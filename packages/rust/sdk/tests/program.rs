//! The program (`kissly::__sdk_glue::main`), started as a server and as
//! `kissly replay` start it: the example `program`, which is the loop's
//! test project with a `main`, linked with the core.
//!
//! - `replay`: its READY, then each CALL of a pipe answered with the
//!   bytes `Process::answer` gives in this process, on the descriptor
//!   `FRAMEWORK_REPLAY_FD` names;
//! - `serve` with no server: the core's own words for why, and 1;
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

#[test]
fn any_other_start_says_what_it_takes() {
    for arguments in ["", "serve now", "worker"] {
        let output = run(arguments, &[], b"");
        assert!(output.status.code() == Some(2));
        assert!(String::from_utf8_lossy(&output.stderr).starts_with("usage:"));
    }
}
