use super::*;

const TRACK: &str = "fixture/recording";
const ENTRY: i64 = 7;
const OFFSET: f64 = 65.25;

type Commands = tokio::sync::mpsc::UnboundedReceiver<serde_json::Value>;

// The cache supplies the initial stream. After eviction, the fixture ID
// fails resolver input validation before it can launch yt-dlp.
async fn playing() -> (Worker, Scratch, Commands) {
    let (mut worker, dir) = worker();
    worker.state.autoplay = false;
    worker.remember_player(TRACK.into(), sound::PlayerInfo::default());
    cache_stream(&mut worker, &fixture_stream(TRACK).url);
    let (mpv, mut commands) = Mpv::test_ipc(ENTRY);
    worker.mpv = Some(mpv);
    worker
        .command(Command::PlayTracks {
            tracks: vec![track(TRACK)],
            start: 0,
        })
        .await;
    let message = worker.internal_rx.as_mut().unwrap().recv().await.unwrap();
    worker.internal(message).await;
    worker
        .mpv_event(MpvEvent::PlaybackRestart { entry: ENTRY })
        .await;
    worker.reported = true; // A synthetic track must never write listening history.
    property(&mut worker, "time-pos", json!(OFFSET)).await;
    assert_eq!(worker.state.position, OFFSET);
    assert!(worker.state.playing);
    assert_load(&mut commands, None);
    (worker, dir, commands)
}

fn cache_stream(worker: &mut Worker, url: &str) {
    let cache = json!({"scope": null, "streams": {TRACK: {
        "itag": 774, "url": url, "expires": resolver::now() + 3600
    }}});
    std::fs::write(worker.paths.runtime.join("streams.json"), cache.to_string()).unwrap();
    worker.resolver = Arc::new(Resolver::new(worker.paths.runtime.clone()));
}

async fn property(worker: &mut Worker, name: &str, data: serde_json::Value) {
    worker
        .mpv_event(MpvEvent::Property {
            entry: ENTRY,
            name: name.into(),
            data,
        })
        .await;
}

async fn stream_error(worker: &mut Worker) {
    worker
        .mpv_event(MpvEvent::EndFile {
            entry: ENTRY,
            reason: "error".into(),
            error: Some("fixture stream closed".into()),
        })
        .await;
}

async fn control(worker: &mut Worker, action: Transport, video: Option<&str>) {
    worker
        .command(Command::Transport {
            action,
            video: video.map(str::to_owned),
        })
        .await;
}

async fn confirm_pause(worker: &mut Worker) {
    let reply = ControlReply::finish(&mut worker.pause_reply).await;
    worker.confirmed(reply);
}

async fn confirm_seek(worker: &mut Worker) {
    let reply = ControlReply::finish(&mut worker.seek_reply).await;
    worker.confirmed(reply);
}

#[tokio::test]
async fn a_missing_audio_reply_does_not_hold_the_next_control() {
    let (mut worker, _dir, _) = playing().await;
    let (mpv, mut received) = Mpv::test_ipc_with(|_| serde_json::Value::Null);
    worker.mpv = Some(mpv);
    tokio::time::timeout(Duration::from_secs(1), async {
        control(&mut worker, Transport::Pause, None).await;
        control(&mut worker, Transport::Seek(10.0), None).await;
        control(&mut worker, Transport::Play, None).await;
        assert_eq!(
            received.recv().await.unwrap(),
            json!(["set_property", "pause", true])
        );
        assert_eq!(
            received.recv().await.unwrap(),
            json!(["seek", 10.0, "absolute"])
        );
        assert_eq!(
            received.recv().await.unwrap(),
            json!(["set_property", "pause", false])
        );
        assert!(worker.state.playing);
    })
    .await
    .expect("all three writes precede an acknowledgment");
}

