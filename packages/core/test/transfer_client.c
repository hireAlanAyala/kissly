// The transfer test's process: a sidecar in C over sidecar_core.h and
// nothing else, as an adapter in any language is (and, with act_serve,
// over the loop an adapter's author is shown, ../serve.c). The driver
// (src/transfer_driver.zig) is the server's real code; it gives this
// process CALLs whose every byte both sides compute from the CALL's
// request id, and compares what comes back.
//
// Usage: transfer_client <seed> <act> [<fault>]
//   act    what the process does beside answering, as a number (enum act)
//   fault  for the client linked with the planted core: the fault's
//          number (sidecar_planted_set), before sidecar_open
//
// It exits 0 when the server closed the socket and nothing was wrong;
// 9 with a line on standard error when a byte it was given is wrong or a
// call answered what it must not; by the core's abort when the server
// broke the protocol.

#define _GNU_SOURCE
#include <poll.h>
#include <pthread.h>
#include <sched.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

#include "sidecar_core.h"

#ifdef SIDECAR_PLANTED
void sidecar_planted_set(uint8_t fault);
#endif

// The protocol's numbers an adapter writes (src/dte/protocol.zig; the
// driver asserts each against the server's own).
enum { tag_call = 0x10, tag_result = 0x11, tag_query = 0x12, tag_query_result = 0x13 };
enum { tag_ready = 0x20, ready_size = 48 };
enum { flag_success = 0x00, query_mode_all = 0x01, query_answer_rows = 0x00 };
enum { sql_max = 4096, worker_result_max = 4096, worker_result_data_min = 2 };

// What the process does beside answering (the driver's `Act`).
enum act {
  act_answer = 0,
  // Every wrong call an adapter can make, each before the right one: the
  // core must say so by its status and change nothing.
  act_misuse = 1,
  // Hand one CALL's answer in with another's ticket, and leave it there.
  act_swap = 2,
  // Finish every ticket twice.
  act_twice = 3,
  // Hand a QUERY over while the run's last stands.
  act_query_twice = 4,
  // Hold the first CALL: answer the others only once it is held, and
  // finish it when the server stops it.
  act_hold = 5,
  // A child made by fork after the open calls the core.
  act_fork = 6,
  // Change the last byte of every answer that has data.
  act_corrupt = 7,
  // Idle as an adapter with an event loop of its own does: by
  // sidecar_wait_arm and a poll of the core's descriptor.
  act_loop = 8,
  // act_hold, and no take once the first CALL is held and another was
  // answered: what the server does to the held slot is found at the
  // finish, not at a take.
  act_hold_blind = 9,
  // A run of two queries, whatever its request id says: the server takes
  // the run's slot away before it answers the first, and the core finds
  // out at the second.
  act_run_query = 10,
  // The same with one query: the core finds out at the run's finish.
  act_run_finish = 11,
  // The adapter that keeps the server's socket itself: it connects and
  // says READY, and the core is opened by sidecar_open_region.
  act_region = 12,
  // Close the descriptor the core gave to poll; then a process of
  // requests waits, and a worker process closes its core.
  act_descriptor = 13,
  // Change the last byte of the SQL of every QUERY that has any.
  act_corrupt_query = 14,
  // act_region, with a READY whose fingerprint is not the handlers'.
  act_ready_wrong = 15,
  // No loop of this file's: ../serve.c's, which this file gives the three
  // functions an adapter writes.
  act_serve = 16,
  // The same, with a run of two queries whatever its request id says: the
  // server stops it while the first stands.
  act_serve_stopped = 17,
};

static uint64_t seed;
static enum act act;
static sidecar_core *core;
// act_region: the server's socket, which is this process's and not the
// core's.
static int own_socket = -1;
static int own_start;

static void fail(const char *format, ...) {
  va_list args;
  va_start(args, format);
  fprintf(stderr, "transfer_client %d: ", (int)getpid());
  vfprintf(stderr, format, args);
  fprintf(stderr, "\n");
  va_end(args);
  exit(9);
}

static void expect(sidecar_status status, sidecar_status expected, const char *what) {
  if (status != expected) fail("%s: status %d, expected %d", what, (int)status, (int)expected);
}

// --- What a frame holds, from its request id: the driver's twin
// (transfer_driver.zig, `Content`). ---

static uint64_t mix(uint64_t x) {
  x += 0x9E3779B97F4A7C15ull;
  x = (x ^ (x >> 30)) * 0xBF58476D1CE4E5B9ull;
  x = (x ^ (x >> 27)) * 0x94D049BB133111EBull;
  return x ^ (x >> 31);
}

enum { kind_args = 0, kind_answer = 1, kind_sql = 2, kind_rows = 3 };

static uint64_t content_base(uint64_t request_id, uint32_t kind, uint32_t query) {
  return mix(seed ^ mix(request_id * 1024 + query * 4 + kind));
}

// Sizes from nothing to `max`: most small, some large, and the largest
// and the one under it among them.
static uint32_t content_size(uint64_t base, uint32_t max) {
  uint32_t class = (uint32_t)(base % 1000);
  uint64_t rest = base >> 10;
  uint64_t size;
  if (class < 20) size = 0;
  else if (class < 780) size = rest % 257;
  else if (class < 980) size = rest % 4097;
  else if (class < 998) size = rest % 65537;
  else if (class == 998) size = max - (max > 0 ? rest % 2 : 0);
  else size = max;
  return size > max ? max : (uint32_t)size;
}

static void content_fill(uint8_t *out, uint32_t len, uint64_t base) {
  uint32_t at = 0;
  uint64_t counter = 1;
  while (at < len) {
    uint64_t word = mix(base + counter++);
    for (int byte = 0; byte < 8 && at < len; byte++) out[at++] = (uint8_t)(word >> (8 * byte));
  }
}

