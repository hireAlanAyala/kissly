//! A worker's own code, run by `kissly check`
//! (`src/check_worker_code.zig`).
//!
//! `check` plays a project's tests on a simulated server, and a step of a
//! test only says how a worker ended. Here the worker's real function is
//! given the id and the data a test gave it, in a process that has no
//! network but `check`'s stand-in (`src/check_worker_standin.zig`). The
//! stand-in writes one command a line to standard input, and reads one
//! answer a line from the descriptor `FRAMEWORK_WORKER_RUN_FD` names, the
//! same lines in every language:
//!
//!   in   {"run": {"worker", "id", "data", "now", "timeout"}}
//!        {"abort": true}
//!        {"quiet": {...}}                          passed over
//!        {"answer": {"ok": true, "rows": hex}}     to a query
//!        {"answer": {"ok": false, "text": "..."}}
//!   out  {"ready": true}
//!        {"query": {"mode", "sql", "count", "params": hex}}
//!        {"aborted": true}                         its `// timeout` passed
//!        {"end": {"kind": "named", "action", "data"}}
//!        {"end": {"kind": "none"}}
//!        {"end": {"kind": "threw", "text"}}
//!        {"settled": true}
//!
//! A run is what `serve` makes of a CALL: the same CALL's bytes, read by
//! the same loop (`WorkerProcess`), and its end is read from the RESULT
//! that loop would have sent. What is otherwise: a query is answered from
//! the test's database as it was at the step, and time is the machine's,
//! so a run whose `// timeout` passes is stopped as the server stops one:
//! `ctx.signal` says so and its queries are refused.

use std::io::{self, BufRead as _, BufReader, Read, Write};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{Receiver, RecvTimeoutError, Sender, channel};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use crate::call::Reader;
use crate::json::{Document, Place, Value, Writer, read_sized};
use crate::protocol_generated::{
    CallTag, FRAME_MAX, FailureClass, QUERY_FAILURE_TEXT_MAX, QueryMode, ResultFlag, SqlFault,
};
use crate::worker_host::{Ended, Turns, Unserved, WorkerProcess, WorkerTable};

/// The longest line read: an answer's rows as hex, or a run's data with
/// every byte escaped, and the words around either. Of outside input:
/// one longer ends the process, said.
const LINE_MAX: usize = 2 * FRAME_MAX + 4096;

/// The request id of every run's CALL: a run here is no request's.
const REQUEST_ID: u64 = 1;

/// What a run that was stopped is said to have ended with.
const STOPPED_WORDS: &str = "the run has ended: its timeout passed, or `kissly check` stopped it";

/// What the reading thread hands the one that runs the workers.
enum Said {
    /// A run to begin, or a query's answer.
    Command(Document),
    /// The run is stopped: by the stand-in, or by its own timeout.
    Stop,
    /// The input ended.
    End,
    /// The input cannot be read on.
    Broken(io::Error),
}

/// The answers' end of the pipe. Written by the thread that runs the
/// workers, and by a run's timer.
type Answers = Arc<Mutex<Box<dyn Write + Send>>>;

/// Serves the stand-in until its commands end.
pub(crate) fn worker_run(
    table: &'static WorkerTable,
    input: impl Read + Send + 'static,
    answers: impl Write + Send + 'static,
) -> io::Result<()> {
    let answers: Answers = Arc::new(Mutex::new(Box::new(answers)));
    let stopped = Arc::new(AtomicBool::new(false));
    let (said, commands) = channel();
    let reader_said = said.clone();
    let reader_stopped = Arc::clone(&stopped);
    // Never joined: it waits for a line until the input ends, and a run
    // that fails the loop ends the process while it does.
    std::thread::spawn(move || lines_read(input, &reader_said, &reader_stopped));
    // Checked before READY, so that a table that is wrong is no run's.
    _ = WorkerProcess::new(table).map_err(io::Error::other)?;
    say(&answers, "{\"ready\":true}")?;
    loop {
        let document = match commands.recv() {
            Ok(Said::Command(document)) => document,
            // For a run that is over.
            Ok(Said::Stop) => continue,
            Ok(Said::End) => return Ok(()),
            Ok(Said::Broken(error)) => return Err(error),
            // The timer's sender lives in this function: never met.
            Err(_) => unreachable!("the sender is held here"),
        };
        let Some(asked) = document.root().get("run") else {
            continue;
        };
        let (frame, timeout) = run_read(asked)?;
        stopped.store(false, Ordering::SeqCst);
        let mut turns = Lines {
            answers: Arc::clone(&answers),
            commands: &commands,
            stopped: Arc::clone(&stopped),
            failed: None,
        };
        let timer = Timer::start(timeout, &answers, &stopped, &said);
        // One for each run: a process runs nothing after a run that was
        // stopped, and here the next run is another test's.
        let mut process = WorkerProcess::new(table).map_err(io::Error::other)?;
        let ended = process.run(&frame, &mut turns);
        if let Some(error) = turns.failed {
            return Err(error);
        }
        timer.end()?;
        let end = match ended {
            Ended::Answered => end_line(table, process.answer()),
            Ended::Stopped => threw_line(STOPPED_WORDS),
        };
        say(&answers, &end)?;
        say(&answers, "{\"settled\":true}")?;
    }
}