#[tokio::test]
async fn duplicate_and_delayed_media_controls_preserve_the_last_intent() {
    let (mut worker, _dir, mut commands) = playing().await;
    property(&mut worker, "paused-for-cache", json!(true)).await;
    control(&mut worker, Transport::Play, None).await;
    assert!(
        commands.try_recv().is_err(),
        "Play must not cancel buffering"
    );
    property(&mut worker, "paused-for-cache", json!(false)).await;

    for (action, paused) in [(Transport::Pause, true), (Transport::Play, false)] {
        control(&mut worker, action, None).await;
        let duplicate = if paused {
            Transport::Pause
        } else {
            Transport::Play
        };
        control(&mut worker, duplicate, None).await;
        confirm_pause(&mut worker).await;
        assert_eq!(
            commands.try_recv().unwrap(),
            json!(["set_property", "pause", paused])
        );
        assert!(
            commands.try_recv().is_err(),
            "only one pause mutation per change"
        );
        property(&mut worker, "pause", json!(!paused)).await;
        confirm_pause(&mut worker).await;
        assert_eq!(
            commands.try_recv().unwrap(),
            json!(["get_property", "pause"])
        );
        assert_eq!(
            worker.state.playing, !paused,
            "old observer must not reverse the UI"
        );
    }

    for action in [Transport::Pause, Transport::Seek(140.0)] {
        control(&mut worker, action, Some("old-track")).await;
    }
    assert!(
        commands.try_recv().is_err(),
        "a row or slider cannot control its successor"
    );
}

#[tokio::test]
async fn explicit_play_supersedes_a_pending_pause_observation() {
    let (mut worker, _dir, _) = playing().await;
    let (mpv, mut commands) = Mpv::test_ipc_with(|command| {
        if command[0] == "get_property" {
            serde_json::Value::Null
        } else {
            json!({"error":"success"})
        }
    });
    worker.mpv = Some(mpv);
    property(&mut worker, "pause", json!(true)).await;
    assert!(
        worker.pending_pause().is_some(),
        "confirm the unexpected observation"
    );
    tokio::select! {
        _ = ControlReply::finish(&mut worker.pause_reply) => panic!("readback must await its reply"),
        read = commands.recv() => assert_eq!(read.unwrap(), json!(["get_property", "pause"])),
    }
    control(&mut worker, Transport::Play, None).await;
    assert_eq!(
        commands.recv().await.unwrap(),
        json!(["set_property", "pause", false])
    );
    confirm_pause(&mut worker).await;
    assert!(worker.state.playing && worker.play_requested);
}

#[tokio::test]
async fn explicit_pause_cancels_the_first_selection_only_once() {
    let (mut worker, _dir) = worker();
    worker.pending_selection = Some(Selection {
        target: Target::Watch {
            video_id: Some(TRACK.into()),
            playlist_id: None,
            params: None,
        },
        source: None,
        collection: false,
    });
    worker.starting = true;
    worker.update_transport();
    let queue = tokio::spawn(std::future::pending::<()>());
    worker.queue_request = Some(queue.abort_handle());
    let initial = worker.epoch;
    control(&mut worker, Transport::Play, None).await;
    control(&mut worker, Transport::Pause, Some("replaced")).await;
    assert_eq!(worker.epoch, initial);
    control(&mut worker, Transport::Pause, Some(TRACK)).await;
    assert!(queue.await.unwrap_err().is_cancelled());
    assert!(!worker.state.loading && worker.state.pending_selection);
    assert!(
        worker.current().is_none(),
        "Play remains available without a queue"
    );
    let cancelled = worker.epoch;
    control(&mut worker, Transport::Pause, None).await;
    assert_eq!(worker.epoch, cancelled);
    assert!(worker.queue_request.is_none());
}

#[tokio::test]
async fn failed_pause_uses_mpv_state_and_keeps_retry_available() {
    for actual_pause in [Some(false), Some(true), None] {
        let (mut worker, _dir, _) = playing().await;
        let (mpv, mut commands) = Mpv::test_ipc_with(move |command| {
            if command[0] == "get_property" {
                json!({"error":"success", "data":actual_pause})
            } else {
                json!({"error":"command error"})
            }
        });
        worker.mpv = Some(mpv);
        let (tx, events) = std::sync::mpsc::channel();
        worker.sink.tx = tx;
        control(&mut worker, Transport::Pause, None).await;
        confirm_pause(&mut worker).await;
        let paused = actual_pause.unwrap_or(false);
        assert_eq!(worker.state.playing, !paused);
        assert_eq!(worker.play_requested, actual_pause == Some(false));
        assert_eq!(
            events
                .try_iter()
                .any(|e| matches!(e, Event::Error(message) if message.contains("pause"))),
            actual_pause != Some(true)
        );
        assert_eq!(
            commands.try_recv().unwrap(),
            json!(["set_property", "pause", true])
        );
        assert_eq!(
            commands.try_recv().unwrap(),
            json!(["get_property", "pause"])
        );
        let (mpv, mut retry) = Mpv::test_ipc(ENTRY);
        worker.mpv = Some(mpv);
        let action = if paused {
            Transport::Play
        } else {
            Transport::Pause
        };
        control(&mut worker, action, None).await;
        assert_eq!(
            retry.recv().await.unwrap(),
            json!(["set_property", "pause", !paused])
        );
    }
}

