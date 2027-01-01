/* The core under every Kissly sidecar. Written by src/sidecar_core.zig
   (zig build vectors writes it again); do not edit.

   A process has one core for each region it is a process of
   (SIDECAR_CORES_MAX at most open at once: a test that plays every
   process of one server has that many). The core starts no thread,
   never calls back, and keeps nothing of the caller's once a function
   returns but the buffers given to sidecar_frame_open.

   Threads. Each core has an owning thread, which opens and closes it
   and calls sidecar_ready, sidecar_take, sidecar_leave, sidecar_wait
   and sidecar_wait_arm. The functions that take a ticket are for any
   thread. No function may be called from a signal handler: the thread
   the signal interrupted may hold a slot's lock. A child made by fork
   never uses a core, its parent's or one it would open: it has its
   parent's memory and not its place with the server, and the core
   aborts such a child at its first call, with a line on standard
   error. A program that wants children with cores forks before its
   first open, or starts each child as a program of its own (exec).

   Link the library once in a process. Two copies of it (two shared
   objects that each hold the archive) know nothing of each other's
   cores: both open the same region as the same process, and both take
   the same CALL. The archive shows the sidecar_ functions and no
   other name, and takes four from the program's C library: environ,
   getauxval, memcpy and memset. A program with no C library gives
   them itself.

   A ticket names one CALL of one core, from the sidecar_take that gave
   it to the sidecar_finish that ends it. No number is a ticket twice
   in a process: one that is finished, invented, another core's, or
   kept from a core that was closed reaches nothing, NOT_HELD.

   Every function returns a status, and stores nothing when it
   refuses. Read it as an int: it is one, its values are sidecar_status,
   and a later library may have one more, which an adapter stops at
   as at any status it does not expect. A language whose enum may hold
   no other value than its own (Rust's) declares the functions to
   return an int. An argument that cannot be right is INVALID. The library
   is built with its checks of the shared memory on: if the server
   breaks the protocol (a slot taken from this process before it
   finished), the core writes one line to standard error and aborts
   the process.

   An adapter's whole loop over these functions, for requests and for
   workers, is serve.c beside this file. In short:
     sidecar_about_read, sidecar_open, sidecar_frame_open (and one more
     for a worker's replies), the handlers loaded, sidecar_ready; then
     again and again sidecar_take, and with a CALL sidecar_finish, with
     NONE sidecar_wait, with ENDED the process's exit.
     A worker's run, between its take and its finish: for each query
     sidecar_query, then sidecar_reply until it is not WAITING, and
     while it is, sidecar_wait_arm and a sleep. STOPPED: sidecar_finish
     with nothing, sidecar_collected until it is not WAITING, exit. */
#ifndef SIDECAR_CORE_H
#define SIDECAR_CORE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct sidecar_core sidecar_core;
typedef struct sidecar_frame sidecar_frame;

typedef enum {
  SIDECAR_OK = 0,
  SIDECAR_NONE = 1,
  SIDECAR_BUSY = 2,
  SIDECAR_ENDED = 3,
  SIDECAR_NOT_HELD = 4,
  SIDECAR_STOPPED = 5,
  SIDECAR_WAITING = 6,
  SIDECAR_BROKEN = 7,
  SIDECAR_TOO_LONG = 8,
  SIDECAR_NOT_THIS_CALL = 9,
  SIDECAR_QUERY_STANDS = 10,
  SIDECAR_NO_QUERY = 11,
  SIDECAR_QUERIES_SPENT = 12,
  SIDECAR_OUT_OF_ORDER = 13,
  SIDECAR_INVALID = 14,
  SIDECAR_REFUSED = 15,
} sidecar_status;

#define SIDECAR_PROTOCOL 32
#define SIDECAR_FRAME_MAX 262144
#define SIDECAR_CORES_MAX 48
#define SIDECAR_FRAMES_MAX 64
#define SIDECAR_WAIT_MS_MAX 60000
#define SIDECAR_ROLE_REQUESTS 1
#define SIDECAR_ROLE_WORKER 2

typedef struct {
  uint32_t protocol;
  uint32_t frame_max;
  uint32_t cores_max;
  uint32_t frames_max;
} sidecar_about;

/* message: the adapter's buffer for the words of a refusal, ended by
   a 0; none with message_size 0. */
typedef struct {
  uint8_t *message;
  uint32_t message_size;
} sidecar_options;

/* region: the region's name under /dev/shm, ended by a 0 (the worker
   region's with its -workers). process: the id the server knows this
   process by. role: SIDECAR_ROLE_REQUESTS or SIDECAR_ROLE_WORKER. */
typedef struct {
  const char *region;
  uint64_t process;
  uint32_t role;
  uint32_t message_size;
  uint8_t *message;
} sidecar_region_options;

/* What READY says of the handlers; the two arrays big-endian. */
typedef struct {
  uint32_t registry_checksum;
  uint8_t handlers_fingerprint[16];
  uint8_t build_digest[16];
} sidecar_ready_options;

typedef struct {
  uint64_t region_size;
  uint64_t process;
  uint32_t slot_count;
  uint32_t role;
} sidecar_info;

