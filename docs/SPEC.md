# Inherited Omarchy desktop spec

This describes the optional Linux desktop product. [macOS scope](MACOS.md) · [Integration research](integration.md)

## Product

- The desktop app uses Rust, egui/eframe, pinned egui and winit forks, and `fastframe` on Wayland/Hyprland. The launcher shows **Music**. Internal tools use `ytfast`. Omarchy supplies the palette, and original cover art keeps its colors.
- Home, Explore, Library and Search use YouTube Music shelves, suggestions and pages. Cached content opens before refresh. Long lists load progressively. Now Playing provides Up next, Lyrics and Related. History, moods, recent searches and artist pages remain browseable.
- Selecting a song builds a queue from its collection. Radio and autoplay use YouTube Music queues. Upcoming songs prepare ahead. The app plays source audio, including Premium Opus near 256 kbps when offered, and shows its format.
- One remembered Chromium-family profile supplies local cookies. An account-only request confirms sign-in. Reconnect rereads the live profile. Public playback and cached browsing cover signed-out and offline states respectively. Stream failure retries once, and offline playback waits for recovery.
- Keyboard and context menus control playback, queue edits and account actions. Relaunch restores the queue and position paused. Volume, shuffle, repeat and autoplay persist. The app offers loudness leveling, EQ and a sleep timer.
- MPRIS, media keys, the tray, the mini player and CLI control one session. Close keeps playback running, and Quit stops it. Song-change notifications default to off. Paste, drop or pass listening links to `ytfast open`.
- Account actions include ratings, saves, subscriptions and playlist edits. The UI applies edits immediately and rolls back refused writes. Plays report to YouTube Music history.

## Desktop interactions

- Cover transitions connect pages, Now Playing and Stage. Stage fills the window with the cover and timed lyrics. A replay ridge marks the most replayed sections. Audition previews a song over ducked playback without changing the queue or history.
- Theme-painted covers, Ctrl+K quick play, interruptible motion and optional smooth mixes are desktop features. Mixes and radio can crossfade, while albums and regular playlists use gapless transitions.
- YouTube Music or LRCLIB supply timed or plain lyrics. Network traffic goes to YouTube/Google, the stream CDN and LRCLIB. The app has no hosted service, telemetry, offline audio cache, scrobbling or presence.

## Acceptance

- Record an E2E run through browse, search, Now Playing and playback on a real Premium account. Verify three track changes, seek position, source format and a history entry.
- Test expired cookies, reconnect, stream failure and offline recovery without restarting the browser. Confirm each account edit from the service and restore the starting state.
- Verify light and dark themes, keyboard-only control, queue order, EQ and session restore. Verify MPRIS, background playback, mini player, CLI and link opening.
- Record cached first-window time against the under-one-second goal, idle memory against the low-hundreds-of-MB goal, and frame times for signature interactions on the OptiPlex. Keep private captures out of Git.
