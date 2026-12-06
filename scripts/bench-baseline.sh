#!/bin/bash
# Build the native package and write the account-free measurements as JSON.
set -euo pipefail
[[ "$(uname -s)" == Darwin ]] || { echo 'Use macOS for the native benchmark.' >&2; exit 2; }
cd "$(dirname "$0")/.."
scripts/build-macos.sh >&2
exec /usr/bin/caffeinate -di python3 scripts/check-macos-window.py benchmark
