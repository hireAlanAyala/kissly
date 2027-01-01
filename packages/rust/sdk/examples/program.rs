//! The program of the loop's test project (`tests/project/`), as the
//! `main` the build writes for a project is: `tests/program.rs` starts
//! it, and it is the one binary of the crate that links the core.

#[path = "../tests/project/mod.rs"]
mod project;

use kissly::__sdk_glue::Program;

fn main() -> std::process::ExitCode {
    kissly::__sdk_glue::main(&Program {
        table: &project::TABLE,
        workers: &project::WORKERS,
        handlers_fingerprint: 0x0123_4567_89ab_cdef_0123_4567_89ab_cdef,
        build_digest: 0x0f0e_0d0c_0b0a_0908_0706_0504_0302_0100,
    })
}
