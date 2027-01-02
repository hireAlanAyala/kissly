//! The program (`kissly::__sdk_glue::main`), started as a server and as
//! `kissly replay` start it: the example `program`, which is the loop's
//! test project with a `main`, linked with the core.
//!
//! - `replay`: its READY, then each CALL of a pipe answered with the
//!   bytes `Process::answer` gives in this process, on the descriptor
//!   `FRAMEWORK_REPLAY_FD` names;
//! - `worker-run`: a worker's runs, commanded and said in lines on the
//!   descriptor `FRAMEWORK_WORKER_RUN_FD` names, as `kissly check` runs
//!   them;
//! - `serve` with no server: the core's own words for why, and 1, printed
//!   or in the file `FRAMEWORK_START_FAILURE` names;
//! - started any other way: what it takes, and 2.

mod json;
mod project;
mod wire;

use std::io::Write as _;
use std::path::PathBuf;
use std::process::{Command, Output, Stdio};

use json::vector;
use kissly::__sdk_glue::Process;
use kissly::answer::Ready;
use kissly::protocol_generated::ProcessRole;

/// The example's binary: cargo builds every example beside the tests.
fn program() -> PathBuf {
    let tests = std::env::current_exe().unwrap();
    let debug = tests.parent().unwrap().parent().unwrap();
    let program = debug.join("examples").join("program");
    assert!(program.exists(), "{} is not built", program.display());
    program
}

/// The program run by `sh`, which gives it descriptor 3 as its standard
/// output's pipe: std's `Command` passes on none past 2.
fn run(arguments: &str, environment: &[(&str, &str)], input: &[u8]) -> Output {
    let mut command = Command::new("sh");
    command
        .arg("-c")
        .arg(format!("exec \"$0\" {arguments} 3>&1 1>&2"))
        .arg(program())
        .env_remove("SHM")
        .env_remove("SOCK")
        .env_remove("FRAMEWORK_REPLAY_FD")
        .env_remove("FRAMEWORK_WORKER_RUN_FD")
        .env_remove("FRAMEWORK_START_FAILURE")
        .envs(environment.iter().copied())
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    let mut child = command.spawn().unwrap();
    child.stdin.take().unwrap().write_all(input).unwrap();
    child.wait_with_output().unwrap()
}

fn vector_frame(name: &str) -> Vec<u8> {
    let frames = vector("frames.json").get("frames").items();
    let frame = frames
        .into_iter()
        .find(|frame| frame.get("name").str() == name);
    frame.unwrap().get("hex").hex()
}

fn framed(frames: &[Vec<u8>]) -> Vec<u8> {
    let mut out = Vec::new();
    for frame in frames {
        out.extend_from_slice(&u32::try_from(frame.len()).unwrap().to_le_bytes());
        out.extend_from_slice(frame);
    }
    out
}

fn unframed(mut bytes: &[u8]) -> Vec<Vec<u8>> {
    let mut frames = Vec::new();
    while !bytes.is_empty() {
        let length = u32::from_le_bytes(bytes[..4].try_into().unwrap()) as usize;
        frames.push(bytes[4..4 + length].to_vec());
        bytes = &bytes[4 + length..];
    }
    frames
}

#[test]
fn replay_answers_a_pipe_as_this_process_does() {
    let call = vector_frame("route_prefetch: a request of two trips, its first");
    // A frame that is no CALL is answered as one that cannot be read,
    // and the CALL after it as the one before it.
    let calls = [call.clone(), vec![0x7f, 1, 2, 3], call.clone()];
    let output = run("replay", &[("FRAMEWORK_REPLAY_FD", "3")], &framed(&calls));
    assert!(output.status.code() == Some(0), "{output:?}");
    let frames = unframed(&output.stdout);
    assert!(frames.len() == 1 + calls.len());

    let mut ready = Vec::new();
    let mut checksum = Vec::new();
    for (name, value) in project::WORKERS.registry {
        checksum.extend_from_slice(&value.to_be_bytes());
        checksum.push(u8::try_from(name.len()).unwrap());
        checksum.extend_from_slice(name.as_bytes());
    }
    kissly::answer::ready(
        &mut ready,
        &Ready {
            registry_checksum: kissly::crc::checksum(&checksum),
            process: 1,
            handlers_fingerprint: 0x0123_4567_89ab_cdef_0123_4567_89ab_cdef,
            build_digest: 0x0f0e_0d0c_0b0a_0908_0706_0504_0302_0100,
            role: ProcessRole::Requests,
        },
    );
    assert!(frames[0] == ready);

    let mut process = Process::new(&project::TABLE).unwrap();
    for (call, answered) in calls.iter().zip(&frames[1..]) {
        assert!(process.answer(call) == answered.as_slice());
    }
    assert!(frames[1] == frames[3] && frames[1] != frames[2]);
    // Why the one CALL failed is the developer's to read.
    let said = String::from_utf8_lossy(&output.stderr);
    assert!(said.contains("[replay]"), "{said}");

    let quiet = run(
        "replay",
        &[
            ("FRAMEWORK_REPLAY_FD", "3"),
            ("FRAMEWORK_REPLAY_QUIET", "1"),
        ],
        &framed(&calls),
    );
    assert!(quiet.stdout == output.stdout && quiet.stderr.is_empty());
}

