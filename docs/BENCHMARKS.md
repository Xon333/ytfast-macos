# Native macOS benchmark

## T3 project scripts

Run these commands from the worktree root.

| Host | Script | Command |
| --- | --- | --- |
| M1 Pro | Native verification | `scripts/verify-m1-e2e.sh` |
| M1 Pro | Native baseline | `mkdir -p artifacts/native && scripts/bench-baseline.sh > artifacts/native/benchmark.json` |
| OMV | Portable menu-bar gates | `"$HOME/.local/bin/t3-check" -- env PATH="$HOME/.cargo/bin:$PATH" scripts/check-menubar.sh` |

On M1 Pro, use a caller with Accessibility access in the logged-in macOS session. Use an awake display and keep other YTfast instances closed. The harness reports the SimpleDisplay installation, process and online displays. It uses the current display setup. The OMV script runs the Rust gates in the `t3-check` scope. AppKit, WindowServer and Keychain checks run on the Mac.

The native verification checks a synthetic Helium item in a temporary Keychain. It also checks that the old service name fails in that fixture. The app runs with a temporary home and private IPC socket. The smoke checks cold Show, AX dismiss, warm CLI Show, AX reopen, Quit and the absence of idle audio helpers.

## Measurement method

- Start each cold CLI Show with a fresh process and empty app state. The file and OS caches can be warm.
- Start warm CLI Show from a closed popover in the same process. Time it from launching the CLI. Time AX open from sending `AXPress` to the status item.
- Stop the clock at the first matching on-screen window for the fixture PID. The WindowServer probe polls every 4 ms. This measures window visibility. It does not time the first displayed pixel.
- Start a separate process with the popover closed. Sample physical footprint and RSS after five seconds, then twice more at one-second intervals. Read both counters from `proc_pid_rusage`.
- Use the native 1,000-row fixture for layout and drawing. Time snapshot apply plus AppKit layout, then the synchronous `displayIfNeeded` call. These are CPU-side timings.
- Sum logical file sizes for the signed app bundle. Report the signed Mach-O size separately. Both sizes use bytes.

## M1 Pro baseline

Captured on 6 December 2026 at 22:21 UTC. The MacBookPro18,3 used an Apple M1 Pro, macOS 27.2.1 (26B131), AC power, Rust 1.100.1 and Apple Swift 6.4. The only online display was a Dell U2312HM at 1080 × 1920 and 60 Hz. SimpleDisplay was installed and running. Accessibility and the console display check passed.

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

Each layout trial instantiated five rows. Popover and idle measurements used a signed-out app with an empty session. The layout fixture used a synthetic library.
