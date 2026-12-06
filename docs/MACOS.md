# macOS product and architecture

YTfast is a lean native YouTube Music menu-bar player with one AppKit popover and one Rust playback owner.

## Interface

The 360-point AppKit popover starts and reopens as a compact player with Search, Playlists, Liked and Albums launchers. Only the selected destination expands, showing up to five music rows with scrolling; clicking its launcher again collapses it. Account has its own connection view. A single player card groups transport, seek and volume above the list. The status beside the source shows playback, buffering, seeking, recovery and network waits. The circular transport control cancels a pending start or recovery and pauses loaded audio. Shuffle On / Off explicitly names its saved global state and is available before choosing a song. Seek previews the position during a drag and submits it on release. Both time fields reserve room for the full duration. The volume slider updates locally during a drag and sends the final value on release. Quit and secondary actions live in More (…), including the saved Volume normalization toggle.

System Glass uses the native popover material and follows the app’s light or dark appearance and accent. Graphite adds a charcoal tint. OLED Dark keeps the black background and Oxocarbon pink accent. Paper Light uses a warm, solid surface. High Contrast follows light or dark mode with solid surfaces and stronger outlines. More → Theme saves this Mac preference in the app’s UserDefaults. Switching themes updates the open controls and keeps the selected library row, scroll position, and playback state.

The popover supplies one backdrop. On macOS 14 and later it extends through the arrow, with controls inside the 360-point safe area. Reduce Transparency selects a solid background. Increase Contrast strengthens text and outlines. Card borders are one backing pixel wide by default. Buttons use the same shape for their hover fill and keyboard focus ring.

**Search / Playlists / Liked / Albums** are direct destinations. Search displays local loading state immediately, waits 180 ms before a network request, and runs on Return. Its editor preserves spaces and IME composition; only committed queries are normalized for requests. Search retains a stable viewport through typing, loading and empty results, without leaving preceding results actionable. Leaving Account resumes an interrupted query. Selecting the current song uses transport rather than fetching its queue again. Library pages load only on expansion; connecting or reopening the compact player does not fetch the playlist index or start audio/resolver processes.

Playlists, albums and search destinations open inline. One navigation row switches between library tabs and a collection's Back/title/Play actions. Back restores query and scroll position; closing preserves the destination as history but resets expansion and releases the native page copy; reopening is compact. Rows expose Play and Add on hover or selection, plus a context menu, without confusing selection with activation. Position ticks and unchanged warm opens do not rebuild the table. `NSTableView` instantiates reusable visible cells, not a view per song. Refresh retains the visible list while the account-scoped snapshot and HTTPS path run.

Arrow keys select without playing. Return activates the selection. Space activates the focused button and types a space in an editor. The compact player initially focuses its transport control when available. Escape goes back, Command-F focuses search (also leaving the Add chooser without submitting it) and Command-R refreshes. Controls retain native accessibility labels, SF Symbol sizes and hover/selected/disabled states. Volume's speaker symbol follows the displayed level, including during dragging. No animation clock or per-row backing layers are added.

The player displays the accepted collection/search context, saved with its queue across launches. More (⋯) contains codec/bitrate/source metadata. Shuffle changes upcoming queue order without restarting the current song. Collection Play actions reflect the global mode and choose a random loaded first song when shuffled; explicit song selections are preserved. The existing reversible queue shuffle owns order for playlists, albums, liked music and search-derived collections.

**Add to playlist** captures the playing song and shows only server-confirmed editable destinations. Playback advancing does not change the add target. A seek begun on one song cannot affect its successor; backend updates do not move a slider being dragged.

**Account** opens an inline connection view. Sign in opens the selected supported browser; Connect/Reconnect rechecks its session. A profile picker appears only when there is a choice. An unavailable selected profile is identified rather than displayed as a different account. Browser-access errors show a Full Disk Access action, and detailed errors are available on demand. Successful action notices clear after a one-shot delay. Show fix reveals a selectable Homebrew repair command for a playback setup error. Library errors offer Retry library for the visible page. Playback failures keep the selected song available for Play or Next.

## Ownership

| Component | Responsibility |
| --- | --- |
| AppKit popover and macOS media controls | Display state and dispatch actions |
| Rust backend | Queue, transport, account state and ordered writes |
| InnerTube client | YouTube Music API with shared HTTPS connections |
| Resolver: yt-dlp + Deno | Select and resolve audio streams |
| mpv | Audio output, buffering and queued transitions |