/* yields: the looks that found nothing and gave the processor up, on
   a machine that gives this process one (sidecar_take NONE,
   sidecar_reply WAITING). A process of requests takes until NONE:
   the NONE that ends a round that took a CALL is not such a look. */
typedef struct {
  uint64_t yields;
} sidecar_counters;

/* A CALL taken: the frame's first frame_len bytes, its name and its
   arguments in it at the offsets. slot and assignment are numbers to
   name the CALL by, as the server's lines do; the ticket alone lets a
   call reach its slot. With NONE, idle_ms and nothing else. */
typedef struct {
  uint64_t ticket;
  uint64_t request_id;
  uint64_t assignment;
  uint32_t frame_len;
  uint32_t name_offset;
  uint32_t name_len;
  uint32_t args_offset;
  uint32_t idle_ms;
  uint32_t slot;
} sidecar_call;

/* What this library is. Call it before an open and compare with the
   numbers the adapter was generated for. */
void sidecar_about_read(sidecar_about *out);

/* A sidecar's start: find the region and the socket the server gave
   this process (its environment: SHM, SOCK, FRAMEWORK_ROLE,
   FRAMEWORK_PROCESS), map the region, connect. Before the handlers and
   their libraries load. Then sidecar_ready. The connect waits at most
   five seconds for a server that does not accept, and is then REFUSED.
   OK; REFUSED, the words in options->message; OUT_OF_ORDER: this process
   has a core for that region and process id; BUSY; INVALID. */
sidecar_status sidecar_open(const sidecar_options *options, sidecar_core **out);

/* For an adapter that keeps the server's socket itself: map the region
   it names, as the process and role it says. The adapter then owns the
   socket: it connects, says READY, and learns that the server ended.
   This core has no socket: sidecar_take is allowed at once,
   sidecar_ready and sidecar_wait_descriptor answer OUT_OF_ORDER,
   sidecar_wait only sleeps and nothing answers ENDED.
   OK; REFUSED, the words in options->message; OUT_OF_ORDER: this process
   has a core for that region and process id (two ids on one region are
   two cores); BUSY; INVALID. */
sidecar_status sidecar_open_region(const sidecar_region_options *options,
                                 sidecar_core **out);

/* Give a core's place back: its region out of the map, its socket
   closed, its frames gone. The caller promises that no call is running
   on the core on any thread, and that none starts: nothing checks it,
   and a call that is inside the core while it is closed reads memory
   the close gave back. CALLs it holds are not finished: the server
   gives them up as it does those of a process that ended. The pointer
   is dead: a call with it answers OUT_OF_ORDER until a later open is
   given the same place, and from then on it is that core's pointer. A
   ticket of the closed core is NOT_HELD there. A frame of the closed
   core is not: its pointer is INVALID until the new core has made as
   many frames, and from then on names one of the new core's. Keep no
   frame past the close of its core.
   OK; OUT_OF_ORDER: closed already; BUSY; INVALID. */
sidecar_status sidecar_close(sidecar_core *core);

/* Say READY to the server. Once, after the handlers loaded.
   OK; ENDED; OUT_OF_ORDER: said already, or the core has no socket;
   INVALID. */
sidecar_status sidecar_ready(sidecar_core *core, const sidecar_ready_options *options);

/* Make a frame of a buffer of the adapter's, size bytes, at least
   SIDECAR_FRAME_MAX: what sidecar_take and sidecar_reply copy into. The
   core keeps how much of the buffer an earlier frame may have left, so
   after every copy the buffer holds that frame and zeros. The adapter
   only reads the buffer, and keeps it where it is until the core is
   closed. A frame is used by one call at a time, and is never freed:
   keep it and use it again.
   OK; INVALID: a null pointer, a size under SIDECAR_FRAME_MAX, bytes that
   are in a frame of this core already, or SIDECAR_FRAMES_MAX frames
   made; BUSY; OUT_OF_ORDER. */
sidecar_status sidecar_frame_open(sidecar_core *core, uint8_t *bytes, uint32_t size,
                                sidecar_frame **out);

/* The next CALL of this process's, copied into frame. The owning thread.
   The copy replaces what the frame held, a CALL that is not finished
   too, and the core does not know who still reads it: an adapter whose
   handlers read a CALL in its frame after the next take gives each CALL
   that can be held at once a frame of its own.
   OK, with a ticket: the slot is held until sidecar_finish.
   NONE: out->idle_ms is 0, take again at once (the core bounds that
   itself), or over 0: sleep at most that long, by sidecar_wait or by
   sidecar_wait_arm and the descriptor. The adapter never chooses.
   BUSY: another thread is in sidecar_take, or in a call with this frame.
   ENDED; OUT_OF_ORDER; INVALID. */
sidecar_status sidecar_take(sidecar_core *core, sidecar_frame *frame, sidecar_call *out);