static uint8_t *expected;  // SIDECAR_FRAME_MAX bytes: what a frame's content must be

static void content_check(const uint8_t *bytes, uint32_t len, uint64_t base, uint64_t request_id,
                          const char *what) {
  content_fill(expected, len, base);
  if (memcmp(bytes, expected, len) != 0) fail("request %llu: %s: a byte is wrong",
                                              (unsigned long long)request_id, what);
}

static void u64_write(uint8_t *out, uint64_t value) {
  for (int byte = 0; byte < 8; byte++) out[byte] = (uint8_t)(value >> (8 * (7 - byte)));
}

// --- Requests ---

// The RESULT of request `request_id` in `out`: [tag][id][flag][data].
static uint32_t answer_build(uint8_t *out, uint64_t request_id) {
  uint64_t base = content_base(request_id, kind_answer, 0);
  uint32_t len = content_size(base, SIDECAR_FRAME_MAX - 10);
  out[0] = tag_result;
  u64_write(out + 1, request_id);
  out[9] = flag_success;
  content_fill(out + 10, len, base);
  return 10 + len;
}

static void call_check(const uint8_t *frame, const sidecar_call *call, uint32_t args_max) {
  uint64_t base = content_base(call->request_id, kind_args, 0);
  uint32_t args_len = call->frame_len - call->args_offset;
  if (args_len != content_size(base, args_max)) fail("request %llu: its arguments are %u bytes",
                                                     (unsigned long long)call->request_id,
                                                     args_len);
  if (call->name_len != 1) fail("a CALL's name is %u bytes", call->name_len);
  content_check(frame + call->args_offset, args_len, base, call->request_id, "the CALL");
}

// Past the frame the buffer is zeros: nothing of the frame before it.
static void tail_check(const uint8_t *bytes, uint32_t frame_len) {
  for (uint32_t at = frame_len; at < SIDECAR_FRAME_MAX; at++) {
    if (bytes[at] != 0) fail("byte %u past a frame of %u is not 0", at, frame_len);
  }
}

// A frame over a buffer of the process's own, which is not zeros: the
// core has to clear what it does not fill.
static sidecar_frame *frame_make(uint8_t **bytes) {
  sidecar_frame *frame = NULL;
  *bytes = malloc(SIDECAR_FRAME_MAX);
  memset(*bytes, 0xEE, SIDECAR_FRAME_MAX);
  expect(sidecar_frame_open(core, *bytes, SIDECAR_FRAME_MAX, &frame), SIDECAR_OK, "frame");
  return frame;
}

// Idle after a take that found nothing, or a reply not there yet.
// Whether the server has ended.
static int idle(uint32_t idle_ms) {
  if (own_start) {
    // The core has no socket: its wait only sleeps, and the end of the
    // server is the process's own to find.
    if (idle_ms == 0) return 0;
    expect(sidecar_wait(core, 0), SIDECAR_OK, "wait, a core with no socket");
    struct pollfd fds = {own_socket, POLLIN, 0};
    uint8_t byte;
    if (poll(&fds, 1, (int)idle_ms) <= 0) return 0;
    return recv(own_socket, &byte, 1, MSG_DONTWAIT) == 0;
  }
  if (act != act_loop) {
    if (idle_ms == 0) return 0;
    return sidecar_wait(core, idle_ms) == SIDECAR_ENDED;
  }
  // The event loop's way: the core says whether to sleep and how long,
  // and the sleep is the loop's own, on the core's descriptor.
  uint32_t ms = 0;
  int descriptor = -1;
  sidecar_status status = sidecar_wait_arm(core, &ms);
  if (status == SIDECAR_ENDED) return 1;
  if (status == SIDECAR_OK) return 0;
  expect(status, SIDECAR_WAITING, "wait_arm");
  if (ms == 0 || ms > 5) fail("wait_arm said to sleep %u ms", ms);
  expect(sidecar_wait_descriptor(core, &descriptor), SIDECAR_OK, "wait_descriptor");
  struct pollfd fds = {descriptor, POLLIN, 0};
  if (poll(&fds, 1, (int)ms) < 0) fail("poll");
  return 0;
}

static sidecar_status finish_as(uint64_t ticket, uint64_t request_id, uint8_t *answer) {
  uint32_t len = answer_build(answer, request_id);
  if (act == act_corrupt && len > 10) answer[len - 1] ^= 1;
  return sidecar_finish(core, ticket, answer, len);
}

// Each wrong call an adapter can make with a request's ticket, and what
// the core says. The ticket is still good after all of them.
static void request_misuse(const sidecar_call *call, uint8_t *answer) {
  uint32_t len = answer_build(answer, call->request_id);
  expect(sidecar_finish(core, 0, answer, len), SIDECAR_NOT_HELD, "finish, no ticket");
  expect(sidecar_finish(core, call->ticket + 32, answer, len), SIDECAR_NOT_HELD,
         "finish, the next ticket of the slot");
  expect(sidecar_finish(core, call->assignment + call->slot, answer, len), SIDECAR_NOT_HELD,
         "finish, the assignment as a ticket");
  expect(sidecar_finish(core, call->ticket ^ 1, answer, len), SIDECAR_NOT_HELD,
         "finish, the next slot's ticket");
  expect(sidecar_finish(core, call->ticket, NULL, 1), SIDECAR_INVALID, "finish, no bytes");
  expect(sidecar_finish((sidecar_core *)&seed, call->ticket, answer, len), SIDECAR_INVALID,
         "finish, another core");
  expect(sidecar_stopped(core, call->ticket), SIDECAR_OK, "stopped");
  expect(sidecar_stopped(core, call->ticket + 32), SIDECAR_NOT_HELD, "stopped, no ticket");
  expect(sidecar_collected(core, call->ticket), SIDECAR_NOT_HELD, "collected, a held ticket");
  // A process of requests has no QUERY.
  expect(sidecar_query(core, call->ticket, answer, len), SIDECAR_OUT_OF_ORDER, "query, requests");
}

