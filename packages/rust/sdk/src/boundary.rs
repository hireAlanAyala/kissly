//! The failure boundary (4.9): each phase runs inside `catch_unwind`,
//! and a panic in it fails its CALL with a class, while the process goes
//! on to the next CALL (2.7, decision 60).
//!
//! The SDK's panic hook records the phase's failure when the panic
//! starts, before anything unwinds, so a phase that catches its own
//! panic still fails: after the phase the boundary looks at the record,
//! not at how the phase returned. The first failure of a phase is its
//! result. The hook classes a panic:
//!
//! - its payload the SDK's own `Refused` (a limit refused at a call):
//!   the refusal's class and text, at the developer's line;
//! - any other, on a line of the assertion table, of that file:
//!   `assertion`, the panic's message and its line, unless the message is
//!   Rust's own for another fault (`assertion_said`);
//! - any other: `threw`, the panic's message and its place.
//!
//! The payload is downcast to the crate-private `Refused` alone: a phase
//! that panics with a public `Refusal` of its choosing is `threw`.
//!
//! The record is one fixed buffer on the thread that runs the phases:
//! the hook writes `[phase] .action: ` and as much of the message as
//! fits, and the place beside it, with no allocation, and reads a long
//! message only as far as it fits.
//!
//! Where the SDK cannot say what happened in a phase it does not answer:
//! the process aborts, and the server fails the CALLs it held ("process
//! ended"). That is a panic that unwound with no record while the hook
//! is not the SDK's (found by a probe: a panic the hook must see), a
//! payload whose drop panics (dropped under a guard that aborts), and,
//! by Rust's own rule, a panic while unwinding. The hook is put back
//! before every phase. Where code the build's lints do not reach runs in
//! a phase (a project that lists dependencies, and always a worker's,
//! whose crate has none of pass 1's lints) it is also probed after every
//! phase, since that code may replace it; code that replaces it and puts
//! it back within a phase hides a caught panic of that phase, and
//! nothing here sees that (4.9, the known gap). A panic on a thread such
//! code spawns is that thread's, not the phase's: the record is the
//! thread's that runs the phases.

use std::any::Any;
use std::cell::{Cell, RefCell};
use std::fmt::{self, Write as _};
use std::panic::{self, AssertUnwindSafe, Location, PanicHookInfo};
use std::sync::{Once, OnceLock};

use crate::db::Refused;
use crate::failure::{Refusal, place_cut, text_cut};
use crate::protocol_generated::{FAILURE_PLACE_MAX, FAILURE_TEXT_MAX, FailureClass};

/// The lines of the `assert!`s in one file of the project, as rustc
/// names the file in a panic's place (`src/todos.rs`): written by the
/// build, every `assert!` outside `#[cfg(test)]`, ascending.
#[derive(Clone, Copy, Debug)]
pub struct Assertions {
    pub file: &'static str,
    pub lines: &'static [u32],
}

/// The phase a failure is of: its name begins the failure's text.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Phase {
    Route,
    Prefetch,
    Handle,
    Render,
    Worker,
}

impl Phase {
    fn name(self) -> &'static str {
        match self {
            Phase::Route => "route",
            Phase::Prefetch => "prefetch",
            Phase::Handle => "handle",
            Phase::Render => "render",
            Phase::Worker => "worker",
        }
    }
}

/// `[phase] .action`, which a failure's text begins with.
pub(crate) fn prefix(phase: Phase, action: &str) -> String {
    format!("[{}] .{action}", phase.name())
}

/// A text of a failure's in a fixed buffer, cut on a character at `MAX`
/// bytes: once a write is cut, the rest is dropped, never a later piece
/// of it appended after the cut.
struct Text<const MAX: usize> {
    bytes: [u8; MAX],
    length: usize,
    cut: bool,
}

impl<const MAX: usize> Text<MAX> {
    const fn new() -> Text<MAX> {
        Text {
            bytes: [0; MAX],
            length: 0,
            cut: false,
        }
    }