/// Commands to `worker-run` and what it says to them, each answer's rows
/// the vectors'. All are written at once: a run reads its own in turn.
#[test]
fn worker_run_says_each_runs_queries_and_its_end() {
    let rows = vector_frame("QUERY_RESULT: a worker's query answered");
    let rows: String = rows[12..]
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect();
    let run_of = |worker: &str, amount: i64| {
        format!(
            "{{\"run\":{{\"worker\":\"{worker}\",\"id\":\"{:032x}\",\
             \"data\":\"{{\\\"amount\\\":{amount}}}\",\"now\":1,\"timeout\":60000}}}}\n",
            project::ORDER_ID
        )
    };
    let answered = format!("{{\"answer\":{{\"ok\":true,\"rows\":\"{rows}\"}}}}\n");
    let input = [
        // For no run: passed over.
        answered.clone(),
        run_of("charge_payment", 4999),
        "{\"quiet\":{\"question\":1,\"activity\":1}}\n".to_owned(),
        answered.clone(),
        run_of("charge_payment", 1),
        answered.clone(),
        // Failed runs: the next is as the first.
        run_of("charge_payment", -1),
        answered.clone(),
        run_of("charge_payment", 1),
        "{\"answer\":{\"ok\":false,\"text\":\"no such column: qty\"}}\n".to_owned(),
        run_of("elsewhere", 1),
        run_of("charge_payment", 65),
        answered.repeat(64),
    ]
    .concat();
    let environment = [("FRAMEWORK_WORKER_RUN_FD", "3")];
    let output = run("worker-run", &environment, input.as_bytes());
    assert!(output.status.code() == Some(0), "{output:?}");
    let said = String::from_utf8(output.stdout).unwrap();
    let mut lines = said.lines();
    assert!(lines.next() == Some("{\"ready\":true}"));
    let (queries, lines): (Vec<&str>, Vec<&str>) =
        lines.partition(|line| line.starts_with("{\"query\":"));
    // One of each run but the last but one, which is no worker, and 64.
    assert!(queries.len() == 4 + 64);
    assert!(queries.iter().all(|query| *query == queries[0]));
    assert!(
        queries[0].starts_with("{\"query\":{\"mode\":\"query\",\"sql\":\"SELECT id, inventory")
            && queries[0].contains("\"count\":2,\"params\":\""),
        "{}",
        queries[0]
    );
    let ends: Vec<&str> = lines.iter().copied().step_by(2).collect();
    let settled = lines.iter().skip(1).step_by(2);
    assert!(settled.copied().all(|line| line == "{\"settled\":true}") && lines.len() == 12);
    assert!(
        ends[0]
            == "{\"end\":{\"kind\":\"named\",\"action\":\"charged\",\"data\":\
                \"{\\\"charge\\\":\\\"ch_1\\\",\\\"amount\\\":4999}\"}}"
    );
    assert!(
        ends[1]
            == "{\"end\":{\"kind\":\"named\",\"action\":\"charged\",\"data\":\
                \"{\\\"charge\\\":\\\"ch_1\\\",\\\"amount\\\":1}\"}}"
    );
    let threw = [
        "card declined (at ",
        "no such column: qty",
        "the worker \\\"elsewhere\\\"",
        "at most 64 queries a run",
    ];
    for (end, words) in ends[2..].iter().zip(threw) {
        assert!(
            end.starts_with("{\"end\":{\"kind\":\"threw\"") && end.contains(words),
            "{end}"
        );
    }
}