static void *taker_second(void *unused) {
  (void)unused;
  // A second thread in the loop's place: it is told BUSY or given a
  // CALL of its own, and what it is given it answers. Never the same
  // CALL as the first.
  uint8_t *bytes;
  uint8_t *answer = malloc(SIDECAR_FRAME_MAX);
  sidecar_frame *frame = frame_make(&bytes);
  for (int looks = 0; looks < 200000; looks++) {
    sidecar_call call;
    sidecar_status status = sidecar_take(core, frame, &call);
    if (status == SIDECAR_ENDED) break;
    if (status == SIDECAR_OK) {
      expect(finish_as(call.ticket, call.request_id, answer), SIDECAR_OK, "second taker's finish");
    } else if (status != SIDECAR_BUSY && status != SIDECAR_NONE) {
      fail("second taker: status %d", (int)status);
    }
  }
  return NULL;
}

static void requests_run(void) {
  uint8_t *bytes;
  uint8_t *answer = malloc(SIDECAR_FRAME_MAX);
  sidecar_frame *frame = frame_make(&bytes);
  uint32_t args_max = SIDECAR_FRAME_MAX - 11 - 1;
  // act_hold: request 1, held, and a CALL taken before it, which waits.
  uint64_t hold_ticket = 0, early_ticket = 0, early_request = 0;
  int hold_finished = 0, hold_answered = 0;
  int holds = act == act_hold || act == act_hold_blind;
  // act_swap: a CALL kept until the next comes, to cross their answers.
  uint64_t kept_ticket = 0, kept_request = 0;
  pthread_t second;
  if (act == act_misuse) pthread_create(&second, NULL, taker_second, NULL);

  for (;;) {
    sidecar_call call;
    sidecar_status status;
    if (act == act_hold_blind && hold_ticket != 0 && hold_answered) {
      // No look at the slots from here: only whether the held CALL was
      // stopped, and whether the server ended.
      call.idle_ms = 1;
      status = SIDECAR_NONE;
    } else {
      status = sidecar_take(core, frame, &call);
    }
    if (status == SIDECAR_ENDED) break;
    if (holds && hold_ticket != 0 && sidecar_stopped(core, hold_ticket) == SIDECAR_STOPPED) {
      // The server stopped the held CALL (and, in one test, took its
      // slot away first): the finish is where the core finds out.
      expect(finish_as(hold_ticket, 1, answer), SIDECAR_OK, "the held CALL's finish");
      hold_ticket = 0;
      hold_finished = 1;
    }
    if (status == SIDECAR_NONE || status == SIDECAR_BUSY) {
      if (status == SIDECAR_NONE && idle(call.idle_ms)) break;
      continue;
    }
    expect(status, SIDECAR_OK, "take");
    call_check(bytes, &call, args_max);
    tail_check(bytes, call.frame_len);
    switch (act) {
      case act_misuse:
        request_misuse(&call, answer);
        expect(finish_as(call.ticket, call.request_id, answer), SIDECAR_OK, "finish");
        // The abandoned handler: it finishes again, late, with another
        // answer and with nothing, and reaches nothing.
        expect(finish_as(call.ticket, call.request_id + 1, answer), SIDECAR_NOT_HELD,
               "finish, a second time");
        expect(sidecar_finish(core, call.ticket, NULL, 0), SIDECAR_NOT_HELD, "finish, a third");
        expect(sidecar_stopped(core, call.ticket), SIDECAR_NOT_HELD, "stopped, finished");
        break;
      case act_twice:
        expect(finish_as(call.ticket, call.request_id, answer), SIDECAR_OK, "finish");
        // With the core's check of the ticket this is NOT_HELD; without
        // it the core stores into a slot it does not hold, and stops.
        expect(finish_as(call.ticket, call.request_id, answer), SIDECAR_NOT_HELD,
               "finish, a second time");
        break;
      case act_swap:
        if (kept_ticket == 0) {
          kept_ticket = call.ticket;
          kept_request = call.request_id;
          // The next CALL goes into the same buffer: this one's bytes
          // are checked, and its answer needs its id alone.
          break;
        }
        // Each ticket with the other's answer. The core refuses both,
        // and finishes both with nothing.
        expect(finish_as(call.ticket, kept_request, answer), SIDECAR_NOT_THIS_CALL,
               "finish, another CALL's answer");
        expect(finish_as(kept_ticket, call.request_id, answer), SIDECAR_NOT_THIS_CALL,
               "finish, another CALL's answer");
        kept_ticket = 0;
        break;
      case act_hold:
      case act_hold_blind:
        // Any other CALL is answered only while request 1 is held: its
        // answer tells the server that it is.
        if (hold_finished) fail("a CALL after the held one was finished");
        if (call.request_id == 1) {
          hold_ticket = call.ticket;
          if (early_ticket != 0) {
            expect(finish_as(early_ticket, early_request, answer), SIDECAR_OK, "finish");
            hold_answered = 1;
          }
        } else if (hold_ticket != 0) {
          expect(finish_as(call.ticket, call.request_id, answer), SIDECAR_OK, "finish");
          hold_answered = 1;
        } else {
          early_ticket = call.ticket;
          early_request = call.request_id;
        }
        break;
      default:
        expect(finish_as(call.ticket, call.request_id, answer), SIDECAR_OK, "finish");
        break;
    }
  }
  if (act == act_misuse) pthread_join(second, NULL);
}

