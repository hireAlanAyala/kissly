// The Node-API half of a handlers' process: JavaScript's way to the core
// under every sidecar (packages/core/sidecar_core.h, src/sidecar_core.zig).
// The core alone reads and writes the memory shared with the server, and
// keeps rule H, the hand-off. This file checks JavaScript's arguments,
// makes one call of the core, and says its status as a value or a throw.
// A CALL reaches JavaScript as a copy, an answer leaves it as bytes of
// its own: no address in the shared memory is given out.
//
// The request region goes through `openRequests` and `pollRequests`, the
// worker region through `openWorkers` and the worker calls below. The
// server's socket is JavaScript's (sidecar.ts), so a region is opened
// without one (`sidecar_open_region`). `mmapShm` maps a region whole, for
// a test that plays the server.
//
// Every call is on Node's one thread, which is each core's owning thread.

#include <node_api.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "sidecar_core.h"

// The words of a status that no call of this file expects: the core
// refused in a way that is this file's mistake, or the server's.
static napi_value status_throw(napi_env env, const char *call, sidecar_status status) {
  char message[96];
  snprintf(message, sizeof(message), "%s: the core answered %d", call, (int)status);
  napi_throw_error(env, NULL, message);
  return NULL;
}

// mmap_shm(name, size) → Buffer backed by shared memory
static napi_value mmap_shm(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value args[2];
  napi_get_cb_info(env, info, &argc, args, NULL, NULL);

  // Get name string.
  char name[256];
  size_t name_len;
  napi_get_value_string_utf8(env, args[0], name, sizeof(name), &name_len);

  // Get size.
  int64_t size;
  napi_get_value_int64(env, args[1], &size);

  // Boundary assertions: validate external JS args.
  if (name_len == 0 || name_len >= sizeof(name)) {
    napi_throw_error(env, NULL, "shm name empty or too long");
    return NULL;
  }
  if (size <= 0 || size > 256 * 1024 * 1024) {
    napi_throw_error(env, NULL, "shm size out of range");
    return NULL;
  }

  // Open shared memory.
  int fd = shm_open(name, O_RDWR, 0600);
  if (fd < 0) {
    napi_throw_error(env, NULL, "shm_open failed");
    return NULL;
  }

  // Map it.
  void *ptr = mmap(NULL, (size_t)size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
  close(fd);
  if (ptr == MAP_FAILED) {
    napi_throw_error(env, NULL, "mmap failed");
    return NULL;
  }

  // Create an external Buffer backed by the mmap'd memory.
  // The Buffer shares the memory — no copy.
  napi_value buffer;
  napi_create_external_buffer(env, (size_t)size, ptr, NULL, NULL, &buffer);
  return buffer;
}

// =====================================================================
// A region, opened.
//
// openRequests(name, processId, about) → handle
// openWorkers(name, processId, about) → handle
//   name: the region's name, with its leading "/".
//   processId: this process, as it tells the server in READY (BigInt,
//     not 0). A CALL is run only if its slot names this process:
//     another sidecar process looks at the same slots.
//   about: { protocol, frameMax } as generated beside the JavaScript that
//     calls (protocol_generated.ts), compared with the core's own
//     (`sidecar_about_read`): JavaScript of one protocol beside native
//     code of another is refused here, not discovered as a lost CALL.
//   The handle's `slotCount`, `frameMax` and `size` are the region's.
// closeRegion(handle): the core's place given back now. A handle that is
//   collected closes itself; a test that opens many closes each, since
//   when Node collects is nobody's to count on (the core holds
//   SIDECAR_CORES_MAX at once).
// processorYields(handle) → how many looks gave the processor up; for
//   the tests.
// =====================================================================

// A worker's run as JavaScript names it, by its slot and assignment, and
// the ticket the core knows it by. The newest of its slot: kept past its
// finish, for `workerHeld`.
typedef struct {
  uint64_t ticket; // 0: no run was taken in this slot
  uint64_t assignment;
  // The QUERYs of the run the core took, and whether the last one's
  // reply was taken: JavaScript says which QUERY it means (`k`), and one
  // that is not next is its mistake, refused before the core is asked.
  uint32_t handed;
  bool replied;
} region_run;

typedef struct {
  sidecar_core *core; // NULL once closed
  sidecar_frame *frame;
  uint8_t *copy; // SIDECAR_FRAME_MAX bytes: what the core copies a frame into
  uint32_t slot_count;
  uint32_t role; // SIDECAR_ROLE_REQUESTS or SIDECAR_ROLE_WORKER
  region_run *runs; // slot_count of them
  bool polling; // inside pollRequests: its callback may not close the region
} region;

static void region_close(region *opened) {
  if (opened->core == NULL) return;
  // No call is running on the core: every call is on this thread, and
  // `polling` refuses the one that could be under way (`close_region`).
  if (sidecar_close(opened->core) != SIDECAR_OK) abort();
  opened->core = NULL;
  opened->frame = NULL;
}

static void region_finalize(napi_env env, void *data, void *hint) {
  (void)env;
  (void)hint;
  region *opened = (region *)data;
  region_close(opened);
  free(opened->copy);
  free(opened->runs);
  free(opened);
}

static napi_value fail(napi_env env, const char *message) {
  napi_throw_error(env, NULL, message);
  return NULL;
}

// The handle's region, open. `call` names who asks, for the throw.
static region *region_of(napi_env env, napi_value handle, const char *call) {
  napi_value external;
  region *opened = NULL;
  char message[96];
  if (napi_get_named_property(env, handle, "map", &external) != napi_ok ||
      napi_get_value_external(env, external, (void **)&opened) != napi_ok || opened == NULL) {
    snprintf(message, sizeof(message), "%s: not a handle of openRequests or openWorkers", call);
    napi_throw_error(env, NULL, message);
    return NULL;
  }
  if (opened->core == NULL) {
    snprintf(message, sizeof(message), "%s: the region is closed", call);
    napi_throw_error(env, NULL, message);
    return NULL;
  }
  return opened;
}

static int64_t about_get(napi_env env, napi_value about, const char *name) {
  napi_value value;
  int64_t result = -1;
  if (napi_get_named_property(env, about, name, &value) != napi_ok) return -1;
  if (napi_get_value_int64(env, value, &result) != napi_ok) return -1;
  return result;
}

static napi_value region_open(napi_env env, napi_callback_info info, uint32_t role,
                              const char *call) {
  size_t argc = 3;
  napi_value argv[3];
  char message[384];
  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc != 3) {
    snprintf(message, sizeof(message), "%s takes 3 arguments", call);
    return fail(env, message);
  }
  char name[256];
  size_t name_len = 0;
  if (napi_get_value_string_utf8(env, argv[0], name, sizeof(name), &name_len) != napi_ok ||
      name_len < 2 || name_len >= sizeof(name) - 1 || name[0] != '/') {
    return fail(env, "a region's name begins with \"/\" and has under 254 bytes after it");
  }
  uint64_t process = 0;
  bool lossless = false;
  if (napi_get_value_bigint_uint64(env, argv[1], &process, &lossless) != napi_ok ||
      !lossless || process == 0) {
    return fail(env, "processId must be a BigInt of 64 bits, not 0");
  }
  sidecar_about about;
  sidecar_about_read(&about);
  int64_t protocol = about_get(env, argv[2], "protocol");
  int64_t frame_max = about_get(env, argv[2], "frameMax");
  if (protocol != (int64_t)about.protocol || frame_max != (int64_t)about.frame_max) {
    snprintf(message, sizeof(message),
             "this JavaScript was generated for protocol %lld and frames of %lld bytes, and the "
             "native addon beside it is of protocol %u and frames of %u: run `kissly build`, which puts both in place",
             (long long)protocol, (long long)frame_max, about.protocol, about.frame_max);
    return fail(env, message);
  }

  region *opened = calloc(1, sizeof(region));
  uint8_t *copy = malloc(SIDECAR_FRAME_MAX);
  if (opened == NULL || copy == NULL) {
    free(opened);
    free(copy);
    return fail(env, "out of memory");
  }
  opened->copy = copy;

  // The core's words of a refusal, after this call's own.
  size_t said = (size_t)snprintf(message, sizeof(message), "%s: ", call);
  sidecar_region_options options = {
    .region = name + 1,
    .process = process,
    .role = role,
    .message_size = (uint32_t)(sizeof(message) - said),
    .message = (uint8_t *)message + said,
  };
  sidecar_status status = sidecar_open_region(&options, &opened->core);
  if (status != SIDECAR_OK) {
    opened->core = NULL;
    region_finalize(env, opened, NULL);
    if (status == SIDECAR_REFUSED) return fail(env, message);
    if (status == SIDECAR_OUT_OF_ORDER) {
      snprintf(message + said, sizeof(message) - said,
               "this process has %s open as process %llu already", name,
               (unsigned long long)process);
      return fail(env, message);
    }
    return status_throw(env, call, status);
  }
  sidecar_info region_info;
  status = sidecar_frame_open(opened->core, opened->copy, SIDECAR_FRAME_MAX, &opened->frame);
  if (status == SIDECAR_OK) status = sidecar_info_read(opened->core, &region_info);
  if (status == SIDECAR_OK) {
    opened->slot_count = region_info.slot_count;
    opened->role = role;
    opened->runs = calloc(region_info.slot_count, sizeof(region_run));
  }
  if (status != SIDECAR_OK || opened->runs == NULL) {
    region_finalize(env, opened, NULL);
    if (status != SIDECAR_OK) return status_throw(env, call, status);
    return fail(env, "out of memory");
  }

  napi_value handle, external, value;
  napi_create_object(env, &handle);
  napi_create_external(env, opened, region_finalize, NULL, &external);
  napi_set_named_property(env, handle, "map", external);
  napi_create_uint32(env, region_info.slot_count, &value);
  napi_set_named_property(env, handle, "slotCount", value);
  napi_create_uint32(env, about.frame_max, &value);
  napi_set_named_property(env, handle, "frameMax", value);
  napi_create_double(env, (double)region_info.region_size, &value);
  napi_set_named_property(env, handle, "size", value);
  return handle;
}