    fn as_str(&self) -> &str {
        std::str::from_utf8(&self.bytes[..self.length]).expect("cut on a character")
    }
}

impl<const MAX: usize> fmt::Write for Text<MAX> {
    fn write_str(&mut self, text: &str) -> fmt::Result {
        if self.cut {
            return Ok(());
        }
        assert!(self.length <= MAX);
        let piece = text_cut(text, MAX - self.length);
        self.bytes[self.length..self.length + piece.len()].copy_from_slice(piece.as_bytes());
        self.length += piece.len();
        self.cut = piece.len() < text.len();
        Ok(())
    }
}

/// The most bytes of `:line:column`, two u32s.
const LINE_MAX: usize = 22;

/// A panic's place: `file:line`, or with its column for a `threw` (an
/// assertion and a limit are named by their line). A file's path too
/// long for the room loses its first folders, never its line.
fn place_of(at: &Location<'_>, column: bool) -> Text<FAILURE_PLACE_MAX> {
    let mut place = Text::new();
    let file = place_cut(at.file(), FAILURE_PLACE_MAX - LINE_MAX);
    _ = write!(place, "{file}:{}", at.line());
    if column {
        _ = write!(place, ":{}", at.column());
    }
    assert!(!place.cut);
    place
}

/// The place of an error a worker returned, as a panic's there is
/// written: `file:line:column`.
pub(crate) fn place_text(at: &Location<'_>) -> String {
    place_of(at, true).as_str().to_owned()
}

/// A phase's first failure, as the hook recorded it.
struct Record {
    class: FailureClass,
    text: Text<FAILURE_TEXT_MAX>,
    place: Text<FAILURE_PLACE_MAX>,
}

/// The boundary's state on the thread that runs the phases.
struct State {
    /// A phase runs: a panic on this thread is its failure.
    armed: Cell<bool>,
    phase: Cell<Phase>,
    action: Cell<&'static str>,
    assertions: Cell<&'static [Assertions]>,
    /// The phase's first failure, recorded by the hook.
    record: RefCell<Option<Record>>,
    /// The hook saw the probe.
    probed: Cell<bool>,
}

thread_local! {
    static STATE: State = const {
        State {
            armed: Cell::new(false),
            phase: Cell::new(Phase::Route),
            action: Cell::new(""),
            assertions: Cell::new(&[]),
            record: RefCell::new(None),
            probed: Cell::new(false),
        }
    };
}

/// The probe's payload: a panic only the SDK's hook knows.
struct Probe;

type Hook = Box<dyn Fn(&PanicHookInfo<'_>) + Sync + Send + 'static>;

/// The hook that was installed before the SDK's: it is told of a panic
/// outside any phase (the SDK's own, a test's), which the SDK leaves as
/// it was.
static PREVIOUS: OnceLock<Hook> = OnceLock::new();
static INSTALL: Once = Once::new();

fn hook(info: &PanicHookInfo<'_>) {
    let payload = info.payload();
    // `try_with`: a panic while the thread's state is being destroyed
    // is outside any phase.
    if payload.is::<Probe>() {
        _ = STATE.try_with(|state| state.probed.set(true));
        return;
    }
    if !STATE.try_with(|state| state.armed.get()).unwrap_or(false) {
        if let Some(previous) = PREVIOUS.get() {
            previous(info);
        }
        return;
    }
    _ = STATE.try_with(|state| {
        // The first failure of a phase is its result.
        if state.record.borrow().is_some() {
            return;
        }
        let record = recorded(payload, info.location(), state);
        *state.record.borrow_mut() = Some(record);
    });
}

/// A panic's failure, by its payload, its text after the phase and
/// action `state` names, and its place.
fn recorded(payload: &(dyn Any + Send), at: Option<&Location<'_>>, state: &State) -> Record {
    let mut text = Text::new();
    _ = write!(
        text,
        "[{}] .{}: ",
        state.phase.get().name(),
        state.action.get()
    );
    let Some(at) = at else {
        _ = text.write_str("a panic with no place");
        return Record {
            class: FailureClass::Threw,
            text,
            place: Text::new(),
        };
    };
    let said = payload_text(payload);
    let (class, message, column) = if let Some(Refused(refusal)) = payload.downcast_ref::<Refused>()
    {
        (refusal.class, refusal.text.as_str(), false)
    } else if let Some(message) = said
        && assertion_at(state.assertions.get(), at)
        && assertion_said(message)
    {
        (FailureClass::Assertion, message, false)
    } else {
        let message = said.unwrap_or("a panic whose payload is not text");
        (FailureClass::Threw, message, true)
    };
    _ = text.write_str(message);
    Record {
        class,
        text,
        place: place_of(at, column),
    }
}

fn payload_text(payload: &(dyn Any + Send)) -> Option<&str> {
    if let Some(text) = payload.downcast_ref::<&'static str>() {
        return Some(text);
    }
    payload.downcast_ref::<String>().map(String::as_str)
}