/// A run's `// timeout`, on a thread of its own: when it passes the run
/// is told, and the stand-in, which then counts how long the run takes to
/// end.
struct Timer {
    over: Sender<()>,
    thread: std::thread::JoinHandle<io::Result<()>>,
}

impl Timer {
    fn start(
        timeout: Duration,
        answers: &Answers,
        stopped: &Arc<AtomicBool>,
        said: &Sender<Said>,
    ) -> Timer {
        let (over, ended) = channel::<()>();
        let (answers, stopped, said) = (Arc::clone(answers), Arc::clone(stopped), said.clone());
        let thread = std::thread::spawn(move || {
            if ended.recv_timeout(timeout) != Err(RecvTimeoutError::Timeout) {
                return Ok(());
            }
            stopped.store(true, Ordering::SeqCst);
            // The query that waits for its answer, if one does.
            _ = said.send(Said::Stop);
            say(&answers, "{\"aborted\":true}")
        });
        Timer { over, thread }
    }

    /// The run has returned: nothing of the timer's is said after this.
    fn end(self) -> io::Result<()> {
        drop(self.over);
        self.thread.join().expect("the timer does not panic")
    }
}

/// A run's queries, as lines.
struct Lines<'c> {
    answers: Answers,
    commands: &'c Receiver<Said>,
    stopped: Arc<AtomicBool>,
    /// What broke the pipes: the run is told it was stopped, and the
    /// loop ends after it.
    failed: Option<io::Error>,
}

impl Turns for Lines<'_> {
    fn signal(&self) -> Box<dyn Fn() -> bool + Send + Sync> {
        let stopped = Arc::clone(&self.stopped);
        Box::new(move || stopped.load(Ordering::SeqCst))
    }

    fn query(&mut self, query: &[u8], reply: &mut Vec<u8>) -> Result<(), Unserved> {
        if self.failed.is_some() || self.stopped.load(Ordering::SeqCst) {
            return Err(Unserved::Stopped);
        }
        match self.ask(query, reply) {
            Ok(true) => Ok(()),
            Ok(false) => Err(Unserved::Stopped),
            Err(error) => {
                // The run ends with nothing: nobody reads its end.
                self.stopped.store(true, Ordering::SeqCst);
                self.failed = Some(error);
                Err(Unserved::Stopped)
            }
        }
    }
}

impl Lines<'_> {
    /// Says the query and waits for its answer, made the QUERY_RESULT the
    /// server would have sent. False: the run was stopped first.
    fn ask(&mut self, query: &[u8], reply: &mut Vec<u8>) -> io::Result<bool> {
        say(&self.answers, &query_line(query))?;
        loop {
            let document = match self.commands.recv().map_err(io::Error::other)? {
                Said::Command(document) => document,
                Said::Stop => return Ok(false),
                Said::End => return Err(malformed("the input ended while a query waited")),
                Said::Broken(error) => return Err(error),
            };
            if let Some(answer) = document.root().get("answer") {
                answer_read(query, answer, reply)?;
                return Ok(true);
            }
        }
    }
}

