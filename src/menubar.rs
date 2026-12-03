//! Renderer-free front end. Swift owns one NSStatusItem; this bridge owns the
//! existing Rust backend. JSON crosses an in-process C boundary, never a server.
//! The CLI claims the instance before AppKit starts. Swift runs the bridge on a
//! serial queue and delivers snapshots on its main run loop.

use std::collections::HashMap;
use std::ffi::{CStr, CString, c_char};
use std::fs::File;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::PathBuf;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use anyhow::{Context, Result, bail};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::backend::{Backend, Command, Event, PlaybackFailure, Transport};
use crate::model::{Account, Item, LikeStatus, Page, PlaybackPhase, Target};
use crate::parse::More;
use crate::paths::Paths;
use crate::single_instance::{self, Message};

const LIBRARY: &str = "FEmusic_liked_playlists";
const MAX_PAGES: usize = 8;
const MAX_ROWS: usize = 1000;

// A serial DispatchQueue can change OS threads between calls.
static BRIDGE: Mutex<Option<Bridge>> = Mutex::new(None);

enum Bridge {
    Starting {
        instance: Instance,
        messages: std::sync::mpsc::Receiver<Message>,
        wake: extern "C" fn(),
    },
    Ready(Box<Core>),
}

struct Instance {
    #[cfg(target_os = "macos")]
    session: crate::platform::SessionFiles,
    runtime: PathBuf,
    // Release the lock after cleaning up the listener and session exports.
    _lock: File,
}

impl Drop for Instance {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(self.runtime.join("ytfast.sock"));
    }
}

/// No artwork, rich text, or renderer resources enter a native menu.
#[derive(Clone, Debug, Default, Serialize)]
struct MenuRow {
    title: String,
    subtitle: String,
    play: Option<String>,
    browse: Option<String>,
    video: Option<String>,
    editable: Option<String>,
}

impl MenuRow {
    fn from_item(item: Item) -> Self {
        let encode = |t: &Target| serde_json::to_string(t).ok();
        let play = item
            .play
            .as_ref()
            .or_else(|| {
                item.target
                    .as_ref()
                    .filter(|t| matches!(t, Target::Watch { .. }))
            })
            .and_then(encode)
            .or_else(|| {
                item.track.as_ref().and_then(|t| {
                    encode(&Target::Watch {
                        video_id: Some(t.video_id.clone()),
                        playlist_id: None,
                        params: None,
                    })
                })
            });
        Self {
            title: item.title,
            subtitle: item.subtitle.iter().map(|r| r.text.as_str()).collect(),
            browse: item
                .target
                .as_ref()
                .filter(|t| !matches!(t, Target::Watch { .. }))
                .and_then(encode),
            play,
            video: item.track.map(|t| t.video_id),
            editable: item.editable,
        }
    }
}

#[derive(Clone, Debug, Default, Serialize)]
struct MenuPage {
    key: String,
    target: String,
    title: String,
    rows: Vec<MenuRow>,
    play: Option<String>,
    loading: bool,
    more: bool,
    message: Option<String>,
}

#[derive(Serialize)]
struct MenuTrack {
    id: String,
    title: String,
    artist: String,
}

#[derive(Serialize)]
struct MenuProfile<'a> {
    id: &'a str,
    label: &'a str,
}

/// Borrow the catalogue until its single serialization into the FFI buffer.
/// Building an owned JSON tree here would duplicate every loaded row before
/// Swift decodes the same catalogue on the other side of this boundary.
#[derive(Serialize)]
struct MenuSnapshot<'a> {
    track: Option<MenuTrack>,
    playing: bool,
    loading: bool,
    pending_selection: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    playback_phase: Option<PlaybackPhase>,
    position: f64,
    duration: f64,
    volume: f64,
    shuffle: bool,
    format: Option<&'a str>,
    source: Option<&'a str>,
    normalize: bool,
    signed_in: bool,
    account_checking: bool,
    account_unverified: bool,
    account: String,
    profile: Option<&'a str>,
    profiles: Vec<MenuProfile<'a>>,
    pages: Option<Vec<&'a MenuPage>>,
    notice: Option<&'a str>,
    error: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    setup_error: Option<&'a crate::platform::SetupError>,
    #[serde(skip_serializing_if = "Option::is_none")]
    playback_error: Option<&'a str>,
    adding: bool,
    show: bool,
    quit: bool,
}