#[tokio::test]
async fn disconnected_controls_keep_the_last_intent_in_both_exit_orders() {
    for wanted in [false, true] {
        for exited_first in [false, true] {
            let (mut worker, _dir, _) = playing().await;
            if wanted {
                control(&mut worker, Transport::Pause, None).await;
                confirm_pause(&mut worker).await;
            }
            worker.mpv.as_ref().unwrap().disconnect_for_test().await;
            control(
                &mut worker,
                if wanted {
                    Transport::Play
                } else {
                    Transport::Pause
                },
                None,
            )
            .await;
            if exited_first {
                worker.mpv_event(MpvEvent::Died).await;
            }
            confirm_pause(&mut worker).await;
            if !exited_first {
                worker.mpv_event(MpvEvent::Died).await;
            }
            assert_eq!(worker.play_requested, wanted);
            assert_eq!(worker.resolving.is_some(), wanted);
            worker.cancel_resolution();
        }
    }
}

#[tokio::test]
async fn account_check_keeps_the_loaded_entries_failed_pause_and_retry() {
    let (mut worker, _dir, _) = playing().await;
    let (mpv, mut commands) = Mpv::test_ipc_with(|command| {
        if command[0] == "set_property" {
            return json!({"error":"command error"});
        }
        let data = match command[1].as_str() {
            Some("playlist/0/id") => json!(ENTRY),
            Some("pause") => json!(false),
            _ => serde_json::Value::Null,
        };
        json!({"error":"success", "data":data})
    });
    worker.mpv = Some(mpv);
    control(&mut worker, Transport::Pause, None).await;
    worker.begin_account_check().await;
    assert_eq!(worker.current_entry, Some(ENTRY));
    confirm_pause(&mut worker).await;
    assert!(worker.state.playing);
    control(&mut worker, Transport::Pause, None).await;
    confirm_pause(&mut worker).await;
    let mut attempts = 0;
    while let Ok(command) = commands.try_recv() {
        if command == json!(["set_property", "pause", true]) {
            attempts += 1;
        }
    }
    assert_eq!(attempts, 2);
}

#[tokio::test]
async fn rejected_initial_unpause_parks_the_track_for_retry() {
    let (mut worker, _dir) = worker();
    worker.set_queue(vec![track(TRACK)], 0);
    worker.starting = true;
    worker.play_requested = true;
    let (mpv, _) = Mpv::test_ipc_with(|command| match command[0].as_str() {
        Some("loadfile") => json!({"error":"success", "data":{"playlist_entry_id":ENTRY}}),
        Some("set_property") => json!({"error":"command error"}),
        Some("get_property") => json!({"error":"success", "data":true}),
        _ => json!({"error":"success"}),
    });
    worker.mpv = Some(mpv.clone());
    let (tx, events) = std::sync::mpsc::channel();
    worker.sink.tx = tx;
    resolved(&mut worker, mpv).await;
    assert!(!worker.state.loading && !worker.state.playing && !worker.play_requested);
    assert_eq!(worker.current().unwrap().video_id, TRACK);
    assert!(
        events
            .try_iter()
            .any(|e| matches!(e, Event::Error(message) if message.contains("start playback")))
    );
}

#[tokio::test]
async fn failed_seek_publishes_the_current_files_confirmed_position() {
    for (read_entry, observed, expected) in [
        (ENTRY, None, 83.5),
        (ENTRY + 1, None, OFFSET),
        (ENTRY, Some(93.0), 93.0),
    ] {
        let (mut worker, _dir, _) = playing().await;
        let (mpv, _) = Mpv::test_ipc_with(move |command| {
            if command[0] == "seek" {
                return json!({"error":"command error"});
            }
            let data = match command[1].as_str().unwrap() {
                "playlist/0/id" => json!(read_entry),
                "playlist/0/playing" => json!(true),
                "time-pos" => json!(83.5),
                name => panic!("unexpected property {name}"),
            };
            json!({"error":"success", "data":data})
        });
        worker.mpv = Some(mpv);
        let (tx, events) = std::sync::mpsc::channel();
        worker.sink.tx = tx;
        control(&mut worker, Transport::Seek(140.0), Some(TRACK)).await;
        if let Some(position) = observed {
            property(&mut worker, "time-pos", json!(position)).await;
        }
        confirm_seek(&mut worker).await;
        assert_eq!(worker.state.position, expected);
        let events: Vec<_> = events.try_iter().collect();
        assert!(
            events
                .iter()
                .any(|e| matches!(e, Event::Playback(pb) if pb.position == expected))
        );
        assert!(
            events
                .iter()
                .any(|e| matches!(e, Event::Error(message) if message.contains("seek")))
        );
    }
}

