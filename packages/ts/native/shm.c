// The Node-API half of a handlers' process: JavaScript's way to the core
// under every sidecar (packages/core/sidecar_core.h, src/sidecar_core.zig).
// The core alone reads and writes the memory shared with the server, and
// keeps rule H, the hand-off. This file checks JavaScript's arguments,
// makes one call of the core, and says its status as a value or a throw.
// A CALL reaches JavaScript as a copy, an answer leaves it as bytes of
// its own: no address in the shared memory is given out.
//
// A region is opened for requests (`openRequests`, shm_client.ts) or for a
// worker's runs (`openWorkers`, worker_slot.ts), and both take a CALL and
// finish it by the same calls. The loop is JavaScript's, and so is the
// server's socket (sidecar.ts): a region is opened without one
// (`sidecar_open_region`), and nothing here calls JavaScript back.
// `mmapShm` maps a region whole, for a test that plays the server.
//
// Every call that reaches a region is on one thread, the first that loaded
// this file, which is each core's owning thread: another thread is given
// those calls as a throw (`init`).

#include <node_api.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <fcntl.h>
#include <unistd.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "sidecar_core.h"

// The version of this file's calls, which JavaScript names at the open
// (`nativeAbout.calls`, shm_client.ts) beside the core's protocol: what a
// call is named, takes and gives is this file's own, and can change while
// the protocol stays.
#define CALLS_VERSION 2

// What a caller's `call` holds, a BigUint64Array: `take` writes all of it,
// the calls on a CALL that is held read its first two words.
enum {
  CALL_TICKET = 0,
  CALL_REQUEST_ID = 1,
  CALL_FUNCTION = 2,
  CALL_SLOT = 3,
  CALL_NAME_LEN = 4,
  CALL_IDLE_MS = 5,
  CALL_WORDS = 6, // for `take`
  CALL_WORDS_HELD = 2, // for every call after it
};

// The throws. Their words are made only here, once something is wrong.
#define WORDS_MAX 384

__attribute__((format(printf, 2, 3)))
static napi_value fail(napi_env env, const char *format, ...) {
  char message[WORDS_MAX];
  va_list given;
  va_start(given, format);
  vsnprintf(message, sizeof(message), format, given);
  va_end(given);
  napi_throw_error(env, NULL, message);
  return NULL;
}

__attribute__((format(printf, 2, 3)))
static napi_value fail_range(napi_env env, const char *format, ...) {
  char message[WORDS_MAX];
  va_list given;
  va_start(given, format);
  vsnprintf(message, sizeof(message), format, given);
  va_end(given);
  napi_throw_range_error(env, NULL, message);
  return NULL;
}

