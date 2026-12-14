# YTfast

Lean native YouTube Music menu-bar player. Native T3 owns workflow/delegation.
Direction/source override old designs. [MACOS](docs/MACOS.md) owns
architecture/bounds; [CURRENT](docs/CURRENT.md) records verified state/limits.

## Product contracts

- AppKit, macOS media controls and CLI share one Rust engine/status item; macOS
  owns Now Playing. Keep Mac renderer-free, dependencies proportionate. Build
  with `--no-default-features --features menubar`.
- Keep controls usable during refresh; cancel obsolete work; bound caches,
  views and audio. Native UI fetches no artwork, Home or Lyrics.
- Account scopes caches/replies/writes; never silently fall back. Never log or
  upload cookies, Safe Storage secrets or real-account captures. Keep exports
  private/short-lived; never restart or alter the browser for auth.
- For implementation, [reuse proven work](https://github.com/Xon333/fleet-foundation/blob/main/docs/reference/execution/README.md#reuse-first) and research gaps. Record
  source/revision/license. Do not copy GPL code into MIT.
- Keep `Cargo.lock`/target pins; avoid unrelated upgrades; keep desktop buildable.

## Verification

```sh
cargo fmt --all --check
cargo clippy --locked --no-default-features --features menubar --lib -- -D warnings
cargo test --locked --release --no-default-features --features menubar --lib
```

Build/smoke scripts own packaging; CI owns optional desktop. Builds do not prove
browser/Keychain, audible transitions, mutations or memory. Prose needs meaning/
link checks. `README.md` owns install/use; `docs/MACOS.md` architecture;
`docs/CURRENT.md` results.