static napi_value open_requests(napi_env env, napi_callback_info info) {
  return region_open(env, info, SIDECAR_ROLE_REQUESTS, "openRequests");
}

static napi_value open_workers(napi_env env, napi_callback_info info) {
  return region_open(env, info, SIDECAR_ROLE_WORKER, "openWorkers");
}

// The one argument of a call that takes the handle alone.
static region *handle_arg(napi_env env, napi_callback_info info, const char *call) {
  size_t argc = 1;
  napi_value argv[1];
  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc != 1) {
    char message[96];
    snprintf(message, sizeof(message), "%s takes 1 argument", call);
    napi_throw_error(env, NULL, message);
    return NULL;
  }
  return region_of(env, argv[0], call);
}

// Whether the region is of the role the call is for: a poll takes
// requests, the worker calls a worker's runs. Thrown when not.
static bool role_is(napi_env env, const region *opened, uint32_t role, const char *call) {
  if (opened->role == role) return true;
  char message[96];
  snprintf(message, sizeof(message), "%s: a handle of %s", call,
           role == SIDECAR_ROLE_REQUESTS ? "openWorkers" : "openRequests");
  napi_throw_error(env, NULL, message);
  return false;
}

// The bytes of a Buffer or a Uint8Array. Nothing else is bytes: another
// typed array's length counts elements.
static bool bytes_of(napi_env env, napi_value value, void **data, size_t *len) {
  bool is_typed = false;
  napi_typedarray_type type = napi_int8_array;
  if (napi_is_typedarray(env, value, &is_typed) != napi_ok || !is_typed) return false;
  if (napi_get_typedarray_info(env, value, &type, len, data, NULL, NULL) != napi_ok) return false;
  return type == napi_uint8_array;
}

