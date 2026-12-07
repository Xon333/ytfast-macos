# Native macOS benchmark

Captured 6 December 2026 at 22:21 UTC on a **MacBook Pro (14-inch, 2021)** (Apple M1 Pro, `MacBookPro18,3`). It ran macOS 27.2.1 (26B131), Rust 1.100.1 and Apple Swift 6.4 on AC. The only online display was a Dell U2312HM at 1080 × 1920 and 60 Hz. SimpleDisplay was running. Accessibility and the console display check passed.

## Baseline

- Packaged commit `09887908b7b45062d59d2aa12bbd21c8debf7268`
- Executable SHA-256 `3acb65cdc5961dfe6774c89cec069bcfd89f10228ba3ba8a3488481151dcd8fb`
- Command `scripts/bench-baseline.sh > artifacts/native/benchmark.json`

| Measurement | Median or size | Range | Samples |
| --- | ---: | ---: | ---: |
| Cold CLI Show | 327.36 ms | 309.23–329.66 ms | 5 |
| Warm CLI Show | 40.48 ms | 33.60–48.23 ms | 20 |
| Warm status-item AX open | 27.88 ms | 22.57–42.80 ms | 20 |
| Idle physical footprint | 22,971,304 bytes (21.91 MiB) | 22,725,544–23,380,904 bytes | 3 |
| Idle RSS | 93,372,416 bytes (89.05 MiB) | 93,323,264–93,470,720 bytes | 3 |
| 1,000-row apply and layout | 9.24 ms | 9.11–10.19 ms | 3 |
| 1,000-row display call | 1.06 ms | 1.06–1.15 ms | 3 |
| Signed app bundle | 8,714,463 bytes | | 1 |
| Signed executable | 8,702,384 bytes | | 1 |

The app started signed out with empty state. A cold trial uses a new process and may reuse warm OS caches. Warm trials start with the popover closed. WindowServer polls every 4 ms and measures the time from CLI launch or status-item `AXPress` to a visible window. Idle uses `proc_pid_rusage` at 5, 6 and 7 seconds. Layout and synchronous `displayIfNeeded` measure CPU time on a synthetic library with five instantiated rows per trial. Sizes are logical bytes.

## Run the checks

- Mac with a logged-in session, awake display and Accessibility access. Close other YTfast instances. Run `scripts/verify-m1-e2e.sh` for packaging, a synthetic Helium Keychain lookup, and cold Show, dismissal, warm reopen, Quit and idle helper checks.
- Mac baseline. Run `mkdir -p artifacts/native && scripts/bench-baseline.sh > artifacts/native/benchmark.json` in the same display state.
- OMV portable checks. Run `"$HOME/.local/bin/t3-check" -- env PATH="$HOME/.cargo/bin:$PATH" scripts/check-menubar.sh`.

See [current results](CURRENT.md) and [matched playback measurements](evidence/perf/README.md).
