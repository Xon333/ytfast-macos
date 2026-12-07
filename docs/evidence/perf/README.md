# Native playback measurements

The **MacBook Pro (14-inch, 2021)** (Apple M1 Pro, `MacBookPro18,3`) ran macOS 27.2.1 (26B131) on AC with a logged-in desktop. Both ad-hoc-signed packages used Rust 1.100.1 and `scripts/build-macos.sh`. The baseline is PR #16 commit `d3395b92`. Each trial JSON records source revision and hashes for the binary, collector, observer, mpv and media.

## Local playback

The app played a generated 240-second, 48 kHz stereo Opus file (256 kbps target) through mpv 0.42.0 and unmuted built-in speakers. A temporary signed-out home and sandbox excluded the user’s browser directories and network. Two separate Rust fixtures used null audio output.

[CPU, wakeups and Energy Impact](process-cost.svg) · [RSS and footprint](process-memory.svg) · [Compositor, GPU and power](graphics-power.svg) · [Raw CSV](samples.csv)

One matched pair passed all four phases. The charts exclude incomplete runs and an unmatched second candidate trial.

1. **Idle.** Start a fresh app with a restored selection, closed popover and no mpv child.
2. **Playback.** Play the tone with the popover closed.
3. **Recovery.** With the popover closed, stop the verified private mpv child 1.5 s after sampling starts. Verify a replacement, a resumed position within two seconds and a live speaker route.
4. **Popover.** Keep the compact player open while the replacement plays.

The probe waits five seconds after launch, Play and Show. Each phase has six consecutive three-second `powermetrics` intervals. It checks visibility and position before and after each window, and checks the output route through CoreAudio. A failed phase discards the trial. Stack samples run separately.

- App CPU (% of one core) and wakeups/s use phase-wide process counter deltas. The local JSON retains Mach ticks. The charts use 125 ns per three ticks. Collector hashes identify the original capture in `290f193`. The observer now converts ticks at collection time.
- Per-interval rates and power use `powermetrics`, which can omit quiet tasks. Apple Energy Impact is a score per second. WindowServer serves the desktop. CPU/GPU residency and CPU/GPU/ANE rails cover the Mac. The rail readings exclude the display and other loads.
- RSS uses `ps` and footprint uses `footprint`. Two snapshots bracket each power window. Recovery starts with the old mpv and ends with its replacement. The first interval may group the exiting child with other dead tasks. The mpv columns use work attributed to identified children.
- Bars show the median of trial medians. Each dot is one trial median. Blank values indicate an unavailable process or counter.

These windows cover compact-player operation and a synthetic child exit. Expanded-library use, acoustic continuity, battery drain and per-process GPU time still need direct measurements. [Results and limits](../../CURRENT.md#matched-playback-measurements)

## YouTube network playback

The **MacBook Air (13-inch, M4, 2025)** (Apple M4, `Mac16,12`) signed-in trial stopped before playback. No session export appeared within 14 seconds or during a 20-second diagnostic. The diagnostic found no Keychain lookup process. Non-interactive sudo required a password. The staging files, runtime, processes and lock were removed.

The 14-inch MacBook Pro (2021) streamed the public Big Buck Bunny recording `aqz-KE-bpKQ` signed out over HTTPS. Both builds used the same mpv, CoreAudio and unmuted built-in speakers. Each arm took four three-second readings with the popover closed. The raw data records a source check as a boolean and omits the media URL.

[Network CPU and wakeups](youtube/process-cost.svg) · [Network memory](youtube/process-memory.svg) · [Network graphics and power](youtube/graphics-power.svg) · [Network raw data](youtube/samples.csv)

## Reproduce

Use the logged-in Apple Silicon desktop and built-in speakers. Keep display, AC power and volume fixed. Use the same mpv and FFmpeg builds. Start with no YTfast process or runtime directory and confirm `sudo -n /usr/bin/powermetrics` works. Use worktree packages outside `/Applications`.

```sh
git worktree add --detach ../ytfast-perf-baseline d3395b92efc23a5d06d180adee258a44c4313258
(cd ../ytfast-perf-baseline && scripts/build-macos.sh)
scripts/build-macos.sh

mpv=/absolute/path/to/mpv
out=$(mktemp -d)
caffeinate -di python3 -B scripts/measure-macos-perf.py \
    --app ../ytfast-perf-baseline/dist/YTfast.app --mpv "$mpv" --revision baseline --trial 1 --out "$out" &&
caffeinate -di python3 -B scripts/measure-macos-perf.py \
    --app dist/YTfast.app --mpv "$mpv" --revision candidate --trial 1 --out "$out" &&
python3 -B scripts/render-macos-perf.py "$out/samples.csv"
```

Use the same phase checks for each new trial number. For network playback use a separate output directory, add `--youtube-id aqz-KE-bpKQ --samples 4` to both collector calls and render with `--workload "MacBook Pro (14-inch, 2021) · YouTube"`. Convert each chart with `sips -s format png chart.svg --out chart.png`.
