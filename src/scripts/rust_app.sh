#!/usr/bin/env bash
# The program of an app's Rust actions, built from the package the scan
# wrote (`src/annotation_rust_glue.zig`): `zig build rust-adapter-app` runs
# this with the folder of the core's library and the folder the scan wrote
# in. The program is left as bin/actions in that folder.
#
# The SDK is the repository's, put beside the package as `sdk`. The
# toolchain is the pinned one (packages/rust/rust-toolchain.toml), found as
# test_rust.sh finds it, and nothing is fetched.
set -eu
cd "$(git rev-parse --show-toplevel)"
root=$(pwd)

if [ $# -ne 2 ] || [ ! -f "$1/libsidecar_core.a" ] || [ ! -f "$2/rust/Cargo.toml" ]; then
    echo "rust_app.sh: give the folder of libsidecar_core.a and the folder the scan wrote in,"
    echo "as zig build rust-adapter-app does"
    exit 1
fi
SIDECAR_CORE_LIB=$(cd "$1" && pwd)
export SIDECAR_CORE_LIB
scan=$(cd "$2" && pwd)

channel=$(sed -n 's/^channel = "\(.*\)"$/\1/p' packages/rust/rust-toolchain.toml)
if ! command -v cargo >/dev/null 2>&1; then
    echo "rust_app.sh: cargo is not on the PATH. Install rustup, then:"
    echo "    (cd packages/rust && rustup toolchain install)"
    exit 1
fi

unset RUSTFLAGS RUSTDOCFLAGS CARGO_BUILD_RUSTFLAGS CARGO_TARGET_DIR CARGO_BUILD_TARGET
export CARGO_ENCODED_RUSTFLAGS=
export RUSTC_WRAPPER=
export RUSTC_WORKSPACE_WRAPPER=
export CARGO_TERM_COLOR=never
# The pin is read from the folder cargo runs in: the package is elsewhere.
if command -v rustup >/dev/null 2>&1; then
    export RUSTUP_TOOLCHAIN="$channel"
fi
version=$(rustc --version)
case "$version" in
    "rustc $channel "*) ;;
    *)
        echo "rust_app.sh: $version, not the pinned $channel (packages/rust/rust-toolchain.toml)"
        exit 1
        ;;
esac

ln -sfn "$root/packages/rust/sdk" "$scan/rust/sdk"
cd "$scan/rust"
cargo build --offline --quiet
mkdir -p "$scan/bin"
cp target/debug/actions "$scan/bin/actions"