// The words of a status that no call of this file expects: the core
// refused in a way that is this file's mistake, or the server's.
static napi_value status_throw(napi_env env, const char *call, sidecar_status status) {
  return fail(env, "%s: the core answered %d", call, (int)status);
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
//   about: { protocol, frameMax, calls } of the JavaScript that calls
//     (`nativeAbout`, shm_client.ts), compared with the core's own
//     (`sidecar_about_read`) and with CALLS_VERSION: JavaScript of one
//     build beside native code of another is refused here, not discovered
//     as a lost CALL.
//   The handle is an object: its `slotCount`, `frameMax` and `size` are the
//   region's, and its `region` is a Node-API External, which every call
//   below takes. A caller reads `region` once and keeps it: the External
//   is the cheapest thing Node-API can turn into an address.
// closeRegion(region): the core's place given back now. A region whose
//   External is collected closes itself; a test that opens many closes
//   each, since when Node collects is nobody's to count on (the core holds
//   SIDECAR_CORES_MAX at once).
// processorYields(region) → how many looks gave the processor up; for
//   the tests.
//
// A region's record lives as long as its External: `region_finalize`, the
// External's finaliser, alone frees it, and Node runs that once nothing
// can give the External to a call again. closeRegion closes the core and
// leaves the record, so a closed region that is still held is told as one.
// An External of another addon holds an address this file knows nothing
// about: it is in neither `regions` nor `records`, and is refused unread.
// =====================================================================

typedef struct region {
  struct region *record_next; // in `records`
  sidecar_core *core; // NULL once closed
  sidecar_frame *frame;
  uint8_t *copy; // SIDECAR_FRAME_MAX bytes: what the core copies a frame into
  uint32_t role; // SIDECAR_ROLE_REQUESTS or SIDECAR_ROLE_WORKER
  // The ticket `take` gave last in each slot, and the request id the core
  // named with it. JavaScript's `call` holds both as well, and JavaScript
  // can write over them: which request id an answer should have begun with
  // is said from here. A CALL that is held is the last taken in its slot.
  uint64_t taken_ticket[SIDECAR_FRAMES_MAX];
  uint64_t taken_request_id[SIDECAR_FRAMES_MAX];
} region;

// The regions that are open, which the calls look their External's address
// up in before they read it. The core opens no more than this many, so an
// open that the core granted has a place here.
static region *regions[SIDECAR_CORES_MAX];

// Where `opened` is in the table, or SIDECAR_CORES_MAX.
static size_t region_place(const region *opened) {
  size_t place = 0;
  while (place < SIDECAR_CORES_MAX && regions[place] != opened) place++;
  return place;
}

// Every record that is not freed, open or closed: more than the table
// holds, when closed ones wait for Node to collect them. Walked only to say
// what is wrong with a region that is not open, and to take a record out.
static region *records;

static void region_close(region *opened) {
  size_t place = region_place(opened);
  if (place < SIDECAR_CORES_MAX) regions[place] = NULL;
  if (opened->core == NULL) return;
  // No call is running on the core: every call is on this thread, and
  // none of them runs JavaScript while it is in the core.
  if (sidecar_close(opened->core) != SIDECAR_OK) abort();
  opened->core = NULL;
  opened->frame = NULL;
}

static void region_finalize(napi_env env, void *data, void *hint) {
  (void)env;
  (void)hint;
  region *opened = (region *)data;
  region_close(opened);
  region **link = &records;
  while (*link != NULL && *link != opened) link = &(*link)->record_next;
  if (*link != NULL) *link = opened->record_next;
  free(opened->copy);
  free(opened);
}

// The region of an External, open. `call` names who asks, for the throw.
static region *region_of(napi_env env, napi_value external, const char *call) {
  void *data = NULL;
  bool given = napi_get_value_external(env, external, &data) == napi_ok && data != NULL;
  if (given && region_place(data) < SIDECAR_CORES_MAX) return data;
  // Not an open region's. A record of this file that is not open is closed.
  const region *record = given ? records : NULL;
  while (record != NULL && record != data) record = record->record_next;
  if (record != NULL) {
    fail(env, "%s: the region is closed", call);
  } else {
    fail(env, "%s: not a handle of openRequests or openWorkers", call);
  }
  return NULL;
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
  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc != 3) return fail(env, "%s takes 3 arguments", call);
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
  int64_t calls = about_get(env, argv[2], "calls");
  if (protocol != (int64_t)about.protocol || frame_max != (int64_t)about.frame_max ||
      calls != CALLS_VERSION) {
    return fail(env,
                "this JavaScript was generated for protocol %lld and frames of %lld bytes, and "
                "makes version %lld of the addon's calls; the native addon beside it is of "
                "protocol %u and frames of %u, and has version %d of them: run `kissly build`, "
                "which puts both in place",
                (long long)protocol, (long long)frame_max, (long long)calls, about.protocol,
                about.frame_max, CALLS_VERSION);
  }

  region *opened = calloc(1, sizeof(region));
  uint8_t *copy = malloc(SIDECAR_FRAME_MAX);
  if (opened == NULL || copy == NULL) {
    free(opened);
    free(copy);
    return fail(env, "out of memory");
  }
  opened->copy = copy;

  char refusal[WORDS_MAX - 32] = "";
  sidecar_region_options options = {
    .region = name + 1,
    .process = process,
    .role = role,
    .message_size = sizeof(refusal),
    .message = (uint8_t *)refusal,
  };
  sidecar_status status = sidecar_open_region(&options, &opened->core);
  if (status != SIDECAR_OK) {
    opened->core = NULL;
    region_finalize(env, opened, NULL);
    if (status == SIDECAR_REFUSED) return fail(env, "%s: %s", call, refusal);
    if (status == SIDECAR_OUT_OF_ORDER) {
      return fail(env, "%s: this process has %s open as process %llu already", call, name,
                  (unsigned long long)process);
    }
    return status_throw(env, call, status);
  }
  opened->role = role;
  sidecar_info region_info;
  status = sidecar_frame_open(opened->core, opened->copy, SIDECAR_FRAME_MAX, &opened->frame);
  if (status == SIDECAR_OK) status = sidecar_info_read(opened->core, &region_info);
  if (status != SIDECAR_OK) {
    region_finalize(env, opened, NULL);
    return status_throw(env, call, status);
  }

  napi_value handle, value;
  if (napi_create_object(env, &handle) != napi_ok ||
      napi_create_external(env, opened, region_finalize, NULL, &value) != napi_ok) {
    region_finalize(env, opened, NULL);
    return fail(env, "%s: no handle could be made", call);
  }
  // From here the External's finaliser frees the record, and nothing else.
  opened->record_next = records;
  records = opened;
  if (napi_set_named_property(env, handle, "region", value) != napi_ok) {
    region_close(opened);
    return fail(env, "%s: no handle could be made", call);
  }
  size_t place = region_place(NULL);
  if (place == SIDECAR_CORES_MAX) abort();
  regions[place] = opened;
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

// The arguments of `call`, `count` of them, the first a region's External:
// the region, open, or NULL with a throw.
static region *region_args(napi_env env, napi_callback_info info, const char *call, size_t count,
                           napi_value *argv) {
  size_t argc = count;
  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc != count) {
    fail(env, "%s takes %zu argument%s", call, count, count == 1 ? "" : "s");
    return NULL;
  }
  return region_of(env, argv[0], call);
}

