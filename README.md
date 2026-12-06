# YTfast for macOS

**A small YouTube Music player in your menu bar.** Native AppKit + Rust, without a WebView, browser player or Dock window.

[Build from source](#build-from-source) · [Connect YouTube Music](#connect-youtube-music) · [Verified state](docs/CURRENT.md) · [CI checks](https://github.com/Xon333/ytfast-macos/actions/workflows/ci.yml)

![Compact YTfast menu-bar player with sample music](docs/evidence/system-glass-compact.png)

## Use

The compact player shows the song, collection and playback state. During recovery, **Resuming…** or **Waiting for network** appears beside the collection. Use the stop button to cancel and keep your place. **Search / Playlists / Liked / Albums** expand only when selected. Click the selected launcher again to collapse; closing the popover always returns the next open to the compact player.

**Shuffle On / Off** controls the current queue and future collections. It preserves the current song; a collection's Play action becomes Shuffle when enabled and starts at a random loaded song. Explicitly selecting a song still starts that song. Turn shuffle off to restore the collection's order. The mode is available before choosing music.

Choose **More (⋯) → Theme** to switch between **System Glass**, **OLED Dark**, **Graphite**, **Paper Light**, and **High Contrast**. System Glass follows the Mac’s appearance and accent color. YTfast remembers your choice the next time it opens. The More menu also shows the codec, bitrate, and available Premium metadata.

Press **Space** to activate the focused button, including **Connect**. In the compact player, focus starts on Play/Pause when available. **⌘F** opens Search, **⌘R** refreshes the expanded view, **Return** activates the selected row, and **Esc** goes back or closes the player. **⌘Q** quits.

## Build from source

**macOS 13+** · Requires [Rust 1.98+](https://rustup.rs/), [Homebrew](https://brew.sh/) and Xcode Command Line Tools (`xcode-select --install` if missing).

1. Install the audio tools (mpv **0.41+**):

   ```sh
   brew install mpv yt-dlp deno
   ```

2. Clone and build:

   ```sh
   git clone https://github.com/Xon333/ytfast-macos.git
   cd ytfast-macos
   scripts/build-macos.sh
   ```

3. Open the locally built app:

   ```sh
   open dist/YTfast.app
   ```

To install it in Applications, quit YTfast and copy `dist/YTfast.app` into `/Applications`, replacing any previous version.

For build internals, see [architecture](docs/MACOS.md) and [contributor guidance](AGENTS.md).

The app is ad-hoc signed, not notarized. If macOS blocks it, use **System Settings → Privacy & Security → Open Anyway**.

If an audio tool needs attention, choose **Show fix**, copy the selected Homebrew command into Terminal and run it. Return to YTfast and press **Play** to retry the selected song.

## Connect YouTube Music

1. Sign in to YouTube Music in **Chrome, Brave, Chromium or Helium**, using the profile shown in YTfast's **Account** view.
2. Select **Connect / Reconnect** and approve the browser's Keychain prompt when requested. Helium uses **Helium Storage Key**. Chrome, Brave and Chromium use **Safe Storage** items.
3. If browser access is blocked, select **Allow Full Disk Access…**, enable YTfast under **Privacy & Security → Full Disk Access**, then quit, reopen and reconnect.

Existing working accounts do not need to be reconfigured for these UI changes. Safari and Firefox sessions are not supported. Credentials stay local; authenticated traffic goes directly to YouTube/Google. No hosted sign-in service or telemetry.

## Playback and footprint

Direct mpv playback preserves yt-dlp's source-quality and Premium-aware stream selection. No transcoding or artificial enhancement. Queue requests, stream resolution and player preparation overlap. Unused mpv script interfaces, including positioning and context menu, and duplicate media controls are disabled through its own embedding profile and built-in switches; cold next-track resolution waits for the current load to be accepted.

Only the expanded library page crosses the native bridge; closing drops its Swift catalogue copy. The Rust cache remains bounded for quick reopening. No artwork, Home feed, lyrics, idle resolver, theme framework or UI polling loop.

**Memory numbers need a named metric.** App RSS, physical footprint, OS AutoFill helpers and the mpv/resolver processes are not interchangeable. A 50 MB target and consistent sub-100 MB real-Mac use are goals, not established guarantees. [Measurements and limits](docs/CURRENT.md).

---

Based on [MayberryDT/ytfast](https://github.com/MayberryDT/ytfast) (MIT). Reuses adapted [Mino](https://github.com/nad-bit/Mino) button source, [MacControlCenterUI](https://github.com/orchetect/MacControlCenterUI) volume symbols and [Oxocarbon](https://github.com/nyoom-engineering/oxocarbon.nvim) colour tokens; MIT notices are bundled. [Radio](https://github.com/pom11/Radio) was inspected for native UI reuse; [Sonora](https://github.com/sonorahq/sonora) remains a playback reference. [License](LICENSE).

*Unofficial. Not affiliated with YouTube or Google.*
