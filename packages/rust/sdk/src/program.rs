//! The program that runs a project's Rust actions beside its server:
//! what the `main` the build writes calls. `serve` answers a running
//! server's CALLs, taken through the core (`binding.rs`); `replay` answers
//! the CALLs of a pipe, which `kissly replay`, `kissly check` and the
//! adapter kit use (`replay.rs`). Both answer a CALL with the one
//! function, `Process::answer`. `worker-run` gives a worker's own code the
//! runs of a test's steps, for `kissly check` (`worker_run.rs`).
//!
//! `serve` is one process and answers one CALL at a time: one call of
//! the core's takes it and one finishes it. With nothing to do it sleeps
//! as long as the core says, and it ends, with 1, when the server closes
//! its socket. The server starts the same program again for workers
//! (`FRAMEWORK_ROLE`), where a process runs one worker's run at a time
//! and its queries wait for the server's answers.
//!
//! A failure's reason is not printed by `serve`: the server logs it with
//! the request's reference, and twice would read as two failures. Nor is
//! why it could not start, when the server asks for that in a file
//! (`start_failure_say`): the server says it once, however many starts
//! fail for it.

use std::io::{self, Write as _};
use std::process::ExitCode;

use crate::answer::Ready;
use crate::binding::{Asked, Core, Frame, Role, Stop, Taken, Ticket, answers_file};
use crate::crc;
use crate::dispatch::{Process, Table};
use crate::failure::text_cut;
use crate::protocol_generated::ProcessRole;
use crate::replay::replay;
use crate::worker_host::{Ended, Turns, Unserved, WorkerProcess, WorkerTable};
use crate::worker_run::worker_run;

/// A project's actions as the build writes them, and what READY says of
/// them.
#[derive(Debug)]
pub struct Program {
    pub table: &'static Table,
    pub workers: &'static WorkerTable,
    /// The fingerprint of the actions' code, which the build computed
    /// over the files it compiled. Not 0.
    pub handlers_fingerprint: u128,
    /// The digest of the build the tables were written in (the
    /// manifest's): the server refuses a process of another build.
    pub build_digest: u128,
}

/// The environment variable that names the descriptor replay's answers
/// go to.
const REPLAY_ANSWERS: &str = "FRAMEWORK_REPLAY_FD";

/// The one that names the descriptor a worker's runs are said on.
const WORKER_RUN_ANSWERS: &str = "FRAMEWORK_WORKER_RUN_FD";

/// Set to 1 by `kissly check` when it reads what an action printed: it
/// has said already why the CALL failed.
const REPLAY_QUIET: &str = "FRAMEWORK_REPLAY_QUIET";

/// The one that names the file the server made for why this process could
/// not start (`docs/internal/sidecar-protocol.md`, READY).
const START_FAILURE: &str = "FRAMEWORK_START_FAILURE";

/// The most bytes of that reason: the server reads as many (`size_max`,
/// `src/dte/start_failure.zig`). Ours are a few lines.
const START_FAILURE_SIZE_MAX: usize = 8 * 1024;

/// The process replay's READY names: never a live one's.
const REPLAY_PROCESS: u64 = 1;

/// How long a process whose run the server stopped waits for the server
/// to take the run's place back before it exits anyway.
const COLLECTED_WAIT_MS_MAX: u32 = 1000;

/// What a process that served exits with: as the TypeScript adapter's.
/// A process with no server to serve has not done what it was started
/// for, whoever closed.
const SERVED: u8 = 1;

/// The program: `serve`, `replay` or `worker-run`.
pub fn main(program: &Program) -> ExitCode {
    assert!(program.handlers_fingerprint != 0);
    let mut arguments = std::env::args().skip(1);
    let command = arguments.next().unwrap_or_default();
    let alone = arguments.next().is_none();
    let code = match (command.as_str(), alone) {
        ("serve", true) => serve(program),
        ("replay", true) => replay_command(program),
        ("worker-run", true) => worker_run_command(program),
        _ => {
            eprintln!(
                "usage: <this program> serve | replay | worker-run\n\
                 serve answers the server that started it, replay the CALLs of a pipe,\n\
                 and worker-run runs the workers a test's commands name."
            );
            2
        }
    };
    ExitCode::from(code)
}

