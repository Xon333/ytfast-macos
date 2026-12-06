#!/bin/bash
# Run the account-free native release gates from an authorized macOS GUI session.
set -euo pipefail
[[ "$(uname -s)" == Darwin ]] || { echo 'Use macOS for the native checks.' >&2; exit 2; }
cd "$(dirname "$0")/.."
scripts/check-menubar.sh
cargo test --locked --release --no-default-features --features menubar --lib \
  auth::tests::macos_keychain_lookup_contract -- --ignored --exact
scripts/build-macos.sh
exec /usr/bin/caffeinate -di scripts/smoke-macos.sh --windowserver