// Deliver a deterministic completion at the worker boundary. No resolver or
// audio process is needed to exercise the production loadfile command.
async fn resolved(worker: &mut Worker, player: Arc<Mpv>) {
    worker.cancel_resolution();
    worker
        .internal(Internal::Started {
            generation: worker.generation,
            result: Ok((fixture_stream(TRACK), player)),
        })
        .await;
}

fn assert_load(commands: &mut Commands, offset: Option<f64>) {
    let mut loads = Vec::new();
    while let Ok(command) = commands.try_recv() {
        if command[0] == "loadfile" {
            loads.push(command);
        }
    }
    assert_eq!(loads.len(), 1);
    assert_eq!(loads[0][1], fixture_stream(TRACK).url);
    let options = loads[0][4].as_str().unwrap();
    let start = options
        .split(',')
        .find(|option| option.starts_with("start="));
    let expected = offset.map(|value| {
        let value = format!("{value:.2}");
        format!("start=%{}%{value}", value.len())
    });
    assert_eq!(start, expected.as_deref());
}

#[cfg(feature = "menubar")]
#[tokio::test]
async fn closed_popover_limits_only_ordinary_position_updates() {
    let (mut worker, _dir) = worker();
    worker.current_entry = Some(ENTRY);
    worker.reported = true;
    worker.state.position = 4.0;
    worker.emit(true);
    worker.command(Command::NativePopoverVisible(false)).await;

    worker.last_emit = Instant::now() - Duration::from_millis(500);
    property(&mut worker, "time-pos", json!(4.5)).await;
    assert_eq!(worker.state.position, 4.5);
    assert_eq!(worker.sink.now.borrow().playback.position, 4.0);

    worker.command(Command::NativePopoverVisible(true)).await;
    assert_eq!(worker.sink.now.borrow().playback.position, 4.5);
    worker.last_emit = Instant::now() - Duration::from_millis(500);
    property(&mut worker, "time-pos", json!(5.0)).await;
    assert_eq!(worker.sink.now.borrow().playback.position, 5.0);

    worker.command(Command::NativePopoverVisible(false)).await;
    property(&mut worker, "time-pos", json!(40.0)).await;
    assert_eq!(worker.sink.now.borrow().playback.position, 40.0);
    worker.last_emit = Instant::now() - Duration::from_secs(1);
    property(&mut worker, "time-pos", json!(40.2)).await;
    assert_eq!(worker.sink.now.borrow().playback.position, 40.2);

    property(&mut worker, "time-pos", json!(40.3)).await;
    assert_eq!(worker.sink.now.borrow().playback.position, 40.2);
    property(&mut worker, "pause", json!(true)).await;
    assert_eq!(worker.sink.now.borrow().playback.position, 40.3);
}

#[tokio::test]
async fn fresh_stream_and_reconnection_resume_the_same_recording() {
    let (mut worker, _dir, mut commands) = playing().await;
    let player = worker.mpv.clone().unwrap();
    // An accepted seek has not yet produced a matching time-pos update.
    worker.seek(120.0).await;
    stream_error(&mut worker).await;
    assert!(worker.retried);
    resolved(&mut worker, player.clone()).await;
    assert_load(&mut commands, Some(OFFSET));

    // The replacement itself fails before its first playback-restart.
    stream_error(&mut worker).await;
    worker.cancel_resolution();
    let generation = worker.generation;
    worker
        .internal(Internal::Failed {
            generation,
            title: "fixture".into(),
            error: "offline".into(),
            online: false,
        })
        .await;
    assert!(worker.waiting_for_network);
    worker.internal(Internal::Online { generation }).await;
    resolved(&mut worker, player).await;
    assert_load(&mut commands, Some(OFFSET));
    assert_eq!(worker.current().unwrap().video_id, TRACK);
    assert!(worker.reported, "a retry is still the same listen");
}

