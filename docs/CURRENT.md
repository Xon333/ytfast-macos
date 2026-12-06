# Current state

The M1 Pro checks below use the native 0.5.1 player. Earlier package and playback measurements retain their original scope.

[Implementation and merge record](https://github.com/Xon333/ytfast-macos/pull/7) · [Architecture](MACOS.md) · [Measured audio correction](https://github.com/Xon333/ytfast-macos/pull/6)

## M1 Pro native verification

On 6 December 2026, formatting, Clippy, 74 menu-bar tests, the synthetic Keychain lookup, packaging and native smoke all passed. WindowServer reported the cold and warm popover opens. The smoke check used Accessibility to press the status item and verify popover dismissal and reopening. The Dell display was online. SimpleDisplay was running with no virtual display online.

The signed-out baseline recorded 327.36 ms for cold CLI Show, 40.48 ms for warm CLI Show and 27.88 ms for warm status-item AX open. The idle app measured 21.91 MiB physical footprint and 89.05 MiB RSS. The lookup used a temporary Keychain with a synthetic Helium item. Real browser access and signed-in playback remain separate checks. [Commands, sample ranges and package identity](BENCHMARKS.md)

## Playback recovery

On Linux with mpv 0.42.0 and null audio output, the worker played a generated 90-second PCM file past 65 seconds. After its private player process exited, the replacement resumed within two seconds of the saved position. When the child exited while paused, the worker waited for Play and resumed within the same tolerance. Worker tests also cover fresh-stream retry, reconnection, stale replies and streams without a usable offset.

On M1 Pro, the isolated AppKit recovery candidate played synthetic audio through mpv 0.42.0. Playing and paused child exits preserved the selected recording and offset. A fresh stream resumed playback, a second rapid exit waited for Play, and later Next and Pause commands took precedence over recovery. The candidate mpv process had an active 48 kHz route to the unmuted built-in speakers before and after the interruption. The decoded tone measured about −23 dBFS RMS. Acoustic continuity, a live YouTube interruption, physical device changes and system sleep/wake still need separate checks.

The menu-core tests also cover terminal failure with the queue parked, late autoplay replies, recovery phase changes and bounded tool diagnosis.

## Native theme checks

On M1 Pro running macOS 27.2.1, the native status-item popover showed a synthetic song and four playlists. The usable area measured 360 × 196 points when compact and 360 × 418 with the playlists open. WindowServer captures include the arrow and use the same fixture backdrop for the base and all five presets. [Compact comparison](evidence/themes-compact.png) · [Expanded comparison](evidence/themes-expanded.png)

The native fixture switched presets through the More submenu while preserving the selected row. System Glass and High Contrast followed light and dark appearance changes while the popover was open. A second fixture process restored the Paper Light choice saved by the first. [System Glass in light and dark](evidence/system-glass-compact.png)

## Native player checks

On M1 Pro, the compact fixture measured 360 × 196 points and the four-row expanded fixture measured 360 × 418. The selected song, playback state and collection fit in both layouts. The setup view showed a selectable repair command. The comparison uses the same synthetic catalogue and foreground window on both sides. The baseline views were captured separately from their old status-item timing check. [Compact and expanded before and after](evidence/compact-expanded-comparison.png)

The AppKit fixture passed its 53 existing checks, 10 compact checks, 11 playback and keyboard check groups, and 20 popover dismissal cycles. Space activated the focused control, including Shuffle and Connect. Restoring the previous handler reproduced an unwanted playback toggle on Shuffle. The fixture checked the MediaPlayer publisher inside the app. During real speaker playback, an external accessibility check found the selected synthetic title in the Now Playing tile of the macOS Control Center window. [Playback behavior](MACOS.md#playback-path)

## M1 Pro playback performance

The matched runs use worktree packages on an M1 Pro with macOS 27.2.1 and AC power. Both packages play the same generated stereo Opus file through mpv 0.42.0 and the built-in speakers. The probe checks the physical route, playback position and compact popover visibility. The installed app and user account are outside the fixture. [Method, charts and raw data](evidence/perf/README.md)

Baseline stack samples showed the idle main loop waiting. During playback they sampled Swift JSON decoding and mpv IPC reads. With the popover open they also captured full control renders and AppKit view invalidation. The candidate reduces ordinary position publications from four per second to one with the popover closed. Opening refreshes the position immediately. While open, ordinary position ticks update the slider and clock without rewriting the other controls. [Native bridge and playback architecture](MACOS.md)

| Local Opus phase | App CPU, % of one core | App interrupt wakeups/s | App physical footprint, MiB |
| --- | ---: | ---: | ---: |
| Idle | 0.013 → 0.015 | 0.43 → 0.32 | 21.76 → 21.45 |
| Playing, closed | 0.17 → 0.21 | 0.75 → 0.75 | 21.92 → 21.56 |
| Child exit, closed | 0.18 → 0.24 | 1.51 → 1.39 | 21.86 → 21.49 |
| Playing, open | 2.84 → 0.57 | 4.76 → 1.17 | 33.15 → 32.91 |

These are baseline-to-candidate values from one complete matched pair. Open-playback WindowServer CPU moved from 4.76% to 2.31% of one core and whole-Mac GPU active residency from 1.49% to 0.80%. App Energy Impact during that phase rose from 2.45 to 6.44 score/s. mpv physical footprint rose from 154 to 203 MiB. Whole-Mac power varied with background load. The comparison supports a reduction in open-player CPU and interrupt wakeups. It leaves sustained memory and power savings unproven. [Process, memory and graphics charts](evidence/perf/README.md)

The replacement mpv restored the speaker route in 0.43 s on baseline and 0.33 s on candidate. Both resumed within 0.05 s of the sampled position. The local Rust gates passed 61 regular tests and all four separately run fixtures. The native package, Swift typecheck and AppKit smoke checks passed on M1 Pro. The Rust audio transport fixtures used null audio output.

### YouTube network playback

The M4 signed-in attempt stopped before playback. The isolated app did not establish its browser-derived session within the 14-second run or the 20-second diagnostic. The M1 Pro fallback streamed the same public YouTube recording in both builds while signed out. CoreAudio and the built-in speakers carried the 48 kHz stereo output. [Separate network measurements](evidence/perf/README.md#youtube-network-playback)

In the 12-second closed-player windows, app CPU moved from 0.16% to 0.24% of one core. App interrupt wakeups moved from 1.03 to 0.88 per second. App physical footprint moved from 21.90 to 23.02 MiB and mpv footprint from 133.89 to 117.49 MiB. This short pair leaves sustained resource savings during network playback unproven.

## Native runtime correction

The 9 October user-supplied native inspection identified two unused built-in Lua scripts still loaded by the installed 0.5.0 package. The invocation now uses mpv's exact `--load-positioning=no` and `--load-context-menu=no` switches, and the existing production-transport test checks both through IPC. No memory or CPU saving is assigned to this cleanup without measurement. Flat EQ was already bypassed (`af=[]` in the inspection); output selection, audio format, normalization, source-quality selection, cache limits and dependencies are unchanged.

The existing memory probe now has an explicit [real-output comparison](MACOS.md#bounded-real-output-comparison). It compares the installed AVFoundation/CoreAudio backends and a CoreAudio interleaved-float arm with identical media and buffering, without copying or rebuilding an audio backend. The float arm follows [upstream macOS 27 initialization evidence](https://github.com/mpv-player/mpv/issues/18384#issuecomment-5597870245); it is not a validated default. Upstream closed the [original AVFoundation pause-loop patch](https://github.com/mpv-player/mpv/pull/18390) and merged its [replacement](https://github.com/mpv-player/mpv/pull/18788). The installed Mac binary still needs a provenance check. Neither upstream report diagnoses this user's earlier incident. No dependency upgrade or unreviewed patch is adopted.

Formatting, menu-core Clippy, **48 active core tests** and **seven portable probe checks** passed locally. [Runtime-branch CI](https://github.com/Xon333/ytfast-macos/actions?query=branch%3Afix%2Fnative-audio-runtime-20261009) records native launch/IPC, packaging and regression checks. The transport fixture still uses null output; real-output measurements remain native work. The valid 0.5.0 UI evidence below is retained with its original scope.

## 9 October real-Mac evidence

User-reported measurements on an Apple M4 / macOS 27.0 (26A428), installed revision `d64a6093d0646fc043dc3738238fd1916486f4c5` with the executable hash recorded below:

| Measurement | YTfast | mpv 0.41.0 |
| --- | ---: | ---: |
| CPU, 60.79-second window, fraction of one core | 0.13% | 3.78% |
| Physical footprint, three snapshots | 28.22 / 28.28 / 28.34 MiB | 101.27 / 204.59 / 141.49 MiB |
| Reported process-lifetime footprint peak | 30.8 MiB | 432.14 MiB |

Playback used AVFoundation, 48 kHz stereo Opus, float output and approximately 5 MiB of demux cache. Two short stack samples predominantly showed normal waits; the earlier full-core incident did not recur. Footprint fell as playback continued, so the record establishes variable allocation, not an unbounded leak or its cause. These are separate process footprints, not RSS or a deduplicated application total. The October checks did not cover real-output A/B, pause/resume, device changes or acoustic acceptance. No claim of sustained sub-100 MB or 50 MB playback is established.

## Applied result

The 360-point player opens at **196 points high** in the connected fixture. Search, Playlists, Liked and Albums expand on demand and collapse on dismissal. The current song/collection remains in the player; codec/bitrate metadata is in More. The Play/Pause fill is a true circle. Visible Shuffle On/Off governs current and future queues, preserves the current song, and changes collection Play into Shuffle. Explicit song selections stay exact; existing queue shuffle/unshuffle is reused.

OLED Dark retains the original black root and Oxocarbon accents. The current player also offers the native glass, graphite, paper and high-contrast appearances. All five use the existing AppKit controls and bundled notices.

Only the expanded page crosses the Rust/Swift bridge. Closing releases its native page/row copies; the bounded Rust cache remains. Only opening a library requests its page. App-local text assistance is disabled where supported, without changing host settings. Queue fetching begins before old-player cleanup, redundant Stop is avoided, and cold successor resolution waits for current load acceptance. Source-quality selection, account isolation and audio-buffer bounds are retained.

## Preserved 0.5.0 package and verification

[CI run 37814352878](https://github.com/Xon333/ytfast-macos/actions/runs/37814352878) passed on macOS 15 Apple Silicon and Ubuntu for source **`0ec7844adc7cc8a5b610804f6912c410d4b152ea`**. The Mac job was retried after a runner-less cancellation. The final README/CURRENT update changes no production code or tests; this valid build evidence is reused.

[Historical CI package and native captures](https://github.com/Xon333/ytfast-macos/actions/runs/37814352878/artifacts/11568240145) document the generated `dist/ytfast-macos-arm64.zip` artifact; current installation uses the [source build instructions](../README.md#build-from-source). Version **0.5.0**, packaged revision **`d64a6093d0646fc043dc3738238fd1916486f4c5`**: its tree equals the tested source tree. This PR build revision differs from the later documentation/merge commit.

| Identity | SHA-256 |
| --- | --- |
| Actions archive | `8b196360333270d645aed8cfb0da428fe6faa252f5696a395e51f5a25671d1fd` |
| Installable ZIP | `3272ec5eff62a1104d81391216857ab43352f12e75e7e6386c3c830eead3d899` |
| Executable | `7145db634f81f55de320fd7d0f7c2d147307fb92432d244ad1783b2060a8b7bb` |

Downloaded archive integrity, hashes, executable permission, version, both revision fields and licenses were checked. AppKit typecheck, formatting/Clippy, core and retained-desktop tests, production mpv transport, offline format selection, renderer-free dependency checks, packaging/signature and isolated launch/Show/Quit/no idle audio children passed. The native result contains **53 regression checks plus 10 compact-flow checks**. All **15 actual AppKit fixture captures** were inspected, including dark appearance under a light host. No clipping or control overlap was observed in those captures.

## Current synthetic measurements

| Native fixture | Result |
| --- | --- |
| Collapsed / four-row expanded height | 196 / 418 pt |
| Warm-open handler, 30 cycles | 0.259 ms mean; zero table reloads |
| 1,000-row apply/layout | 25.787 ms; five instantiated rows |
| Signed-out idle process | 12.74 MiB physical footprint / 58.09 MiB RSS |
| Expanded test-process snapshot | 71.66 MiB footprint / 116.64 MiB RSS |
| Collapsed test-process snapshot | 72.03 MiB footprint / 117.02 MiB RSS |

These are account-free CI observations, not live click-to-audio or a matched previous-build memory comparison. The expanded/collapsed snapshots are from the UI test process, not the separate idle app. **Native reference release passed, but an immediate process-memory decrease on collapse was not observed.** No sustained sub-100 MB or 50 MB listening-session claim is established.

## Reused measured audio result

[Probe 37806011920](https://github.com/Xon333/ytfast-macos/actions/runs/37806011920) used the same macOS 15 runner, generated 48 kHz stereo 256 kbps Opus, unchanged cache bounds and a queued successor, with null audio output. Nine short and two three-minute trials passed. The exact built-in mpv `libmpv` profile was tried before adapting through existing script-disable options; this implementation remains unchanged.

| Helper-only fixture | Baseline | Applied policy |
| --- | ---: | ---: |
| Short playback footprint, median of 3 | 21.9M | 17.3M |
| Three-minute footprint, one trial each | 25.7M | 20.0M |
| Three-minute RSS | 135.09 MiB | 142.23 MiB |
| Short load to playback-restart, median of 3 | 22.00 ms | 3.99 ms |

`M` preserves vmmap output. RSS did not consistently improve. These are not acoustic onset, real YouTube latency or total application memory. [Raw probe data](https://github.com/Xon333/ytfast-macos/actions/runs/37806011920/artifacts/11562374079). The preceding callback-pool/metadata experiment did not improve memory and remains discarded; the new shell page release exists specifically to satisfy collapsed-state ownership, not to resurrect that experiment.

## Real-Mac limits and predecessor

The earlier native report measured app footprint 34.0M idle / 43.0M during playback-state observation, plus 116.7M for its mpv child. These are previous-build, separate-process readings. The later screenshots show 107.5–133 MB without memory-column headings; their metric is not inferred.

Acoustic onset and dropouts, real IME composition and long-running memory behavior still need direct checks. Removal of the OS AutoFill helper is not established. No real account was accessed or modified for CI. Raw account reports/captures stay outside Git/CI. Distribution remains ad-hoc signed and not notarized.

[PR #5](https://github.com/Xon333/ytfast-macos/pull/5) retains the earlier native report and dismissal evidence. [Predecessor CI](https://github.com/Xon333/ytfast-macos/actions/runs/37808615571) and [0.4.0 package](https://github.com/Xon333/ytfast-macos/actions/runs/37808615571/artifacts/11564426394) preserve source `71c982f`, package revision `0a56c40`, and its measured mpv correction.