static napi_value close_region(napi_env env, napi_callback_info info) {
  region *opened = handle_arg(env, info, "closeRegion");
  if (opened == NULL) return NULL;
  if (opened->polling) return fail(env, "closeRegion: from inside the region's own poll");
  region_close(opened);
  return NULL;
}

static napi_value processor_yields_read(napi_env env, napi_callback_info info) {
  region *opened = handle_arg(env, info, "processorYields");
  if (opened == NULL) return NULL;
  sidecar_counters counters;
  sidecar_status status = sidecar_counters_read(opened->core, &counters);
  if (status != SIDECAR_OK) return status_throw(env, "processorYields", status);
  napi_value result;
  napi_create_double(env, (double)counters.yields, &result);
  return result;
}

// =====================================================================
// The request region: take, run and finish in one call. JavaScript only
// runs the handler.
//
// pollRequests(handle, callback) → how many CALLs were answered
//   callback(slotIndex, funcIndex, requestId, argsBuffer) → resultBuffer
//   funcIndex: 0=route, 1=prefetch, 2=handle, 3=render, 4=handle_render,
//   5=route_prefetch, 6=submitted_prefetch, -1=unknown
//   argsBuffer is a copy of the process's own: the frame is used again
//   by the next CALL, and a handler may keep what it was given.
//   CALLs are taken until none is left, at most one for each slot: a
//   poll never runs for longer than the region is wide.
//   Every CALL taken is finished, whatever the callback did: with its
//   result, or with nothing if it threw, gave no buffer, gave one longer
//   than the slot, or gave one that does not begin with the CALL's
//   request id. After either of the last two the poll throws too: such
//   an answer is this SDK's fault, and the process stops on it. The
//   server has the slot's finish by then, so its request fails at once
//   and waits for no time limit.
// =====================================================================

// Map CALL function name to index. Returns -1 for unknown.
static int func_name_index(const uint8_t *name, uint16_t len) {
  if (len == 5 && memcmp(name, "route", 5) == 0) return 0;
  if (len == 8 && memcmp(name, "prefetch", 8) == 0) return 1;
  if (len == 6 && memcmp(name, "handle", 6) == 0) return 2;
  if (len == 6 && memcmp(name, "render", 6) == 0) return 3;
  if (len == 13 && memcmp(name, "handle_render", 13) == 0) return 4;
  if (len == 14 && memcmp(name, "route_prefetch", 14) == 0) return 5;
  if (len == 18 && memcmp(name, "submitted_prefetch", 18) == 0) return 6;
  return -1;
}