/// A run whose `// timeout` passes, then one the stand-in stops: each has
/// its waiting query refused, and how it returned is no end of the
/// worker's. The process goes on to the next.
#[test]
fn worker_run_stops_a_run_at_its_time_or_when_told() {
    let run_of = |timeout: u32| {
        format!(
            "{{\"run\":{{\"worker\":\"charge_payment\",\"id\":\"{:032x}\",\
             \"data\":\"{{\\\"amount\\\":1}}\",\"now\":1,\"timeout\":{timeout}}}}}\n",
            project::ORDER_ID
        )
    };
    let mut child = Command::new("sh")
        .args(["-c", "exec \"$0\" worker-run 3>&1 1>&2"])
        .arg(program())
        .env("FRAMEWORK_WORKER_RUN_FD", "3")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    let mut input = child.stdin.take().unwrap();
    let mut output = std::io::BufReader::new(child.stdout.take().unwrap());
    let mut said = || {
        let mut line = String::new();
        assert!(std::io::BufRead::read_line(&mut output, &mut line).unwrap() > 0);
        line
    };
    assert!(said() == "{\"ready\":true}\n");
    for told in [false, true, true] {
        let timeout = if told { 60_000 } else { 20 };
        input.write_all(run_of(timeout).as_bytes()).unwrap();
        assert!(said().starts_with("{\"query\":"));
        if told {
            input.write_all(b"{\"abort\":true}\n").unwrap();
        } else {
            assert!(said() == "{\"aborted\":true}\n");
        }
        assert!(said().starts_with("{\"end\":{\"kind\":\"threw\",\"text\":\"the run has ended"));
        assert!(said() == "{\"settled\":true}\n");
    }
    drop(input);
    assert!(child.wait().unwrap().code() == Some(0));
}

#[test]
fn worker_run_refuses_what_is_no_command() {
    let environment = [("FRAMEWORK_WORKER_RUN_FD", "3")];
    for input in ["nothing\n", "{\"run\":{\"worker\":\"charge_payment\"}}\n"] {
        let output = run("worker-run", &environment, input.as_bytes());
        assert!(output.status.code() == Some(1), "{output:?}");
        assert!(String::from_utf8_lossy(&output.stderr).starts_with("worker-run: "));
    }
    let output = run("worker-run", &[], b"");
    assert!(output.status.code() == Some(2));
    assert!(String::from_utf8_lossy(&output.stderr).contains("FRAMEWORK_WORKER_RUN_FD"));
}

#[test]
fn replay_started_without_its_descriptor_is_refused() {
    for named in [None, Some("2"), Some("three")] {
        let environment: Vec<(&str, &str)> = named
            .iter()
            .map(|named| ("FRAMEWORK_REPLAY_FD", *named))
            .collect();
        let output = run("replay", &environment, b"");
        assert!(output.status.code() == Some(2) && output.stdout.is_empty());
        assert!(String::from_utf8_lossy(&output.stderr).contains("FRAMEWORK_REPLAY_FD"));
    }
}

#[test]
fn serve_with_no_server_says_the_cores_words() {
    let output = run("serve", &[], b"");
    assert!(output.status.code() == Some(1), "{output:?}");
    let said = String::from_utf8_lossy(&output.stderr);
    // The core's refusal names what it looked for.
    assert!(
        said.starts_with("serve: ") && said.contains("SHM"),
        "{said}"
    );
}

/// Why it cannot start is left in the server's file, when there is one,
/// and not printed; the file is never made.
#[test]
fn serve_leaves_why_it_cannot_start_with_the_server() {
    let name = format!("framework-start-failure-{}", std::process::id());
    let path = std::env::temp_dir().join(name);
    _ = std::fs::remove_file(&path);
    let environment = [("FRAMEWORK_START_FAILURE", path.to_str().unwrap())];

    let missing = run("serve", &environment, b"");
    assert!(missing.status.code() == Some(1), "{missing:?}");
    assert!(missing.stderr.starts_with(b"serve: ") && !path.exists());

    std::fs::write(&path, "").unwrap();
    let left = run("serve", &environment, b"");
    let said = std::fs::read(&path).unwrap();
    std::fs::remove_file(&path).unwrap();
    assert!(left.status.code() == Some(1), "{left:?}");
    assert!(left.stderr.is_empty(), "{left:?}");
    assert!(said == missing.stderr, "{}", String::from_utf8_lossy(&said));
}

#[test]
fn any_other_start_says_what_it_takes() {
    for arguments in ["", "serve now", "worker"] {
        let output = run(arguments, &[], b"");
        assert!(output.status.code() == Some(2));
        assert!(String::from_utf8_lossy(&output.stderr).starts_with("usage:"));
    }
}