struct Continuation {
    token: String,
    shelf: Option<usize>,
}

struct PageEntry {
    target: Target,
    seq: u64,
    touched: Instant,
    fetched: Option<Instant>,
    page: MenuPage,
    tokens: Vec<Continuation>,
    pending: Option<String>,
}

impl PageEntry {
    fn new(target: Target, seq: u64) -> Self {
        Self {
            page: MenuPage {
                key: target.key(),
                target: serde_json::to_string(&target).unwrap_or_default(),
                loading: true,
                ..Default::default()
            },
            target,
            seq,
            touched: Instant::now(),
            fetched: None,
            tokens: vec![],
            pending: None,
        }
    }

    fn refresh(&mut self, seq: u64) {
        self.seq = seq;
        self.touched = Instant::now();
        self.page.loading = true;
        self.page.message = None;
        self.pending = None;
    }

    fn replace(&mut self, page: Page, cached: bool) {
        self.page.rows.clear();
        self.tokens.clear();
        self.page.title.clear();
        self.page.play = None;
        if let Some(h) = page.header {
            self.page.title = h.title;
            self.page.play = h.play.and_then(|t| serde_json::to_string(&t).ok());
        }
        self.page.message = page.message;
        for (index, shelf) in page.shelves.into_iter().enumerate() {
            self.append_rows(shelf.items);
            if let Some(token) = shelf.continuation {
                self.tokens.push(Continuation {
                    token,
                    shelf: Some(index),
                });
            }
        }
        if let Some(token) = page.continuation {
            self.tokens.push(Continuation { token, shelf: None });
        }
        if !cached {
            self.fetched = Some(Instant::now());
        }
        self.page.loading = cached;
        self.pending = None;
        self.finish();
    }

    fn append_rows(&mut self, items: Vec<Item>) {
        let remaining = MAX_ROWS - self.page.rows.len();
        self.page
            .rows
            .extend(items.into_iter().take(remaining).map(MenuRow::from_item));
    }

    fn finish(&mut self) {
        if self.page.rows.len() >= MAX_ROWS {
            self.tokens.clear();
            self.page.message =
                Some("Showing the first 1,000 entries. Open YouTube Music for the rest.".into());
        }
        self.page.more = !self.tokens.is_empty();
    }

