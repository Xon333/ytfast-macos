# Verified macOS state

The native 0.5.1 checks used a **MacBook Pro (14-inch, 2021)** (Apple M1 Pro, `MacBookPro18,3`). Earlier results below keep their original test scope. [Architecture](MACOS.md)

## Native verification

On 6 December 2026, formatting, Clippy, 74 menu-bar tests, packaging and native smoke passed. The smoke checked WindowServer visibility and Accessibility dismissal and reopen. A temporary Keychain verified a synthetic Helium item. The Dell display was online, and SimpleDisplay ran without a virtual display. [Signed-out baseline, timings and package hashes](BENCHMARKS.md)

The macOS 27.2.1 fixture measured 360 × 196 pt compact and 360 × 418 pt with four rows. It passed 53 existing checks, 10 compact checks, 11 playback and keyboard groups, and 20 dismissal cycles. Space activated focused controls, including Shuffle and Connect. The theme menu preserved the selected row, System Glass and High Contrast followed live appearance changes, and a second process restored Paper Light. macOS Control Center showed the synthetic title during speaker playback.

The README shows the native compact popover with sample data in dark System Glass and Paper Light. WindowServer captured both on a temporary 2× display on the 14-inch MacBook Pro (2021). Each crop is 732 × 424 px. [Dark](screenshots/player-dark@2x.png) · [Light](screenshots/player-light@2x.png)

## Playback and recovery

On Linux with mpv 0.42.0 and null output, recovery resumed a 90-second PCM file within two seconds of its saved position after an exit past 65 seconds. A paused track waited for Play. Tests also cover fresh-stream retry, reconnect, stale replies, offsets, parked queues and bounded tool diagnosis.

On the 14-inch MacBook Pro (2021), mpv 0.42.0 kept the selected recording and offset after playing and paused exits. A fresh stream resumed, a second rapid exit waited for Play, and later Next and Pause won. CoreAudio showed a 48 kHz route to unmuted built-in speakers on both sides. The decoded tone was about −23 dBFS RMS.

## Matched playback measurements

One local Opus pair used macOS 27.2.1, AC and built-in speakers. Closed-player position updates dropped from four per second to one, and open-player updates touched the slider and clock. The local Rust gates passed 61 tests and four separate fixtures. Swift typecheck, packaging and AppKit smoke passed. [Method, charts and raw data](evidence/perf/README.md)

| Local phase | App CPU (% of one core) | Interrupt wakeups/s | App footprint (MiB) |
| --- | ---: | ---: | ---: |
| Idle | 0.013 → 0.015 | 0.43 → 0.32 | 21.76 → 21.45 |
| Playing, closed | 0.17 → 0.21 | 0.75 → 0.75 | 21.92 → 21.56 |
| Child exit, closed | 0.18 → 0.24 | 1.51 → 1.39 | 21.86 → 21.49 |
| Playing, open | 2.84 → 0.57 | 4.76 → 1.17 | 33.15 → 32.91 |

Open-player WindowServer CPU fell from 4.76% to 2.31% of one core and whole-Mac GPU active residency from 1.49% to 0.80%. App Energy Impact rose from 2.45 to 6.44 score/s and mpv footprint from 154 to 203 MiB. Whole-Mac power varied with background load. Speaker-route recovery took 0.43 → 0.33 s, with both builds within 0.05 s of the saved position.