// The CALL of `call`, held, is given up: finished with nothing.
static void call_abandon(region *opened, const sidecar_call *call) {
  if (sidecar_finish(opened->core, call->ticket, NULL, 0) != SIDECAR_OK) abort();
}

static napi_value poll_requests(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value argv[2];
  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc != 2) return fail(env, "pollRequests takes 2 arguments");
  region *opened = region_of(env, argv[0], "pollRequests");
  if (opened == NULL) return NULL;
  if (!role_is(env, opened, SIDECAR_ROLE_REQUESTS, "pollRequests")) return NULL;
  if (opened->polling) return fail(env, "pollRequests: from inside the region's own poll");
  napi_value callback = argv[1];
  int found = 0;

  for (uint32_t taken = 0; taken < opened->slot_count; taken++) {
    sidecar_call call;
    sidecar_status status = sidecar_take(opened->core, opened->frame, &call);
    if (status == SIDECAR_NONE) break;
    if (status != SIDECAR_OK) return status_throw(env, "pollRequests", status);

    const uint8_t *frame = opened->copy;
    int func_idx = func_name_index(frame + call.name_offset, (uint16_t)call.name_len);
    napi_value args_buf;
    void *args_data = NULL;
    if (napi_create_buffer_copy(env, call.frame_len - call.args_offset, frame + call.args_offset,
                                &args_data, &args_buf) != napi_ok) {
      // No buffer to hand on (out of memory): the CALL is not run, the
      // slot is finished with nothing, and the error goes to the poll's
      // caller.
      call_abandon(opened, &call);
      return fail(env, "pollRequests: the CALL's args could not be copied");
    }

    // requestId is u64 — passed as BigInt (u32 wrapped at 24h sustained 50K rps).
    napi_value js_slot, js_func, js_reqid;
    napi_create_int32(env, (int32_t)call.slot, &js_slot);
    napi_create_int32(env, func_idx, &js_func);
    napi_create_bigint_uint64(env, call.request_id, &js_reqid);

    napi_value js_args[4] = { js_slot, js_func, js_reqid, args_buf };
    napi_value js_result;
    napi_value global;
    napi_get_global(env, &global);
    opened->polling = true;
    napi_status called = napi_call_function(env, global, callback, 4, js_args, &js_result);
    opened->polling = false;
    // The callback threw: the slot is finished with nothing, and the
    // exception, pending, goes to whoever called the poll.
    if (called != napi_ok) {
      call_abandon(opened, &call);
      return NULL;
    }

    void *result_data = NULL;
    size_t result_len = 0;
    bool is_buf = bytes_of(env, js_result, &result_data, &result_len);
    if (!is_buf || result_len == 0) {
      call_abandon(opened, &call);
      continue;
    }
    // A result longer than the slot is refused whole: nothing of it is
    // written, and the slot is finished with nothing. The sidecar never
    // builds one (shm_client.ts, answerChecked).
    if (result_len > SIDECAR_FRAME_MAX) {
      call_abandon(opened, &call);
      char message[128];
      snprintf(message, sizeof(message),
               "pollRequests: a result of %zu bytes for a slot of %u: not written", result_len,
               (unsigned)SIDECAR_FRAME_MAX);
      napi_throw_range_error(env, NULL, message);
      return NULL;
    }
    // An answer that does not begin with its CALL's request id: the core
    // refuses it below and finishes the CALL with nothing, and the server,
    // which sees no more than that, ends this process at once. The cause
    // is said here, on standard error, before the finish can be seen: the
    // throw's words would come too late to be printed.
    const uint8_t *answer = (const uint8_t *)result_data;
    uint64_t answer_id = 0;
    for (size_t at = 1; at < 9 && at < result_len; at++) answer_id = answer_id << 8 | answer[at];
    if (result_len < 9 || answer_id != call.request_id) {
      char message[168];
      int said = snprintf(message, sizeof(message),
                          "pollRequests: a result that does not begin with the request id of "
                          "its CALL (%llu): not written, and the CALL is finished with nothing\n",
                          (unsigned long long)call.request_id);
      ssize_t written = write(STDERR_FILENO, message, (size_t)said);
      (void)written;
      status = sidecar_finish(opened->core, call.ticket, answer, (uint32_t)result_len);
      // The core's check is this one: it cannot have taken the answer.
      if (status != SIDECAR_NOT_THIS_CALL) abort();
      message[said - 1] = 0;
      return fail(env, message);
    }
    // Checked by the core, then copied into the answer area, then `done`.
    status = sidecar_finish(opened->core, call.ticket, answer, (uint32_t)result_len);
    // NOT_THIS_CALL and TOO_LONG were refused above; NOT_HELD and
    // QUERY_STANDS cannot be: the CALL was taken in this call, on the one
    // thread, and asks nothing.
    if (status != SIDECAR_OK) abort();
    found++;
  }

  napi_value js_found;
  napi_create_int32(env, found, &js_found);
  return js_found;
}