    fn accept_more(&mut self, token: &str, more: More) -> bool {
        if self.pending.as_deref() != Some(token) {
            return false;
        }
        let Some(index) = self.tokens.iter().position(|c| c.token == token) else {
            return false;
        };
        let old = self.tokens.remove(index);
        match more {
            More::Items { items, next } => {
                self.append_rows(items);
                if let Some(token) = next {
                    self.tokens.push(Continuation {
                        token,
                        shelf: old.shelf,
                    });
                }
            }
            More::Shelves { shelves, next } => {
                for shelf in shelves {
                    self.append_rows(shelf.items);
                    if let Some(token) = shelf.continuation {
                        self.tokens.push(Continuation {
                            token,
                            shelf: old.shelf,
                        });
                    }
                }
                if let Some(token) = next {
                    self.tokens.push(Continuation { token, shelf: None });
                }
            }
        }
        self.pending = None;
        self.page.loading = false;
        self.finish();
        true
    }
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
enum Request {
    Poll,
    Popover {
        visible: bool,
    },
    Collapse,
    Browse {
        target: String,
        #[serde(default)]
        force: bool,
    },
    More {
        key: String,
    },
    Play {
        target: String,
        #[serde(default)]
        source: Option<String>,
        #[serde(default)]
        collection: bool,
    },
    Transport {
        action: String,
        video: Option<String>,
    },
    Shuffle {
        enabled: Option<bool>,
    },
    Volume {
        value: f64,
    },
    Normalize {
        enabled: bool,
    },
    Seek {
        value: f64,
        video: Option<String>,
    },
    Add {
        playlist: String,
        video: String,
    },
    Profile {
        id: String,
    },
    Reconnect,
    Dismiss,
    Quit,
}

struct Core {
    backend: Backend,
    messages: std::sync::mpsc::Receiver<Message>,
    _instance: Instance,
    account: Account,
    profiles: Vec<crate::auth::Profile>,
    profile: Option<String>,
    pages: HashMap<String, PageEntry>,
    seq: u64,
    visible: VisiblePage,
    notice: Option<String>,
    error: Option<String>,
    playback_failure: Option<PlaybackFailure>,
    pending_add: Option<u64>,
    quit: bool,
    show: bool,
}

impl Core {
    fn browse(&mut self, target: Target, force: bool) {
        let key = target.key();
        if let Some(entry) = self.pages.get_mut(&key) {
            entry.touched = Instant::now();
            if entry.page.loading
                || (!force
                    && entry
                        .fetched
                        .is_some_and(|at| at.elapsed() < Duration::from_secs(300)))
            {
                return;
            }
        }
        if !self.pages.contains_key(&key) && self.pages.len() >= MAX_PAGES {
            // Keep the playlist index: add-to-playlist validates against this page.
            let library_key = Target::browse(LIBRARY).key();
            let oldest = self
                .pages
                .iter()
                .filter(|(k, _)| **k != library_key)
                .min_by_key(|(_, v)| v.touched)
                .map(|(k, _)| k.clone());
            if let Some(key) = oldest {
                self.pages.remove(&key);
            }
        }
        self.seq += 1;
        self.visible.changed(&key);
        if let Some(entry) = self.pages.get_mut(&key) {
            entry.refresh(self.seq);
        } else {
            self.pages
                .insert(key, PageEntry::new(target.clone(), self.seq));
        }
        self.backend.send(Command::Page {
            target,
            seq: self.seq,
        });
    }

    fn transport(&self, action: &str, video: Option<String>) -> Result<()> {
        let command = match action {
            "play" => Command::Transport {
                action: Transport::Play,
                video,
            },
            "pause" => Command::Transport {
                action: Transport::Pause,
                video,
            },
            "toggle" => Command::TogglePause,
            "next" => Command::Next,
            "previous" => Command::Previous,
            _ => bail!("Unknown playback command"),
        };
        self.backend.send(command);
        Ok(())
    }

