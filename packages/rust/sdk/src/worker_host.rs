//! The SDK's loop over a worker process's runs (2.8, 4.10): a worker's
//! CALL in, the run's RESULT out, or nothing when the server stopped the
//! run. The run is one phase, inside the failure boundary; its queries
//! go to the server one at a time, each a QUERY handed over and a
//! QUERY_RESULT taken back (`Turns`, which the transport implements:
//! rule H's worker turns, R6).
//!
//! A run that failed, of any class, fails that run: its RESULT says the
//! class, and the process takes the next run (decision 60). A run the
//! server stopped (`cancel == g`) is another matter: its signal says
//! so, its queries are refused, and when its function returns the slot
//! is finished with nothing, after which the process exits (`Ended::
//! Stopped`): the server ended the run on its own word, and the process
//! cannot vouch for what the run left running. It runs nothing more.
//!
//! The workers crate has none of pass 1's lints (4.6), so a run may
//! replace the panic hook or catch its own panic: the hook is put back
//! before every run and probed after it, and a run that left it replaced
//! ends the process (`Boundary::worker`).

use crate::answer;
use crate::boundary::{Assertions, Boundary, Phase};
use crate::call::{QueryAnswered, query_result_read, worker_call_read};
use crate::dispatch::assertions_check;
use crate::failure::Refusal;
use crate::glue::{self, RequestPhases, Runner};
use crate::protocol_generated::{FRAME_MAX, QueryMode, WORKER_QUERIES_MAX};
use crate::rows::RowSet;
use crate::value::Value;
use crate::worker::{Named, Queries, QueryError, Signal, Unanswered, WorkerRun, queries_spent};

/// One worker of the workers crate's table: its name and the function
/// that hands it over (`glue::worker`).
#[derive(Clone, Copy, Debug)]
pub struct WorkerEntry {
    pub name: &'static str,
    pub run: fn(&mut glue::Call<'_>),
}

/// A worker process's table, as the build writes it.
#[derive(Debug)]
pub struct WorkerTable {
    pub workers: &'static [WorkerEntry],
    /// Every action of the project by name, with its number: what an
    /// action a run names is sent as.
    pub registry: &'static [(&'static str, u16)],
    pub assertions: &'static [Assertions],
}

// A query's id is what it is numbered by on the wire: a run's last fits.
const _: () = assert!(WORKER_QUERIES_MAX < u16::MAX as usize);

/// Why a QUERY has no answer.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Unserved {
    /// The server stopped the run before the QUERY or while it stood.
    Stopped,
    /// The run has made every query a run may (`WORKER_QUERIES_MAX`), by
    /// the count of the core under it: the run fails at this query, and
    /// the process goes on.
    Spent,
}

/// A worker's slot, as the run sees it: the transport's.
pub trait Turns {
    /// Whether the server has stopped the run: `ctx.signal`'s, a load of
    /// the slot's `cancel`.
    fn signal(&self) -> Box<dyn Fn() -> bool + Send + Sync>;
    /// Hands the server `query` and waits for its QUERY_RESULT, copied
    /// into `reply`; or why there is none.
    fn query(&mut self, query: &[u8], reply: &mut Vec<u8>) -> Result<(), Unserved>;
}

/// How a run ended.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Ended {
    /// Its RESULT is `WorkerProcess::answer`'s: finish the slot with it.
    Answered,
    /// The server stopped it: finish the slot with nothing, and exit.
    Stopped,
}

/// A run's queries over its slot.
struct Asked<'t> {
    turns: &'t mut dyn Turns,
    request_id: u64,
    /// The id of the next QUERY: the run's k-th has k - 1.
    next: u16,
    stopped: bool,
    query: Vec<u8>,
    reply: Vec<u8>,
}