// =====================================================================
// The worker region: the worker host's (worker_host.ts) one way to its
// slots. Every call names the slot and the assignment its run was taken
// under. Every call but `takeWorker` throws, storing and
// loading nothing of the slot, when the slot is not held under that
// assignment (the run finished, or was never this process's; `workerHeld`
// throws for a run that was never this process's, only), and a
// query or a look for its reply when it is not that query's turn: a
// caller's mistake, which must not reach a slot the server may be
// reading or may have given to another process.
//
// takeWorker(handle) → null | { slot, assignment, requestId, name, args }
//   The next CALL that is this process's to run, with copies of its name
//   and args. One it cannot read, has run, or that was cancelled before
//   it ran is finished with nothing as it is taken, and passed over.
// workerCancelled(handle, slot, assignment) → bool: the server gave the
//   run up.
// workerQuery(handle, slot, assignment, k, query) → bool
//   The run's k-th QUERY handed over: true, the turn is the server's;
//   false, the run was stopped and nothing was stored. Throws unless k
//   is 1 with no QUERY handed over yet, or the last one's + 1 with its
//   reply taken; and for a QUERY that does not begin with the run's
//   request id.
// workerReply(handle, slot, assignment, k, requestId, queryId)
//   → undefined (the turn is still the server's) | null (stopped) |
//     false (an answer that is not this query's) | Buffer (a copy of the
//     QUERY_RESULT). Throws unless the k-th QUERY stands unanswered. The
//     core checks the answer against the ids of the QUERY it handed
//     over; the two given here are only checked to be ids.
// workerFinish(handle, slot, assignment, result): checked, then the
//   RESULT copied into the answer area, then `done`. A result longer than
//   the area, or one that does not begin with the run's request id, is
//   not written: the slot is finished with nothing, and the call throws.
//   Throws, and stores nothing, while a QUERY of the run stands
//   unanswered and the run was not stopped: the answer area is the
//   server's until its reply.
// workerFinishNothing(handle, slot, assignment): finished with nothing;
//   refused as workerFinish is.
// workerHeld(handle, slot, assignment) → bool: the server has not taken
//   the slot back since this process took that run (`sidecar_collected`:
//   one word of a slot the process finished with, and nothing else). The
//   run is the newest this process took in the slot, finished or not.
// =====================================================================

// The handle, the slot and the assignment every worker call starts with;
// the run they name, or NULL with nothing thrown when the slot's newest
// run is another.
static int worker_args(napi_env env, napi_callback_info info, size_t argc_expected,
                       napi_value *argv, const char *call, region **opened, region_run **run,
                       uint32_t *index, uint64_t *a) {
  size_t argc = argc_expected;
  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc != argc_expected) {
    napi_throw_error(env, NULL, "a worker call with the wrong number of arguments");
    return 0;
  }
  *opened = region_of(env, argv[0], call);
  if (*opened == NULL) return 0;
  if (!role_is(env, *opened, SIDECAR_ROLE_WORKER, call)) return 0;
  bool lossless = false;
  if (napi_get_value_uint32(env, argv[1], index) != napi_ok || *index >= (*opened)->slot_count) {
    napi_throw_range_error(env, NULL, "a worker slot past the region");
    return 0;
  }
  if (napi_get_value_bigint_uint64(env, argv[2], a, &lossless) != napi_ok || !lossless ||
      *a == 0) {
    napi_throw_error(env, NULL, "an assignment is a BigInt of 64 bits, not 0");
    return 0;
  }
  region_run *newest = &(*opened)->runs[*index];
  *run = newest->ticket != 0 && newest->assignment == *a ? newest : NULL;
  return 1;
}

static napi_value not_held_throw(napi_env env, const char *call, uint32_t index, uint64_t a) {
  char message[160];
  snprintf(message, sizeof(message),
           "%s: slot %u is not held under assignment %llu: its run has finished, or was "
           "never this process's",
           call, index, (unsigned long long)a);
  napi_throw_error(env, NULL, message);
  return NULL;
}