    fn request(&mut self, request: Request) -> Result<()> {
        match request {
            Request::Poll => {}
            Request::Popover { visible } => {
                self.backend.send(Command::NativePopoverVisible(visible));
                if !visible {
                    self.visible = VisiblePage::select(None);
                }
            }
            Request::Collapse => self.visible = VisiblePage::select(None),
            Request::Browse { target, force } => {
                if !matches!(self.account, Account::SignedIn { .. }) {
                    bail!("Reconnect to load your library");
                }
                let target: Target =
                    serde_json::from_str(&target).context("Invalid library target")?;
                if matches!(target, Target::Watch { .. }) {
                    bail!("Expected a library page");
                }
                self.visible.open(target.key());
                self.browse(target, force);
            }
            Request::More { key } => {
                let entry = self.pages.get_mut(&key).context("Open the library again")?;
                if entry.page.loading {
                    return Ok(());
                }
                if let Some(next) = entry.tokens.first() {
                    entry.pending = Some(next.token.clone());
                    entry.page.loading = true;
                    self.visible.changed(&key);
                    self.backend.send(Command::More {
                        key,
                        token: next.token.clone(),
                        search: matches!(&entry.target, Target::Search { .. }),
                        shelf: next.shelf,
                    });
                }
            }
            Request::Play {
                target,
                source,
                collection,
            } => {
                let target: Target =
                    serde_json::from_str(&target).context("Invalid playback target")?;
                if !matches!(target, Target::Watch { .. }) {
                    bail!("Open this playlist and choose Play");
                }
                self.error = None;
                self.playback_failure = None;
                let source =
                    source.map(|s| s.chars().filter(|c| !c.is_control()).take(160).collect());
                self.backend.send(Command::PlayNative {
                    target,
                    source,
                    collection,
                });
            }
            Request::Transport { action, video } => self.transport(&action, video)?,
            Request::Shuffle { enabled } => self
                .backend
                .send(enabled.map_or(Command::ToggleShuffle, Command::SetShuffle)),
            Request::Volume { value } => {
                if !value.is_finite() {
                    bail!("Invalid volume");
                }
                self.backend.send(Command::Volume(value.clamp(0.0, 100.0)));
            }
            Request::Normalize { enabled } => self.backend.send(Command::Normalize(enabled)),
            Request::Seek { value, video } => {
                if !value.is_finite() {
                    bail!("Invalid position");
                }
                self.backend.send(Command::Transport {
                    action: Transport::Seek(value),
                    video,
                });
            }
            Request::Add { playlist, video } => {
                if !matches!(self.account, Account::SignedIn { .. }) {
                    bail!("Reconnect before adding a song");
                }
                if self.pending_add.is_some() {
                    bail!("A song is already being added");
                }
                if !valid_video(&video) {
                    bail!("Invalid song");
                }
                let owned = self
                    .pages
                    .get(&Target::browse(LIBRARY).key())
                    .is_some_and(|entry| {
                        entry
                            .page
                            .rows
                            .iter()
                            .any(|row| row.editable.as_deref() == Some(playlist.as_str()))
                    });
                if !owned {
                    bail!("Refresh Playlists to choose one you can edit");
                }
                self.seq += 1;
                self.pending_add = Some(self.seq);
                self.error = None;
                self.notice = Some("Adding song…".into());
                self.backend.send(Command::AccountEdit {
                    op: self.seq,
                    edit: crate::account::Edit::Add {
                        playlist_id: playlist.clone(),
                        video_ids: vec![video],
                    },
                    refresh: vec![Target::browse(format!("VL{playlist}"))],
                });
            }
            Request::Profile { id } => {
                if !self.profiles.iter().any(|p| p.id == id) {
                    bail!("That browser profile is unavailable");
                }
                self.clear_account();
                self.backend.send(Command::UseProfile(id));
            }
            Request::Reconnect => {
                self.clear_account();
                self.backend.send(Command::Reconnect);
            }
            Request::Dismiss => {
                self.playback_failure = None;
                self.error = None;
                self.notice = None;
            }
            Request::Quit => self.quit = true,
        }
        Ok(())
    }

    fn clear_account(&mut self) {
        self.account = Account::Checking;
        self.pages.clear();
        self.visible = VisiblePage::select(None);
        self.pending_add = None;
        self.playback_failure = None;
        self.notice = None;
        self.error = None;
    }