// The words of a caller's `call`, at least `count` of them, or NULL with a
// throw. They stay where they are while the caller keeps the array.
static uint64_t *call_words(napi_env env, napi_value value, size_t count, const char *call) {
  size_t length = 0;
  void *words = NULL;
  // Asked as bytes, which is a view of any kind: which kind a typed array
  // is costs Node-API up to eleven questions, on every call. What is
  // checked is what the words need: their room, and their alignment.
  if (napi_get_buffer_info(env, value, &words, &length) != napi_ok ||
      length < count * sizeof(uint64_t) || (uintptr_t)words % sizeof(uint64_t) != 0) {
    fail(env, "%s: `call` is a BigUint64Array of at least %zu words", call, count);
    return NULL;
  }
  return (uint64_t *)words;
}

// The bytes of a Buffer or a Uint8Array. Nothing else is bytes: another
// typed array's length counts elements.
static bool bytes_of(napi_env env, napi_value value, void **data, size_t *len) {
  napi_typedarray_type type = napi_int8_array;
  if (napi_get_typedarray_info(env, value, &type, len, data, NULL, NULL) != napi_ok) return false;
  return type == napi_uint8_array;
}

// JavaScript's true or false. The call fails for a null argument alone.
static napi_value boolean_of(napi_env env, bool value) {
  napi_value result = NULL;
  napi_get_boolean(env, value, &result);
  return result;
}

static napi_value close_region(napi_env env, napi_callback_info info) {
  napi_value argv[1];
  region *opened = region_args(env, info, "closeRegion", 1, argv);
  if (opened == NULL) return NULL;
  region_close(opened);
  return NULL;
}

static napi_value processor_yields_read(napi_env env, napi_callback_info info) {
  napi_value argv[1];
  region *opened = region_args(env, info, "processorYields", 1, argv);
  if (opened == NULL) return NULL;
  sidecar_counters counters;
  sidecar_status status = sidecar_counters_read(opened->core, &counters);
  if (status != SIDECAR_OK) return status_throw(env, "processorYields", status);
  napi_value result;
  napi_create_double(env, (double)counters.yields, &result);
  return result;
}