// worker_args, and the slot held under the assignment: a run that has
// finished, or was never this process's, reaches nothing of the slot.
// The core says which (`sidecar_stopped`), before any other argument is
// looked at: `stopped`, when not NULL, is whether the server gave the run
// up.
static region_run *worker_held_args(napi_env env, napi_callback_info info,
                                    size_t argc_expected, napi_value *argv, const char *call,
                                    region **opened, uint32_t *index, uint64_t *a,
                                    bool *stopped) {
  region_run *run = NULL;
  if (!worker_args(env, info, argc_expected, argv, call, opened, &run, index, a)) return NULL;
  sidecar_status status =
      run == NULL ? SIDECAR_NOT_HELD : sidecar_stopped((*opened)->core, run->ticket);
  if (status == SIDECAR_NOT_HELD) {
    not_held_throw(env, call, *index, *a);
    return NULL;
  }
  if (status != SIDECAR_OK && status != SIDECAR_STOPPED) {
    status_throw(env, call, status);
    return NULL;
  }
  if (stopped != NULL) *stopped = status == SIDECAR_STOPPED;
  return run;
}

// A worker's finish, with what the core refuses said as a throw. 1 when
// the slot is finished with the bytes given.
static int worker_finish_checked(napi_env env, region *opened, region_run *run, uint32_t index,
                                 const uint8_t *answer, uint32_t len, const char *call) {
  char message[200];
  sidecar_status status = sidecar_finish(opened->core, run->ticket, answer, len);
  switch (status) {
    case SIDECAR_OK:
      return 1;
    case SIDECAR_QUERY_STANDS:
      snprintf(message, sizeof(message),
               "%s: QUERY %u of this run stands unanswered: the answer area is the server's "
               "until its reply, and nothing was stored",
               call, run->handed);
      napi_throw_error(env, NULL, message);
      return 0;
    case SIDECAR_NOT_THIS_CALL:
      snprintf(message, sizeof(message),
               "%s: a RESULT that does not begin with the request id of its run: not written, "
               "and the run is finished with nothing",
               call);
      napi_throw_error(env, NULL, message);
      return 0;
    case SIDECAR_NOT_HELD:
      not_held_throw(env, call, index, run->assignment);
      return 0;
    default:
      status_throw(env, call, status);
      return 0;
  }
}

static napi_value take_worker(napi_env env, napi_callback_info info) {
  region *opened = handle_arg(env, info, "takeWorker");
  if (opened != NULL && !role_is(env, opened, SIDECAR_ROLE_WORKER, "takeWorker")) return NULL;
  if (opened == NULL) return NULL;
  napi_value result;
  napi_get_null(env, &result);
  sidecar_call call;
  sidecar_status status = sidecar_take(opened->core, opened->frame, &call);
  if (status == SIDECAR_NONE) return result;
  if (status != SIDECAR_OK) return status_throw(env, "takeWorker", status);
  if (call.slot >= opened->slot_count) abort();

  const uint8_t *frame = opened->copy;
  napi_value js_slot, js_a, js_id, js_name, js_args;
  void *data = NULL;
  if (napi_create_buffer_copy(env, call.name_len, frame + call.name_offset, &data, &js_name) !=
          napi_ok ||
      napi_create_buffer_copy(env, call.frame_len - call.args_offset, frame + call.args_offset,
                              &data, &js_args) != napi_ok) {
    // Not run: finished with nothing, and the error goes to the caller.
    call_abandon(opened, &call);
    return fail(env, "takeWorker: the CALL could not be copied");
  }
  opened->runs[call.slot] = (region_run){ .ticket = call.ticket, .assignment = call.assignment };
  napi_create_uint32(env, call.slot, &js_slot);
  napi_create_bigint_uint64(env, call.assignment, &js_a);
  napi_create_bigint_uint64(env, call.request_id, &js_id);
  napi_create_object(env, &result);
  napi_set_named_property(env, result, "slot", js_slot);
  napi_set_named_property(env, result, "assignment", js_a);
  napi_set_named_property(env, result, "requestId", js_id);
  napi_set_named_property(env, result, "name", js_name);
  napi_set_named_property(env, result, "args", js_args);
  return result;
}

static napi_value worker_cancelled(napi_env env, napi_callback_info info) {
  napi_value argv[3];
  region *opened;
  uint32_t index;
  uint64_t a;
  bool stopped = false;
  if (worker_held_args(env, info, 3, argv, "workerCancelled", &opened, &index, &a, &stopped) ==
      NULL) {
    return NULL;
  }
  napi_value result;
  napi_get_boolean(env, stopped, &result);
  return result;
}