The Swift executable links the Rust core statically. The `menubar` dependency graph excludes egui, eframe, winit, wgpu and the desktop image/font stack. There is no WebView, browser player or UI polling/repaint timer; backend events wake the native run loop. A serial queue starts the backend and encodes and decodes bridge messages. AppKit applies replies in order on the main run loop, including during slider tracking.

Ordinary position updates reach Swift at most once per second with the popover closed and four times per second while open. Opening publishes the current position. Transport changes and large position jumps while closed publish immediately. The worker keeps processing all mpv position events for recovery and session saves.

The bridge serializes the expanded page directly from the bounded Rust cache into the bridge buffer when the page changes or the user opens a different page. Swift consumes the bytes directly into `Data`. Background results update the Rust cache. Collapsed state sends no catalogue rows. The panel owns the native catalogue and clears its pages and rows on close. The native search field disables unneeded completion, writing, spelling and data-detection services without changing system preferences; this does not establish removal of the OS AutoFill helper.

The app is an `LSUIElement` with one status item. An ordinary cold launch starts in the menu bar. An explicit `ytfast show` or a Finder reopen presents the popover as soon as its status item has a window. The separate macOS global Now Playing item is OS-owned. The Rust worker applies Play and Pause in command order. A rejected pause or seek reads back the player state and reports the error. mpv yields media keys to the native controls.

`PopoverDismissal` owns closing while AppKit retains popover placement and anchoring. Application-defined behavior prevents transient mouse-down dismissal from racing the status item's mouse-up toggle. Local/global mouse monitors ignore the status anchor and attached controls; outside clicks, other-app activation, Space changes and Escape close the panel. Monitors and workspace observers are removed on close/termination and are absent while hidden. Mouse-only monitoring requires no new keyboard-monitoring permission.

The optional `desktop-ui` target is separate from the Mac package.

## Playback path

On selection of a known song, its stream lookup, authoritative queue request and mpv startup proceed concurrently. A preparation object owns the shared resolver request and player-start task across the queue handoff. The returned queue still selects the actual current song: a mismatched suggested video ID is discarded rather than played under different metadata. Playlist-only targets start mpv while the queue identifies their first song.

The authoritative queue request starts before old-player cleanup waits. A handoff does not repeat a stop command already sent for that queue. The next cold resolver waits until the current load is accepted, avoiding competing yt-dlp/Deno work during a first start. Loudness/history metadata is fetched separately and does not gate stream readiness. A quick skip shares an existing next-track lookup. Cancelling, replacing or rejecting a queue drops its pending preparation; each cold player attempt has its own socket. Player adoption reapplies the latest volume, including adjustments made during loading.

The native mpv invocation reuses the installed player's `[libmpv]` profile and disables its unused built-in scripts (stats, console, commands, select, auto-profiles, positioning and context menu), OSD and adjacent-file autoload. Built-ins have separate switches: `load-scripts=no` only prevents loading scripts from the user configuration directory. These exact options are supplied by [mpv 0.41](https://github.com/mpv-player/mpv/blob/v0.41.0/options/options.c); no mpv GPL source is copied into YTfast. The same decoder, automatic audio-output selection, buffering and prefetch behavior remain.

mpv's eight property observations are submitted in one ordered IPC write, with every request ID/reply checked and all pending replies released on cancellation. Selection-to-playback timing includes queue latency; diagnostic stage timings distinguish queue readiness, stream/player readiness and accepted load. Actual mpv playback events determine completion. Buffer bounds and the reliable audio-output defaults are retained.

Pause cancels a pending start while preserving its selected track and seek position. Playback, queue and account generations reject obsolete completions; actual mpv events determine loading, seeking and playing state. Account verification cancels pending starts and queued successors and blocks fresh playback until the connection is accepted. Already-loaded audio keeps its pause, seek and volume controls.

If a stream fails, the worker retries it once with a fresh URL. If the source is still unavailable while YouTube is reachable, the native player keeps the selected song and queue until Play or Next. When playback preparation fails, the worker can check the relevant mpv, yt-dlp or Deno executable and report a Homebrew repair command. Each version check has a three-second deadline and an 8 KiB output limit. When the network returns or mpv exits unexpectedly, the worker keeps the selected queue entry and the last position mpv reported for it. Buffering and seeking preserve the user's play intent. A paused track waits for Play. A second player exit within 30 seconds requires manual Play.