#[tokio::test]
async fn death_during_buffering_or_seeking_resumes_once() {
    for name in ["paused-for-cache", "seeking"] {
        let (mut worker, _dir, _) = playing().await;
        property(&mut worker, name, json!(true)).await;
        assert!(worker.state.loading && !worker.state.playing);
        worker.mpv_event(MpvEvent::Died).await;
        assert!(worker.starting && worker.resolving.is_some());
        let (replacement, mut commands) = Mpv::test_ipc(ENTRY);
        resolved(&mut worker, replacement).await;
        assert_load(&mut commands, Some(OFFSET));

        worker.mpv_event(MpvEvent::Died).await;
        assert!(!worker.state.loading && worker.resolving.is_none());
        assert_eq!(worker.resume_at, Some(OFFSET));
    }
}

#[tokio::test]
async fn replaced_player_events_cannot_change_recovery_with_a_reused_entry_id() {
    let (mut worker, _dir, _) = playing().await;
    let retired = worker.mpv.as_ref().unwrap().serial();
    worker.deck_event(retired, MpvEvent::Died).await;

    let (replacement, mut commands) = Mpv::test_ipc(ENTRY);
    let active = replacement.serial();
    resolved(&mut worker, replacement).await;
    assert_load(&mut commands, Some(OFFSET));

    // Both players assigned ENTRY to their first file. Only the replacement's
    // restart may clear recovery and only its properties may update the clock.
    for serial in [retired, active] {
        worker
            .deck_event(serial, MpvEvent::PlaybackRestart { entry: ENTRY })
            .await;
        assert_eq!(worker.state.loading, serial == retired);
    }
    let position = |seconds| MpvEvent::Property {
        entry: ENTRY,
        name: "time-pos".into(),
        data: json!(seconds),
    };
    worker.deck_event(active, position(OFFSET + 2.0)).await;
    worker.deck_event(retired, position(0.0)).await;
    worker.deck_event(retired, MpvEvent::Died).await;
    assert_eq!(worker.state.position, OFFSET + 2.0);
    assert_eq!(worker.current().unwrap().video_id, TRACK);
    assert_eq!(worker.mpv.as_ref().unwrap().serial(), active);
    assert!(worker.state.playing && !worker.state.loading);
}

#[tokio::test]
async fn paused_failure_waits_for_play_at_the_saved_position() {
    for died in [true, false] {
        let (mut worker, _dir, _) = playing().await;
        worker.command(Command::TogglePause).await;
        // A property already queued before Pause must not reverse the request.
        property(&mut worker, "pause", json!(false)).await;
        if died {
            worker.mpv_event(MpvEvent::Died).await;
        } else {
            stream_error(&mut worker).await;
        }
        assert!(!worker.state.loading && !worker.state.playing);
        assert!(worker.resolving.is_none());
        assert_eq!(worker.state.position, OFFSET);
        worker.command(Command::TogglePause).await;
        let (replacement, mut commands) = Mpv::test_ipc(ENTRY);
        resolved(&mut worker, replacement).await;
        assert_load(&mut commands, Some(OFFSET));
    }
}

#[tokio::test]
async fn retired_recovery_cannot_load_after_a_new_command() {
    for action in ["pause", "next", "last-next", "account", "select", "sleep"] {
        let (mut worker, _dir, mut commands) = playing().await;
        let player = worker.mpv.clone().unwrap();
        stream_error(&mut worker).await;
        let stale = worker.generation;
        match action {
            "pause" => worker.command(Command::TogglePause).await,
            "next" => {
                // A second queue entry can have the same video ID.
                worker.queue.add_to_queue(worker.pos, vec![track(TRACK)]);
                worker.command(Command::Next).await;
                assert_eq!(worker.pos, Some(1));
            }
            "last-next" => worker.command(Command::Next).await,
            "account" => worker.begin_account_check().await,
            "sleep" => {
                worker.set_sleep(Some(Sleep::Minutes(0))).await;
                worker
                    .sleep_tick(worker.sleep_stamp.load(Ordering::SeqCst))
                    .await;
                assert!(!worker.state.loading);
            }
            "select" => {
                worker.remember_player("fixture/other".into(), sound::PlayerInfo::default());
                worker
                    .command(Command::PlayTracks {
                        tracks: vec![track("fixture/other")],
                        start: 0,
                    })
                    .await;
            }
            _ => unreachable!(),
        }
        let current = worker.generation;
        assert_ne!(stale, current, "{action}");
        worker
            .internal(Internal::Online { generation: stale })
            .await;
        worker
            .internal(Internal::Started {
                generation: stale,
                result: Ok((fixture_stream(TRACK), player)),
            })
            .await;
        assert_eq!(worker.generation, current);
        while let Ok(command) = commands.try_recv() {
            assert_ne!(command[0], "loadfile", "{action}");
        }
        worker.cancel_resolution();
    }
}