/// READY's registry checksum: the plain CRC of `[value: u16 BE][name_len:
/// u8][name]` for each action, by ascending value.
fn registry_checksum(registry: &[(&str, u16)]) -> u32 {
    assert!(registry.is_sorted_by(|a, b| a.1 < b.1));
    let mut canonical = Vec::new();
    for (name, value) in registry {
        canonical.extend_from_slice(&value.to_be_bytes());
        canonical.push(u8::try_from(name.len()).expect("an action's name is short"));
        canonical.extend_from_slice(name.as_bytes());
    }
    crc::checksum(&canonical)
}

/// The descriptor the variable names, or none when it names none.
fn descriptor_named(command: &str, variable: &str) -> Option<i32> {
    let named = std::env::var(variable).unwrap_or_default();
    // Below 3 are the input and the two the developer reads.
    let found = named.parse::<i32>().ok().filter(|number| *number >= 3);
    if found.is_none() {
        eprintln!("{command}: {variable} is `{named}`: it names the file descriptor answers go to");
    }
    found
}

fn worker_run_command(program: &Program) -> u8 {
    let Some(descriptor) = descriptor_named("worker-run", WORKER_RUN_ANSWERS) else {
        return 2;
    };
    match worker_run(program.workers, io::stdin(), answers_file(descriptor)) {
        Ok(()) => 0,
        Err(error) => {
            eprintln!("worker-run: {error}");
            1
        }
    }
}

fn replay_command(program: &Program) -> u8 {
    let Some(descriptor) = descriptor_named("replay", REPLAY_ANSWERS) else {
        return 2;
    };
    let mut process = match Process::new(program.table) {
        Ok(process) => process,
        Err(why) => {
            eprintln!("replay: {why}");
            return 1;
        }
    };
    let ready = Ready {
        registry_checksum: registry_checksum(program.workers.registry),
        process: REPLAY_PROCESS,
        handlers_fingerprint: program.handlers_fingerprint,
        build_digest: program.build_digest,
        role: ProcessRole::Requests,
    };
    let quiet = std::env::var(REPLAY_QUIET).is_ok_and(|value| value == "1");
    let mut answers = answers_file(descriptor);
    match replay(
        &mut process,
        &ready,
        &mut io::stdin().lock(),
        &mut answers,
        quiet,
    ) {
        Ok(()) => 0,
        Err(error) => {
            eprintln!("replay: {error}");
            1
        }
    }
}

/// Leaves why this process could not start with the server that started
/// it, in the file it made, which it reads as this process ends. One that
/// is not there (no server that makes one, or another file system) is not
/// made, and the reason is printed.
fn start_failure_say(why: &str) {
    let text = format!("serve: {why}\n");
    let text = text_cut(&text, START_FAILURE_SIZE_MAX);
    let left = std::env::var_os(START_FAILURE).is_some_and(|path| {
        let file = std::fs::OpenOptions::new().write(true).open(path);
        file.is_ok_and(|mut file| file.write_all(text.as_bytes()).is_ok())
    });
    if !left {
        eprint!("{text}");
    }
}

fn serve(program: &Program) -> u8 {
    // Before the tables are checked: the core finds the server first.
    let core = match Core::open() {
        Ok(core) => core,
        Err(why) => {
            start_failure_say(&why);
            return SERVED;
        }
    };
    let served = match core.role() {
        Role::Requests => serve_requests(&core, program),
        Role::Worker => serve_workers(&core, program),
    };
    match served {
        Ok(code) => code,
        // Each is from before READY: after it nothing is refused so.
        Err(why) => {
            start_failure_say(&why);
            SERVED
        }
    }
}

/// READY, said only when the tables are checked and the process can
/// answer the next CALL. False: the server closed its socket first.
fn ready(core: &Core, program: &Program) -> bool {
    core.ready(
        registry_checksum(program.workers.registry),
        program.handlers_fingerprint,
        program.build_digest,
    )
}

fn serve_requests(core: &Core, program: &Program) -> Result<u8, String> {
    let mut process = Process::new(program.table)?;
    let mut frame = core.frame();
    if !ready(core, program) {
        return Ok(SERVED);
    }
    // For the life of the process: each turn takes one CALL, or sleeps.
    loop {
        match core.take(&mut frame) {
            Taken::Call(ticket) => core.finish(ticket, process.answer(frame.bytes())),
            // How long is the core's to say: 0 for a while after a CALL,
            // when the next look is at once, and never for ever.
            Taken::Idle(0) => {}
            Taken::Idle(ms) => {
                if !core.wait(ms) {
                    return Ok(SERVED);
                }
            }
            Taken::Ended => return Ok(SERVED),
        }
    }
}

