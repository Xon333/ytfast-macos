# YTfast for macOS

YTfast is a native YouTube Music player for the macOS menu bar. AppKit draws the player and a Rust engine handles playback with mpv.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/player-dark@2x.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/screenshots/player-light@2x.png">
  <img src="docs/screenshots/player-light@2x.png" width="366" alt="Compact YTfast player with a sample song, playback controls and library shortcuts">
</picture>

## Build from source

Requires macOS 13 or later, [Rust 1.98+](https://rustup.rs/), [Homebrew](https://brew.sh/) and Xcode Command Line Tools (`xcode-select --install`). Use mpv 0.41 or later.

```sh
brew install mpv yt-dlp deno
git clone https://github.com/Xon333/ytfast-macos.git
cd ytfast-macos
scripts/build-macos.sh
open dist/YTfast.app
```

To install the app, quit YTfast and copy `dist/YTfast.app` to `/Applications`. The app uses ad-hoc signing. If macOS blocks launch, choose **Open Anyway** under **System Settings → Privacy & Security**.

## Connect YouTube Music

1. Sign in to YouTube Music with **Chrome, Brave, Chromium or Helium** in the profile shown under **Account**.
2. Select **Connect** or **Reconnect**. If Keychain asks, approve access to **Helium Storage Key** or the browser’s **Safe Storage** item.
3. If browser access is blocked, select **Allow Full Disk Access…**, enable YTfast, then quit, reopen and reconnect.

Credentials stay on your Mac. YTfast connects directly to YouTube and Google.

## Use

- Open **Search**, **Playlists**, **Liked** or **Albums** from the compact player. Select the same tab again or close the popover to collapse it.
- **Shuffle** reorders upcoming songs and sets the default for new collections. **More (⋯)** offers themes and shows stream quality. **Show fix** gives a repair command if an audio tool fails.
- **Space** activates the focused control, usually Play/Pause when you open the compact player. **⌘F** opens Search, **⌘R** refreshes the open list, **Return** activates its selected row, **Esc** goes back or closes, and **⌘Q** quits.

[Architecture](docs/MACOS.md) · [Verified state](docs/CURRENT.md) · [Benchmarks](docs/BENCHMARKS.md) · [CI checks](https://github.com/Xon333/ytfast-macos/actions/workflows/ci.yml)

Based on [MayberryDT/ytfast](https://github.com/MayberryDT/ytfast) (MIT). Adapts MIT code and colors from [Mino](https://github.com/nad-bit/Mino), [MacControlCenterUI](https://github.com/orchetect/MacControlCenterUI) and [Oxocarbon](https://github.com/nyoom-engineering/oxocarbon.nvim). See the [license](LICENSE) and [bundled notices](native/ThirdParty).

Unofficial YouTube Music client.