#[tokio::test]
async fn recovery_clamps_the_offset_and_skips_unusable_timelines() {
    for (seekable, partial, duration, position, expected) in [
        (true, false, 100.0, 110.0, Some(99.0)),
        (false, false, 100.0, OFFSET, None),
        (true, true, 100.0, OFFSET, None),
        (true, false, 0.0, OFFSET, None),
        (true, false, 100.0, -1.0, None),
    ] {
        let (mut worker, _dir, _) = playing().await;
        let (mpv, _) = Mpv::test_ipc_with(move |command| {
            let value = match command[1].as_str().unwrap() {
                "playlist/0/id" => json!(ENTRY),
                "playlist/0/playing" => json!(true),
                "seekable" => json!(seekable),
                "partially-seekable" => json!(partial),
                other => panic!("unexpected property {other}"),
            };
            json!({"error":"success", "data": value})
        });
        worker.mpv = Some(mpv);
        worker.confirm_seekability().await;
        property(&mut worker, "duration", json!(duration)).await;
        property(&mut worker, "time-pos", json!(position)).await;
        stream_error(&mut worker).await;
        let (replacement, mut commands) = Mpv::test_ipc(ENTRY);
        resolved(&mut worker, replacement).await;
        assert_load(&mut commands, expected);
    }
}

#[tokio::test]
async fn live_replacement_uses_its_default_start_even_with_a_dvr_duration() {
    let (mut worker, _dir, mut commands) = playing().await;
    let player = worker.mpv.clone().unwrap();
    stream_error(&mut worker).await;
    worker.cancel_resolution();
    let mut live = fixture_stream(TRACK);
    live.audio = Some(crate::innertube::AudioFormat {
        format_id: "251".into(),
        codec: None,
        bitrate_kbps: None,
        sample_rate_hz: None,
        channels: None,
        fixed_timeline: Some(false),
    });
    worker
        .internal(Internal::Started {
            generation: worker.generation,
            result: Ok((live, player)),
        })
        .await;
    assert_load(&mut commands, None);
    worker
        .mpv_event(MpvEvent::PlaybackRestart { entry: ENTRY })
        .await;
    property(&mut worker, "time-pos", json!(OFFSET)).await;
    worker.command(Command::TogglePause).await;
    worker.mpv_event(MpvEvent::Died).await;
    assert_eq!(worker.resume_at, None);
}

#[tokio::test]
async fn rejected_seek_keeps_the_confirmed_position_for_recovery() {
    let (mut worker, _dir, _) = playing().await;
    let (mpv, _) = Mpv::test_ipc_with(|_| json!({"error": "command error"}));
    worker.mpv = Some(mpv);
    let (tx, events) = std::sync::mpsc::channel();
    worker.sink.tx = tx;
    worker.command(Command::Seek(140.0)).await;
    confirm_seek(&mut worker).await;
    assert!(
        events
            .try_iter()
            .any(|e| matches!(e, Event::Error(message) if message.contains("seek")))
    );
    worker.mpv_event(MpvEvent::Died).await;
    let (replacement, mut commands) = Mpv::test_ipc(ENTRY);
    resolved(&mut worker, replacement).await;
    assert_load(&mut commands, Some(OFFSET));
}

#[tokio::test]
async fn last_next_cancels_an_accepted_reload_before_output_starts() {
    let (mut worker, _dir, _) = playing().await;
    let player = worker.mpv.clone().unwrap();
    stream_error(&mut worker).await;
    resolved(&mut worker, player).await;
    worker.command(Command::Next).await;
    worker
        .mpv_event(MpvEvent::PlaybackRestart { entry: ENTRY })
        .await;
    assert!(!worker.state.playing && !worker.state.loading);
    assert_eq!(worker.resume_at, Some(OFFSET));
}