Recovery passes a per-file start time to mpv for a recording with a known duration and full seek support. The worker checks the playing entry's ID and seek support together when playback starts. It keeps the offset at least one second before the reported end. Live streams, streams that support seeking only within the old player's cache, and streams with unknown duration reopen at the source's default position. For older cached URLs without live status, the worker uses a positive catalogue duration to identify a recording.

The native path prepares the current and next track. It does not resolve visible library rows or fetch unused watch-next metadata. A saved queue is restored paused without starting mpv, yt-dlp or Deno.

The resolver uses yt-dlp's best audio selection with language, quality, source, codec and bitrate ordering. It accepts suffixed Premium formats and future audio format IDs, preserves original/default-language preference and avoids DRC variants when a better equivalent exists. Upstream Premium-aware client selection and account discovery remain intact. Only unusable DASH fragment-manifest extraction is skipped; direct HTTPS and HLS audio remain available.

The displayed codec/bitrate comes from the selected source's metadata rather than a fixed bitrate inferred from its itag. Sample rate, non-stereo channel count and format ID are available in the tooltip. Existing valid URL caches remain readable; entries without source metadata display only known codec/Premium information. The resolver scopes cached URLs and metadata to the selected browser session and only reuses URLs with more than ten minutes remaining. A matching session can reuse valid URLs across launches. mpv receives the selected stream directly and prepares the queued transition.

When enabled, loudness normalization uses YouTube's metadata with attenuation only; it never applies positive gain without peak-headroom evidence. The native More menu now exposes this existing setting. It does not alter the selected codec or bitrate, transcode audio or impose additional compression.

## Resource bounds

Native catalogue transport is at most one expanded page; the collapsed panel retains no page/row snapshot. These are not total-process memory guarantees.

| Resource | Current bound |
| --- | --- |
| Library pages held in memory | 8 |
| Rows exposed per loaded page | 1,000 |
| Navigation history | 16 locations |
| Persisted library snapshots | 32 files, 8 MiB total, 1 MiB per file, 7 days |
| Resolved stream URLs | 32 entries; expire before their signed URLs |
| mpv forward / back buffers | 4 MiB / 1 MiB |
| mpv read-ahead | 60 seconds |

All native library pages load on demand, including the playlist index. No artwork, Home feed or lyrics are fetched for the native interface. Bounds limit individual caches and buffers; they are not a total-process memory guarantee.

### Bounded real-output comparison

`python3 scripts/probe-mpv-memory.py --real-audio` runs a one-off comparison on a Mac using the installed mpv and generated 48 kHz stereo Opus. It adapts the existing probe and reads the current native options from `src/mpv.rs`. It compares explicit AVFoundation, CoreAudio and CoreAudio with interleaved float output, verifies the selected output, and records CPU-time deltas and separate physical-footprint/RSS snapshots through natural transitions, pause and resume. It does not read accounts, alter the app or save host settings. Keep the physical output device unchanged; the fixture produces audible test tones.