/// `[tag][request_id][query_id]`: what a QUERY and its QUERY_RESULT both
/// begin with.
const QUERY_PREFIX: usize = 1 + 8 + 2;

/// The QUERY's own bytes, a moment old, as a line.
fn query_line(query: &[u8]) -> String {
    let mut reader = Reader::new(&query[QUERY_PREFIX..]);
    let own = "the query this process wrote";
    let length = usize::from(reader.u16(own).expect(own));
    let sql = reader.text(length, own).expect(own);
    let mode = if reader.u8(own).expect(own) == QueryMode::Query as u8 {
        "query"
    } else {
        "queryAll"
    };
    let count = reader.u8(own).expect(own);
    let parameters = reader.bytes(reader.left(), own).expect(own);
    line(|out| {
        member_object(out, "query", |out| {
            member_text(out, "mode", mode);
            member_text(out, "sql", sql);
            out.name("count");
            out.u64(u64::from(count));
            member_text(out, "params", &hex(parameters));
        });
    })
}

fn answer_read(query: &[u8], answer: Value<'_>, reply: &mut Vec<u8>) -> io::Result<()> {
    reply.clear();
    reply.push(CallTag::QueryResult as u8);
    reply.extend_from_slice(&query[1..QUERY_PREFIX]);
    if answer.get("ok").and_then(Value::bool) == Some(true) {
        let rows = answer.text("rows").unwrap_or_default();
        reply.push(0);
        return hex_read(rows, reply);
    }
    let text = answer.text("text").filter(|text| !text.is_empty());
    let text = crate::failure::text_cut(text.unwrap_or("refused"), QUERY_FAILURE_TEXT_MAX);
    reply.push(SqlFault::Sql as u8);
    reply.extend_from_slice(&u16::try_from(text.len()).expect("cut").to_be_bytes());
    reply.extend_from_slice(text.as_bytes());
    Ok(())
}

/// A run's CALL, as the server writes one, and its `// timeout`.
fn run_read(asked: Value<'_>) -> io::Result<(Vec<u8>, Duration)> {
    let (Some(worker), Some(id), Some(data), Some(timeout_ms)) = (
        asked.text("worker"),
        asked.text("id"),
        asked.text("data"),
        asked.get("timeout").and_then(Value::number),
    ) else {
        return Err(malformed("a run with no worker, id, data or timeout"));
    };
    let mut frame = vec![CallTag::Call as u8];
    frame.extend_from_slice(&REQUEST_ID.to_be_bytes());
    let length = u16::try_from(worker.len()).map_err(|_| malformed("a worker's long name"))?;
    frame.extend_from_slice(&length.to_be_bytes());
    frame.extend_from_slice(worker.as_bytes());
    let digits = id.len() == 32 && id.bytes().all(|byte| byte.is_ascii_hexdigit());
    let id = u128::from_str_radix(id, 16).ok().filter(|_| digits);
    let id = id.ok_or_else(|| malformed("an id that is not 32 hex digits"))?;
    frame.extend_from_slice(&id.to_le_bytes());
    frame.extend_from_slice(data.as_bytes());
    if frame.len() > FRAME_MAX {
        return Err(malformed("a run's data longer than a frame"));
    }
    let timeout_ms = timeout_ms
        .u64()
        .ok_or_else(|| malformed("a timeout that is no number of milliseconds"))?;
    Ok((frame, Duration::from_millis(timeout_ms)))
}

/// How the run ended, from the RESULT it would have sent the server.
fn end_line(table: &WorkerTable, result: &[u8]) -> String {
    let own = "the RESULT this process wrote";
    let mut reader = Reader::new(result);
    assert!(reader.u8(own).expect(own) == CallTag::Result as u8);
    _ = reader.u64(own).expect(own);
    let flag = reader.u8(own).expect(own);
    if flag == ResultFlag::Failure as u8 {
        assert!(FailureClass::from_value(reader.u8(own).expect(own)).is_some());
        let length = usize::from(reader.u16(own).expect(own));
        let place = reader.text(length, own).expect(own);
        let length = usize::from(reader.u16(own).expect(own));
        let text = reader.text(length, own).expect(own);
        if place.is_empty() {
            return threw_line(text);
        }
        return threw_line(&format!("{text} (at {place})"));
    }
    assert!(flag == ResultFlag::Success as u8);
    let operation = reader.u16(own).expect(own);
    if operation == 0 {
        return line(|out| member_object(out, "end", |out| member_text(out, "kind", "none")));
    }
    _ = reader.id(own).expect(own);
    let data = reader.text(reader.left(), own).expect(own);
    let found = table.registry.iter().find(|(_, value)| *value == operation);
    let (name, _) = found.expect("the run's answer names an action of the table");
    line(|out| {
        member_object(out, "end", |out| {
            member_text(out, "kind", "named");
            member_text(out, "action", name);
            member_text(out, "data", data);
        });
    })
}