// --- Workers ---

static uint32_t queries_of(uint64_t request_id) {
  return (uint32_t)(mix(seed ^ (request_id * 7 + 3)) % 4);
}

// The run's QUERY number `query` in `out`:
// [tag][id][query id][sql len][sql][mode][no parameters]. The SQL names
// the run and the query, then content.
static uint32_t query_build(uint8_t *out, uint64_t request_id, uint32_t query) {
  uint64_t base = content_base(request_id, kind_sql, query);
  uint32_t sql_len = 10 + content_size(base, sql_max - 10);
  out[0] = tag_query;
  u64_write(out + 1, request_id);
  out[9] = (uint8_t)(query >> 8);
  out[10] = (uint8_t)query;
  out[11] = (uint8_t)(sql_len >> 8);
  out[12] = (uint8_t)sql_len;
  u64_write(out + 13, request_id);
  out[21] = (uint8_t)(query >> 8);
  out[22] = (uint8_t)query;
  content_fill(out + 23, sql_len - 10, base);
  out[13 + sql_len] = query_mode_all;
  out[14 + sql_len] = 0;
  return 15 + sql_len;
}

// The run's RESULT: [tag][id][flag][operation 1][id, 16 bytes][data].
static uint32_t result_build(uint8_t *out, uint64_t request_id) {
  uint64_t base = content_base(request_id, kind_answer, 0);
  uint32_t len = worker_result_data_min +
                 content_size(base, worker_result_max - worker_result_data_min);
  out[0] = tag_result;
  u64_write(out + 1, request_id);
  out[9] = flag_success;
  out[10] = 0;
  out[11] = 1;
  memset(out + 12, 0, 16);
  for (int byte = 0; byte < 8; byte++) out[12 + byte] = (uint8_t)(request_id >> (8 * byte));
  content_fill(out + 28, len, base);
  return 28 + len;
}

// --- The loop shown to an adapter's author (../serve.c): the three
// functions it asks of an adapter, over the same content. ---

#include "serve.c"

static void ready_fill(sidecar_ready_options *ready) {
  ready->registry_checksum = 0x01020304;
  for (int byte = 0; byte < 16; byte++) {
    ready->handlers_fingerprint[byte] = (uint8_t)(0xA0 + byte);
    ready->build_digest[byte] = (uint8_t)(0xB0 + byte);
  }
}

void adapter_load(sidecar_ready_options *ready) { ready_fill(ready); }

uint32_t adapter_answer(const sidecar_call *call, const uint8_t *frame, uint8_t *out) {
  call_check(frame, call, SIDECAR_FRAME_MAX - 11 - 1);
  return answer_build(out, call->request_id);
}

// [tag][id][query id][rows follow][rows]
static void reply_check(const uint8_t *bytes, uint32_t len, uint64_t request_id, uint32_t query) {
  uint64_t base = content_base(request_id, kind_rows, query);
  uint32_t rows = content_size(base, SIDECAR_FRAME_MAX - 12);
  if (len != 12 + rows || bytes[0] != tag_query_result || bytes[11] != query_answer_rows) {
    fail("request %llu: query %u: its answer is %u bytes", (unsigned long long)request_id, query,
         len);
  }
  content_check(bytes + 12, rows, base, request_id, "the QUERY_RESULT");
  tail_check(bytes, len);
}

static int run_was_stopped;

uint32_t adapter_run(const sidecar_call *call, const uint8_t *frame, serve_run *run,
                     uint8_t *out) {
  uint32_t queries = act == act_serve_stopped ? 2 : queries_of(call->request_id);
  for (uint32_t query = 0; query < queries; query++) {
    uint32_t len = serve_ask(run, out, query_build(out, call->request_id, query));
    if (len == 0) {
      run_was_stopped = 1;
      return 0;
    }
    if (act == act_serve_stopped) fail("a run that was stopped was given its rows");
    reply_check(run->reply_bytes, len, call->request_id, query);
  }
  // The CALL is the run's until it ends: no reply was copied over it.
  call_check(frame, call, 4096);
  return result_build(out, call->request_id);
}