    fn poll(&mut self) {
        // Drain messages already delivered; never wait on network or audio I/O here.
        while let Ok(message) = self.messages.try_recv() {
            match message {
                Message::Show => self.show = true,
                Message::Quit => self.quit = true,
                Message::Toggle => {
                    let _ = self.transport("toggle", None);
                }
                Message::Play => {
                    let _ = self.transport("play", None);
                }
                Message::Pause => {
                    let _ = self.transport("pause", None);
                }
                Message::Next => {
                    let _ = self.transport("next", None);
                }
                Message::Previous => {
                    let _ = self.transport("previous", None);
                }
                Message::Open(link) => {
                    if let Some(target) = crate::links::target_from_link(&link) {
                        if matches!(target, Target::Watch { .. }) {
                            self.backend.send(Command::PlayTarget(target));
                        } else {
                            self.browse(target, false);
                            self.show = true;
                        }
                    }
                }
                Message::Like => {
                    let now = self.backend.now.borrow();
                    if let Some(track) = now
                        .track()
                        .filter(|_| matches!(self.account, Account::SignedIn { .. }))
                    {
                        self.backend.send(Command::AccountEdit {
                            op: 0,
                            edit: crate::account::Edit::Rate {
                                video_id: track.video_id.clone(),
                                status: if track.like == Some(LikeStatus::Like) {
                                    LikeStatus::Indifferent
                                } else {
                                    LikeStatus::Like
                                },
                            },
                            refresh: vec![],
                        });
                    }
                }
                Message::ReloadThemes => {}
            }
        }
        while let Ok(event) = self.backend.events.try_recv() {
            match event {
                Event::Account(account) => {
                    if !matches!(account, Account::SignedIn { .. })
                        || matches!(self.account, Account::Checking)
                    {
                        // A settled attempt also clears temporary playback
                        // feedback raised while the connection was pending.
                        self.clear_account();
                    }
                    self.account = account;
                }
                Event::Profiles { list, current } => {
                    self.profiles = list;
                    self.profile = current;
                }
                // The backend validates the active account scope before publishing
                // snapshots. Keep them usable while the fresh request is in flight.
                Event::Page {
                    key,
                    seq,
                    result,
                    cached,
                } => {
                    if let Some(entry) = self.pages.get_mut(&key).filter(|e| e.seq == seq) {
                        match result {
                            Ok(page) => {
                                // A late disk read must never overwrite a fresh reply.
                                if !cached || entry.fetched.is_none() {
                                    entry.replace(*page, cached);
                                }
                            }
                            Err(error) => {
                                entry.page.loading = false;
                                entry.page.message = Some(error);
                            }
                        }
                        self.visible.changed(&key);
                    }
                }
                Event::More {
                    key, token, result, ..
                } => {
                    if let Some(entry) = self
                        .pages
                        .get_mut(&key)
                        .filter(|e| e.pending.as_deref() == Some(token.as_str()))
                    {
                        match result {
                            Ok(more) => {
                                entry.accept_more(&token, more);
                            }
                            Err(error) => {
                                entry.pending = None;
                                entry.page.loading = false;
                                entry.page.message = Some(error);
                            }
                        }
                        self.visible.changed(&key);
                    }
                }
                Event::AccountEdited { op, result } if self.pending_add == Some(op) => {
                    self.pending_add = None;
                    self.notice = None;
                    match result {
                        Ok(_) => {
                            self.error = None;
                            self.notice = Some("Added to playlist".into());
                        }
                        Err(crate::account::Failure::AlreadyInPlaylist) => {
                            self.notice = Some("Already in this playlist".into())
                        }
                        Err(crate::account::Failure::SignedOut) => {
                            self.error = Some("Reconnect, then add the song again".into())
                        }
                        Err(crate::account::Failure::Offline) => {
                            self.error = Some("Offline. The song was not added".into())
                        }
                        Err(crate::account::Failure::Refused(message)) => {
                            self.error = Some(message)
                        }
                    }
                }
                Event::AccountRefresh(targets) => {
                    for target in targets {
                        if self.pages.contains_key(&target.key()) {
                            self.browse(target, true);
                        }
                    }
                }
                Event::PlaybackFailed(failure) => self.playback_failure = Some(failure),
                Event::Playback(playback) if playback.loading || playback.playing => {
                    self.playback_failure = None;
                }
                Event::Error(error) => self.error = Some(error),
                _ => {}
            }
        }
    }

    fn snapshot(&mut self) -> Result<String> {
        let now = self.backend.now.borrow();
        let pb = now.playback.clone();
        let track = now.track().map(|t| MenuTrack {
            id: t.video_id.clone(),
            title: t.title.clone(),
            artist: t.artist_line(),
        });
        // The worker can publish transport updates while we serialize a page.
        drop(now);
        let (signed_in, status) = match &self.account {
            Account::Checking => (false, "Connecting…".to_owned()),
            Account::SignedIn { name, source, .. } => (true, format!("{name} · {source}")),
            Account::SignedOut { reason } | Account::Unverified { reason } => {
                (false, reason.clone())
            }
        };
        let pages = self.visible.take(&self.pages);
        Ok(serde_json::to_string(&MenuSnapshot {
            track,
            playing: pb.playing,
            loading: pb.loading,
            pending_selection: pb.pending_selection,
            playback_phase: pb.phase,
            position: pb.position,
            duration: pb.duration,
            volume: pb.volume,
            shuffle: pb.shuffle,
            format: pb.format.as_deref(),
            source: pb.source.as_deref(),
            normalize: pb.normalize,
            signed_in,
            account_checking: matches!(self.account, Account::Checking),
            account_unverified: matches!(self.account, Account::Unverified { .. }),
            account: status,
            profile: self.profile.as_deref(),
            profiles: self
                .profiles
                .iter()
                .map(|p| MenuProfile {
                    id: &p.id,
                    label: &p.label,
                })
                .collect(),
            pages,
            notice: self.notice.as_deref(),
            error: self
                .error
                .as_deref()
                .or_else(|| self.playback_failure.as_ref().map(PlaybackFailure::message)),
            playback_error: match &self.playback_failure {
                Some(PlaybackFailure::Message(error)) => Some(error),
                _ => None,
            },
            setup_error: match &self.playback_failure {
                Some(PlaybackFailure::Setup(error)) => Some(error),
                _ => None,
            },
            adding: self.pending_add.is_some(),
            show: std::mem::take(&mut self.show),
            quit: self.quit,
        })?)
    }
}

/// Keep the current page subscribed while other requests fill the cache.
struct VisiblePage {
    key: Option<String>,
    dirty: bool,
}

impl VisiblePage {
    fn select(key: Option<String>) -> Self {
        Self { key, dirty: true }
    }