// What is said of a `k` that is not the run's next QUERY, or of a QUERY
// handed over while one stands.
static napi_value query_refused_throw(napi_env env, uint32_t k, const region_run *run) {
  char message[200];
  snprintf(message, sizeof(message),
           "workerQuery: QUERY %u is not this run's to hand over: the last handed over is %u, "
           "%s; one stands at a time, each after the reply to the one before is taken",
           k, run->handed,
           run->handed == 0 ? "none" : run->replied ? "its reply taken" : "its reply not taken");
  napi_throw_error(env, NULL, message);
  return NULL;
}

// The most QUERYs a run hands over (`exchanges_max`, shm_layout.zig): the
// core refuses the next (QUERIES_SPENT), and JavaScript's `k` past it is
// refused here in its own terms.
#define WORKER_QUERIES_MAX 65u

static napi_value worker_query(napi_env env, napi_callback_info info) {
  napi_value argv[5];
  region *opened;
  uint32_t index;
  uint64_t a;
  region_run *run =
      worker_held_args(env, info, 5, argv, "workerQuery", &opened, &index, &a, NULL);
  if (run == NULL) return NULL;
  uint32_t k = 0;
  if (napi_get_value_uint32(env, argv[3], &k) != napi_ok || k == 0 || k > WORKER_QUERIES_MAX) {
    napi_throw_range_error(env, NULL, "workerQuery: k is 1 to 65");
    return NULL;
  }
  void *query = NULL;
  size_t query_len = 0;
  if (!bytes_of(env, argv[4], &query, &query_len)) {
    return fail(env, "workerQuery: the QUERY is a Uint8Array");
  }
  if (query_len == 0 || query_len > SIDECAR_FRAME_MAX) {
    napi_throw_range_error(env, NULL, "workerQuery: a QUERY of 1 byte to the slot's area");
    return NULL;
  }
  if (k != run->handed + 1 || (run->handed != 0 && !run->replied)) {
    return query_refused_throw(env, k, run);
  }
  napi_value result;
  sidecar_status status =
      sidecar_query(opened->core, run->ticket, (const uint8_t *)query, (uint32_t)query_len);
  switch (status) {
    case SIDECAR_OK:
      run->handed = k;
      run->replied = false;
      napi_get_boolean(env, true, &result);
      return result;
    case SIDECAR_STOPPED:
      napi_get_boolean(env, false, &result);
      return result;
    case SIDECAR_QUERY_STANDS:
    case SIDECAR_QUERIES_SPENT:
      return query_refused_throw(env, k, run);
    case SIDECAR_NOT_THIS_CALL:
      return fail(env, "workerQuery: a QUERY that does not begin with the request id of its "
                       "run: nothing was stored");
    case SIDECAR_NOT_HELD:
      return not_held_throw(env, "workerQuery", index, a);
    default:
      return status_throw(env, "workerQuery", status);
  }
}

static napi_value worker_reply(napi_env env, napi_callback_info info) {
  napi_value argv[6];
  region *opened;
  uint32_t index;
  uint64_t a;
  region_run *run =
      worker_held_args(env, info, 6, argv, "workerReply", &opened, &index, &a, NULL);
  if (run == NULL) return NULL;
  uint32_t k = 0, query_id = 0;
  uint64_t request_id = 0;
  bool lossless = false;
  if (napi_get_value_uint32(env, argv[3], &k) != napi_ok || k == 0 || k > WORKER_QUERIES_MAX ||
      napi_get_value_bigint_uint64(env, argv[4], &request_id, &lossless) != napi_ok ||
      !lossless || napi_get_value_uint32(env, argv[5], &query_id) != napi_ok ||
      query_id > 0xffff) {
    napi_throw_range_error(env, NULL, "workerReply: k 1 to 65, a request id, a query id");
    return NULL;
  }
  uint32_t len = 0;
  napi_value result;
  sidecar_status status = k != run->handed || run->replied
                              ? SIDECAR_NO_QUERY
                              : sidecar_reply(opened->core, run->ticket, opened->frame, &len);
  switch (status) {
    case SIDECAR_NO_QUERY: {
      char message[160];
      snprintf(message, sizeof(message),
               "workerReply: no QUERY %u of this run stands unanswered (the last handed over is "
               "%u)", k, run->handed);
      return fail(env, message);
    }
    case SIDECAR_WAITING:
      napi_get_undefined(env, &result);
      return result;
    case SIDECAR_STOPPED:
      napi_get_null(env, &result);
      return result;
    case SIDECAR_BROKEN:
      run->replied = true;
      napi_get_boolean(env, false, &result);
      return result;
    case SIDECAR_OK: {
      run->replied = true;
      void *data = NULL;
      if (napi_create_buffer_copy(env, len, opened->copy, &data, &result) != napi_ok) {
        return fail(env, "workerReply: the answer could not be copied");
      }
      return result;
    }
    case SIDECAR_NOT_HELD:
      return not_held_throw(env, "workerReply", index, a);
    default:
      return status_throw(env, "workerReply", status);
  }
}