The float arm isolates the [reported macOS 27 CoreAudio initialization issue](https://github.com/mpv-player/mpv/issues/18384#issuecomment-5597870245). It is a diagnostic option, not a shipped output policy. A failed output is reported rather than silently replaced with null output. Output-device changes, normalization, native media controls, mono/multichannel routing and acoustic quality still need separate observation before adopting a driver change. The default and `--endurance` modes remain historical account-free **CI/null-output** comparisons; their earlier numbers do not establish real-device memory or audibility.

## Authentication and account isolation

Supported browser profiles are Chrome, Brave, Chromium and Helium under `~/Library/Application Support`. Both `Network/Cookies` and `Cookies` layouts are read through SQLite transactions including the WAL. Discovery and session loading reuse one set of snapshots; discovery does not unlock Keychain.

YTfast reads the selected browser's Keychain secret locally to decrypt applicable cookies. Helium uses the `Helium Storage Key` service under the `Helium` Keychain account. Profile/API verification is staged, and only the newest connection attempt can publish its result. The initial discovered source is remembered. A missing profile, denied Keychain request or failed cookie read never selects a different account.

Full Disk Access may be required to read the protected cookie store. The Account actions open the supported browser or relevant System Settings page; they do not change browser preferences. The browser can open its last-used profile, so sign-in must occur in the profile selected in YTfast.

Each connection owns a private immutable Netscape export, removed when replaced or released. Resolver runs use their own temporary copy. HTTPS operations freeze their session, and account writes remain ordered. Stale replies cannot update a newer account's interface.

Library snapshots and signed stream URLs use an opaque fingerprint of the profile and authentication cookies. Raw cookie values do not enter cache names or metadata. Legacy unscoped page/stream caches are not used for authenticated results. An unreachable API is reported as unverified rather than as proof of browser sign-out.

## Files and privacy

| Data | macOS location |
| --- | --- |
| Playback and account settings | `~/Library/Application Support/ytfast` |
| Appearance preset | UserDefaults in the app’s preference domain |
| Library snapshots, queue and session | `~/Library/Caches/ytfast` |
| Runtime sockets, signed URL cache, temporary cookie exports | `/tmp/ytfast-<uid>` |

Owned private directories use mode 0700; cookie exports and written cache files use 0600. The short runtime path accommodates Unix-domain sockets.

There is no hosted YTfast server or telemetry. Authenticated traffic goes directly to YouTube/Google. Cookies, Safe Storage secrets, real-account captures and private logs must not enter Git or CI artifacts.

## Design provenance

The action controls **reuse and adapt Mino's AppKit `MenuActionButton` source**, including its color/tracking/reset lifecycle: [revision `0ee56b7`](https://github.com/nad-bit/Mino/blob/0ee56b782b60c47ae1313d3f2c5c07bfb7497d0e/SwiftApp/Sources/RepoMenuItemView.swift). `native/MenuActionButton.swift` retains native button behavior and uses YTfast's existing layer-free drawing, larger hit targets and accessibility. `native/VolumeSymbol.swift` adapts **MacControlCenterUI's five volume levels and SF Symbols**: [revision `0869227`](https://github.com/orchetect/MacControlCenterUI/blob/086922750e4286477431be75032218350441db3c/Sources/MacControlCenterUI/Controls/MenuSlider/MenuSliderImage/VolumeMenuSliderImage.swift). `native/NativeTheme.swift` adapts exact non-blue **Oxocarbon palette literals** from [revision `cd6523a`](https://github.com/nyoom-engineering/oxocarbon.nvim/blob/cd6523a0836d6e8ee823d343149fd06c7b71fdde/lua/oxocarbon/init.lua#L9-L12), with the explicit OLED-black root override. Its Neovim/Lua highlighting code cannot run as an AppKit component, so only compatible tokens are adapted. Existing Mino button lifecycle and native navigation/queue implementations are reused for the compact flow and named shuffle state. The complete MIT notices are kept in `native/ThirdParty` and the app bundle.

[Radio's player card at `f50fa2d`](https://github.com/pom11/Radio/blob/f50fa2d9685be17bfbdee0534ed9408dace8e2c1/Sources/PlayerControlCard.swift) was inspected for reuse. It is coupled to Radio's SwiftUI player/store/output types and macOS 14 target. MacControlCenterUI's larger controls similarly require a SwiftUI host and its MenuBarExtraAccess dependency. Those integrations are unsuitable for this bounded AppKit correction; the compatible source is adapted directly. Mino's search handler lacks composition protection, so it is not transplanted. Existing table reuse, navigation and slider ownership are retained.

[Sonora](https://github.com/sonorahq/sonora) informed the existing playback preparation, snapshot and account-isolation design. YTfast keeps its own InnerTube/yt-dlp/mpv implementation.

For native interaction, [MonitorControl's slider handler](https://github.com/MonitorControl/MonitorControl/blob/84ac2d72bfb53b653536e484946f6ed027e4229c/MonitorControl/Support/SliderHandler.swift) informed explicit mouse-tracking ownership and compact volume controls. [Maccy's popup model](https://github.com/p0deje/Maccy/blob/a92c11ae3e7a86a57dc6359bad59e330e4625ede/Maccy/Observables/Popup.swift) informed compact sizing and the separation of navigation from activation. These patterns are independently implemented with AppKit; no external UI framework or GPL source was incorporated.

## Build and evidence

Build on macOS 13+ with Rust 1.98+, Xcode Command Line Tools and Homebrew `mpv` 0.41+, `yt-dlp` and `deno`:

```sh
scripts/build-macos.sh
```

Outputs are `dist/YTfast.app` and `dist/ytfast-macos-<arch>.zip`. The app is ad-hoc signed and is not notarized.

See [CURRENT](CURRENT.md) for dated evidence and material limits, and [AGENTS](../AGENTS.md#verification) for focused checks. [SPEC](SPEC.md) and [integration research](integration.md) retain the inherited desktop reference material.
