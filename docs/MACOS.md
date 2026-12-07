# Native macOS architecture

YTfast runs as one macOS menu-bar app. The status item opens the player, and `ytfast show` or a Finder reopen opens it once AppKit places the anchor. macOS owns the system Now Playing item. [Install and use](../README.md) · [Tested state](CURRENT.md)

## AppKit and the Rust engine

| Component | Responsibility |
| --- | --- |
| AppKit and MediaPlayer | Display state and send actions |
| Rust engine | Own the queue, playback, account state and ordered writes |
| InnerTube | Use shared HTTPS connections for YouTube Music |
| yt-dlp and Deno | Select and resolve source audio |
| mpv | Buffer, play and prepare audio transitions |

The Swift executable statically links the Rust core with `--no-default-features --features menubar`. This excludes egui, eframe, winit, wgpu, and the desktop image and font stack. Backend events wake the AppKit run loop. A serial queue runs the bridge and JSON codec. AppKit applies replies in order, including during slider tracking.

The compact player opens at 360 × 196 pt in the connected fixture. Search, Playlists, Liked and Albums expand on demand. A reusable `NSTableView` keeps controls responsive during refresh. Closing clears native rows and pages. Only the open page crosses the bridge, directly from the bounded Rust cache. Native search disables available app-level writing and completion services. [Layout evidence](CURRENT.md#native-verification)

AppKit owns placement. `PopoverDismissal` owns closing and ignores clicks on the status anchor and attached controls. An outside click, app switch, Space change or Escape closes the panel and releases its observers. Mouse monitoring uses no keyboard-monitoring permission. The optional `desktop-ui` target has its own [desktop spec](SPEC.md).

## Playback path

Stream lookup, queue fetch and mpv startup overlap for a known song. The accepted queue owns the actual selection. A mismatch or replacement discards pending work, and quick skips share lookups. Cleanup avoids duplicate Stop calls. A cold successor lookup waits for the current load to be accepted. Player adoption reapplies the latest volume.

The app uses mpv’s installed `[libmpv]` profile and disables unused built-in scripts, OSD and adjacent-file autoload. It batches eight property subscriptions in one ordered IPC write and checks replies. The native app owns media keys. [mpv 0.41 options](https://github.com/mpv-player/mpv/blob/v0.41.0/options/options.c)

Actual mpv events set playback state. Swift receives ordinary position updates at up to 1 Hz closed or 4 Hz open. Opening, transport changes and large jumps publish immediately. The worker keeps all positions for recovery and session saves. A paused queue restores without audio helpers.

The worker retries a failed stream once with a fresh URL. It resumes after network return or an mpv exit and waits for Play if paused or after a second exit within 30 seconds. Fully seekable recordings resume at least one second before their end. Live, cache-only or unknown-duration sources use the default start. Older cached recordings use a positive catalogue duration when live status is unavailable. Tool version checks have a three-second deadline and an 8 KiB output limit.

yt-dlp keeps its Premium-aware selection and prefers original/default language, quality and non-DRC audio when available. It skips unusable DASH fragment manifests and supports direct HTTPS and HLS audio. The player shows source metadata and passes the stream to mpv directly. Optional normalization uses attenuation only. Shuffle preserves the current song, and explicit song selections start the song chosen. A seek or playlist add keeps its original song target as playback advances.

## Resource bounds

| Resource | Current bound |
| --- | --- |
| Library cache and navigation | 8 pages, 1,000 loaded rows per page, 16 locations |
| Persisted library snapshots | 32 files, 8 MiB total, 1 MiB per file, 7 days |
| Resolved stream URLs | 32 entries, reused only with more than 10 minutes left |
| mpv buffering | 4 MiB forward, 1 MiB back, 60 seconds read-ahead |

The native app fetches no artwork, Home feed or lyrics. These limits apply to individual caches and buffers. [Memory measurements](CURRENT.md)

### Bounded real-output comparison

`python3 scripts/probe-mpv-memory.py --real-audio` compares the installed AVFoundation and CoreAudio outputs with generated 48 kHz stereo Opus. It also tests a CoreAudio interleaved-float option and verifies the selected route. It measures CPU time, RSS and footprint across transitions, pause and resume. Keep the output device fixed. The fixture plays audible tones.

The float option tests a [reported macOS 27 initialization issue](https://github.com/mpv-player/mpv/issues/18384#issuecomment-5597870245). The default and `--endurance` probe modes use null output. Real device changes, acoustic quality, normalization, media controls and mono or multichannel routing require separate checks.

## Authentication and account isolation

Chrome, Brave, Chromium and Helium profiles use `~/Library/Application Support`. Profile discovery reads both SQLite cookie layouts with WAL support and does not unlock Keychain. Connection reads the selected browser secret locally. Helium uses service **Helium Storage Key**, account **Helium**. Only the newest verified connection can publish results. A missing profile, denied secret or failed cookie read leaves that profile selected. An unreachable API shows an unverified state.

Connection freezes a private export for HTTPS work and gives each resolver run its own temporary copy. Account writes stay ordered. Late replies cannot update a newer account. Library snapshots and URLs are scoped by an opaque session fingerprint. Legacy unscoped caches cannot answer authenticated requests.

| Data | macOS location |
| --- | --- |
| Playback and account settings | `~/Library/Application Support/ytfast` |
| Appearance | App UserDefaults |
| Library snapshots, queue and session | `~/Library/Caches/ytfast` |
| Sockets, signed URL cache and cookie exports | `/tmp/ytfast-<uid>` |

Private directories use mode 0700. Cookie exports and written cache files use 0600. The Account view opens the browser or System Settings. Credentials stay local, and there is no hosted service or telemetry. Keep cookies, browser secrets and real-account captures out of Git and CI.

## Provenance and packaging

The native UI adapts [Mino’s button lifecycle at `0ee56b7`](https://github.com/nad-bit/Mino/blob/0ee56b782b60c47ae1313d3f2c5c07bfb7497d0e/SwiftApp/Sources/RepoMenuItemView.swift), [MacControlCenterUI’s five volume levels and symbols at `0869227`](https://github.com/orchetect/MacControlCenterUI/blob/086922750e4286477431be75032218350441db3c/Sources/MacControlCenterUI/Controls/MenuSlider/MenuSliderImage/VolumeMenuSliderImage.swift), and [Oxocarbon palette literals at `cd6523a`](https://github.com/nyoom-engineering/oxocarbon.nvim/blob/cd6523a0836d6e8ee823d343149fd06c7b71fdde/lua/oxocarbon/init.lua#L9-L12) with an OLED-black override. MIT notices ship in the app. [Third-party notices](../native/ThirdParty)

[Radio at `f50fa2d`](https://github.com/pom11/Radio/blob/f50fa2d9685be17bfbdee0534ed9408dace8e2c1/Sources/PlayerControlCard.swift) was evaluated. [Sonora](https://github.com/sonorahq/sonora) informed playback preparation. [MonitorControl at `84ac2d7`](https://github.com/MonitorControl/MonitorControl/blob/84ac2d72bfb53b653536e484946f6ed027e4229c/MonitorControl/Support/SliderHandler.swift) and [Maccy at `a92c11a`](https://github.com/p0deje/Maccy/blob/a92c11ae3e7a86a57dc6359bad59e330e4625ede/Maccy/Observables/Popup.swift) informed tracking and compact navigation. The Mac app uses its own AppKit implementation for those patterns.

`scripts/build-macos.sh` creates `dist/YTfast.app` and `dist/ytfast-macos-<arch>.zip`. The app uses ad-hoc signing and has no notarization. [Build instructions](../README.md#build-from-source) · [Checks](../AGENTS.md#verification)