// =====================================================================
// A CALL, from its take to its finish. Each call here is one call of the
// core. `call` is a BigUint64Array the caller keeps: `take` writes the
// CALL's words in it, and the calls after it read the ticket, by which the
// core knows the CALL, and the request id. A ticket that is finished, or
// that this process never had, reaches nothing of the shared memory.
//
// take(region, call) → Buffer | null
//   The next CALL that is this process's to run, as a copy. Of a request:
//   its args and no more, since its function is a number (call[2]), and
//   call[4] is 0. Of a worker's run, whose name can be any text: its name
//   and, from call[4] on, its args. The copy is the caller's own: the
//   frame is used again by the next CALL, and a handler may keep what it
//   was given.
//   call: [ticket, request id, function, slot, the name's length, 0].
//   function: 0=route, 1=prefetch, 2=handle, 3=render, 4=handle_render,
//   5=route_prefetch, 6=submitted_prefetch, 255=no name of these (a
//   worker's).
//   A CALL the core cannot read, has run, or that was given up before it
//   ran is finished with nothing as it is taken, and passed over.
//   null: none waits. call[0] is 0, and call[5] how many milliseconds to
//   wait before the next look, 0 for none.
// finish(region, call, answer) → undefined
//   answer: bytes, copied into the slot's answer area before the slot is
//   the server's; or null or undefined: finished with nothing, as a
//   request is with no bytes, and a worker's run too, with a throw.
//   Bytes that do not fit, or that do not begin with the CALL's request
//   id, and an answer that is not bytes: the CALL is finished with
//   nothing, and the call throws. Such an answer is this SDK's fault, and
//   the process stops on it; the server has the slot's finish by then, so
//   the request fails at once and waits for no time limit.
//   Throws, and stores nothing, for a CALL that is not held, and while a
//   QUERY of a run stands unanswered and the run was not stopped: the
//   answer area is the server's until its reply.
// stopped(region, call) → bool: the server gave the CALL up.
//
// Of a worker's run, on a region of openWorkers only:
//
// query(region, call, query) → bool
//   The run's next QUERY handed over: true, the turn is the server's;
//   false, the run was stopped, and nothing was stored. Throws, and stores
//   nothing, while one stands, past the most a run may ask, and for one
//   that does not fit or does not begin with the run's request id.
// reply(region, call) → undefined (the turn is still the server's) | null
//     (stopped) | false (an answer that is not this query's) | Buffer (a
//     copy of the QUERY_RESULT). Throws unless a QUERY stands unanswered.
// collected(region, call) → bool: the server took back the slot that was
//   finished under this ticket, the last finished in its slot. false for
//   a run that is not finished.
//
// waitMs(region) → how many milliseconds to wait before the next look, 0
//   for none: the core's idle rule (`idle_ms`, src/sidecar_core.zig).
// =====================================================================

// The number of a CALL's function, by its name.
#define FUNCTION_UNKNOWN 255

static uint64_t func_name_index(const uint8_t *name, uint32_t len) {
  if (len == 5 && memcmp(name, "route", 5) == 0) return 0;
  if (len == 8 && memcmp(name, "prefetch", 8) == 0) return 1;
  if (len == 6 && memcmp(name, "handle", 6) == 0) return 2;
  if (len == 6 && memcmp(name, "render", 6) == 0) return 3;
  if (len == 13 && memcmp(name, "handle_render", 13) == 0) return 4;
  if (len == 14 && memcmp(name, "route_prefetch", 14) == 0) return 5;
  if (len == 18 && memcmp(name, "submitted_prefetch", 18) == 0) return 6;
  return FUNCTION_UNKNOWN;
}

// The request id the core named with `ticket`, when `ticket` is the last
// taken in its slot: true of every CALL that is held.
static bool request_id_taken(const region *opened, uint64_t ticket, uint64_t *request_id) {
  if (ticket == 0) return false; // No ticket is 0: an empty place.
  for (size_t slot = 0; slot < SIDECAR_FRAMES_MAX; slot++) {
    if (opened->taken_ticket[slot] != ticket) continue;
    *request_id = opened->taken_request_id[slot];
    return true;
  }
  return false;
}

