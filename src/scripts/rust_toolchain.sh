#!/usr/bin/env bash
# The Rust toolchain a job of CI needs: rustup when the runner has none,
# then the pinned toolchain (packages/rust/rust-toolchain.toml), made the
# default so that a project outside this repository is compiled with it
# too. Run from the repository's root, by CI: it refuses anywhere else.
set -euo pipefail

# It changes the default toolchain of whoever runs it: CI's machine alone.
if [ -z "${CI:-}" ] || [ -z "${RUNNER_TEMP:-}" ]; then
    echo "rust_toolchain.sh: for CI only: it makes the pinned Rust the default of the user" >&2
    exit 1
fi

if ! command -v rustup >/dev/null 2>&1; then
    bash src/scripts/retry.sh curl --proto '=https' --tlsv1.2 -sSf \
        -o "$RUNNER_TEMP/rustup.sh" https://sh.rustup.rs
    bash src/scripts/retry.sh sh "$RUNNER_TEMP/rustup.sh" -y --profile minimal \
        --default-toolchain none
    echo "$HOME/.cargo/bin" >> "$GITHUB_PATH"
fi
export PATH="$HOME/.cargo/bin:$PATH"
channel=$(sed -n 's/^channel = "\(.*\)"$/\1/p' packages/rust/rust-toolchain.toml)
test -n "$channel"
bash src/scripts/retry.sh rustup toolchain install "$channel" --profile minimal \
    --component clippy,rustfmt
rustup default "$channel"