#[tokio::test]
async fn outgoing_player_exit_leaves_the_pending_queue_in_charge() {
    for selection in [true, false] {
        let (mut worker, _dir, _) = playing().await;
        if selection {
            // The chosen queue has not yet supplied its first track.
            worker.pending_selection = Some(Selection {
                target: Target::browse("incoming"),
                source: None,
                collection: true,
            });
            worker.current_entry = None;
            worker.starting = true;
        } else {
            // Hold the radio reply until after the outgoing player's exit.
            worker.state.autoplay = true;
            worker.extending = true;
            worker.command(Command::Next).await;
        }
        let generation = worker.generation;
        worker.mpv_event(MpvEvent::Died).await;
        assert_eq!(worker.generation, generation);
        assert!(worker.starting && worker.resolving.is_none());
        assert!(worker.pending_selection.is_some() || worker.advance_pending);
    }
}

#[tokio::test]
async fn loading_phase_tracks_recovery_offline_and_user_transport() {
    let (mut worker, _dir, _) = playing().await;
    assert_eq!(worker.state.phase, None);
    property(&mut worker, "paused-for-cache", json!(true)).await;
    assert_eq!(worker.state.phase, Some(PlaybackPhase::Buffering));
    property(&mut worker, "seeking", json!(true)).await;
    assert_eq!(worker.state.phase, Some(PlaybackPhase::Seeking));
    stream_error(&mut worker).await;
    assert_eq!(worker.state.phase, Some(PlaybackPhase::Recovering));
    worker.cancel_resolution();
    worker
        .internal(Internal::Failed {
            generation: worker.generation,
            title: "fixture".into(),
            error: "offline".into(),
            online: false,
        })
        .await;
    assert_eq!(worker.state.phase, Some(PlaybackPhase::Offline));
    let stale = worker.generation;
    worker.command(Command::TogglePause).await;
    worker
        .internal(Internal::Online { generation: stale })
        .await;
    assert_eq!(worker.state.phase, None);
    assert!(!worker.state.playing);
    worker.command(Command::TogglePause).await;
    assert_eq!(worker.state.phase, Some(PlaybackPhase::Starting));
    worker.cancel_resolution();
}

#[tokio::test]
async fn terminal_failure_parks_the_queue_until_manual_play() {
    for setup_failure in [false, true] {
        let (mut worker, _dir, mut commands) = playing().await;
        let (tx, events) = std::sync::mpsc::channel();
        worker.sink.tx = tx;
        let player = worker.mpv.clone().unwrap();
        worker
            .queue
            .add_to_queue(worker.pos, vec![track("fixture/next")]);
        worker.state.autoplay = true;
        worker.state.repeat = Repeat::All;
        worker.extending = true;
        let queue_ids: Vec<_> = (0..worker.queue.len())
            .map(|i| worker.queue.id(i))
            .collect();
        stream_error(&mut worker).await;
        worker.cancel_resolution();
        let stale = worker.generation;
        if setup_failure {
            worker
                .internal(Internal::Started {
                    generation: stale,
                    result: Err(StartError::Setup(crate::platform::SetupError {
                        tool: "yt-dlp",
                        command: "brew install yt-dlp".into(),
                        message: "yt-dlp is missing".into(),
                    })),
                })
                .await;
            assert!(
                events
                    .try_iter()
                    .any(|e| matches!(e, Event::PlaybackFailed(PlaybackFailure::Setup(_))))
            );
        } else {
            worker
                .internal(Internal::Failed {
                    generation: stale,
                    title: "fixture".into(),
                    error: "unavailable".into(),
                    online: true,
                })
                .await;
            assert!(events.try_iter().any(|e| matches!(e, Event::PlaybackFailed(PlaybackFailure::Message(m)) if m.contains("Play to retry"))));
        }
        worker
            .internal(Internal::Extended {
                epoch: worker.epoch,
                autoplay: true,
                tracks: vec![track("fixture/late-radio")],
            })
            .await;
        assert_eq!(worker.pos, Some(0));
        assert_eq!(worker.current().unwrap().video_id, TRACK);
        assert_eq!(
            (0..worker.queue.len())
                .map(|i| worker.queue.id(i))
                .collect::<Vec<_>>(),
            queue_ids
        );
        assert_eq!(worker.resume_at, Some(OFFSET));
        assert!(
            worker.resolving.is_none() && !worker.play_requested && worker.state.phase.is_none()
        );
        assert!(!worker.state.playing && !worker.state.loading);
        // Even a diagnostic already waiting in the worker's inbox cannot
        // overwrite the terminal feedback or start an old selected entry.
        worker
            .internal(Internal::Started {
                generation: stale,
                result: Err(StartError::Setup(crate::platform::SetupError {
                    tool: "mpv",
                    command: "brew install mpv".into(),
                    message: "late".into(),
                })),
            })
            .await;
        assert!(
            events
                .try_iter()
                .all(|e| !matches!(e, Event::PlaybackFailed(_)))
        );
        // The retry must not start a network request for synthetic successor metadata.
        worker.state.autoplay = false;
        worker.remember_player("fixture/next".into(), sound::PlayerInfo::default());
        worker.command(Command::TogglePause).await;
        resolved(&mut worker, player).await;
        assert_load(&mut commands, Some(OFFSET));
        worker
            .mpv_event(MpvEvent::PlaybackRestart { entry: ENTRY })
            .await;
        assert!(worker.state.playing && worker.state.phase.is_none());
        worker.cancel_resolution();
    }
}