static void workers_run(void) {
  uint8_t *bytes;
  uint8_t *out = malloc(SIDECAR_FRAME_MAX);
  sidecar_frame *frame = frame_make(&bytes);
  for (;;) {
    sidecar_call call;
    sidecar_status status = sidecar_take(core, frame, &call);
    if (status == SIDECAR_ENDED) break;
    if (status == SIDECAR_NONE) {
      if (idle(call.idle_ms)) break;
      continue;
    }
    expect(status, SIDECAR_OK, "take");
    call_check(bytes, &call, 4096);
    tail_check(bytes, call.frame_len);
    uint64_t ticket = call.ticket, request_id = call.request_id;
    if (act == act_misuse) {
      // A worker process runs one run at a time: there is no other CALL,
      // and with a run on it is told to look again in a millisecond,
      // which is the most a stop of the run waits.
      sidecar_call other;
      uint32_t ms = 0;
      expect(sidecar_take(core, frame, &other), SIDECAR_NONE, "take, a run on");
      if (other.idle_ms != 1) fail("with a run on, idle_ms is %u", other.idle_ms);
      expect(sidecar_wait_arm(core, &ms), SIDECAR_WAITING, "wait_arm, a run on");
      if (ms != 1) fail("with a run on, wait_arm said %u ms", ms);
      // The CALL's bytes are still the frame's: the take that found
      // nothing copied nothing.
      call_check(bytes, &call, 4096);
    }
    uint32_t queries = queries_of(request_id);
    if (act == act_query_twice && queries == 0) queries = 1;
    if (act == act_run_query) queries = 2;
    if (act == act_run_finish) queries = 1;
    for (uint32_t query = 0; query < queries; query++) {
      uint32_t len = query_build(out, request_id, query);
      // [..][sql][mode][no parameters]: the SQL's last byte of content.
      if (act == act_corrupt_query && len > 25) out[len - 3] ^= 1;
      if (act == act_misuse) {
        uint32_t reply_len = 0;
        expect(sidecar_reply(core, ticket, frame, &reply_len), SIDECAR_NO_QUERY, "reply, no query");
        out[8] ^= 1;
        expect(sidecar_query(core, ticket, out, len), SIDECAR_NOT_THIS_CALL, "query, another id");
        out[8] ^= 1;
        expect(sidecar_query(core, ticket, out, SIDECAR_FRAME_MAX + 1), SIDECAR_TOO_LONG,
               "query, too long");
        expect(sidecar_query(core, ticket + 32, out, len), SIDECAR_NOT_HELD, "query, no ticket");
      }
      expect(sidecar_query(core, ticket, out, len), SIDECAR_OK, "query");
      if (act == act_misuse || act == act_query_twice) {
        // With the core's check both are QUERY_STANDS; without it the
        // second QUERY is written over the one the server may be
        // reading, and the core's own check of its turn stops it.
        expect(sidecar_query(core, ticket, out, len), SIDECAR_QUERY_STANDS, "query, one stands");
        expect(sidecar_finish(core, ticket, out, len), SIDECAR_QUERY_STANDS, "finish, one stands");
      }
      uint32_t reply_len = 0;
      for (;;) {
        status = sidecar_reply(core, ticket, frame, &reply_len);
        if (status != SIDECAR_WAITING) break;
        // An event loop sleeps for a reply as it does for a CALL.
        if (act == act_loop && idle(1)) fail("the server ended under a QUERY");
      }
      expect(status, SIDECAR_OK, "reply");
      reply_check(bytes, reply_len, request_id, query);
    }
    uint32_t result_len = result_build(out, request_id);
    if (act == act_corrupt) out[result_len - 1] ^= 1;
    expect(sidecar_finish(core, ticket, out, result_len), SIDECAR_OK, "finish");
    if (act == act_misuse) {
      expect(sidecar_query(core, ticket, out, 16), SIDECAR_NOT_HELD, "query, finished");
      // The worker host's last look: the server takes the slot back.
      do status = sidecar_collected(core, ticket);
      while (status == SIDECAR_WAITING);
      expect(status, SIDECAR_OK, "collected");
    }
  }
}

// Every function of the header that takes a core or opens one, by
// number: the first call of a fork's child may be any of them.
enum { core_calls = 16 };

static void core_call(int which, sidecar_frame *frame) {
  sidecar_call call;
  sidecar_info info;
  sidecar_counters counters;
  sidecar_ready_options ready = {0, {0}, {0}};
  sidecar_options options = {NULL, 0};
  sidecar_region_options region = {"none", 1, SIDECAR_ROLE_REQUESTS, 0, NULL};
  sidecar_core *other = NULL;
  sidecar_frame *made = NULL;
  uint8_t byte = 0;
  uint32_t number = 0;
  int descriptor = 0;
  switch (which) {
    case 0: sidecar_take(core, frame, &call); break;
    case 1: sidecar_finish(core, 32, NULL, 0); break;
    case 2: sidecar_stopped(core, 32); break;
    case 3: sidecar_query(core, 32, &byte, 1); break;
    case 4: sidecar_reply(core, 32, frame, &number); break;
    case 5: sidecar_collected(core, 32); break;
    case 6: sidecar_wait(core, 0); break;
    case 7: sidecar_wait_arm(core, &number); break;
    case 8: sidecar_wait_descriptor(core, &descriptor); break;
    case 9: sidecar_info_read(core, &info); break;
    case 10: sidecar_counters_read(core, &counters); break;
    case 11: sidecar_frame_open(core, &byte, 1, &made); break;
    case 12: sidecar_ready(core, &ready); break;
    case 13: sidecar_open(&options, &other); break;
    case 14: sidecar_open_region(&region, &other); break;
    case 15: sidecar_close(core); break;
    default: fail("no such call");
  }
}

// A child made by fork calls the core: the core stops it there, with a
// line, whichever function it calls first. With the planted core it is
// not stopped, and has the region too.
static void fork_check(sidecar_frame *frame, int which) {
  int words[2];
  if (pipe(words) != 0) fail("pipe");
  pid_t child = fork();
  if (child < 0) fail("fork");
  if (child == 0) {
    dup2(words[1], 2);
    core_call(which, frame);
    _exit(0);
  }
  close(words[1]);
  char said[256] = {0};
  size_t at = 0;
  for (;;) {
    ssize_t len = read(words[0], said + at, sizeof(said) - 1 - at);
    if (len <= 0) break;
    at += (size_t)len;
  }
  close(words[0]);
  int status = 0;
  if (waitpid(child, &status, 0) != child) fail("waitpid");
  if (!WIFSIGNALED(status) || WTERMSIG(status) != SIGABRT) {
    fail("a child made by fork used the core and was not stopped (call %d)", which);
  }
  if (strstr(said, "kissly core: used in a child made by fork") != said) {
    fail("the child's line: %s", said);
  }
}

// --- A timer signal shorter than a wait ---

static volatile sig_atomic_t signals;

static void on_timer(int signal) {
  (void)signal;
  // Three seconds of signals inside one wait: it does not return.
  if (++signals > 3000) {
    static const char said[] = "transfer_client: a wait did not return while signals arrived\n";
    if (write(2, said, sizeof(said) - 1) < 0) _exit(8);
    _exit(9);
  }
}