    fn changed(&mut self, key: &str) {
        self.dirty |= self.key.as_deref() == Some(key);
    }

    fn open(&mut self, key: String) {
        if self.key.as_ref() != Some(&key) {
            *self = Self::select(Some(key));
        }
    }

    fn take<'a>(&mut self, pages: &'a HashMap<String, PageEntry>) -> Option<Vec<&'a MenuPage>> {
        std::mem::take(&mut self.dirty).then(|| {
            self.key
                .as_ref()
                .and_then(|key| pages.get(key))
                .map(|entry| vec![&entry.page])
                .unwrap_or_default()
        })
    }
}

fn valid_video(id: &str) -> bool {
    id.len() == 11
        && id
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || c == b'_' || c == b'-')
}

fn ffi_result(f: impl FnOnce() -> Result<Value>) -> *mut c_char {
    ffi_encoded_result(|| Ok(f()?.to_string()))
}

fn ffi_encoded_result(f: impl FnOnce() -> Result<String>) -> *mut c_char {
    let text = match catch_unwind(AssertUnwindSafe(f)) {
        Ok(Ok(text)) => text,
        Ok(Err(error)) => json!({"fatal":format!("{error:#}")}).to_string(),
        Err(_) => {
            json!({"fatal":"YTfast encountered an internal error. Quit and reopen it."}).to_string()
        }
    };
    CString::new(text)
        .expect("JSON has no literal NUL")
        .into_raw()
}

/// Forward a CLI command or claim the instance before starting AppKit.
/// `wake` must remain callable until shutdown;
/// it may run on any worker thread and must only enqueue nonblocking UI work.
#[unsafe(no_mangle)]
pub extern "C" fn ytfast_claim(wake: extern "C" fn()) -> *mut c_char {
    ffi_result(|| {
        let args: Vec<String> = std::env::args().skip(1).collect();
        if matches!(
            args.first().map(String::as_str),
            Some("--help" | "-h" | "help")
        ) {
            return Ok(
                json!({"exit":0,"message":"YTfast menu bar: show | play | pause | toggle | next | previous | open <YouTube link> | quit"}),
            );
        }
        let message = args
            .first()
            .map(|word| {
                Message::parse(word, args.get(1).map(String::as_str))
                    .context("Unknown command. Use --help")
            })
            .transpose()?;
        // A second bare launch reopens the player. A first bare launch stays
        // in the menu bar, while an explicit cold `show` opens it.
        let forwarded = message.as_ref().unwrap_or(&Message::Show);
        let runtime = Paths::runtime_dir()?;
        let notify = || match single_instance::notify(&runtime, forwarded) {
            Ok(false) => None,
            Ok(true) => Some(json!({"exit":0})),
            Err(error) => Some(
                json!({"exit":1,"message":format!("YTfast could not confirm delivery: {error}")}),
            ),
        };
        if let Some(result) = notify() {
            return Ok(result);
        }
        let Some(lock) = crate::platform::instance_lock(&runtime)? else {
            // A first launch may be between acquiring the lock and binding its socket.
            for _ in 0..20 {
                std::thread::sleep(Duration::from_millis(50));
                if let Some(result) = notify() {
                    return Ok(result);
                }
            }
            return Ok(
                json!({"exit":1,"message":"YTfast is starting but has not accepted the command. Try again shortly."}),
            );
        };
        if !matches!(forwarded, Message::Show | Message::Open(_)) {
            return Ok(json!({"exit":1,"message":"YTfast isn't running"}));
        }
        let (sender, messages) = std::sync::mpsc::channel();
        let show = message == Some(Message::Show);
        // UI-only startup intent need not wait for disk-backed player state.
        if let Some(open @ Message::Open(_)) = message {
            sender.send(open)?;
        }
        single_instance::listen(&runtime, move |message| {
            if sender.send(message).is_ok() {
                wake();
            }
        })?;
        let instance = Instance {
            #[cfg(target_os = "macos")]
            session: crate::platform::SessionFiles(runtime.clone()),
            runtime,
            _lock: lock,
        };
        *BRIDGE
            .lock()
            .map_err(|_| anyhow::anyhow!("Bridge unavailable"))? = Some(Bridge::Starting {
            instance,
            messages,
            wake,
        });
        Ok(json!({"ready":true, "show":show}))
    })
}