/// How Rust's own message begins for a fault that an `assert!`'s condition
/// can have before it is known: an `unwrap` of nothing, an index past the
/// end, an overflow or a division by zero.
const FAULTS: [&str; 4] = [
    "called `Option::unwrap()`",
    "called `Result::unwrap()`",
    "index out of bounds",
    "attempt to ",
];

/// Whether a panic on an `assert!`'s line, which said `message`, is taken
/// as that assertion's. One that begins "assertion" is the macro's. But
/// `assert!(c, "words")` panics with the words alone, which are like any
/// other panic's: so all are taken as the assertion's but those that
/// begin as Rust's own for another fault. The limit of it: another panic
/// within the condition (an `expect`, a `panic!` on that line) is called an
/// assertion, and a developer's message that begins as one of `FAULTS` is
/// not. Either way the text is what the panic said.
fn assertion_said(message: &str) -> bool {
    !FAULTS.iter().any(|fault| message.starts_with(fault))
}

/// Whether a panic at `at` is on the line of an `assert!` of the table's.
fn assertion_at(assertions: &[Assertions], at: &Location<'_>) -> bool {
    assertions
        .iter()
        .any(|file| file.file == at.file() && file.lines.binary_search(&at.line()).is_ok())
}

/// The phase now running: the glue's handle says when its render
/// starts, so that a render's failure is named as one. (The glue's own
/// tests run phases with no boundary, which names nothing.)
pub(crate) fn phase_now(phase: Phase) {
    STATE.with(|state| state.phase.set(phase));
}

/// Whether the hook installed is the SDK's: a probe that only it sees.
fn hook_intact() -> bool {
    STATE.with(|state| state.probed.set(false));
    let probe = panic::catch_unwind(|| panic::panic_any(Probe));
    // The probe's payload is the SDK's, and its drop cannot panic.
    drop(probe);
    STATE.with(|state| state.probed.get())
}

/// The process cannot say what happened in a phase: it ends.
fn lost(why: &str) -> ! {
    // A closed standard error is no reason not to end.
    let line = format!("kissly: {why}; this process cannot vouch for itself and ends\n");
    _ = std::io::Write::write_all(&mut std::io::stderr(), line.as_bytes());
    std::process::abort()
}

/// Aborts when dropped: around the drop of a caught panic's payload,
/// which can panic again (a dependency's payload whose `Drop` panics).
struct AbortOnUnwind;

impl Drop for AbortOnUnwind {
    fn drop(&mut self) {
        lost("a panic's payload panicked when it was dropped");
    }
}

fn payload_drop(payload: Box<dyn Any + Send>) {
    let guard = AbortOnUnwind;
    drop(payload);
    std::mem::forget(guard);
}

/// The boundary a process's phases run in.
#[derive(Clone, Copy, Debug)]
pub(crate) struct Boundary {
    assertions: &'static [Assertions],
    /// Code the build's lints do not reach runs in the phases: the hook
    /// is probed after every phase.
    probe_after: bool,
}

