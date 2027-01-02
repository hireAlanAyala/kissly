//! The binding to the core under every sidecar
//! (`packages/core/sidecar_core.h`, linked as `libsidecar_core.a`): the
//! shared memory, the server's socket, READY's bytes, a CALL's hand-off
//! and how long to sleep are all its own. This file calls its functions
//! and touches none of that; nothing else in the crate calls them.
//!
//! It is the one file of the SDK with `unsafe` (`rust_unsafe_files`,
//! `src/tidy.zig`). What it gives the rest is safe by its types:
//!
//! - a `Core` is opened once and never closed: a call that is late (a
//!   developer's thread asking whether a run was stopped) then never
//!   reads memory a close gave back. It is not `Send`: the calls of the
//!   owning thread stay on the thread that opened it;
//! - a `Frame` is memory the core copies a CALL or a reply into. It is
//!   taken from the allocator once and never given back, as the core
//!   keeps its address. Its bytes are read through `&Frame`, and the
//!   core writes through `&mut Frame`: a CALL that is still read cannot
//!   be written over, which rustc checks;
//! - a `Ticket` is not copied, and `finish` consumes it: a CALL is
//!   finished once;
//! - a `Stop` is the one thing for any thread: whether the server gave a
//!   run up.
//!
//! A status the header does not give for a call is a mistake of this
//! file or of the library: the process says which and aborts, as the core
//! itself does when the server breaks the protocol.

#![allow(unsafe_code)]

use std::alloc::{Layout, alloc_zeroed, handle_alloc_error};
use std::ffi::CStr;
use std::marker::PhantomData;
use std::ptr::{self, NonNull};

use crate::binding_generated as raw;
use crate::protocol_generated::{FRAME_MAX, PROTOCOL_VERSION};

/// The library's own types: only ever behind a pointer it gave.
#[repr(C)]
struct RawCore {
    _opaque: [u8; 0],
}

#[repr(C)]
struct RawFrame {
    _opaque: [u8; 0],
}

// SAFETY: the declarations of `packages/core/sidecar_core.h`, each with
// the header's arguments in its order; the structures are generated from
// the library's own types, their sizes and offsets checked by rustc
// (`binding_generated.rs`), and a status is the `int` C returns. A test of
// the server's (`src/sidecar_core_rust.zig`) holds each name here to the
// ones the library exports.
unsafe extern "C" {
    fn sidecar_about_read(out: *mut raw::About);
    fn sidecar_open(options: *const raw::Options, out: *mut *mut RawCore) -> u32;
    fn sidecar_ready(core: *mut RawCore, options: *const raw::ReadyOptions) -> u32;
    fn sidecar_frame_open(
        core: *mut RawCore,
        bytes: *mut u8,
        size: u32,
        out: *mut *mut RawFrame,
    ) -> u32;
    fn sidecar_take(core: *mut RawCore, frame: *mut RawFrame, out: *mut raw::Call) -> u32;
    fn sidecar_finish(core: *mut RawCore, ticket: u64, answer: *const u8, answer_len: u32) -> u32;
    fn sidecar_stopped(core: *mut RawCore, ticket: u64) -> u32;
    fn sidecar_query(core: *mut RawCore, ticket: u64, query: *const u8, query_len: u32) -> u32;
    fn sidecar_reply(
        core: *mut RawCore,
        ticket: u64,
        frame: *mut RawFrame,
        reply_len: *mut u32,
    ) -> u32;
    fn sidecar_collected(core: *mut RawCore, ticket: u64) -> u32;
    fn sidecar_wait(core: *mut RawCore, ms: u32) -> u32;
    fn sidecar_wait_arm(core: *mut RawCore, ms: *mut u32) -> u32;
    fn sidecar_info_read(core: *mut RawCore, out: *mut raw::Info) -> u32;
}

const _: () = assert!(raw::FRAME_MAX as usize == FRAME_MAX);
const _: () = assert!(raw::PROTOCOL == PROTOCOL_VERSION as u32);

/// The most bytes of the core's words for an open it refused: a line
/// with a path of at most 108 bytes in it, and room for twice that.
const REFUSAL_SIZE_MAX: usize = 512;

/// What the server started this process for.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Role {
    Requests,
    Worker,
}

/// This process's place with its server.
#[derive(Debug)]
pub(crate) struct Core {
    raw: NonNull<RawCore>,
    role: Role,
}

