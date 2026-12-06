#!/bin/sh
# Portable Rust release gates for the menu-bar core.
set -eu
cd "$(dirname "$0")/.."
cargo fmt --all --check
cargo clippy --locked --no-default-features --features menubar --lib -- -D warnings
cargo test --locked --release --no-default-features --features menubar --lib