impl Boundary {
    /// A request process's: probed after every phase when the project
    /// lists dependencies.
    pub(crate) fn requests(assertions: &'static [Assertions], dependencies: bool) -> Boundary {
        Boundary::new(assertions, dependencies)
    }

    /// A worker process's: the workers crate has none of pass 1's lints,
    /// so a run may set the hook or catch its own panic, and the hook is
    /// probed after every run.
    pub(crate) fn worker(assertions: &'static [Assertions]) -> Boundary {
        Boundary::new(assertions, true)
    }

    /// Installs the SDK's hook, once a process, and checks it is there.
    fn new(assertions: &'static [Assertions], probe_after: bool) -> Boundary {
        INSTALL.call_once(|| {
            let previous = panic::take_hook();
            assert!(PREVIOUS.set(previous).is_ok());
            panic::set_hook(Box::new(hook));
        });
        if !hook_intact() {
            lost("the panic hook is not the SDK's at start");
        }
        Boundary {
            assertions,
            probe_after,
        }
    }

    /// The state of the last CALL, gone: at the start of each CALL, so
    /// that a panic cannot skip it.
    pub(crate) fn reset() {
        STATE.with(|state| {
            assert!(!state.armed.get(), "a CALL starts outside any phase");
            *state.record.borrow_mut() = None;
            state.phase.set(Phase::Route);
            state.probed.set(false);
        });
    }

    /// Runs `body`, the phase `phase` of `action`: its failure, however
    /// it came, with `[phase] .action` before its text.
    pub(crate) fn run<T>(
        &self,
        phase: Phase,
        action: &'static str,
        body: impl FnOnce() -> Result<T, Refusal>,
    ) -> Result<T, Refusal> {
        // Before every phase: whatever replaced it since (a dependency,
        // outside any phase) is replaced. A fn item: no allocation.
        panic::set_hook(Box::new(hook));
        STATE.with(|state| {
            assert!(!state.armed.get(), "phases do not nest");
            *state.record.borrow_mut() = None;
            state.phase.set(phase);
            state.action.set(action);
            state.assertions.set(self.assertions);
            state.armed.set(true);
        });
        let result = panic::catch_unwind(AssertUnwindSafe(body));
        let (record, phase) = STATE.with(|state| {
            state.armed.set(false);
            (state.record.borrow_mut().take(), state.phase.get())
        });
        let unwound = match result {
            Ok(result) => Some(result),
            Err(payload) => {
                payload_drop(payload);
                None
            }
        };
        if (self.probe_after || (unwound.is_none() && record.is_none())) && !hook_intact() {
            lost("a phase ran under a panic hook that is not the SDK's");
        }
        let failed = match (record, unwound) {
            (Some(record), _) => {
                return Err(Refusal {
                    class: record.class,
                    text: record.text.as_str().to_owned(),
                    place: record.place.as_str().to_owned(),
                });
            }
            (None, Some(Ok(value))) => return Ok(value),
            (None, Some(Err(refusal))) => refusal,
            // The hook is the SDK's and saw no panic: `resume_unwind`.
            (None, None) => Refusal::threw("an unwind with no panic (resume_unwind)"),
        };
        Err(failed.within(&prefix(phase, action)))
    }
}

/// A test's view of a limit refused at a call: the refusal `call`
/// panicked with, and the line it was refused at.
#[cfg(test)]
pub(crate) fn refused_at(call: impl FnOnce()) -> (Refusal, u32) {
    let boundary = Boundary::requests(&[], false);
    let mut refusal = boundary
        .run(Phase::Handle, "test", || {
            call();
            Ok(())
        })
        .expect_err("the call is refused");
    let text = refusal
        .text
        .strip_prefix("[handle] .test: ")
        .expect("the boundary's prefix");
    refusal.text = text.to_owned();
    let (_, line) = refusal.place.rsplit_once(':').expect("a place");
    let line = line.parse().expect("a line");
    (refusal, line)
}