The **MacBook Air (13-inch, M4, 2025)** (Apple M4, `Mac16,12`) signed-in attempt stopped before playback after 14- and 20-second session checks. The 14-inch MacBook Pro (2021) streamed the same public recording signed out in both builds at 48 kHz stereo. Over 12 seconds with the player closed, app CPU went 0.16% → 0.24%, interrupt wakeups 1.03 → 0.88/s, app footprint 21.90 → 23.02 MiB and mpv footprint 133.89 → 117.49 MiB. [Network evidence](evidence/perf/README.md#youtube-network-playback)

## Earlier evidence

The 9 October report used installed 0.5.0 on the 13-inch MacBook Air (M4, 2025), macOS 27.0 (26A428). It played 48 kHz stereo Opus with AVFoundation, float output and about 5 MiB of demux cache. Two short stack samples mostly showed waits. Footprint varied during playback.

| Measurement | YTfast | mpv 0.41.0 |
| --- | ---: | ---: |
| CPU over 60.79 s (% of one core) | 0.13% | 3.78% |
| Footprint snapshots (MiB) | 28.22 / 28.28 / 28.34 | 101.27 / 204.59 / 141.49 |
| Lifetime footprint peak (MiB) | 30.8 | 432.14 |

The related fix disables mpv’s unused positioning and context menu scripts. The production IPC test covers both flags. Formatting, Clippy, 48 active core tests and seven portable probe checks passed. Resource impact remains unmeasured. The [real-output probe](MACOS.md#bounded-real-output-comparison) keeps the float option diagnostic. Upstream merged [mpv #18788](https://github.com/mpv-player/mpv/pull/18788) after closing [#18390](https://github.com/mpv-player/mpv/pull/18390). The installed binary’s patch provenance remains open. [Runtime CI](https://github.com/Xon333/ytfast-macos/actions?query=branch%3Afix%2Fnative-audio-runtime-20261009)

[0.5.0 CI](https://github.com/Xon333/ytfast-macos/actions/runs/37814352878) passed on macOS 15 Apple Silicon and Ubuntu at source `0ec7844adc7cc8a5b610804f6912c410d4b152ea`. The packaged revision `d64a6093d0646fc043dc3738238fd1916486f4c5` used the same tree. Package identity, licenses and 15 AppKit captures passed inspection. The run lists the package as artifact `11568240145`.

| 0.5.0 package identity | SHA-256 |
| --- | --- |
| Actions archive | `8b196360333270d645aed8cfb0da428fe6faa252f5696a395e51f5a25671d1fd` |
| Installable ZIP | `3272ec5eff62a1104d81391216857ab43352f12e75e7e6386c3c830eead3d899` |
| Executable | `7145db634f81f55de320fd7d0f7c2d147307fb92432d244ad1783b2060a8b7bb` |

| 0.5.0 synthetic CI fixture | Result |
| --- | --- |
| Compact / four-row height | 196 / 418 pt |
| Warm-open handler (30 cycles) | 0.259 ms mean, zero table reloads |
| 1,000-row apply and layout | 25.787 ms, five instantiated rows |
| Separate signed-out idle app (footprint / RSS) | 12.74 / 58.09 MiB |
| Expanded test process (footprint / RSS) | 71.66 / 116.64 MiB |
| Collapsed test process (footprint / RSS) | 72.03 / 117.02 MiB |

Closing released native references. The immediate memory sample did not fall. The [null-output probe](https://github.com/Xon333/ytfast-macos/actions/runs/37806011920) used generated 48 kHz stereo 256 kbps Opus, the same buffers and one queued successor on macOS 15. Nine short and two three-minute trials passed. The run lists the raw results as artifact `11562374079`.

| mpv-only null-output fixture | Baseline → applied policy |
| --- | ---: |
| Short footprint (median of 3) | 21.9M → 17.3M |
| Three-minute footprint (one per arm) | 25.7M → 20.0M |
| Three-minute RSS | 135.09 → 142.23 MiB |
| Short load to playback-restart (median of 3) | 22.00 → 3.99 ms |

`M` preserves vmmap’s units. An [earlier native report](https://github.com/Xon333/ytfast-macos/pull/5) recorded app footprint of 34.0M idle and 43.0M during playback-state observation, plus 116.7M for mpv. Later screenshots showed 107.5–133 MB with no metric label. [Predecessor CI](https://github.com/Xon333/ytfast-macos/actions/runs/37808615571) preserves source `71c982f` and package `0a56c40` (0.4.0 artifact `11564426394`).

## Open checks

Real browser access and signed-in playback remain separate from fixture results. Live interruption, acoustic onset and dropouts, device changes, sleep/wake, IME composition, removal of the OS AutoFill helper and long-session resource use still need direct evidence. RSS and footprint are separate metrics, and app and mpv readings describe separate processes. The available results leave sustained sub-100 MB playback and the 50 MB target unproven.