/// A run's slot, as the run sees it.
struct Slot<'c> {
    core: &'c Core,
    ticket: &'c Ticket,
    stop: Stop,
    reply: &'c mut Frame,
    /// The server is gone, or its answer was not the query's: the run is
    /// told it was stopped, and the process ends when it returns.
    ended: bool,
}

impl Turns for Slot<'_> {
    fn signal(&self) -> Box<dyn Fn() -> bool + Send + Sync> {
        let stop = self.stop;
        Box::new(move || stop.stopped())
    }

    fn query(&mut self, query: &[u8], reply: &mut Vec<u8>) -> Result<(), Unserved> {
        if self.ended {
            return Err(Unserved::Stopped);
        }
        match self.core.ask(self.ticket, query, self.reply) {
            Asked::Answered => {
                reply.clear();
                reply.extend_from_slice(self.reply.bytes());
                Ok(())
            }
            Asked::Stopped => Err(Unserved::Stopped),
            Asked::Spent => Err(Unserved::Spent),
            Asked::Ended => {
                self.ended = true;
                Err(Unserved::Stopped)
            }
        }
    }
}

fn serve_workers(core: &Core, program: &Program) -> Result<u8, String> {
    if program.workers.workers.is_empty() {
        return Err(
            "this project has no [worker], and this process was started as one of workers \
             (FRAMEWORK_ROLE)"
                .to_owned(),
        );
    }
    let mut process = WorkerProcess::new(program.workers)?;
    let mut frame = core.frame();
    // A run's CALL is read until the run ends, so the answers to its
    // queries have a frame of their own.
    let mut reply = core.frame();
    if !ready(core, program) {
        return Ok(SERVED);
    }
    loop {
        let ticket = match core.take(&mut frame) {
            Taken::Call(ticket) => ticket,
            Taken::Idle(0) => continue,
            Taken::Idle(ms) => {
                if !core.wait(ms) {
                    return Ok(SERVED);
                }
                continue;
            }
            Taken::Ended => return Ok(SERVED),
        };
        let stop = core.stop(&ticket);
        // Taken only after the server gave it up: nothing of it runs.
        let mut ended = Ended::Stopped;
        if !stop.stopped() {
            let mut slot = Slot {
                core,
                ticket: &ticket,
                stop,
                reply: &mut reply,
                ended: false,
            };
            ended = process.run(frame.bytes(), &mut slot);
            if slot.ended {
                // As the loop ends when the server does: nothing is
                // finished.
                return Ok(SERVED);
            }
        }
        if ended == Ended::Stopped || stop.stopped() {
            // Not a failure of the process: the server starts another.
            core.finish_stopped(ticket, COLLECTED_WAIT_MS_MAX);
            _ = writeln!(
                io::stderr(),
                "serve: exiting after a run the server stopped"
            );
            return Ok(0);
        }
        core.finish(ticket, process.answer());
    }
}

#[cfg(test)]
mod tests {
    use super::registry_checksum;
    use crate::json::{self, Place};
    use crate::vectors_folder::vector_bytes;

    /// `registry_checksum.json`: a registry, and READY's checksum of it.
    #[test]
    fn registry_checksum_as_the_server_computes_it() {
        let file = vector_bytes("registry_checksum.json");
        let document = json::read(&file, Place::Data).unwrap();
        let entries = document.root().get("entries").unwrap().items().unwrap();
        let registry: Vec<(&str, u16)> = entries
            .map(|entry| {
                let value = entry.get("value").unwrap().u64().unwrap();
                (entry.text("name").unwrap(), u16::try_from(value).unwrap())
            })
            .collect();
        assert!(registry.len() >= 30, "every entry");
        let expected = document.root().get("checksum").unwrap().u64().unwrap();
        assert!(u64::from(registry_checksum(&registry)) == expected);
    }

    #[test]
    fn registry_checksum_of_the_root_alone() {
        // [0, 0][4]["root"]: the canonical form's first entry.
        assert!(registry_checksum(&[("root", 0)]) == crate::crc::checksum(b"\x00\x00\x04root"));
    }
}