// A signal every millisecond, and a wait of thirty seconds: the wait
// returns OK at the first signal. One that started again at every signal
// would never return.
static void signals_check(sidecar_core *waiting, const char *what) {
  struct sigaction action;
  memset(&action, 0, sizeof(action));
  action.sa_handler = on_timer;
  // A poll is not started again by the kernel, with this or without.
  action.sa_flags = SA_RESTART;
  if (sigaction(SIGALRM, &action, NULL) != 0) fail("sigaction");
  struct itimerval every = {{0, 1000}, {0, 1000}}, never = {{0, 0}, {0, 0}};
  signals = 0;
  if (setitimer(ITIMER_REAL, &every, NULL) != 0) fail("setitimer");
  expect(sidecar_wait(waiting, 30000), SIDECAR_OK, what);
  if (setitimer(ITIMER_REAL, &never, NULL) != 0) fail("setitimer");
  if (signals == 0) fail("%s: it returned before a signal arrived", what);
  signal(SIGALRM, SIG_IGN);
}

// --- A core opened by the region's name ---

static void region_name(char *out, size_t size, int worker) {
  const char *shm = getenv("SHM");
  if (shm == NULL) fail("SHM is not set");
  snprintf(out, size, "%s%s", shm, worker ? "-workers" : "");
}

// May this process run on one processor only, or on all it had.
static cpu_set_t processors;

static int processors_one(int one) {
  cpu_set_t set = processors;
  if (one) {
    CPU_ZERO(&set);
    for (int cpu = 0; cpu < CPU_SETSIZE; cpu++) {
      if (!CPU_ISSET(cpu, &processors)) continue;
      CPU_SET(cpu, &set);
      break;
    }
  }
  if (sched_setaffinity(0, sizeof(set), &set) != 0) fail("sched_setaffinity");
  return CPU_COUNT(&processors);
}

// A second core of this process, on the same region under an id the
// server gives no CALL: what sidecar_open_region refuses, what a core
// with no socket answers, and what it counts. It never reaches a slot.
static void region_second_check(int worker, uint64_t process) {
  char name[128];
  uint8_t message[256];
  region_name(name, sizeof(name), worker);
  uint32_t role = worker ? SIDECAR_ROLE_WORKER : SIDECAR_ROLE_REQUESTS;
  sidecar_region_options options = {name, process, role, sizeof(message), message};
  sidecar_core *second = NULL;
  // The core this process has for the region is the one of sidecar_open.
  expect(sidecar_open_region(&options, &second), SIDECAR_OUT_OF_ORDER, "region, this process's");
  options.role = 3;
  expect(sidecar_open_region(&options, &second), SIDECAR_INVALID, "region, a role that is none");
  options.role = role;
  options.region = "no/such";
  expect(sidecar_open_region(&options, &second), SIDECAR_REFUSED, "region, a path");
  if (strstr((const char *)message, "has a / in it") == NULL) fail("region, a path: %s", message);
  if (second != NULL) fail("a refused open gave a core");
  options.region = name;
  options.process = process + 1000000;

  // Opened while the process may run on one processor: a look that
  // finds nothing gives the processor up, and is counted.
  int count = processors_one(1);
  expect(sidecar_open_region(&options, &second), SIDECAR_OK, "region");
  processors_one(0);
  expect(sidecar_open_region(&options, &second), SIDECAR_OUT_OF_ORDER, "region, a second time");

  sidecar_info info;
  expect(sidecar_info_read(second, &info), SIDECAR_OK, "region, info");
  if (info.process != options.process || info.role != role) fail("region, info");
  sidecar_ready_options ready = {0, {0}, {0}};
  int descriptor = -7;
  expect(sidecar_ready(second, &ready), SIDECAR_OUT_OF_ORDER, "region, ready");
  expect(sidecar_wait_descriptor(second, &descriptor), SIDECAR_OUT_OF_ORDER, "region, descriptor");
  if (descriptor != -7) fail("a refused call stored a descriptor");
  expect(sidecar_wait(second, 1), SIDECAR_OK, "region, wait");
  signals_check(second, "wait, a core with no socket, under a timer signal");

  uint8_t *bytes = malloc(SIDECAR_FRAME_MAX);
  sidecar_frame *frame = NULL;
  sidecar_call call;
  sidecar_counters counters = {77};
  expect(sidecar_counters_read(second, NULL), SIDECAR_INVALID, "counters, nowhere");
  expect(sidecar_frame_open(second, bytes, SIDECAR_FRAME_MAX, &frame), SIDECAR_OK, "region, frame");
  expect(sidecar_counters_read(second, &counters), SIDECAR_OK, "counters");
  if (counters.yields != 0) fail("a core that never looked counted %llu yields",
                                 (unsigned long long)counters.yields);
  for (uint64_t looks = 1; looks <= 3; looks++) {
    expect(sidecar_take(second, frame, &call), SIDECAR_NONE, "region, take");
    expect(sidecar_counters_read(second, &counters), SIDECAR_OK, "counters");
    if (counters.yields != looks) fail("%llu looks on one processor counted %llu yields",
                                       (unsigned long long)looks,
                                       (unsigned long long)counters.yields);
  }
  expect(sidecar_close(second), SIDECAR_OK, "region, close");
  expect(sidecar_counters_read(second, &counters), SIDECAR_OUT_OF_ORDER, "counters, closed");

  // Opened with more than one processor: nothing is given up.
  if (count > 1) {
    expect(sidecar_open_region(&options, &second), SIDECAR_OK, "region, again");
    expect(sidecar_frame_open(second, bytes, SIDECAR_FRAME_MAX, &frame), SIDECAR_OK, "frame");
    expect(sidecar_take(second, frame, &call), SIDECAR_NONE, "region, take");
    expect(sidecar_counters_read(second, &counters), SIDECAR_OK, "counters");
    if (counters.yields != 0) fail("a look on %d processors gave the processor up", count);
    expect(sidecar_close(second), SIDECAR_OK, "region, close");
  }
  free(bytes);
}