/// Initialize disk-backed state on the serial bridge queue.
#[unsafe(no_mangle)]
pub extern "C" fn ytfast_start() -> *mut c_char {
    ffi_result(|| {
        let mut slot = BRIDGE
            .lock()
            .map_err(|_| anyhow::anyhow!("Bridge unavailable"))?;
        let Some(Bridge::Starting {
            instance,
            messages,
            wake,
        }) = slot.take_if(|entry| matches!(entry, Bridge::Starting { .. }))
        else {
            bail!("YTfast has not claimed startup");
        };
        #[cfg(target_os = "macos")]
        instance.session.clear();
        let paths = Paths::with_runtime(instance.runtime.clone())?;
        fastframe_log::Logging::new("ytfast", env!("CARGO_PKG_VERSION"))
            .filter("ytfast=info,warn")
            .file(paths.cache.join("ytfast.log"))
            .init()
            .map_err(|e| anyhow::anyhow!("Logging: {e}"))?;
        let backend = Backend::start(paths, move || wake())?;
        backend.send(Command::NativePopoverVisible(false));
        *slot = Some(Bridge::Ready(Box::new(Core {
            backend,
            messages,
            _instance: instance,
            account: Account::Checking,
            profiles: vec![],
            profile: None,
            pages: HashMap::new(),
            seq: 0,
            visible: VisiblePage::select(None),
            notice: None,
            error: None,
            playback_failure: None,
            pending_add: None,
            show: false,
            quit: false,
        })));
        Ok(json!({"ready":true}))
    })
}

/// Run a menu command on the serial bridge queue and return the current snapshot.
/// # Safety
/// `text` must point to a valid NUL-terminated UTF-8 string, at most 64 KiB.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ytfast_call(text: *const c_char) -> *mut c_char {
    ffi_encoded_result(|| {
        if text.is_null() {
            bail!("Missing command");
        }
        // SAFETY: the Swift caller passes a withCString buffer for this call.
        let text = unsafe { CStr::from_ptr(text) }.to_str()?;
        if text.len() > 65536 {
            bail!("Command is too long");
        }
        let request: Request = serde_json::from_str(text)?;
        let mut slot = BRIDGE
            .lock()
            .map_err(|_| anyhow::anyhow!("Bridge unavailable"))?;
        let Some(Bridge::Ready(core)) = slot.as_mut() else {
            bail!("YTfast is not running")
        };
        core.poll();
        if let Err(error) = core.request(request) {
            core.error = Some(format!("{error:#}"));
        }
        core.snapshot()
    })
}

/// Release only a string returned by this bridge, exactly once.
/// # Safety
/// `text` must be null or an unfreed pointer returned by this bridge.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ytfast_free(text: *mut c_char) {
    if !text.is_null() {
        // SAFETY: allocation ownership is handed back by the Swift caller.
        drop(unsafe { CString::from_raw(text) });
    }
}

/// Stop workers before clearing session exports and releasing the instance lock.
#[unsafe(no_mangle)]
pub extern "C" fn ytfast_stop() {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if let Ok(mut slot) = BRIDGE.lock() {
            // Core drops its backend before Instance clears files and releases the lock.
            drop(slot.take());
        }
    }));
}

#[cfg(test)]
mod tests;