fn threw_line(text: &str) -> String {
    line(|out| {
        member_object(out, "end", |out| {
            member_text(out, "kind", "threw");
            member_text(out, "text", text);
        });
    })
}

/// An object of the members `members` writes, on one line: the writer
/// escapes every line break.
fn line(members: impl FnOnce(&mut Writer)) -> String {
    let mut out = Writer::new(Place::Data);
    out.begin_object().expect("three deep at most");
    members(&mut out);
    out.end_object();
    out.finish()
}

fn member_object(out: &mut Writer, name: &str, members: impl FnOnce(&mut Writer)) {
    out.name(name);
    out.begin_object().expect("three deep at most");
    members(out);
    out.end_object();
}

fn member_text(out: &mut Writer, name: &str, text: &str) {
    out.name(name);
    out.string(text);
}

/// One line, whole: the run's thread and its timer's do not mix theirs.
fn say(answers: &Answers, line: &str) -> io::Result<()> {
    assert!(!line.contains('\n'));
    let mut answers = answers.lock().expect("no writer panics");
    answers.write_all(format!("{line}\n").as_bytes())?;
    answers.flush()
}

/// The commands, a line each, until the input ends, which is said as a
/// command of its own. A stop is told to the run at once: its function may
/// be busy, and look at its signal.
fn lines_read(input: impl Read, said: &Sender<Said>, stopped: &AtomicBool) {
    let mut input = BufReader::new(input);
    let mut line = Vec::new();
    loop {
        let command = match line_read(&mut input, &mut line) {
            Ok(Some(document)) if document.root().get("abort").is_some() => {
                stopped.store(true, Ordering::SeqCst);
                Said::Stop
            }
            Ok(Some(document)) => Said::Command(document),
            Ok(None) => Said::End,
            Err(error) => Said::Broken(error),
        };
        let last = matches!(command, Said::End | Said::Broken(_));
        // The other end is gone when the process is ending.
        if said.send(command).is_err() || last {
            return;
        }
    }
}

fn line_read(input: &mut BufReader<impl Read>, line: &mut Vec<u8>) -> io::Result<Option<Document>> {
    line.clear();
    let most = u64::try_from(LINE_MAX + 1).expect("a small number");
    input.take(most).read_until(b'\n', line)?;
    if line.is_empty() {
        return Ok(None);
    }
    let document = read_sized(line, Place::Data, LINE_MAX);
    document.map(Some).map_err(|error| {
        malformed(&format!(
            "a line of {} bytes that is no command: {error}",
            line.len()
        ))
    })
}

fn malformed(why: &str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, why)
}

fn hex(bytes: &[u8]) -> String {
    use std::fmt::Write as _;
    bytes.iter().fold(String::new(), |mut text, byte| {
        write!(text, "{byte:02x}").expect("a String takes it");
        text
    })
}

/// The bytes `digits` name, added to `out`.
fn hex_read(digits: &str, out: &mut Vec<u8>) -> io::Result<()> {
    let digit = |byte: u8| char::from(byte).to_digit(16);
    if !digits.len().is_multiple_of(2) || digits.len() / 2 > FRAME_MAX - out.len() {
        return Err(malformed("rows that are no frame's"));
    }
    for pair in digits.as_bytes().chunks_exact(2) {
        let (Some(high), Some(low)) = (digit(pair[0]), digit(pair[1])) else {
            return Err(malformed("rows that are not hex"));
        };
        out.push(u8::try_from(high * 16 + low).expect("two digits"));
    }
    Ok(())
}