/// Memory the core copies a CALL or a reply into.
#[derive(Debug)]
pub(crate) struct Frame {
    raw: NonNull<RawFrame>,
    bytes: NonNull<u8>,
    /// The bytes of the last copy.
    length: usize,
}

/// One CALL held, until `Core::finish`.
#[derive(Debug)]
pub(crate) struct Ticket {
    number: u64,
    /// Not `Send`: the CALL is finished on the thread that took it.
    owner: PhantomData<*mut ()>,
}

/// What `Core::take` found.
#[derive(Debug)]
pub(crate) enum Taken {
    /// A CALL, its bytes in the frame.
    Call(Ticket),
    /// None: sleep at most this long (`Core::wait`), or not at all, and
    /// take again. How long is the core's to say.
    Idle(u32),
    /// The server closed its socket: the process exits.
    Ended,
}

/// What a worker's QUERY met.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Asked {
    /// Answered, into the frame.
    Answered,
    /// The server gave the run up.
    Stopped,
    /// Not handed over: the run has made every query a run may.
    Spent,
    /// The server is gone, or its answer is not the query's: the process
    /// is to end.
    Ended,
}

/// Whether the server gave a CALL up, for any thread.
#[derive(Clone, Copy, Debug)]
pub(crate) struct Stop {
    raw: NonNull<RawCore>,
    ticket: u64,
}

// SAFETY: `sidecar_stopped` is for any thread and takes no lock (the
// header), and a core is never closed here, so its pointer is good for
// the life of the process.
unsafe impl Send for Stop {}
// SAFETY: as above; the call changes nothing.
unsafe impl Sync for Stop {}

impl Stop {
    pub(crate) fn stopped(&self) -> bool {
        // SAFETY: a core's pointer, never closed.
        let status = unsafe { sidecar_stopped(self.raw.as_ptr(), self.ticket) };
        match status {
            raw::STOPPED => true,
            // Finished since: nothing of it runs, and it was not stopped
            // while it did.
            raw::OK | raw::NOT_HELD => false,
            other => mistake("sidecar_stopped", other),
        }
    }
}

impl Core {
    /// The region and the socket the server gave this process in its
    /// environment (`SHM`, `SOCK`, `FRAMEWORK_ROLE`, `FRAMEWORK_PROCESS`).
    /// An error is the core's words for why not.
    pub(crate) fn open() -> Result<Core, String> {
        let mut about = raw::About {
            protocol: 0,
            frame_max: 0,
            cores_max: 0,
            frames_max: 0,
        };
        // SAFETY: a structure of the library's size to write in.
        unsafe { sidecar_about_read(&raw mut about) };
        if about.protocol != raw::PROTOCOL || about.frame_max != raw::FRAME_MAX {
            return Err(format!(
                "the core linked into this program is of protocol {} with frames of {} bytes, \
                 and the SDK of protocol {} with frames of {}",
                about.protocol,
                about.frame_max,
                raw::PROTOCOL,
                raw::FRAME_MAX
            ));
        }
        let mut words = [0u8; REFUSAL_SIZE_MAX];
        let options = raw::Options {
            message: words.as_mut_ptr(),
            message_size: REFUSAL_SIZE_MAX as u32,
        };
        let mut core: *mut RawCore = ptr::null_mut();
        // SAFETY: the options name a buffer of the size they say, which
        // outlives the call, and `core` is a place for one pointer.
        let status = unsafe { sidecar_open(&raw const options, &raw mut core) };
        match status {
            raw::OK => {}
            raw::REFUSED => {
                let said = CStr::from_bytes_until_nul(&words).map(CStr::to_string_lossy);
                return Err(said.map_or("the core refused".to_owned(), |said| said.into_owned()));
            }
            other => mistake("sidecar_open", other),
        }
        let raw_core = NonNull::new(core).unwrap_or_else(|| mistake("sidecar_open", raw::OK));
        let mut info = raw::Info {
            region_size: 0,
            process: 0,
            slot_count: 0,
            role: 0,
        };
        // SAFETY: the core just opened, and a structure to write in.
        let status = unsafe { sidecar_info_read(raw_core.as_ptr(), &raw mut info) };
        let role = match (status, info.role) {
            (raw::OK, raw::ROLE_REQUESTS) => Role::Requests,
            (raw::OK, raw::ROLE_WORKER) => Role::Worker,
            (other, _) => mistake("sidecar_info_read", other),
        };
        Ok(Core {
            raw: raw_core,
            role,
        })
    }