// The frame checksum of the protocol: CRC-32 of the length, 4 bytes
// little-endian, then the bytes (src/dte/shm_layout.zig, crc_frame).
static uint32_t crc_bytes(uint32_t crc, const uint8_t *bytes, uint32_t len) {
  for (uint32_t at = 0; at < len; at++) {
    crc ^= bytes[at];
    for (int bit = 0; bit < 8; bit++) crc = (crc >> 1) ^ (0xEDB88320u & (0u - (crc & 1)));
  }
  return crc;
}

// act_region: the whole start by the adapter's own hand. The region by
// its name, then the server's socket and READY, which the core of
// sidecar_open would have done.
static void region_start(int worker, uint64_t process) {
  char name[128];
  uint8_t message[256];
  region_name(name, sizeof(name), worker);
  uint32_t role = worker ? SIDECAR_ROLE_WORKER : SIDECAR_ROLE_REQUESTS;
  sidecar_region_options options = {name, process, role, sizeof(message), message};
  sidecar_status opened = sidecar_open_region(&options, &core);
  if (opened == SIDECAR_REFUSED) fail("open_region: %s", (const char *)message);
  expect(opened, SIDECAR_OK, "open_region");

  const char *sock = getenv("SOCK");
  struct sockaddr_un address;
  memset(&address, 0, sizeof(address));
  address.sun_family = AF_UNIX;
  if (sock == NULL || strlen(sock) >= sizeof(address.sun_path)) fail("SOCK");
  strcpy(address.sun_path, sock);
  own_socket = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
  if (own_socket < 0 || connect(own_socket, (struct sockaddr *)&address, sizeof(address)) != 0) {
    fail("the server's socket %s", sock);
  }
  // [length, big-endian][checksum, little-endian], then READY:
  // [tag][protocol][registry][process][fingerprint][digest][role].
  uint8_t frame[8 + ready_size] = {0, 0, 0, ready_size};
  uint8_t *ready = frame + 8;
  ready[0] = tag_ready;
  ready[1] = (uint8_t)(SIDECAR_PROTOCOL >> 8);
  ready[2] = (uint8_t)SIDECAR_PROTOCOL;
  ready[3] = 0x01, ready[4] = 0x02, ready[5] = 0x03, ready[6] = 0x04;
  u64_write(ready + 7, process);
  for (int byte = 0; byte < 16; byte++) {
    ready[15 + byte] = (uint8_t)(0xA0 + byte);
    ready[31 + byte] = (uint8_t)(0xB0 + byte);
  }
  if (act == act_ready_wrong) ready[15] ^= 1;
  ready[47] = (uint8_t)role;
  const uint8_t length[4] = {ready_size, 0, 0, 0};
  uint32_t crc = ~crc_bytes(crc_bytes(0xFFFFFFFFu, length, 4), ready, ready_size);
  for (int byte = 0; byte < 4; byte++) frame[4 + byte] = (uint8_t)(crc >> (8 * byte));
  if (send(own_socket, frame, sizeof(frame), MSG_NOSIGNAL) != (ssize_t)sizeof(frame)) {
    fail("READY was not sent");
  }

  // No socket of the core's: nothing of one, and a take at once.
  sidecar_ready_options said = {0, {0}, {0}};
  int descriptor = -1;
  expect(sidecar_ready(core, &said), SIDECAR_OUT_OF_ORDER, "ready, a core with no socket");
  expect(sidecar_wait_descriptor(core, &descriptor), SIDECAR_OUT_OF_ORDER,
         "wait_descriptor, a core with no socket");
}