static napi_value not_held_throw(napi_env env, const char *call) {
  return fail(env, "%s: the CALL of this ticket is not held: it was finished, or was never this "
              "process's", call);
}

static napi_value role_throw(napi_env env, const char *call) {
  return fail(env, "%s: a handle of openRequests", call);
}

static napi_value take(napi_env env, napi_callback_info info) {
  napi_value argv[2];
  region *opened = region_args(env, info, "take", 2, argv);
  if (opened == NULL) return NULL;
  uint64_t *words = call_words(env, argv[1], CALL_WORDS, "take");
  if (words == NULL) return NULL;
  words[CALL_TICKET] = 0;

  sidecar_call call;
  sidecar_status status = sidecar_take(opened->core, opened->frame, &call);
  napi_value result = NULL;
  if (status == SIDECAR_NONE) {
    words[CALL_IDLE_MS] = call.idle_ms;
    napi_get_null(env, &result); // Fails for a null argument alone.
    return result;
  }
  if (status != SIDECAR_OK) return status_throw(env, "take", status);
  // The args follow the name, to the frame's end.
  if (call.args_offset != call.name_offset + call.name_len) abort();
  if (call.args_offset > call.frame_len) abort();

  const uint8_t *name = opened->copy + call.name_offset;
  bool named = opened->role == SIDECAR_ROLE_WORKER;
  uint32_t from = named ? call.name_offset : call.args_offset;
  void *data = NULL;
  if (napi_create_buffer_copy(env, call.frame_len - from, opened->copy + from, &data, &result) !=
      napi_ok) {
    // No buffer to hand on (out of memory): the CALL is not run, its slot
    // is finished with nothing, and the error goes to the caller.
    if (sidecar_finish(opened->core, call.ticket, NULL, 0) != SIDECAR_OK) abort();
    return fail(env, "take: the CALL could not be copied");
  }
  if (call.slot < SIDECAR_FRAMES_MAX) {
    opened->taken_ticket[call.slot] = call.ticket;
    opened->taken_request_id[call.slot] = call.request_id;
  }
  words[CALL_TICKET] = call.ticket;
  words[CALL_REQUEST_ID] = call.request_id;
  words[CALL_FUNCTION] = func_name_index(name, call.name_len);
  words[CALL_SLOT] = call.slot;
  words[CALL_NAME_LEN] = named ? call.name_len : 0;
  words[CALL_IDLE_MS] = 0;
  return result;
}

// Whether `answer` begins [tag][the request id, 8 bytes big-endian].
static bool answer_names(const uint8_t *answer, size_t len, uint64_t request_id) {
  if (len < 9) return false;
  uint64_t named = 0;
  for (size_t at = 1; at < 9; at++) named = named << 8 | answer[at];
  return named == request_id;
}

// What is said of an answer that does not begin with its CALL's request id.
#define OTHER_CALL_WORDS                                                      \
  "finish: a result that does not begin with the request id of its CALL "     \
  "(%llu): not written, and the CALL is finished with nothing"

// The same, thrown, with the request id the core named at the take: the one
// in the caller's `call` may have been written over.
static void other_call_throw(napi_env env, const region *opened, uint64_t ticket) {
  uint64_t request_id = 0;
  if (request_id_taken(opened, ticket, &request_id)) {
    fail(env, OTHER_CALL_WORDS, (unsigned long long)request_id);
  } else {
    fail(env, "finish: a result that does not begin with the request id of its CALL: not "
         "written, and the CALL is finished with nothing");
  }
}

// The core's finish, with what it refuses thrown: true when the CALL is
// finished, with the bytes given or with nothing.
static bool finish_checked(napi_env env, region *opened, const uint64_t *words,
                           const uint8_t *answer, uint32_t len) {
  sidecar_status status = sidecar_finish(opened->core, words[CALL_TICKET], answer, len);
  if (status == SIDECAR_OK) return true;
  if (status == SIDECAR_NOT_HELD) {
    not_held_throw(env, "finish");
  } else if (status == SIDECAR_QUERY_STANDS) {
    fail(env, "finish: a QUERY of this run stands unanswered: the answer area is the server's "
         "until its reply, and nothing was stored");
  } else if (status == SIDECAR_NOT_THIS_CALL) {
    other_call_throw(env, opened, words[CALL_TICKET]);
  } else {
    status_throw(env, "finish", status);
  }
  return false;
}