    pub(crate) fn role(&self) -> Role {
        self.role
    }

    /// A frame of this core's. Each is for the life of the process: a
    /// process makes the one or two it needs at its start.
    pub(crate) fn frame(&self) -> Frame {
        let layout = Layout::array::<u8>(FRAME_MAX).expect("a frame's size is a layout");
        // SAFETY: the layout is of FRAME_MAX bytes, not zero.
        let bytes = unsafe { alloc_zeroed(layout) };
        let Some(bytes) = NonNull::new(bytes) else {
            handle_alloc_error(layout);
        };
        let mut frame: *mut RawFrame = ptr::null_mut();
        // SAFETY: `bytes` is FRAME_MAX bytes that are never freed or
        // moved, as the core keeps the address, and in no other frame.
        let status = unsafe {
            sidecar_frame_open(
                self.raw.as_ptr(),
                bytes.as_ptr(),
                raw::FRAME_MAX,
                &raw mut frame,
            )
        };
        if status != raw::OK {
            mistake("sidecar_frame_open", status);
        }
        Frame {
            raw: NonNull::new(frame).unwrap_or_else(|| mistake("sidecar_frame_open", raw::OK)),
            bytes,
            length: 0,
        }
    }

    /// Say READY, once the actions can answer. False: the server closed
    /// its socket first.
    pub(crate) fn ready(&self, registry_checksum: u32, fingerprint: u128, digest: u128) -> bool {
        let options = raw::ReadyOptions {
            registry_checksum,
            handlers_fingerprint: fingerprint.to_be_bytes(),
            build_digest: digest.to_be_bytes(),
        };
        // SAFETY: the core's pointer and a structure that outlives the call.
        let status = unsafe { sidecar_ready(self.raw.as_ptr(), &raw const options) };
        match status {
            raw::OK => true,
            raw::ENDED => false,
            other => mistake("sidecar_ready", other),
        }
    }

    /// The next CALL of this process's, copied into `frame`. One call of
    /// the core's.
    pub(crate) fn take(&self, frame: &mut Frame) -> Taken {
        let mut call = raw::Call {
            ticket: 0,
            request_id: 0,
            assignment: 0,
            frame_len: 0,
            name_offset: 0,
            name_len: 0,
            args_offset: 0,
            idle_ms: 0,
            slot: 0,
        };
        frame.length = 0;
        // SAFETY: the core's pointer, a frame of this core that nothing
        // reads (`&mut Frame`), and a structure to write in.
        let status = unsafe { sidecar_take(self.raw.as_ptr(), frame.raw.as_ptr(), &raw mut call) };
        match status {
            raw::OK => {
                let length = call.frame_len as usize;
                assert!(length <= FRAME_MAX);
                frame.length = length;
                Taken::Call(Ticket {
                    number: call.ticket,
                    owner: PhantomData,
                })
            }
            raw::NONE => Taken::Idle(call.idle_ms),
            raw::ENDED => Taken::Ended,
            other => mistake("sidecar_take", other),
        }
    }

    /// Finish the CALL with `answer`, or with nothing when it is empty.
    /// One call of the core's.
    pub(crate) fn finish(&self, ticket: Ticket, answer: &[u8]) {
        assert!(answer.len() <= FRAME_MAX);
        let (bytes, length) = match answer.len() {
            0 => (ptr::null(), 0),
            length => (answer.as_ptr(), length as u32),
        };
        // SAFETY: the core's pointer, and `length` bytes that outlive the
        // call, or none.
        let status = unsafe { sidecar_finish(self.raw.as_ptr(), ticket.number, bytes, length) };
        match status {
            raw::OK => {}
            // An answer that does not begin with the CALL's request id:
            // the failure of a CALL whose id the SDK could not read. The
            // core finished it with nothing, and the server fails it.
            raw::NOT_THIS_CALL => {
                eprintln!("serve: an answer that is not its CALL's was finished with nothing");
            }
            other => mistake("sidecar_finish", other),
        }
    }

    /// Sleep at most `ms` milliseconds, less when the server's socket
    /// closes or a signal arrives. False: the server closed its socket.
    pub(crate) fn wait(&self, ms: u32) -> bool {
        // SAFETY: the core's pointer.
        let status = unsafe { sidecar_wait(self.raw.as_ptr(), ms.min(raw::WAIT_MS_MAX)) };
        match status {
            raw::OK => true,
            raw::ENDED => false,
            other => mistake("sidecar_wait", other),
        }
    }