/* Finish the CALL of ticket with answer, which begins
   [tag][the CALL's request id, 8 bytes big-endian]. answer_len 0 is
   "finished with nothing". Any thread.
   A run whose QUERY stands is finished only after the server stopped
   it: then every finish is OK, with nothing too, whatever stands.
   OK; NOT_HELD: nothing was loaded or stored; QUERY_STANDS: a QUERY
   stands and the run was not stopped, nothing was stored, with nothing
   too, the ticket is good; TOO_LONG, NOT_THIS_CALL: finished with
   nothing, the ticket is dead; OUT_OF_ORDER; INVALID. */
sidecar_status sidecar_finish(sidecar_core *core, uint64_t ticket,
                            const uint8_t *answer, uint32_t answer_len);

/* Whether the server gave the CALL up. No lock. Any thread.
   OK; STOPPED; NOT_HELD; OUT_OF_ORDER; INVALID. */
sidecar_status sidecar_stopped(sidecar_core *core, uint64_t ticket);

/* A worker's run asks the database: query begins
   [tag][the CALL's request id][query id, 2 bytes big-endian]. Any thread.
   OK; STOPPED; NOT_HELD; QUERY_STANDS; QUERIES_SPENT; TOO_LONG;
   NOT_THIS_CALL; OUT_OF_ORDER: a process of requests has no QUERY;
   INVALID. Nothing is stored unless OK. */
sidecar_status sidecar_query(sidecar_core *core, uint64_t ticket,
                           const uint8_t *query, uint32_t query_len);

/* One look for the answer to the QUERY that stands, copied into frame.
   Any thread.
   OK, *reply_len its length; WAITING: not yet, wait by sidecar_wait or by
   sidecar_wait_arm, as after NONE, and look again; STOPPED; BROKEN;
   NOT_HELD; NO_QUERY; BUSY: a call with this frame is running;
   OUT_OF_ORDER: a process of requests has no QUERY; INVALID. */
sidecar_status sidecar_reply(sidecar_core *core, uint64_t ticket, sidecar_frame *frame,
                           uint32_t *reply_len);

/* Whether the server took back the slot finished under ticket, for the
   ticket finished last in its slot. It loads the slot's assignment and
   nothing else of the region. A worker process whose run was stopped
   finishes, waits for OK here, and exits. Any thread.
   OK; WAITING; NOT_HELD; OUT_OF_ORDER; INVALID. */
sidecar_status sidecar_collected(sidecar_core *core, uint64_t ticket);

/* Say that this process is leaving, before its last sidecar_finish: the
   answer it then finishes with says it is the last, and the server
   gives the process no CALL after it. A worker process that will exit
   after a run that failed calls this, then sidecar_finish with the
   failure, then exits: without it the server may give it the next run
   in the look that takes the failure, and that run ends with the
   process, not started. The server's socket is shut down once every
   CALL held is finished, and the server may kill the process from then
   on.
   From here on sidecar_take and the waits answer ENDED; the calls that
   take a ticket are as before. The owning thread.
   OK; ENDED: the server closed the socket first; OUT_OF_ORDER: before
   sidecar_ready, or the core has no socket; INVALID. */
sidecar_status sidecar_leave(sidecar_core *core);

/* Sleep at most ms milliseconds (SIDECAR_WAIT_MS_MAX at most), less when
   the server's socket closes or a signal arrives: a signal ends the
   sleep, with OK. It may return at once. With ms 0 it looks
   at the socket and never blocks. Allowed after sidecar_take answered
   NONE and after sidecar_reply answered WAITING. The owning thread.
   OK: look again; ENDED: the server closed the socket, exit;
   OUT_OF_ORDER: before sidecar_ready; INVALID. */
sidecar_status sidecar_wait(sidecar_core *core, uint32_t ms);

/* For an adapter that sleeps in its own event loop, in place of
   sidecar_wait: whether to sleep, and how long. It never sleeps itself.
   The owning thread.
   WAITING: sleep at most *ms milliseconds, or until the descriptor of
   sidecar_wait_descriptor is readable, then take or reply again.
   OK: do not sleep, take or reply again now.
   ENDED; OUT_OF_ORDER: before sidecar_ready; INVALID.
   The next sidecar_take, sidecar_reply, sidecar_wait or sidecar_wait_arm
   ends what this call began: there is no call to take it back. */
sidecar_status sidecar_wait_arm(sidecar_core *core, uint32_t *ms);

/* The descriptor a sleep after sidecar_wait_arm ends on: one for the life
   of the core, readable when the sleep should end. The adapter only
   polls it for reading, and never reads, writes or closes it: the core
   aborts the process, with a line, when it finds the descriptor closed.
   Another thread may poll it while the owning thread is in any call.
   OK; OUT_OF_ORDER: before sidecar_ready, or the core has no socket;
   INVALID. */
sidecar_status sidecar_wait_descriptor(sidecar_core *core, int *descriptor);

/* What a core can tell of itself. Any thread.
   OK; OUT_OF_ORDER; INVALID. */
sidecar_status sidecar_info_read(sidecar_core *core, sidecar_info *out);

/* What a core counted since it was opened. Any thread.
   OK; OUT_OF_ORDER; INVALID. */
sidecar_status sidecar_counters_read(sidecar_core *core, sidecar_counters *out);

#ifdef __cplusplus
}
#endif

#endif
