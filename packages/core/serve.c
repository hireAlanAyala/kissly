/* An adapter's loop beside a running server, whole, in C: what every
   adapter does with sidecar_core.h, in the order it does it. Write it in
   your language, or copy it. The transfer test compiles this file and
   runs it against the server's own code (`zig build test-transfer`, the
   scenarios loop-shown and loop-stopped).

   It is one process that answers one CALL at a time. The server starts
   it for requests, and for a project with a worker again as a process of
   workers (FRAMEWORK_ROLE): serve() is both.

   What a frame holds is docs/internal/sidecar-protocol.md's: the three
   functions below are where an adapter reads it. */
#include <stdio.h>
#include <stdlib.h>

#include "sidecar_core.h"

/* How serve() ended, for the process to exit: a server reads no code for
   its meaning, and logs it. */
enum serve_end {
  serve_ended = 0,    /* the server closed its socket */
  serve_stopped = 1,  /* the server stopped the run: it starts another process */
  serve_refused = 2,  /* there was no server to serve: the words are printed */
};

typedef struct {
  sidecar_core *core;
  uint64_t ticket;
  sidecar_frame *reply;
  const uint8_t *reply_bytes;
  int ended; /* the server is gone, and the run was told it was stopped */
} serve_run;

/* The adapter's three. Each answer is written whole into out, which has
   SIDECAR_FRAME_MAX bytes, and its length returned. An action that fails
   has an answer as any other, a RESULT that says so: 0 is for no answer
   at all, and the request then fails with no words of yours. A run's
   answer names an action: a run that returned and named none has failed,
   and its RESULT says so. */
void adapter_load(sidecar_ready_options *ready);
uint32_t adapter_answer(const sidecar_call *call, const uint8_t *frame, uint8_t *out);
uint32_t adapter_run(const sidecar_call *call, const uint8_t *frame, serve_run *run, uint8_t *out);

enum serve_end serve(void);
uint32_t serve_ask(serve_run *run, const uint8_t *query, uint32_t query_len);

/* A status this file does not expect is a mistake of this file's. */
static void must(int right, const char *what) {
  if (right) return;
  fprintf(stderr, "serve: %s: a status that cannot be\n", what);
  abort();
}

/* One query of a run, and the wait for its answer: its length, the bytes
   in run->reply_bytes until the next query. 0: the run was stopped; do
   nothing more of it, and return from adapter_run. The next query waits
   for this one's answer. */
uint32_t serve_ask(serve_run *run, const uint8_t *query, uint32_t query_len) {
  if (run->ended) return 0;
  sidecar_status status = sidecar_query(run->core, run->ticket, query, query_len);
  if (status == SIDECAR_STOPPED) return 0;
  /* QUERIES_SPENT and TOO_LONG are the developer's to hear of: count and
     measure before this call, and fail the run in words. */
  must(status == SIDECAR_OK, "sidecar_query");
  for (;;) {
    uint32_t len = 0, ms = 0;
    status = sidecar_reply(run->core, run->ticket, run->reply, &len);
    if (status == SIDECAR_OK) return len;
    if (status == SIDECAR_STOPPED) return 0;
    if (status == SIDECAR_BROKEN) break; /* not this query's answer */
    must(status == SIDECAR_WAITING, "sidecar_reply");
    /* The core says whether to sleep. With an event loop of your own,
       sleep in it, on sidecar_wait_descriptor, in place of sidecar_wait. */
    status = sidecar_wait_arm(run->core, &ms);
    if (status == SIDECAR_WAITING) status = sidecar_wait(run->core, ms);
    if (status == SIDECAR_ENDED) break;
    must(status == SIDECAR_OK, "a wait");
  }
  run->ended = 1;
  return 0;
}

/* A run that was stopped is finished with nothing (OK, whether or not a
   QUERY of it stands), and its process exits once the server has the
   slot back: an exit before that looks like a process that died. */
static enum serve_end stopped_finish(sidecar_core *core, uint64_t ticket) {
  must(sidecar_finish(core, ticket, NULL, 0) == SIDECAR_OK, "sidecar_finish, stopped");
  /* About a second: the server looks every few milliseconds. */
  for (int waited_ms = 0; waited_ms < 1000; waited_ms++) {
    if (sidecar_collected(core, ticket) != SIDECAR_WAITING) break;
    if (sidecar_wait(core, 1) == SIDECAR_ENDED) break;
  }
  return serve_stopped;
}

enum serve_end serve(void) {
  /* Too large for a stack; static is zeros, and there is one of each. */
  static uint8_t call_bytes[SIDECAR_FRAME_MAX], reply_bytes[SIDECAR_FRAME_MAX];
  static uint8_t out[SIDECAR_FRAME_MAX];
  sidecar_about about;
  sidecar_about_read(&about);
  must(about.protocol == SIDECAR_PROTOCOL, "the library is of another protocol");
  must(about.frame_max == SIDECAR_FRAME_MAX, "the library has frames of another size");

  /* Before the handlers and their libraries load. */
  uint8_t words[512];
  sidecar_options options = {words, sizeof(words)};
  sidecar_core *core = NULL;
  sidecar_status status = sidecar_open(&options, &core);
  if (status == SIDECAR_REFUSED) {
    fprintf(stderr, "serve: %s\n", (const char *)words);
    return serve_refused;
  }
  must(status == SIDECAR_OK, "sidecar_open");
  sidecar_info info;
  must(sidecar_info_read(core, &info) == SIDECAR_OK, "sidecar_info_read");
  sidecar_frame *frame = NULL, *reply = NULL;
  must(sidecar_frame_open(core, call_bytes, sizeof(call_bytes), &frame) == SIDECAR_OK, "frame");
  /* A run's CALL is read until the run ends: its replies have their own. */
  must(sidecar_frame_open(core, reply_bytes, sizeof(reply_bytes), &reply) == SIDECAR_OK, "frame");

  /* READY is said when a CALL given at once would be answered. */
  sidecar_ready_options ready = {0, {0}, {0}};
  adapter_load(&ready);
  status = sidecar_ready(core, &ready);
  if (status == SIDECAR_ENDED) return serve_ended;
  must(status == SIDECAR_OK, "sidecar_ready");

  for (;;) {
    sidecar_call call;
    status = sidecar_take(core, frame, &call);
    if (status == SIDECAR_ENDED) return serve_ended;
    if (status == SIDECAR_NONE) {
      /* 0: look again at once. The core bounds how long that goes on. */
      if (call.idle_ms > 0 && sidecar_wait(core, call.idle_ms) == SIDECAR_ENDED) {
        return serve_ended;
      }
      continue;
    }
    must(status == SIDECAR_OK, "sidecar_take");

    uint32_t len;
    if (info.role == SIDECAR_ROLE_WORKER) {
      serve_run run = {core, call.ticket, reply, reply_bytes, 0};
      len = adapter_run(&call, call_bytes, &run, out);
      if (run.ended) return serve_ended; /* nothing is finished: nobody is there */
      if (sidecar_stopped(core, call.ticket) == SIDECAR_STOPPED) {
        return stopped_finish(core, call.ticket);
      }
      /* A process that must exit after a run that failed calls
         sidecar_leave here, before the finish. One that stays does not. */
    } else {
      len = adapter_answer(&call, call_bytes, out);
    }
    must(sidecar_finish(core, call.ticket, out, len) == SIDECAR_OK, "sidecar_finish");
  }
}