async fn drive_until(worker: &mut Worker, done: impl Fn(&Worker) -> bool) {
    tokio::time::timeout(Duration::from_secs(8), async {
        while !done(worker) {
            tokio::select! {
                Some(message) = worker.internal_rx.as_mut().unwrap().recv() => worker.internal(message).await,
                Some((serial, event)) = worker.mpv_rx.as_mut().unwrap().recv() => worker.deck_event(serial, event).await,
            }
        }
    }).await.expect("local playback must reach the requested state");
}

#[tokio::test]
#[ignore = "requires installed mpv; run with the native_audio_transport fixtures"]
async fn native_audio_transport_recovers_after_exit() {
    let (mut worker, _dir) = worker();
    worker.state.autoplay = false;
    worker.remember_player(TRACK.into(), sound::PlayerInfo::default());
    let recording = worker.paths.runtime.join("recording.wav");
    crate::mpv::tests::write_silent_wav(&recording, 90);
    cache_stream(&mut worker, recording.to_str().unwrap());
    worker
        .command(Command::PlayTracks {
            tracks: vec![track(TRACK)],
            start: 0,
        })
        .await;
    worker.reported = true;
    drive_until(&mut worker, |w| w.state.playing).await;

    worker.command(Command::Seek(OFFSET)).await;
    drive_until(&mut worker, |w| {
        w.state.playing && (w.state.position - OFFSET).abs() <= 1.0
    })
    .await;
    let saved = worker.state.position;
    let old = worker.mpv.as_ref().unwrap();
    let serial = old.serial();
    // Only the fixture's private child receives quit. Its socket closing drives recovery.
    let _ = old.command(json!(["quit"])).await;
    drive_until(&mut worker, |w| {
        w.state.playing && w.mpv.as_ref().is_some_and(|p| p.serial() != serial)
    })
    .await;
    let new = worker.mpv.as_ref().unwrap();
    let actual = new.get("time-pos").await.unwrap().as_f64().unwrap();
    assert_eq!(worker.current().unwrap().video_id, TRACK);
    assert!(
        (actual - saved).abs() <= 2.0,
        "saved {saved}s, resumed at {actual}s"
    );
    println!("worker recovery, local PCM/null output: saved {saved:.3}s, resumed at {actual:.3}s");

    worker.command(Command::TogglePause).await;
    let paused = worker.mpv.as_ref().unwrap();
    let actual_paused = paused.get("time-pos").await.unwrap().as_f64().unwrap();
    let _ = paused.command(json!(["quit"])).await;
    drive_until(&mut worker, |w| w.mpv.is_none()).await;
    assert!(!worker.state.loading && worker.resolving.is_none());
    worker.command(Command::TogglePause).await;
    worker.reported = true;
    drive_until(&mut worker, |w| w.state.playing).await;
    let resumed = worker
        .mpv
        .as_ref()
        .unwrap()
        .get("time-pos")
        .await
        .unwrap()
        .as_f64()
        .unwrap();
    assert!(
        (resumed - actual_paused).abs() <= 2.0,
        "paused at {actual_paused}s, resumed at {resumed}s"
    );
    println!(
        "worker recovery, manual Play: paused at {actual_paused:.3}s, resumed at {resumed:.3}s"
    );
}