// A request's answer that does not begin with the request id in the
// caller's `call`. When it does not begin with its CALL's either, the core
// refuses it and finishes the CALL with nothing, and the server, which sees
// no more than that, ends this process at once. The cause is said here, on
// standard error, before the finish can be seen: the throw's words would
// come too late to be printed. A worker's process is not ended for it, and
// its throw is enough (`finish_checked`).
static napi_value finish_other_request(napi_env env, region *opened, const uint64_t *words,
                                       const uint8_t *answer, uint32_t len) {
  // Of a CALL that is not held nothing is finished, and nothing is said.
  uint64_t request_id = 0;
  if (sidecar_stopped(opened->core, words[CALL_TICKET]) == SIDECAR_NOT_HELD ||
      !request_id_taken(opened, words[CALL_TICKET], &request_id)) {
    return not_held_throw(env, "finish");
  }
  if (answer_names(answer, len, request_id)) {
    // The request id in `call` was written over, and the answer is its
    // CALL's after all: the core, which goes by the ticket, takes it.
    finish_checked(env, opened, words, answer, len);
    return NULL;
  }
  char message[168];
  int said = snprintf(message, sizeof(message), OTHER_CALL_WORDS "\n",
                      (unsigned long long)request_id);
  ssize_t written = write(STDERR_FILENO, message, (size_t)said);
  (void)written;
  sidecar_status status = sidecar_finish(opened->core, words[CALL_TICKET], answer, len);
  if (status == SIDECAR_NOT_THIS_CALL) return fail(env, "%.*s", said - 1, message);
  if (status == SIDECAR_OK) {
    // The core's check is the one made above, on the same bytes: they are
    // memory that something else writes while this call reads it.
    return fail(env, "finish: the answer's bytes changed while they were read: they did not "
                "begin with the request id of its CALL (%llu), and then did: stored",
                (unsigned long long)request_id);
  }
  return status_throw(env, "finish", status);
}

static napi_value finish(napi_env env, napi_callback_info info) {
  napi_value argv[3];
  region *opened = region_args(env, info, "finish", 3, argv);
  if (opened == NULL) return NULL;
  const uint64_t *words = call_words(env, argv[1], CALL_WORDS_HELD, "finish");
  if (words == NULL) return NULL;

  void *data = NULL;
  size_t len = 0;
  if (!bytes_of(env, argv[2], &data, &len)) {
    // Read before the finish: the call fails for a null argument alone.
    napi_valuetype type = napi_undefined;
    napi_typeof(env, argv[2], &type);
    if (!finish_checked(env, opened, words, NULL, 0)) return NULL;
    if (type == napi_null || type == napi_undefined) return NULL;
    return fail(env, "finish: the answer is a Uint8Array");
  }
  if (len > SIDECAR_FRAME_MAX) {
    // Refused whole: nothing of it is written. The sidecar never builds
    // one (shm_client.ts, answerChecked).
    if (!finish_checked(env, opened, words, NULL, 0)) return NULL;
    return fail_range(env, "finish: a result of %zu bytes for a slot of %u: not written", len,
                      (unsigned)SIDECAR_FRAME_MAX);
  }
  const uint8_t *answer = (const uint8_t *)data;
  if (opened->role == SIDECAR_ROLE_WORKER) {
    if (!finish_checked(env, opened, words, answer, (uint32_t)len)) return NULL;
    if (len != 0) return NULL;
    // A RESULT is never empty: a worker's process that has none says null.
    return fail_range(env, "finish: a RESULT of 1 byte to the slot's area: finished with "
                      "nothing");
  }
  if (len != 0 && !answer_names(answer, len, words[CALL_REQUEST_ID])) {
    return finish_other_request(env, opened, words, answer, (uint32_t)len);
  }
  finish_checked(env, opened, words, answer, (uint32_t)len);
  return NULL;
}

