# M1 Pro native playback measurements

This comparison uses an Apple M1 Pro MacBookPro18,3 with macOS 27.2.1
(26B131), AC power and a logged-in desktop. Both ad-hoc-signed packages were
built with `scripts/build-macos.sh` and Rust 1.100.1. The baseline uses PR #16
commit `d3395b92`. Each trial JSON records the package source revision and
executable hash, the collector and observer hashes, and the media and mpv hashes.

The app plays a generated 240-second, 48 kHz stereo Opus file at a target
256 kbps using mpv 0.42.0 and the unmuted built-in speakers. YTfast uses a
temporary signed-out home and a seeded local stream. The sandbox blocks
internet access and the user's browser directories. The two separate Rust
transport fixtures use **null output** and are outside this comparison.

The local charts use one complete baseline/candidate pair. Other attempts lost
their required popover state. The paired evidence excludes those attempts and
the unmatched second candidate trial.

## Charts

[Process CPU, wakeups and Energy Impact](process-cost.svg) ·
[RSS and physical footprint](process-memory.svg) ·
[Compositor, GPU and power](graphics-power.svg) · [Raw CSV](samples.csv)

## Capture

Each trial starts a fresh app and samples four phases in this order.

1. **Idle.** The app has a restored selection. YTfast is hidden and has no mpv
   child.
2. **Playback.** The app plays the tone with the popover closed.
3. **Recovery.** With the popover closed, the probe kills the verified private mpv
   child 1.5 seconds after it launches the sampler. It verifies a replacement
   child, a resumed position within two seconds, and a live speaker route.
4. **Popover.** The compact popover stays open while the replacement plays.

The probe waits five seconds after launch, Play and Show before the respective
windows. Each phase has six consecutive three-second `powermetrics` intervals.
The probe verifies popover visibility and playback before and after each window.
It verifies the output route through CoreAudio's Hardware Abstraction Layer.
Any trial that fails a phase check is discarded in full. Stack sampling runs
separately from these windows.

Process CPU is a percentage of one core. Wakeups are interrupts and package idle
wakeups per second. App CPU and wakeup charts use macOS process counter deltas
across the whole phase. The per-interval process and power data come from
`powermetrics`, which can omit quiet tasks. Apple's Energy Impact is a score per
second. WindowServer serves the whole desktop. GPU active residency,
CPU active residency and the reported CPU/GPU/ANE rails cover the whole Mac.
Rail readings exclude the display and other system loads.

The local JSON preserves the captured Mach tick counters. The published CPU
values apply the M1 Pro clock conversion of 125 nanoseconds per three ticks.
The recorded collector hashes refer to the original capture in `290f193`.
The current observer applies the conversion at collection time.

RSS comes from `ps`. Physical footprint comes from `footprint`. The two memory
snapshots per phase sit just outside the power window. Recovery records the old
child at the start and the replacement at the end. In the first recovery interval
Apple can aggregate the exiting child's work with other dead tasks. The mpv
columns report only work that the sampler attributes to an identified child.
The chart bars show the median of trial medians. Each dot is one trial median.
Blank fields mean a process or counter was unavailable.

These short, local runs cover the compact popover and a synthetic child exit.
Expanded-library use, acoustic continuity, battery drain and per-process GPU
time still need direct measurements.

## YouTube network playback

The M4 signed-in run stopped before playback. The isolated baseline produced no
session export in either the 14-second attempt or the 20-second diagnostic.
The diagnostic observed no Keychain lookup process. Non-interactive sudo on M4
required a password. The test stopped and removed its staging files, runtime,
processes and lock.

The separate M1 Pro fallback used the public Big Buck Bunny recording
`aqz-KE-bpKQ` while signed out. Each build played directly from a YouTube media
server over HTTPS. Both used the same mpv binary, CoreAudio and unmuted built-in
speakers. Each arm took four three-second readings with the popover closed.
This covers on-demand playback over the network. The raw data records a
boolean source check instead of the media URL.

[Network process cost](youtube/process-cost.svg) ·
[Network memory](youtube/process-memory.svg) ·
[Network graphics and power](youtube/graphics-power.svg) ·
[Network raw data](youtube/samples.csv)

## Reproduce

Use the logged-in Apple Silicon desktop with built-in speakers selected and
non-interactive `sudo -n /usr/bin/powermetrics` available. Keep the system volume,
display configuration and power source fixed. Use the same mpv and FFmpeg builds
for both variants. Run from a session with no YTfast process or runtime directory.
The collector requires a worktree-built package outside `/Applications`.

```sh
git worktree add --detach ../ytfast-perf-baseline d3395b92efc23a5d06d180adee258a44c4313258
(cd ../ytfast-perf-baseline && scripts/build-macos.sh)
scripts/build-macos.sh

mpv=/absolute/path/to/mpv
out=$(mktemp -d)
for pair in baseline:1 candidate:1; do
    variant=${pair%:*}
    trial=${pair#*:}
    app=dist/YTfast.app
    if [ "$variant" = baseline ]; then
        app=../ytfast-perf-baseline/dist/YTfast.app
    fi
    caffeinate -di python3 -B scripts/measure-macos-perf.py --app "$app" --mpv "$mpv" \
        --revision "$variant" --trial "$trial" --out "$out" || break
done
python3 -B scripts/render-macos-perf.py "$out/samples.csv"
```

Use the same window and phase checks when repeating the pair with a new trial
number. On macOS, regenerate the PNG versions from the SVGs with
`sips -s format png chart.svg --out chart.png`.

For the network comparison, use a separate output directory and add
`--youtube-id aqz-KE-bpKQ --samples 4` to both collector calls. The collector
uses the native resolver and checks the public HTTPS stream. Render it with
`--workload "M1 Pro YouTube"`.