    /// Whether the server gave the CALL up, for a thread of the
    /// developer's too.
    pub(crate) fn stop(&self, ticket: &Ticket) -> Stop {
        Stop {
            raw: self.raw,
            ticket: ticket.number,
        }
    }

    /// A worker's run asks the database, and waits, sleeping as the core
    /// says, until the answer is in `reply`.
    pub(crate) fn ask(&self, ticket: &Ticket, query: &[u8], reply: &mut Frame) -> Asked {
        assert!(!query.is_empty() && query.len() <= FRAME_MAX);
        reply.length = 0;
        // SAFETY: the core's pointer and bytes that outlive the call.
        let status = unsafe {
            sidecar_query(
                self.raw.as_ptr(),
                ticket.number,
                query.as_ptr(),
                query.len() as u32,
            )
        };
        match status {
            raw::OK => {}
            raw::STOPPED => return Asked::Stopped,
            // The action's mistake, a query in a loop, and not this file's.
            raw::QUERIES_SPENT => return Asked::Spent,
            other => mistake("sidecar_query", other),
        }
        // Each turn looks once for the answer, and sleeps as the core says.
        loop {
            let mut length: u32 = 0;
            // SAFETY: the core's pointer, a frame of this core that
            // nothing reads (`&mut Frame`), and a place for a length.
            let status = unsafe {
                sidecar_reply(
                    self.raw.as_ptr(),
                    ticket.number,
                    reply.raw.as_ptr(),
                    &raw mut length,
                )
            };
            match status {
                raw::OK => {
                    assert!(length as usize <= FRAME_MAX);
                    reply.length = length as usize;
                    return Asked::Answered;
                }
                raw::STOPPED => return Asked::Stopped,
                raw::WAITING => {}
                raw::BROKEN => return Asked::Ended,
                other => mistake("sidecar_reply", other),
            }
            let mut ms: u32 = 0;
            // SAFETY: the core's pointer, and a place for a number.
            let status = unsafe { sidecar_wait_arm(self.raw.as_ptr(), &raw mut ms) };
            match status {
                raw::OK => {}
                raw::WAITING => {
                    if !self.wait(ms) {
                        return Asked::Ended;
                    }
                }
                raw::ENDED => return Asked::Ended,
                other => mistake("sidecar_wait_arm", other),
            }
        }
    }

    /// Finish a run the server stopped with nothing, and wait, at most
    /// `wait_ms_max`, until the server has the run's place back.
    pub(crate) fn finish_stopped(&self, ticket: Ticket, wait_ms_max: u32) {
        let number = ticket.number;
        self.finish(ticket, &[]);
        // By the core's wait, a millisecond at a time: a server that has
        // ended is waited for no longer.
        for _ in 0..wait_ms_max {
            // SAFETY: the core's pointer.
            let status = unsafe { sidecar_collected(self.raw.as_ptr(), number) };
            match status {
                raw::OK => return,
                raw::WAITING => {
                    if !self.wait(1) {
                        return;
                    }
                }
                other => mistake("sidecar_collected", other),
            }
        }
    }
}

impl Frame {
    /// What the last take or reply copied in.
    pub(crate) fn bytes(&self) -> &[u8] {
        // SAFETY: FRAME_MAX bytes that live for the process, of which the
        // first `length` the core wrote; it writes again only through
        // `&mut Frame`, which this borrow of `&Frame` shuts out.
        unsafe { std::slice::from_raw_parts(self.bytes.as_ptr(), self.length) }
    }
}

/// A status the header does not give for the call. Not a panic: that
/// would be read as an action's.
fn mistake(call: &str, status: u32) -> ! {
    eprintln!("serve: {call} answered {status}, which it does not: this process ends");
    std::process::abort();
}

/// The descriptor replay's answers go to, which whoever started the
/// process opened for it and named (`FRAMEWORK_REPLAY_FD`), as a file.
pub(crate) fn answers_file(descriptor: i32) -> std::fs::File {
    use std::os::fd::FromRawFd as _;
    assert!(descriptor >= 3);
    // SAFETY: the descriptor was given to this process for its answers
    // and nothing else in it owns or closes it: the three the standard
    // library holds are below 3.
    unsafe { std::fs::File::from_raw_fd(descriptor) }
}