static napi_value stopped(napi_env env, napi_callback_info info) {
  napi_value argv[2];
  region *opened = region_args(env, info, "stopped", 2, argv);
  if (opened == NULL) return NULL;
  const uint64_t *words = call_words(env, argv[1], CALL_WORDS_HELD, "stopped");
  if (words == NULL) return NULL;
  sidecar_status status = sidecar_stopped(opened->core, words[CALL_TICKET]);
  if (status == SIDECAR_NOT_HELD) return not_held_throw(env, "stopped");
  if (status != SIDECAR_OK && status != SIDECAR_STOPPED) {
    return status_throw(env, "stopped", status);
  }
  return boolean_of(env, status == SIDECAR_STOPPED);
}

static napi_value query(napi_env env, napi_callback_info info) {
  napi_value argv[3];
  region *opened = region_args(env, info, "query", 3, argv);
  if (opened == NULL) return NULL;
  const uint64_t *words = call_words(env, argv[1], CALL_WORDS_HELD, "query");
  if (words == NULL) return NULL;
  void *data = NULL;
  size_t len = 0;
  if (!bytes_of(env, argv[2], &data, &len)) {
    return fail(env, "query: the QUERY is a Uint8Array");
  }
  // The core reads no byte of a QUERY that is too long, and is told no
  // length its argument cannot hold. An empty array may have no address.
  if (len > SIDECAR_FRAME_MAX) len = SIDECAR_FRAME_MAX + 1;
  const uint8_t *bytes = data == NULL ? (const uint8_t *)"" : (const uint8_t *)data;
  sidecar_status status =
      sidecar_query(opened->core, words[CALL_TICKET], bytes, (uint32_t)len);
  switch (status) {
    case SIDECAR_OK:
      return boolean_of(env, true);
    case SIDECAR_STOPPED:
      return boolean_of(env, false);
    case SIDECAR_QUERY_STANDS:
      return fail(env, "query: a QUERY is not this run's to hand over: the last handed over has "
                  "its reply not taken; one stands at a time, each after the reply to the one "
                  "before is taken");
    case SIDECAR_QUERIES_SPENT:
      return fail(env, "query: a QUERY is not this run's to hand over: it has handed over the "
                  "most a run may");
    case SIDECAR_TOO_LONG:
      return fail_range(env, "query: a QUERY of 1 byte to the slot's area");
    case SIDECAR_NOT_THIS_CALL:
      // An empty QUERY has no request id to be wrong: it is a length the
      // slot's area does not take, as one too long is.
      if (len == 0) return fail_range(env, "query: a QUERY of 1 byte to the slot's area");
      return fail(env, "query: a QUERY that does not begin with the request id of its run: "
                  "nothing was stored");
    case SIDECAR_NOT_HELD:
      return not_held_throw(env, "query");
    case SIDECAR_OUT_OF_ORDER:
      return role_throw(env, "query");
    default:
      return status_throw(env, "query", status);
  }
}

static napi_value reply(napi_env env, napi_callback_info info) {
  napi_value argv[2];
  region *opened = region_args(env, info, "reply", 2, argv);
  if (opened == NULL) return NULL;
  const uint64_t *words = call_words(env, argv[1], CALL_WORDS_HELD, "reply");
  if (words == NULL) return NULL;
  uint32_t len = 0;
  napi_value result = NULL;
  sidecar_status status = sidecar_reply(opened->core, words[CALL_TICKET], opened->frame, &len);
  switch (status) {
    case SIDECAR_WAITING:
      return NULL; // undefined
    case SIDECAR_STOPPED:
      napi_get_null(env, &result); // Fails for a null argument alone.
      return result;
    case SIDECAR_BROKEN:
      return boolean_of(env, false);
    case SIDECAR_OK: {
      void *data = NULL;
      if (napi_create_buffer_copy(env, len, opened->copy, &data, &result) != napi_ok) {
        return fail(env, "reply: the answer could not be copied");
      }
      return result;
    }
    case SIDECAR_NO_QUERY:
      return fail(env, "reply: no QUERY of this run stands unanswered");
    case SIDECAR_NOT_HELD:
      return not_held_throw(env, "reply");
    case SIDECAR_OUT_OF_ORDER:
      return role_throw(env, "reply");
    default:
      return status_throw(env, "reply", status);
  }
}