impl Queries for Asked<'_> {
    fn query(
        &mut self,
        mode: QueryMode,
        sql: &str,
        parameters: &[Value<'_>],
        read: &mut dyn FnMut(&RowSet<'_>),
    ) -> Result<(), Unanswered> {
        if self.stopped {
            return Err(Unanswered::Error(QueryError::Stopped));
        }
        // `WorkerDb` refuses it first; counted here too, as `next` is.
        if usize::from(self.next) == WORKER_QUERIES_MAX {
            return Err(Unanswered::Refused(queries_spent()));
        }
        let id = self.next;
        answer::query(&mut self.query, self.request_id, id, mode, sql, parameters)
            .map_err(Unanswered::Refused)?;
        self.next += 1;
        match self.turns.query(&self.query, &mut self.reply) {
            Ok(()) => {}
            Err(Unserved::Stopped) => {
                self.stopped = true;
                return Err(Unanswered::Error(QueryError::Stopped));
            }
            Err(Unserved::Spent) => return Err(Unanswered::Refused(queries_spent())),
        }
        let unread = |why: String| {
            Unanswered::Refused(Refusal::unreadable(format!(
                "a worker's query: the server's answer {why}"
            )))
        };
        let result = query_result_read(&self.reply)
            .map_err(|unreadable| unread(format!("is not read: {}", unreadable.refusal.text)))?;
        if result.request_id != self.request_id || result.query_id != id {
            return Err(unread(format!(
                "is of request {} query {}, not of request {} query {id}",
                result.request_id, result.query_id, self.request_id
            )));
        }
        match result.answered {
            QueryAnswered::Rows(rows) => {
                read(&rows);
                Ok(())
            }
            QueryAnswered::Failed(_, why) => Err(Unanswered::Error(QueryError::Failed(format!(
                "the database did not run the query: {why}"
            )))),
        }
    }
}

/// A `Runner` that hands the worker it is given to one function.
struct WithWorker<F, R> {
    with: Option<F>,
    out: Option<R>,
}

impl<F: FnOnce(&dyn WorkerRun) -> R, R> Runner for WithWorker<F, R> {
    fn request(&mut self, _: &dyn RequestPhases) {
        panic!("a worker's function handed over an action");
    }

    fn worker(&mut self, run: &dyn WorkerRun) {
        let with = self
            .with
            .take()
            .expect("a worker's function hands it over once");
        self.out = Some(with(run));
    }
}

fn with_worker<R>(entry: &WorkerEntry, with: impl FnOnce(&dyn WorkerRun) -> R) -> R {
    let mut runner = WithWorker {
        with: Some(with),
        out: None,
    };
    (entry.run)(&mut glue::Call::new(&mut runner));
    runner.out.expect("a worker's function hands it over")
}

/// A worker process's runs: its table, its boundary, and the frame each
/// RESULT is written in.
#[derive(Debug)]
pub struct WorkerProcess {
    table: &'static WorkerTable,
    boundary: Boundary,
    out: Vec<u8>,
    /// A run ended `Stopped`: the process is to exit, and runs nothing
    /// more.
    spent: bool,
}

impl WorkerProcess {
    /// The table checked and the SDK's panic hook installed.
    pub fn new(table: &'static WorkerTable) -> Result<WorkerProcess, String> {
        for (index, entry) in table.workers.iter().enumerate() {
            let named = with_worker(entry, |run| run.worker());
            if named != entry.name {
                return Err(format!("{}: its function hands over .{named}", entry.name));
            }
            if table.workers[..index].iter().any(|e| e.name == entry.name) {
                return Err(format!("{}: in the table twice", entry.name));
            }
        }
        assertions_check(table.assertions)?;
        Ok(WorkerProcess {
            table,
            boundary: Boundary::worker(table.assertions),
            out: Vec::with_capacity(FRAME_MAX),
            spent: false,
        })
    }

    /// The RESULT of the last run that `Ended::Answered`.
    pub fn answer(&self) -> &[u8] {
        assert!(!self.out.is_empty());
        &self.out
    }

    /// Runs the worker's CALL `frame`, its queries through `turns`. Not
    /// after a run that `Ended::Stopped`: the process exits then.
    pub fn run(&mut self, frame: &[u8], turns: &mut dyn Turns) -> Ended {
        assert!(!self.spent, "no run starts after one the server stopped");
        self.out.clear();
        Boundary::reset();
        let stopped = turns.signal();
        let call = match worker_call_read(frame) {
            Ok(call) => call,
            Err(unreadable) => {
                let request_id = unreadable.request_id.unwrap_or(0);
                answer::failure(&mut self.out, request_id, &unreadable.refusal);
                return Ended::Answered;
            }
        };
        let request_id = call.request_id;
        let named = self.named(&call, turns);
        if stopped() {
            self.spent = true;
            return Ended::Stopped;
        }
        let answered = named.and_then(|named| self.result(request_id, &named));
        if let Err(refusal) = answered {
            answer::failure(&mut self.out, request_id, &refusal);
        }
        Ended::Answered
    }

    /// The run, inside the boundary: what it named.
    fn named(
        &self,
        call: &crate::call::WorkerCall<'_>,
        turns: &mut dyn Turns,
    ) -> Result<Named, Refusal> {
        let table: &'static WorkerTable = self.table;
        let Some(entry) = table.workers.iter().find(|e| e.name == call.worker) else {
            return Err(Refusal::unreadable(format!(
                "the server ran the worker {:?}, which is none of this process's",
                call.worker
            )));
        };
        let signal = Signal::new(turns.signal());
        let mut asked = Asked {
            turns,
            request_id: call.request_id,
            next: 0,
            stopped: false,
            query: Vec::new(),
            reply: Vec::new(),
        };
        with_worker(entry, |run| {
            self.boundary.run(Phase::Worker, entry.name, || {
                run.run(call.id, call.body, signal, &mut asked)
            })
        })
    }

    fn result(&mut self, request_id: u64, named: &Named) -> Result<(), Refusal> {
        let Some(action) = &named.action else {
            answer::worker_none(&mut self.out, request_id);
            return Ok(());
        };
        let table: &'static WorkerTable = self.table;
        let found = table.registry.iter().find(|(name, _)| *name == action.name);
        let Some(&(_, value)) = found else {
            return Err(Refusal::threw(format!(
                "the run named .{}, which is no action of the project's",
                action.name
            )));
        };
        answer::worker_named(
            &mut self.out,
            request_id,
            value,
            Some(action.id),
            &action.data,
        )
    }
}