int main(int argc, char **argv) {
  if (argc < 3) fail("usage: transfer_client <seed> <act> [<fault>]");
  // A process the core stops, or a fork's child that faults, is what
  // this test looks for: it leaves no core file.
  prctl(PR_SET_DUMPABLE, 0);
  seed = strtoull(argv[1], NULL, 10);
  act = (enum act)atoi(argv[2]);
#ifdef SIDECAR_PLANTED
  sidecar_planted_set(argc > 3 ? (uint8_t)atoi(argv[3]) : 0);
#endif
  sidecar_about about;
  sidecar_about_read(&about);
  if (about.protocol != SIDECAR_PROTOCOL || about.frame_max != SIDECAR_FRAME_MAX) {
    fail("the library is protocol %u with frames of %u; the header says %u and %u",
         about.protocol, about.frame_max, SIDECAR_PROTOCOL, SIDECAR_FRAME_MAX);
  }
  if (about.cores_max != SIDECAR_CORES_MAX || about.frames_max != SIDECAR_FRAMES_MAX) {
    fail("the library has %u cores and %u frames; the header says %u and %u", about.cores_max,
         about.frames_max, SIDECAR_CORES_MAX, SIDECAR_FRAMES_MAX);
  }
  expected = malloc(SIDECAR_FRAME_MAX);
  const char *role = getenv("FRAMEWORK_ROLE");
  int worker = role != NULL && strcmp(role, "worker") == 0;
  if (sched_getaffinity(0, sizeof(processors), &processors) != 0) fail("sched_getaffinity");
  if (act == act_serve || act == act_serve_stopped) {
    enum serve_end end = serve();
    // Of act_serve_stopped's two processes one is given the run.
    enum serve_end right = run_was_stopped ? serve_stopped : serve_ended;
    if (end != right) fail("serve.c ended as %d, expected %d", (int)end, (int)right);
    return 0;
  }
  own_start = act == act_region || act == act_ready_wrong;
  if (own_start) {
    region_start(worker, strtoull(getenv("FRAMEWORK_PROCESS"), NULL, 10));
    if (worker) workers_run();
    else requests_run();
    // The core never learns of the end: it still answers as before it.
    sidecar_call none;
    sidecar_frame *last = NULL;
    uint8_t *last_bytes = malloc(SIDECAR_FRAME_MAX);
    expect(sidecar_frame_open(core, last_bytes, SIDECAR_FRAME_MAX, &last), SIDECAR_OK, "frame");
    expect(sidecar_take(core, last, &none), SIDECAR_NONE, "take, after the end, no socket");
    expect(sidecar_wait(core, 1), SIDECAR_OK, "wait, after the end, no socket");
    expect(sidecar_close(core), SIDECAR_OK, "close");
    return 0;
  }

  uint8_t message[512];
  sidecar_options options = {message, sizeof(message)};
  sidecar_frame *frame = NULL;
  sidecar_call call;
  uint8_t *bytes = malloc(2 * SIDECAR_FRAME_MAX);
  uint32_t ms = 0;
  int descriptor = -1;
  // Before the open there is no core to call.
  expect(sidecar_take(NULL, NULL, &call), SIDECAR_INVALID, "take, no core");
  expect(sidecar_frame_open(NULL, bytes, SIDECAR_FRAME_MAX, &frame), SIDECAR_INVALID,
         "frame, no core");
  expect(sidecar_open(NULL, &core), SIDECAR_INVALID, "open, no options");
  // A refusal is REFUSED and nothing else, with its words.
  sidecar_status opened = sidecar_open(&options, &core);
  if (opened == SIDECAR_REFUSED) fail("open: %s", (const char *)message);
  expect(opened, SIDECAR_OK, "open");
  sidecar_core *again = NULL;
  expect(sidecar_open(&options, &again), SIDECAR_OUT_OF_ORDER, "open, a second time");
  if (again != NULL) fail("a refused open gave a core");

  sidecar_info info;
  expect(sidecar_info_read(core, &info), SIDECAR_OK, "info");
  if (info.process != strtoull(getenv("FRAMEWORK_PROCESS"), NULL, 10) ||
      info.role != (worker ? SIDECAR_ROLE_WORKER : SIDECAR_ROLE_REQUESTS) ||
      info.slot_count == 0 || info.region_size < (uint64_t)info.slot_count * SIDECAR_FRAME_MAX * 2) {
    fail("info: process %llu, role %u, %u slots, %llu bytes", (unsigned long long)info.process,
         info.role, info.slot_count, (unsigned long long)info.region_size);
  }

  // Frames: too small, and bytes that are a frame's already.
  expect(sidecar_frame_open(core, bytes, SIDECAR_FRAME_MAX - 1, &frame), SIDECAR_INVALID,
         "frame, too small");
  expect(sidecar_frame_open(core, bytes, SIDECAR_FRAME_MAX, &frame), SIDECAR_OK, "frame");
  sidecar_frame *over = NULL;
  expect(sidecar_frame_open(core, bytes + 1, SIDECAR_FRAME_MAX, &over), SIDECAR_INVALID,
         "frame, bytes of another");
  expect(sidecar_take(core, frame, &call), SIDECAR_OUT_OF_ORDER, "take, before ready");
  expect(sidecar_wait(core, 1), SIDECAR_OUT_OF_ORDER, "wait, before ready");
  expect(sidecar_wait_arm(core, &ms), SIDECAR_OUT_OF_ORDER, "wait_arm, before ready");
  expect(sidecar_wait_descriptor(core, &descriptor), SIDECAR_OUT_OF_ORDER,
         "wait_descriptor, before ready");

  sidecar_ready_options ready = {0, {0}, {0}};
  ready_fill(&ready);
  expect(sidecar_ready(core, &ready), SIDECAR_OK, "ready");
  expect(sidecar_ready(core, &ready), SIDECAR_OUT_OF_ORDER, "ready, a second time");
  expect(sidecar_wait(core, SIDECAR_WAIT_MS_MAX + 1), SIDECAR_INVALID, "wait, too long");
  expect(sidecar_wait_descriptor(core, &descriptor), SIDECAR_OK, "wait_descriptor");
  if (descriptor < 0) fail("the descriptor is %d", descriptor);
  expect(sidecar_take(core, (sidecar_frame *)bytes, &call), SIDECAR_INVALID, "take, no frame");
  if (act == act_fork) fork_check(frame, 0);
  if (act == act_misuse) {
    for (int which = 0; which < core_calls; which++) fork_check(frame, which);
  }
  if (act == act_misuse) {
    signals_check(core, "wait, under a timer signal");
    region_second_check(worker, info.process);
  }
  if (act == act_descriptor) {
    // The descriptor is the core's: closed by the adapter, the core's
    // next look at it stops the process, with a line, and so does the
    // core's own close of it.
    close(descriptor);
    if (worker) sidecar_close(core);
    else sidecar_wait(core, 1);
    fail("the core used a descriptor that was closed, and said nothing");
  }

  if (worker) workers_run();
  else requests_run();
  expect(sidecar_take(core, frame, &call), SIDECAR_ENDED, "take, after the end");
  expect(sidecar_wait(core, 1), SIDECAR_ENDED, "wait, after the end");
  expect(sidecar_wait_arm(core, &ms), SIDECAR_ENDED, "wait_arm, after the end");
  // The process's own close, and the pointer after it.
  expect(sidecar_close(core), SIDECAR_OK, "close");
  expect(sidecar_close(core), SIDECAR_OUT_OF_ORDER, "close, a second time");
  expect(sidecar_take(core, frame, &call), SIDECAR_OUT_OF_ORDER, "take, closed");
  return 0;
}
