# Inherited desktop integration notes

These findings describe the optional Omarchy desktop. Recheck dated service behavior before relying on it. [Desktop spec](SPEC.md) · [macOS architecture](MACOS.md)

## Observations

- The Linux build used Rust 1.98, CMake and a C compiler. Runtime tools include mpv, yt-dlp, Deno and libsecret’s `secret-tool`. The release profile unwinds so a broken AT-SPI bus can cost a worker thread without ending the app.
- On 30 September 2026, Brave Origin 153 and Chrome with GNOME libsecret used Chromium’s `v11` cookies. Schema 24 adds a 32-byte host hash. The built-in yt-dlp import decrypted zero cookies in the tested setup. Cookies rotate, so reconnect reads the live store and passes yt-dlp a fresh mode-0600 copy.
- Premium yielded Opus 774 (~271 kbps) and AAC 141 (~258 kbps). Signed-out Opus 251 yielded ~134–160 kbps. Authenticated `WEB_REMIX` Home returned account content in about a second.
- Premium resolution took 4–10 s, about 6 s with a warm in-process resolver in one test. On a Dell OptiPlex with Core i5-7500, 1 October tests took 3.8–4.9 s per song, 12.5 s for three in one run and ~4.9 s for three in parallel. Skipping webpage/config requests saved ~1 s and lost Premium formats. Forced web-music requests needed a PO token. An early iOS response took ~0.12 s and served a 1 KB range but failed in mpv. Later iOS URLs returned 403, and Android VR required login.
- The loudness request took ~0.16 s. Five songs ranged from −11.71 to −7.55 LKFS, with a −7 target in the service metadata. Arch mpv 0.41 applied per-file `volume-gain` (−150 to +150 dB) through appended transitions and reset it at entry end.
- Android Music 7.21.50 returned 109 timed lyric lines for “Get Lucky” without cookies. Authenticated browse returned HTTP 400. LRCLIB returns synchronized LRC lyrics and supports matching within ±3 s.
- Anonymous `WEB` watch-next returned 100 replay markers for a music track in ~0.9 s. The history page returned 200 rows.
- Account read lag on 1 October reached ~25 s. Playlist creation appeared in ~1.3 s, edits in 0.2–1.5 s, and subscriptions in 1–3 s. Like status sometimes lagged 3–24 s. The app preserves a pending overlay for up to 90 s after success and refetches after 3 s. Playlist reorder uses entry IDs, and a move without a successor goes to the end of the full list.

## Implementation notes

- The InnerTube client and renderer parsers serve all views. The resolver shares duplicate requests, drops abandoned work and keeps two playback slots and two speculative slots with an eight-song backlog at `nice -n 10`. URLs expire ten minutes early. Session-scoped results persist in a private runtime cache.
- mpv uses JSON IPC for current and next entries. `loadfile replace` clears queued-entry tracking. The worker checks generation, queue epoch, process serial and entry ID before applying replies. The session saves atomically and every 10 s during playback. History reports after 10 s.
- Desktop leveling targets −14 LKFS, with at most +3 dB gain. EQ uses ten bands (31 Hz–16 kHz, ±12 dB), a headroom preamp and a 600 ms rebuild delay. Sleep fades for eight seconds. These are desktop policies.
- Up to three decks support main playback, mixes and audition. Blends are equal-power, 3–12 s (default six), with a 20 ms clock active only during fades. Audition ducks to 0.2 amplitude over 250 ms, releases without changing history and stops its unused deck after two minutes. The sleep timer can finish at track end. Radio transitions cue within the shorter of the fade time and one-third of the track.
- Lyrics prefer YouTube timed, LRCLIB timed, YouTube plain, then LRCLIB plain. Search stores 20 recent queries. Derived covers use up to 360 px and run two painting jobs at once. The replay ridge ignores the first 5% when choosing a peak and includes adjacent markers at 85% of peak intensity or higher. Theme changes propagate through `fastframe`.

## Build and verification

```sh
cargo build --release
cargo fmt --all --check
cargo clippy --all-targets --features e2e -- -D warnings
```

A clean release took about five minutes and a few GB of memory on a four-core desktop. Use one toolchain across the build to avoid E0514. Run OMV builds through `t3-check`.

Use [the E2E script](../scripts/e2e.sh) on Omarchy. It drives real egui input, waits for controls to settle across two frames, and stores private output under `artifacts/e2e/<UTC>-<scenario>/`. Run one scenario at a time because each stops a running desktop app.

- `showcase` uses an empty home for signed-out captures. `recovery` uses an expired profile copy, and `offline` uses a dead proxy.
- `account` makes real writes and tries to restore the initial state, checking reads for up to 90 s. `pages` and `surfaces` can add plays to history.
- Run `engine` before `engine-restore` to check saved playback settings. Theme scenarios switch to the fixture light theme and back.
- [The demo script](../scripts/demo.sh) records signed-out desktop clips with wf-recorder at 60 fps, with and without sound, in `artifacts/demo/<UTC>/`.
