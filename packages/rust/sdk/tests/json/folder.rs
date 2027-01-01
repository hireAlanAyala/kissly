//! Where a test reads the vectors from: the folder `KIT_VECTORS` names,
//! and else `packages/vectors/` of this repository. The adapter kit runs
//! the tests on the true vectors and on folders in which a case of one
//! file is changed, where they must fail (`packages/kit/rules.json`, the
//! rule `bytes`), so a file is read when the test runs and never compiled
//! in. The crate's unit tests use this file too (`lib.rs`).

use std::fs;
use std::path::{Path, PathBuf};

fn folder() -> PathBuf {
    let named = std::env::var_os("KIT_VECTORS").filter(|folder| !folder.is_empty());
    let Some(named) = named else {
        return Path::new(env!("CARGO_MANIFEST_DIR")).join("../../vectors");
    };
    let named = PathBuf::from(named);
    // cargo runs a test in the crate's folder: a relative path would be
    // another folder than the one meant.
    assert!(named.is_absolute(), "KIT_VECTORS is not a whole path");
    named
}

/// The bytes of the vector file `name`.
pub fn vector_bytes(name: &str) -> Vec<u8> {
    let path = folder().join(name);
    fs::read(&path).unwrap_or_else(|error| panic!("{}: {error}", path.display()))
}