static napi_value collected(napi_env env, napi_callback_info info) {
  napi_value argv[2];
  region *opened = region_args(env, info, "collected", 2, argv);
  if (opened == NULL) return NULL;
  // The core answers this of either role's CALL; a request's process has
  // no use for it, and one that asks has the wrong handle.
  if (opened->role != SIDECAR_ROLE_WORKER) return role_throw(env, "collected");
  const uint64_t *words = call_words(env, argv[1], CALL_WORDS_HELD, "collected");
  if (words == NULL) return NULL;
  sidecar_status status = sidecar_collected(opened->core, words[CALL_TICKET]);
  // NOT_HELD: not finished, so the slot is this process's still.
  if (status != SIDECAR_OK && status != SIDECAR_WAITING && status != SIDECAR_NOT_HELD) {
    return status_throw(env, "collected", status);
  }
  return boolean_of(env, status == SIDECAR_OK);
}

static napi_value wait_ms(napi_env env, napi_callback_info info) {
  napi_value argv[1];
  region *opened = region_args(env, info, "waitMs", 1, argv);
  if (opened == NULL) return NULL;
  uint32_t ms = 0;
  sidecar_status status = sidecar_wait_arm(opened->core, &ms);
  if (status != SIDECAR_OK && status != SIDECAR_WAITING) {
    return status_throw(env, "waitMs", status);
  }
  napi_value result = NULL;
  // Fails for a null argument alone.
  napi_create_uint32(env, status == SIDECAR_OK ? 0 : ms, &result);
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

// The one thread that reaches regions, the first that loaded this file; 0
// before any did.
static _Atomic long loader;

// What another thread's calls that reach a region are, each of them.
static napi_value other_thread(napi_env env, napi_callback_info info) {
  (void)info;
  napi_throw_error(env, NULL,
                   "the server's shared memory is one thread's in a process, the first that "
                   "loaded Kissly's native code, and this is another: call from that thread");
  return NULL;
}

static napi_value init(napi_env env, napi_value exports) {
  // One thread of a process reaches regions. The table of open regions and
  // the list of records above are the process's, with no lock, and the
  // core's close refuses a core another thread is in. A second thread (a
  // `worker_threads` Worker, a test runner's) loads this file all the
  // same, and renders with it: `controlHeld` reads its argument and nothing
  // else, and `mmapShm` maps memory of the caller's own. Under every other
  // name it is given `other_thread`, so `take` and `finish`, which read the
  // table on every call, are the first thread's alone and pay nothing for
  // this. Kissly's own processes have one thread that loads the file.
  long self = syscall(SYS_gettid);
  long none = 0;
  bool first = atomic_compare_exchange_strong(&loader, &none, self) || none == self;
  static const struct {
    const char *name;
    napi_callback function;
    bool region; // it reaches a region
  } functions[] = {
    { "controlHeld", control_held, false },
    { "mmapShm", mmap_shm, false },
    { "openRequests", open_requests, true },
    { "openWorkers", open_workers, true },
    { "closeRegion", close_region, true },
    { "processorYields", processor_yields_read, true },
    { "take", take, true },
    { "finish", finish, true },
    { "stopped", stopped, true },
    { "query", query, true },
    { "reply", reply, true },
    { "collected", collected, true },
    { "waitMs", wait_ms, true },
  };
  for (size_t index = 0; index < sizeof(functions) / sizeof(functions[0]); index++) {
    napi_callback function =
        first || !functions[index].region ? functions[index].function : other_thread;
    napi_value fn;
    napi_create_function(env, functions[index].name, NAPI_AUTO_LENGTH, function, NULL, &fn);
    napi_set_named_property(env, exports, functions[index].name, fn);
  }
  return exports;
}

NAPI_MODULE(NODE_GYP_MODULE_NAME, init)