static napi_value worker_finish(napi_env env, napi_callback_info info) {
  napi_value argv[4];
  region *opened;
  uint32_t index;
  uint64_t a;
  region_run *run =
      worker_held_args(env, info, 4, argv, "workerFinish", &opened, &index, &a, NULL);
  if (run == NULL) return NULL;
  void *data = NULL;
  size_t len = 0;
  if (!bytes_of(env, argv[3], &data, &len)) {
    if (!worker_finish_checked(env, opened, run, index, NULL, 0, "workerFinish")) return NULL;
    return fail(env, "workerFinish: the RESULT is a Uint8Array");
  }
  if (len == 0 || len > SIDECAR_FRAME_MAX) {
    if (!worker_finish_checked(env, opened, run, index, NULL, 0, "workerFinish")) return NULL;
    napi_throw_range_error(env, NULL, "workerFinish: a RESULT of 1 byte to the slot's area: "
                           "finished with nothing");
    return NULL;
  }
  worker_finish_checked(env, opened, run, index, (const uint8_t *)data, (uint32_t)len,
                        "workerFinish");
  return NULL;
}

static napi_value worker_finish_nothing(napi_env env, napi_callback_info info) {
  napi_value argv[3];
  region *opened;
  uint32_t index;
  uint64_t a;
  region_run *run =
      worker_held_args(env, info, 3, argv, "workerFinishNothing", &opened, &index, &a, NULL);
  if (run == NULL) return NULL;
  worker_finish_checked(env, opened, run, index, NULL, 0, "workerFinishNothing");
  return NULL;
}

static napi_value worker_held(napi_env env, napi_callback_info info) {
  napi_value argv[3];
  region *opened;
  region_run *run = NULL;
  uint32_t index;
  uint64_t a;
  if (!worker_args(env, info, 3, argv, "workerHeld", &opened, &run, &index, &a)) return NULL;
  // A run this process never took: the caller's mistake, as in every
  // other call, and nothing of the slot is loaded for it.
  if (run == NULL) return not_held_throw(env, "workerHeld", index, a);
  sidecar_status status = sidecar_collected(opened->core, run->ticket);
  // NOT_HELD: the run is not finished, so the slot is this process's
  // still, and the server has not taken it back.
  if (status == SIDECAR_NOT_HELD) status = SIDECAR_WAITING;
  if (status != SIDECAR_OK && status != SIDECAR_WAITING) {
    return status_throw(env, "workerHeld", status);
  }
  napi_value result;
  napi_get_boolean(env, status == SIDECAR_WAITING, &result);
  return result;
}

// markup.zig: whether the bytes hold a control byte markup may not.
bool markup_control_held(const uint8_t *bytes, size_t length);

// controlHeld(bytes, length) → bool: whether the first `length` bytes of
// the Uint8Array `bytes`, UTF-8, hold a control byte markup may not. Nothing
// of them is kept.
static napi_value control_held(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value argv[2];
  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  napi_typedarray_type type = napi_int8_array;
  size_t room = 0;
  void *bytes = NULL;
  uint32_t length = 0;
  if (argc != 2 ||
      napi_get_typedarray_info(env, argv[0], &type, &room, &bytes, NULL, NULL) != napi_ok ||
      type != napi_uint8_array || napi_get_value_uint32(env, argv[1], &length) != napi_ok ||
      length > room) {
    napi_throw_error(env, NULL, "controlHeld takes a Uint8Array and a length within it");
    return NULL;
  }
  napi_value result;
  napi_get_boolean(env, length > 0 && markup_control_held(bytes, length), &result);
  return result;
}

static napi_value init(napi_env env, napi_value exports) {
  static const struct {
    const char *name;
    napi_callback function;
  } functions[] = {
    { "controlHeld", control_held },
    { "mmapShm", mmap_shm },
    { "openRequests", open_requests },
    { "openWorkers", open_workers },
    { "closeRegion", close_region },
    { "processorYields", processor_yields_read },
    { "pollRequests", poll_requests },
    { "takeWorker", take_worker },
    { "workerCancelled", worker_cancelled },
    { "workerQuery", worker_query },
    { "workerReply", worker_reply },
    { "workerFinish", worker_finish },
    { "workerFinishNothing", worker_finish_nothing },
    { "workerHeld", worker_held },
  };
  for (size_t index = 0; index < sizeof(functions) / sizeof(functions[0]); index++) {
    napi_value fn;
    napi_create_function(env, functions[index].name, NAPI_AUTO_LENGTH, functions[index].function,
                         NULL, &fn);
    napi_set_named_property(env, exports, functions[index].name, fn);
  }
  return exports;
}

NAPI_MODULE(NODE_GYP_MODULE_NAME, init)
