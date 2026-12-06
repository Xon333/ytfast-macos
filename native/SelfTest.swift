import AppKit
import CoreFoundation
import Darwin
import MediaPlayer

final class TestAPI: PlayerAPI {
    var state = State()
    var sent: [[String: Any]] = []
    func send(_ action: [String: Any], completion: @escaping (State?) -> Void) {
        sent.append(action); completion(state)
    }
    func stop() {}
    func last(_ operation: String) -> [String: Any]? { sent.last { $0["op"] as? String == operation } }
}

/// Keep assertion failures readable in optimized native builds.
func verify(_ condition: @autoclosure () -> Bool, _ message: String = "Assertion failed", file: StaticString = #fileID, line: UInt = #line) {
    guard condition() else {
        fputs("Native check failed at \(file):\(line): \(message)\n", stderr)
        exit(1)
    }
}

private func pressSpace(in window: NSWindow, on responder: NSResponder, panel: PlayerPanel, throughApplication: Bool = false) {
    verify(window.makeFirstResponder(responder) && window.firstResponder === responder, "could not focus \(responder)")
    func event(_ type: NSEvent.EventType) -> NSEvent {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)!
    }
    let down = event(.keyDown)
    // Let tracking controls consume the release inside keyDown if needed.
    let app = NSApplication.shared
    app.postEvent(event(.keyUp), atStart: true)
    if throughApplication {
        app.sendEvent(down)
    } else if let delivered = panel.routeKeyDown(down) {
        // Use the installed monitor's handler, then the native window's
        // responder chain. This isolates each key from other app shortcuts.
        window.sendEvent(delivered)
    }
    if let release = app.nextEvent(matching: .keyUp, until: Date(), inMode: .default, dequeue: true) { window.sendEvent(release) }
}

private func verifyNowPlaying(_ controller: MenuApp, api: TestAPI) {
    let original = api.state
    let info = MPNowPlayingInfoCenter.default()
    let commands = MPRemoteCommandCenter.shared()
    func publish() { controller.refresh(); controller.updateNowPlaying() }
    api.state.duration = 180; api.state.position = 41; api.state.playing = true
    publish()
    verify(info.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == api.state.track?.title)
    verify(info.nowPlayingInfo?[MPMediaItemPropertyArtist] as? String == api.state.track?.artist)
    verify(info.nowPlayingInfo?[MPMediaItemPropertyPlaybackDuration] as? Double == 180)
    verify(info.nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 41)
    verify(info.nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1)
    verify(commands.changePlaybackPositionCommand.isEnabled && commands.pauseCommand.isEnabled)
    api.state.loading = true; api.state.playback_phase = "recovering"; publish()
    verify(info.nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 0)
    verify(info.nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 41)
    verify(commands.nextTrackCommand.isEnabled && !commands.changePlaybackPositionCommand.isEnabled)
    api.state.loading = false; api.state.playback_phase = nil; api.state.playing = false; publish()
    verify(info.nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 0 && commands.playCommand.isEnabled)
    api.state.shuffle = true; publish()
    verify(commands.changeShuffleModeCommand.currentShuffleType == .items)
    api.state.shuffle = false; publish()
    verify(commands.changeShuffleModeCommand.currentShuffleType == .off)
    api.state.track = nil; publish()
    verify(info.nowPlayingInfo == nil && !commands.togglePlayPauseCommand.isEnabled && !commands.changePlaybackPositionCommand.isEnabled)
    api.state.pending_selection = true; publish()
    verify(controller.panel.playButton.isEnabled && controller.panel.playButton.accessibilityLabel() == "Play" &&
        commands.playCommand.isEnabled && !commands.changePlaybackPositionCommand.isEnabled,
        "a cancelled first selection must still be playable before track metadata arrives")
    api.state = original; controller.refresh()
}

/// Production AppKit views with synthetic data. No browser or live account is
/// loaded. Capture the views themselves; Screen Recording access is unnecessary.
func selfTest() {
    let app = NSApplication.shared; app.setActivationPolicy(.accessory)
    let api = TestAPI()
    api.state.signed_in = true; api.state.account_checking = false
    api.state.account = "Demo · Chrome"; api.state.profile = "chrome:Default"
    api.state.profiles = [Profile(id: "chrome:Default", label: "Chrome · Default")]
    api.state.track = Song(id: "abcdefghijk", title: "Night Drive", artist: "YTfast demo")
    api.state.duration = 240; api.state.position = 62; api.state.playing = true; api.state.format = "Opus · 160 kbps"
    let playlistStart = encodeTarget("Watch", ["video_id": NSNull(), "playlist_id": "PLowned", "params": NSNull()])
    let fixture = Page(key: playlistKey, target: browseTarget(playlistID), title: "Playlists",
        rows: [Row(title: "Late nights", subtitle: "Playlist · 32 songs", play: playlistStart, browse: browseTarget("VLPLowned"), editable: "PLowned"),
               Row(title: "Focus", subtitle: "Playlist · 85 songs", browse: browseTarget("VLPLfocus"), editable: "PLfocus"),
               Row(title: "New discoveries", subtitle: "Playlist · 48 songs", browse: browseTarget("VLPLshared")),
               Row(title: "Weekend rides", subtitle: "Playlist · 64 songs", browse: browseTarget("VLPLrides"), editable: "PLrides")],
        loading: false, more: false)
    api.state.pages = [fixture]
    let controller = MenuApp(api: api, testing: true)
    controller.refresh()
    verify(api.sent.isEmpty, "prelaunch wake must not access uncreated views")
    controller.setup(); let status = controller.status
    controller.setup(); verify(controller.status === status, "exactly one status item")
    controller.refresh()
    let panel = controller.panel!
    let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: PlayerPanel.width, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
    panel.sizeChanged = { [weak window] size in window?.setContentSize(size) }
    window.contentView = panel.view
    app.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil)
    let keyDeadline = Date().addingTimeInterval(3)
    // The test runs before app.run(). Dispatch the WindowServer activation
    // events that make this window the recipient of normal AppKit key events.
    while !window.isKeyWindow, Date() < keyDeadline {
        if let event = app.nextEvent(matching: .any, until: keyDeadline, inMode: .default, dequeue: true) { app.sendEvent(event) }
    }
    verify(window.isKeyWindow, "AppKit fixture window did not receive keyboard focus")
    panel.opened(); panel.view.layoutSubtreeIfNeeded()
    let compactHeight = panel.preferredContentSize.height
    verify(!panel.browserExpanded && panel.search.isHidden && panel.rows.isEmpty, "startup must be compact")
    verify(!api.sent.contains { $0["op"] as? String == "browse" }, "compact startup must not fetch the library")
    verify(compactHeight == 196, "compact player must be 196 points tall")
    let beforeKeyboard = api.sent.count
    pressSpace(in: window, on: panel.shuffleButton, panel: panel, throughApplication: true)
    verify(api.sent.dropFirst(beforeKeyboard).compactMap { $0["op"] as? String } == ["shuffle"], "focused Shuffle dispatched \(Array(api.sent.dropFirst(beforeKeyboard)))")
    let beforePlayKey = api.sent.count
    pressSpace(in: window, on: panel.playButton, panel: panel)
    verify(api.sent.dropFirst(beforePlayKey).compactMap { $0["action"] as? String } == ["pause"], "focused Pause must act once")
    pressSpace(in: window, on: panel.muteButton, panel: panel)
    verify(api.last("volume")?["value"] as? Double == 0, "focused Mute must mute")
    pressSpace(in: window, on: panel.accountButton, panel: panel)
    verify(panel.showingAccount, "focused Account must open the account pane")
    pressSpace(in: window, on: panel.accountButton, panel: panel)
    verify(!panel.showingAccount && !panel.browserExpanded)
    pressSpace(in: window, on: panel.searchButton, panel: panel)
    verify(panel.browserExpanded && panel.search.currentEditor() != nil,
        "focused Search must enter its editor (expanded \(panel.browserExpanded), hidden \(panel.search.isHidden), responder \(String(describing: window.firstResponder)))")
    let searchEditor = panel.search.currentEditor() as! NSTextView
    searchEditor.insertText("a", replacementRange: searchEditor.selectedRange())
    pressSpace(in: window, on: searchEditor, panel: panel)
    verify(panel.search.stringValue == "a ", "Space in the search editor must enter text")
    let beforeRecovery = api.state
    let beforeRecoveryKeys = api.sent.count
    let caret = NSRange(location: 1, length: 0)
    searchEditor.setSelectedRange(caret)
    for phase in ["recovering", "offline", "recovering", nil] as [String?] {
        api.state.playback_phase = phase
        api.state.loading = phase != nil
        api.state.playing = phase == nil
        controller.refresh()
        verify(window.firstResponder === searchEditor && panel.search.currentEditor() === searchEditor,
            "recovery snapshots must keep focus in the search editor")
        verify(searchEditor.selectedRange() == caret && searchEditor.string == "a ",
            "recovery snapshots must preserve the draft and caret")
    }
    pressSpace(in: window, on: searchEditor, panel: panel)
    verify(searchEditor.string == "a  " && api.sent.dropFirst(beforeRecoveryKeys).allSatisfy { $0["op"] as? String == "poll" },
        "Space must still edit the draft after recovery")
    api.state = beforeRecovery; controller.refresh()
    panel.search.stringValue = ""; panel.searchNow(nil); panel.collapseBrowser()
    pressSpace(in: window, on: panel.addButton, panel: panel)
    verify(panel.location.song == api.state.track, "focused Add must retain the track to add")
    panel.back(nil); panel.collapseBrowser()
    var openedMore = false
    let tracker = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
        guard let menu = note.object as? NSMenu, menu.items.contains(where: { $0.title == "Volume normalization" }) else { return }
        openedMore = true; onMainRunLoop { menu.cancelTracking() }
    }
    pressSpace(in: window, on: panel.overflowButton, panel: panel)
    NotificationCenter.default.removeObserver(tracker)
    verify(openedMore, "focused More must open its menu")
    verifyNowPlaying(controller, api: api)
    let compactTrack = api.state.track
    let longTitle = String(repeating: "Evening at the concert hall ", count: 15)
    api.state.track?.title = longTitle; api.state.track?.artist = longTitle
    api.state.source = longTitle
    api.state.duration = 23 * 3600; api.state.position = 3599; controller.refresh()
    panel.view.layoutSubtreeIfNeeded()
    let sliderFrame = panel.seek.frame
    func checkCompactMetadata() {
        let transport = panel.previousButton.convert(panel.previousButton.bounds, to: panel.view)
        for label in [panel.titleLabel, panel.artistLabel, panel.sourceLabel] {
            let frame = label.convert(label.bounds, to: panel.view)
            verify(frame.width > 40 && frame.maxX <= transport.minX, "long metadata must leave transport in reach")
            verify(label.lineBreakMode == .byTruncatingTail && label.toolTip == longTitle)
        }
    }
    checkCompactMetadata()
    panel.seek.beginEditing()
    let seekCount = api.sent.count
    for position in [3600, 36000, 23 * 3600] {
        panel.seek.doubleValue = Double(position); panel.seekChanged(panel.seek); panel.view.layoutSubtreeIfNeeded()
        verify(panel.elapsed.stringValue == timeLabel(Double(position)) && panel.remaining.stringValue == "−" + timeLabel(api.state.duration - Double(position)))
        verify(panel.seek.frame == sliderFrame && sliderFrame.width >= 100, "time labels must not move either endpoint during a drag")
        for label in [panel.elapsed, panel.remaining] {
            verify(label.frame.width + 0.5 >= label.intrinsicContentSize.width, "two-digit-hour time must fit")
        }
    }
    verify(api.sent.count == seekCount && panel.preferredContentSize.height == 196)
    panel.seek.endEditing()
    verify(api.sent.count == seekCount + 1 && api.last("seek")?["video"] as? String == compactTrack?.id)
    api.state.position = 3610; controller.refresh()
    verify(panel.seek.doubleValue == api.state.duration, "an older poll must not undo the committed seek")
    api.state.error = "Couldn't seek"; controller.refresh()
    verify(panel.seek.doubleValue == 3610, "a failed seek must expose the last player position")
    api.state.error = nil; api.state.duration = 240; api.state.position = 62; controller.refresh()
    panel.navigate(.library(0), remember: false)
    panel.view.layoutSubtreeIfNeeded(); checkCompactMetadata()
    api.state.track = compactTrack; api.state.source = nil; controller.refresh()
    // NSButton.performClick runs AppKit's event loop. Drain startup callbacks
    // before measuring this particular action.
    // The barrier stops this one run-loop turn; it does not sleep or poll.
    var startupSettled = false
    onMainRunLoop { startupSettled = true; CFRunLoopStop(CFRunLoopGetMain()) }
    _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(1))
    verify(startupSettled, "initial native callbacks did not reach the run-loop barrier")
    verify(controller.status.menu == nil && controller.popover.contentViewController === panel)
    let playerLibraryHeight = panel.preferredContentSize.height
    let collectionCell = panel.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as! MusicCell
    collectionCell.showActions(true)
    let collectionBrowses = api.sent.filter { $0["op"] as? String == "browse" }.count
    collectionCell.playActionButton.performClick(nil)
    verify(api.last("play")?["target"] as? String == playlistStart && panel.location.key == playlistKey, "inline playlist Play must not open the collection first")
    let afterPlayBrowses = api.sent.filter { $0["op"] as? String == "browse" }
    verify(afterPlayBrowses.count == collectionBrowses, "inline Play dispatched unexpected browsing: \(afterPlayBrowses.dropFirst(collectionBrowses))")
    var nestedFixture = Page(key: "browse:VLPLowned:", target: browseTarget("VLPLowned"), title: longTitle, rows: fixture.rows, play: playlistStart, loading: false, more: false)
    nestedFixture.rows[0].title = longTitle; nestedFixture.rows[0].subtitle = longTitle
    api.state.pages = [fixture, nestedFixture]; controller.refresh()
    panel.navigate(Location.from(nestedFixture.target, title: nestedFixture.title)!)
    let collectionHeight = panel.preferredContentSize.height
    verify(collectionHeight == playerLibraryHeight, "collection navigation must replace the sections row instead of adding another row")
    verify(!panel.sections.isHidden && !panel.pagePlay.isHidden, "collection navigation at \(panel.location.key): sectionsHidden=\(panel.sections.isHidden), playHidden=\(panel.pagePlay.isHidden), pageHasPlay=\(panel.pages[panel.location.key]?.play != nil)")
    panel.view.layoutSubtreeIfNeeded()
    let pageHeading = panel.pageTitle.convert(panel.pageTitle.bounds, to: panel.view)
    let playCollection = panel.pagePlay.convert(panel.pagePlay.bounds, to: panel.view)
    verify(pageHeading.width > 60 && pageHeading.maxX <= playCollection.minX && panel.pageTitle.toolTip == longTitle)
    let longCell = panel.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as! MusicCell
    for hovered in [false, true] {
        longCell.showActions(hovered); longCell.layoutSubtreeIfNeeded()
        let boundary = hovered ? longCell.playActionButton.frame.minX : longCell.accessory.frame.minX
        for label in [longCell.title, longCell.subtitle] {
            verify(label.frame.width > 100 && label.frame.maxX <= boundary && label.lineBreakMode == .byTruncatingTail)
        }
        verify(longCell.toolTip == longTitle + "\n" + longTitle && longCell.accessibilityLabel() == longTitle + ", " + longTitle)
    }
    panel.back(nil); api.state.pages = [fixture]; controller.refresh()
    verify(panel.makeMoreMenu().item(withTitle: "Volume normalization")?.state == .on)
    panel.toggleNormalization(nil)
    verify(api.last("normalize")?["enabled"] as? Bool == false)
    api.state.normalize = false; controller.refresh()
    verify(panel.makeMoreMenu().item(withTitle: "Volume normalization")?.state == .off)
    api.state.normalize = true; controller.refresh()
    panel.shuffleButton.performClick(nil)
    verify(api.last("shuffle") != nil)
    panel.seek.doubleValue = 90; panel.seekChanged(panel.seek)
    verify(api.last("seek")?["value"] as? Double == 90)

    panel.addSong(nil)
    verify(panel.rows.count == 3 && !panel.rows.contains { $0.title == "New discoveries" })
    api.state.track = Song(id: "lmnopqrstuv", title: "Next song", artist: "Fixture")
    controller.refresh()
    panel.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    panel.activateSelectedRow()
    verify(api.last("add")?["video"] as? String == "abcdefghijk", "add must use the captured song")
    verify(api.last("add")?["playlist"] as? String == "PLowned")
    verify(panel.location.song == nil)

    api.state.pages![0].rows = (0..<1000).map { Row(title: "Playlist \($0)", subtitle: "Fixture", browse: browseTarget("VLPL\($0)"), editable: "PL\($0)") }
    let began = DispatchTime.now()
    controller.refresh(); panel.view.layoutSubtreeIfNeeded()
    let drawingBegan = DispatchTime.now()
    let renderMilliseconds = Double(drawingBegan.uptimeNanoseconds - began.uptimeNanoseconds) / 1e6
    window.displayIfNeeded()
    let drawMilliseconds = Double(DispatchTime.now().uptimeNanoseconds - drawingBegan.uptimeNanoseconds) / 1e6
    verify(panel.table.numberOfRows == 1000)
    let beforeTableKey = api.sent.count
    pressSpace(in: window, on: panel.table, panel: panel)
    verify(api.sent.dropFirst(beforeTableKey).compactMap { $0["action"] as? String } == ["toggle"], "Space in Music must toggle once")
    var liveRows = 0
    panel.table.enumerateAvailableRowViews { _, _ in liveRows += 1 }
    verify(liveRows > 0 && liveRows < 40, "AppKit instantiated \(liveRows) rows; expected 1–39 visible cells")
    panel.table.selectRowIndexes(IndexSet(integer: 500), byExtendingSelection: false)
    api.state.pages![0].loading = true; controller.refresh()
    verify(panel.table.numberOfRows == 1000 && panel.table.selectedRow == 500, "refresh retains rows and selection")
    api.state.pages![0].loading = false; api.state.pages![0].message = "Offline. Showing saved music."
    controller.refresh(); verify(panel.table.numberOfRows == 1000)
    api.state.loading = true; api.state.playing = false; controller.refresh()
    verify(panel.playButton.isEnabled && panel.playButton.toolTip == "Cancel loading")
    let beforeCancel = api.sent.count
    panel.playButton.performClick(nil)
    panel.playButton.performClick(nil)
    verify(api.sent.dropFirst(beforeCancel).compactMap { $0["action"] as? String } == ["pause", "pause"],
        "repeated Cancel loading while awaiting a snapshot must preserve the pause intent")
    api.state.loading = false
    for (phase, status, action) in [("starting", "Starting…", "Cancel loading"), ("recovering", "Resuming…", "Cancel recovery"),
            ("offline", "Waiting for network", "Cancel recovery"), ("buffering", "Buffering…", "Pause"), ("seeking", "Seeking…", "Pause")] {
        api.state.loading = true; api.state.playback_phase = phase; controller.refresh()
        verify(panel.playButton.accessibilityLabel() == action && panel.playbackStatus.stringValue == status, "incorrect action or status for \(phase)")
        panel.view.layoutSubtreeIfNeeded()
        verify(panel.playbackStatus.frame.width + 0.5 >= panel.playbackStatus.intrinsicContentSize.width, "playback status must fit")
    }
    api.state.loading = false; api.state.playback_phase = nil; controller.refresh()
    verify(!panel.retryButton.isHidden && panel.retryButton.isEnabled)
    let repair = SetupError(tool: "mpv", message: "mpv is missing.", command: "brew install mpv")
    api.state.setup_error = repair; controller.refresh()
    verify(panel.retryButton.isHidden && panel.messageLabel.stringValue.contains(repair.tool) && panel.messageDetailsButton.title == "Show fix")
    let repairSelection = panel.table.selectedRow, repairTrack = panel.state.track
    let beforeDetails = api.sent.count
    panel.messageDetailsButton.performClick(nil)
    verify(panel.messageDetails.isSelectable && panel.messageDetails.string.contains(repair.message))
    verify((panel.messageDetails.string as NSString).substring(with: panel.messageDetails.selectedRange()) == repair.command, "the repair command must be ready to copy")
    verify(window.firstResponder === panel.messageDetails && panel.state.track == repairTrack && panel.table.selectedRow == repairSelection)
    panel.escape()
    verify(panel.messageDetails.string.isEmpty && panel.browserExpanded && api.sent.count == beforeDetails, "reading setup details must preserve the queue and selection")
    api.state.setup_error = nil; api.state.error = "Couldn't save changes"; api.state.playback_error = "The player stopped again."; controller.refresh()
    verify(panel.playbackStatus.stringValue == "Playback stopped" && panel.playButton.accessibilityLabel() == "Play")
    verify(panel.retryButton.isHidden && panel.messageLabel.stringValue == api.state.playback_error)
    api.state.playback_error = nil; controller.refresh()
    verify(panel.retryButton.isHidden && panel.messageLabel.stringValue == api.state.error)
    api.state.error = nil; api.state.pages![0].loading = true; controller.refresh()
    verify(!panel.retryButton.isHidden && !panel.retryButton.isEnabled, "in-flight library refresh must disable Retry library")
    api.state.pages![0].loading = false; controller.refresh()

    panel.search.stringValue = "test song"; panel.searchNow(nil)
    verify(panel.location.key == "search:test song:")
    let requests = api.sent.count
    panel.searchNow(nil); verify(api.sent.count == requests, "unchanged search must not refetch")
    api.state.pages = [fixture]; controller.refresh()
    verify(panel.location.key == "search:test song:", "late page replies must not navigate")
    panel.back(nil); verify(panel.location.key == playlistKey)

    api.state.signed_in = false; api.state.profile = nil; api.state.account = "Sign in to YouTube Music in your browser"
    api.state.pages = []; controller.refresh()
    verify(panel.pages.isEmpty && panel.rows.isEmpty && !panel.search.isEnabled && !panel.addButton.isEnabled)
    let account = panel.makeMoreMenu()
    verify(account.items.contains { $0.title == "Open YouTube Music" && $0.isEnabled })
    verify(panel.reconnectButton.isEnabled && panel.reconnectButton.title == "Connect")
    let beforeConnect = api.sent.count
    pressSpace(in: window, on: panel.reconnectButton, panel: panel)
    verify(api.sent.dropFirst(beforeConnect).compactMap { $0["op"] as? String } == ["reconnect"], "focused Connect must own Space while signed out")
    api.state.account_checking = true; controller.refresh()
    verify(!panel.reconnectButton.isEnabled && panel.state.account_checking && panel.reconnectButton.title == "Connecting…")
    verify(!panel.nextButton.isEnabled && !panel.previousButton.isEnabled)

    verify(panel.profilePicker.isHidden, "a single profile is a label, not a disabled picker")
    api.state.account_checking = false; api.state.profile = "chrome:Missing"; controller.refresh()
    verify(!panel.profilePicker.isHidden && panel.profilePicker.selectedItem?.isEnabled == false, "an unavailable selection must not look like another account")
    api.state.profile = "chrome:Default"; controller.refresh()

    // Stable navigation and selection must survive ordinary position updates
    // and closing/reopening. Only changed rows cause a table reload.
    api.state.signed_in = true; api.state.account_checking = false
    api.state.account = "Demo · Chrome"; api.state.pages = [fixture]
    controller.refresh(); panel.navigate(.library(0), remember: false)
    panel.closed(); panel.opened()
    let warmReloads = panel.reloadCount
    let warmBegan = CFAbsoluteTimeGetCurrent()
    for _ in 0..<30 { panel.closed(); panel.opened() }
    let warmOpenMilliseconds = (CFAbsoluteTimeGetCurrent() - warmBegan) * 1000 / 30
    let warmReloadDelta = panel.reloadCount - warmReloads
    verify(warmReloadDelta == 0, "warm open must not rebuild unchanged rows")
    api.state.pages = nil
    let shuffleTitle = panel.shuffleButton.title
    panel.shuffleButton.title = "Position update fixture"
    for _ in 0..<100 { api.state.position += 0.25; controller.refresh() }
    verify(panel.reloadCount == warmReloads, "position ticks must not rebuild the library")
    verify(panel.seek.doubleValue == api.state.position && panel.elapsed.stringValue == timeLabel(api.state.position), "position ticks must advance the seek control and elapsed time")
    verify(panel.shuffleButton.title == "Position update fixture", "position ticks must not reassign the Shuffle controls")
    panel.shuffleButton.title = shuffleTitle

    panel.search.stringValue = "find album"; panel.searchNow(nil)
    let searchLocation = panel.location
    let album = Location.from(browseTarget("MPREfixture"), title: "An album")!
    panel.navigate(album)
    panel.closed(); panel.opened()
    verify(panel.location.key == album.key && !panel.browserExpanded, "reopening must retain but collapse the destination without rerunning its query")
    verify(panel.sections.selectedSegment == -1, "search descendants must not claim to be a library section")
    panel.back(nil)
    verify(panel.location.key == searchLocation.key && panel.search.stringValue == "find album", "Back restores the query")
    verify(panel.sections.selectedSegment == -1, "search results are not a library section")
    panel.back(nil)
    verify(panel.location.key == playlistKey)
    verify(panel.table.action == nil, "selection and arrow keys must never dispatch playback")

    // Seek and volume must resist stale backend echoes during AppKit tracking.
    api.state.loading = false; api.state.track = Song(id: "abcdefghijk", title: "Track one", artist: "Demo")
    controller.refresh()
    panel.seek.beginEditing(); panel.seek.doubleValue = 100
    api.state.position = 3; controller.refresh()
    verify(panel.seek.doubleValue == 100)
    let seeksBeforeChange = api.sent.filter { $0["op"] as? String == "seek" }.count
    api.state.track = Song(id: "lmnopqrstuv", title: "Track two", artist: "Demo"); controller.refresh()
    panel.seek.endEditing()
    verify(api.sent.filter { $0["op"] as? String == "seek" }.count == seeksBeforeChange, "a drag begun on the previous song must not seek its successor")
    func volumeSends() -> Int { api.sent.filter { $0["op"] as? String == "volume" }.count }
    let volumeStart = volumeSends()
    panel.volume.beginEditing()
    for value in 0...31 { panel.volume.doubleValue = Double(value); panel.volumeChanged(panel.volume) }
    verify(volumeSends() == volumeStart + 1, "a drag burst must send only its first sample before the timer fires")
    let volumeDeadline = Date().addingTimeInterval(1)
    while volumeSends() == volumeStart + 1 && Date() < volumeDeadline {
        _ = RunLoop.current.run(mode: .eventTracking, before: Date().addingTimeInterval(0.01))
    }
    verify(volumeSends() == volumeStart + 2 && api.last("volume")?["value"] as? Double == 31, "a held drag must send its newest volume in tracking mode")
    panel.volume.doubleValue = 32; panel.volumeChanged(panel.volume)
    api.state.volume = 70; controller.refresh()
    verify(panel.volume.doubleValue == 32)
    panel.volume.endEditing()
    verify(volumeSends() == volumeStart + 3 && api.last("volume")?["value"] as? Double == 32,
        "mouse-up must immediately send the final volume")
    api.state.volume = 12; controller.refresh()
    verify(panel.volume.doubleValue == 32, "an older volume poll must not move the thumb after release")
    panel.mute(nil); panel.mute(nil)
    verify(api.last("volume")?["value"] as? Double == 32, "Mute followed by Unmute must restore the visible volume before a backend reply")
    api.state.volume = 32; controller.refresh()
    panel.mute(nil); verify(api.last("volume")?["value"] as? Double == 0)
    api.state.volume = 0; controller.refresh()
    panel.mute(nil); verify(api.last("volume")?["value"] as? Double == 32)

    // Arrow navigation selects; Return activates, and an already-playing song
    // uses transport instead of another YouTube queue request.
    let songTarget = encodeTarget("Watch", ["video_id": "lmnopqrstuv", "playlist_id": NSNull(), "params": NSNull()])
    api.state.pages = [Page(key: playlistKey, target: browseTarget(playlistID), title: "Playlists", rows: [Row(title: "Track two", subtitle: "Demo", play: songTarget, video: "lmnopqrstuv")], loading: false, more: false)]
    api.state.playing = true
    controller.refresh(); panel.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    let playsBefore = api.sent.filter { $0["op"] as? String == "play" }.count
    panel.activateSelectedRow()
    verify(api.sent.filter { $0["op"] as? String == "play" }.count == playsBefore)
    verify(api.last("transport")?["action"] as? String == "pause" && api.last("transport")?["video"] as? String == "lmnopqrstuv")
    let trackCell = panel.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as! MusicCell
    trackCell.showActions(true)
    verify(!trackCell.playActionButton.isHidden && !trackCell.addActionButton.isHidden)
    api.state.loading = true; api.state.playback_phase = "buffering"; controller.refresh()
    verify(panel.makeRowMenu(0)?.items.first?.title == "Pause" && trackCell.playActionButton.accessibilityLabel() == "Pause")
    let capturedPause = panel.makeRowMenu(0)!.items.first!
    api.state.loading = false; api.state.playing = false; controller.refresh()
    let capturedPlay = panel.makeRowMenu(0)!.items.first!
    panel.rowMenuAction(capturedPause)
    verify(api.last("transport")?["action"] as? String == "pause", "stale Pause must never resume")
    api.state.playing = true; controller.refresh(); panel.rowMenuAction(capturedPlay)
    verify(api.last("transport")?["action"] as? String == "play", "stale Play must never pause")
    api.state.loading = true
    api.state.playback_phase = "recovering"; controller.refresh()
    verify(panel.makeRowMenu(0)?.items.first?.title == "Cancel recovery" && trackCell.playActionButton.accessibilityLabel() == "Cancel recovery")
    api.state.loading = false; api.state.playback_phase = nil; controller.refresh()
    let staleRowAction = panel.makeRowMenu(0)!.items.first!
    trackCell.addActionButton.performClick(nil)
    verify(panel.location.song?.id == "lmnopqrstuv", "row Add must capture that song")
    api.state.track = Song(id: "newcurrent01", title: "Playback moved on", artist: "Demo"); controller.refresh()
    let requestsAfterAdvance = api.sent.count
    panel.rowMenuAction(capturedPause)
    verify(api.sent.count == requestsAfterAdvance, "a captured Pause must never affect the next song")
    verify(panel.location.song?.id == "lmnopqrstuv", "the captured row song must survive playback advancing")
    panel.back(nil)
    api.state.signed_in = false; api.state.pages = []; controller.refresh()
    api.state.signed_in = true; api.state.pages = [fixture]; controller.refresh()
    panel.navigate(.library(0), remember: false)
    let requestsBeforeStaleAction = api.sent.count
    panel.rowMenuAction(staleRowAction)
    verify(api.sent.count == requestsBeforeStaleAction, "a context-menu action must not survive an account boundary")
    let editor = NSTextView()
    verify(panel.control(panel.search, textView: editor, doCommandBy: NSSelectorFromString("insertTab:")))
    verify(window.firstResponder === panel.table, "Tab from search must enter the music list")
    panel.showAccount(nil); verify(panel.showingAccount && panel.search.isHidden)
    panel.focusSearch(); verify(!panel.showingAccount && !panel.search.isHidden)
    verify(PlayerPanel.searchDelay == 0.18)
    api.state.track = nil; api.state.pages = nil; controller.refresh()
    let idleHeight = panel.preferredContentSize.height
    api.state.loading = true; controller.refresh()
    verify(!panel.playButton.isHidden && panel.playButton.isEnabled && panel.preferredContentSize.height == idleHeight, "a first-ever pending start must expose Cancel without a layout jump")
    api.state.loading = false; controller.refresh()

    // Drive text changes synchronously; no sleeps or assumptions about the
    // debounce clock. Return explicitly submits the final committed draft.
    func browseCount() -> Int { api.sent.filter { $0["op"] as? String == "browse" }.count }
    func typeSearch(_ value: String) {
        panel.search.stringValue = value
        panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: panel.search))
    }
    func libraryRoot() {
        window.makeFirstResponder(panel.table)
        api.state.pages = [fixture]; controller.refresh()
        panel.navigate(.library(0), remember: false)
    }
    func searchPage(_ location: Location, rows: [Row] = [], loading: Bool = false) -> Page {
        Page(key: location.key, target: location.target, title: "Search", rows: rows, loading: loading, more: false)
    }
    api.state.track = Song(id: "abcdefghijk", title: "Night Drive", artist: "YTfast demo")
    api.state.playing = true; api.state.duration = 240; api.state.position = 62
    libraryRoot()
    panel.focusSearch()
    let searchHeight = panel.preferredContentSize.height
    let beforeTyping = browseCount()
    var draft = ""
    for character in "Daft Punk " {
        draft.append(character); typeSearch(draft)
        verify(panel.search.stringValue == draft && panel.location.searchText == draft, "typing must retain spaces in the raw search draft")
        verify(panel.preferredContentSize.height == searchHeight && panel.rows.isEmpty, "pending search must keep its viewport without actionable stale rows")
    }
    verify(browseCount() == beforeTyping, "typing must wait for debounce or explicit submission")
    panel.searchNow(nil)
    verify(panel.location.query == "Daft Punk" && browseCount() == beforeTyping + 1, "Return submits the normalized final query once")
    let rawSearchLocation = panel.location
    let resultRows = (0..<7).map { Row(title: "Result \($0 + 1)", subtitle: "Daft Punk", play: songTarget, video: "fixture\($0)") }
    for page in [searchPage(rawSearchLocation, loading: true), searchPage(rawSearchLocation, rows: resultRows), searchPage(rawSearchLocation)] {
        api.state.pages = [fixture, page]; controller.refresh()
        verify(panel.preferredContentSize.height == searchHeight, "search loading, results and empty states must retain the same viewport")
        verify(panel.search.stringValue == draft, "page snapshots must not normalize the field editor")
    }
    verify(panel.refreshButton.isEnabled && !panel.refreshButton.isHidden, "settled empty results must stop loading")
    panel.navigate(album); panel.back(nil)
    verify(panel.search.stringValue == "Daft Punk ", "Back must restore the exact search draft, including spaces")

    // Exercise AppKit's marked-text path without a particular keyboard layout
    // or input method. Composing text and its editor must survive a snapshot.
    libraryRoot(); panel.focusSearch()
    guard let compositionEditor = panel.search.currentEditor() as? NSTextView else { preconditionFailure("search field editor unavailable") }
    let beforeComposition = browseCount(), composingLocation = panel.location.key
    compositionEditor.setMarkedText("とう", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 0, length: compositionEditor.string.utf16.count))
    verify(compositionEditor.hasMarkedText(), "synthetic composition must establish marked text")
    let composingText = compositionEditor.string
    panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: panel.search))
    controller.refresh()
    verify(compositionEditor.hasMarkedText() && compositionEditor.string == composingText, "backend snapshots must preserve active composition")
    verify(panel.location.key == composingLocation && browseCount() == beforeComposition, "marked text must not navigate or submit a partial search")
    verify(!panel.control(panel.search, textView: compositionEditor, doCommandBy: NSSelectorFromString("insertNewline:")), "Return belongs to the input method while text is marked")
    compositionEditor.unmarkText(); typeSearch("東京"); panel.searchNow(nil)
    verify(panel.location.query == "東京" && browseCount() == beforeComposition + 1, "committed composition must submit once")

    // Account hides/cancels the debounce, but both ways back must resume it.
    for focus in [false, true] {
        libraryRoot(); typeSearch(focus ? "resume from focus" : "resume from back")
        let pendingLocation = panel.location
        panel.showAccount(nil)
        verify(panel.showingAccount, "interrupted search fixture must show Account")
        let beforeResume = browseCount()
        if focus { panel.focusSearch() } else { panel.back(nil) }
        verify(!panel.showingAccount && panel.location.key == pendingLocation.key && browseCount() == beforeResume + 1, "leaving Account must resume the pending query exactly once")
        api.state.pages = [fixture, searchPage(pendingLocation, rows: [resultRows[0]])]; controller.refresh()
        verify(panel.refreshButton.isEnabled && !panel.refreshButton.isHidden, "resumed search must clear its loading state when results arrive")
    }

    // Command-F leaves Add without a write; availability changes update the
    // existing visible buttons even when the song and playback stay unchanged.
    libraryRoot()
    let likedLocation = Location.library(1)
    let likedPage = Page(key: likedLocation.key, target: likedLocation.target, title: "Liked Music", rows: [Row(title: "Night Drive", subtitle: "YTfast demo", play: songTarget, video: "abcdefghijk")], loading: false, more: false)
    api.state.pages = [fixture, likedPage]; controller.refresh()
    panel.sections.selectedSegment = 1; panel.changeSection(panel.sections)
    let writesBeforeSearch = api.sent.filter { $0["op"] as? String == "add" }.count
    panel.addSong(nil); verify(panel.location.song != nil && panel.search.isHidden)
    panel.focusSearch()
    verify(panel.location.isSearch && panel.location.song == nil && !panel.search.isHidden && panel.search.currentEditor() != nil, "Command-F must restore browsing and focus visible search from Add")
    verify(api.sent.filter { $0["op"] as? String == "add" }.count == writesBeforeSearch, "leaving Add for search must not write account data")
    panel.navigate(likedLocation, remember: false)
    panel.view.layoutSubtreeIfNeeded()
    let availableCell = panel.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as! MusicCell
    availableCell.showActions(true)
    let availabilityReloads = panel.reloadCount
    let hoverEvent = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
    availableCell.playActionButton.mouseEntered(with: hoverEvent)
    verify(availableCell.playActionButton.isHovered, "reused native button must expose its hover state")
    api.state.pages = nil; api.state.adding = true; controller.refresh()
    verify(!availableCell.playActionButton.isEnabled && !availableCell.addActionButton.isEnabled && !availableCell.playActionButton.isHovered, "pending Add must disable visible actions and clear hover")
    api.state.adding = false; controller.refresh()
    verify(availableCell.playActionButton.isEnabled && availableCell.addActionButton.isEnabled && panel.reloadCount == availabilityReloads, "Add completion must re-enable the same row without a table reload")
    verify(panel.table.view(atColumn: 0, row: 0, makeIfNecessary: false) === availableCell, "availability changes must retain the existing cell")
    availableCell.playActionButton.mouseEntered(with: hoverEvent); availableCell.showActions(false)
    verify(!availableCell.playActionButton.isHovered, "hiding a reused button must clear hover")
    libraryRoot()

    // Capture only synthetic views when the caller provides a directory.
    if let directory = ProcessInfo.processInfo.environment["YTFAST_UI_CAPTURE_DIR"] {
        let originalAppearance = app.appearance
        defer { app.appearance = originalAppearance }
        func capture(_ name: String, appearance: NSAppearance.Name) {
            app.appearance = NSAppearance(named: appearance)
            RunLoop.current.run(until: Date().addingTimeInterval(0.03))
            verify(panel.view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == appearance, "wrong fixture appearance in \(name)")
            panel.view.layoutSubtreeIfNeeded(); window.displayIfNeeded()
            guard let bitmap = panel.view.bitmapImageRepForCachingDisplay(in: panel.view.bounds) else { preconditionFailure("native capture unavailable") }
            panel.view.cacheDisplay(in: panel.view.bounds, to: bitmap)
            // A cached view omits the popover material that WindowServer composites.
            if !panel.view.isOpaque, let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext {
                panel.view.effectiveAppearance.performAsCurrentDrawingAppearance {
                    context.setBlendMode(.destinationOver)
                    context.setFillColor(NativeTheme.base.cgColor)
                    context.fill(CGRect(x: 0, y: 0, width: bitmap.pixelsWide, height: bitmap.pixelsHigh))
                    context.flush()
                }
            }
            guard let data = bitmap.representation(using: .png, properties: [:]) else { preconditionFailure("native PNG unavailable") }
            try! data.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name))
        }
        api.state.account_checking = false; api.state.signed_in = false
        api.state.track = nil; api.state.playing = false; api.state.loading = false
        api.state.account = "Sign in to YouTube Music in Chrome"; controller.refresh()
        capture("signed-out-dark.png", appearance: .darkAqua)
        api.state.account_checking = true; controller.refresh()
        capture("connecting-dark.png", appearance: .darkAqua)
        api.state.account_checking = false; api.state.account = "Operation not permitted. Full Disk Access is required."; controller.refresh()
        capture("permission-dark.png", appearance: .darkAqua)
        api.state.account_unverified = true; api.state.account = "Can't reach YouTube Music (connection timed out)"; controller.refresh()
        capture("unverified-dark.png", appearance: .darkAqua)
        api.state.account_unverified = false
        api.state.signed_in = true; api.state.account = "Demo · Chrome"; api.state.pages = [fixture]
        api.state.track = Song(id: "abcdefghijk", title: "Night Drive", artist: "YTfast demo")
        api.state.playing = true; api.state.position = 62; api.state.volume = 70
        api.state.format = "Opus 256 kbps · Premium (itag 774)"; controller.refresh()
        api.state.source = "Late nights"; controller.refresh()
        panel.collapseBrowser()
        capture("compact-dark.png", appearance: .darkAqua)
        api.state.loading = true; api.state.playback_phase = "recovering"; controller.refresh()
        capture("recovering-dark.png", appearance: .darkAqua)
        api.state.loading = false; api.state.playback_phase = nil; api.state.playing = false; api.state.setup_error = repair
        controller.refresh(); panel.messageDetailsButton.performClick(nil)
        capture("setup-error-dark.png", appearance: .darkAqua)
        api.state.setup_error = nil; api.state.playing = true; controller.refresh()
        api.state.shuffle = true; controller.refresh()
        capture("compact-shuffle-dark.png", appearance: .darkAqua)
        verify(panel.shuffleButton.title == "Shuffle On" && panel.shuffleButton.isOn)
        api.state.shuffle = false; controller.refresh()
        verify(panel.preferredContentSize.height == compactHeight && panel.sourceLabel.stringValue == "Late nights")
        verify(panel.makeMoreMenu().items.contains { $0.title.contains("Opus") }, "quality belongs in More")
        verify(panel.pages.isEmpty && panel.rows.isEmpty, "compact mode must release the native catalogue")
        panel.navigate(.library(0), remember: false)
        capture("player-dark.png", appearance: .darkAqua)
        capture("player-light.png", appearance: .aqua)
        verify(panel.sections.frame.width >= 220, "compact library launchers must fill their available row; actual width \(panel.sections.frame.width) pt")
        panel.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        capture("player-actions-dark.png", appearance: .darkAqua)
        panel.table.deselectAll(nil)
        api.state.profiles.append(Profile(id: "brave:Default", label: "Brave · Default")); controller.refresh()
        panel.showAccount(nil); capture("account-dark.png", appearance: .darkAqua)
        panel.showAccount(nil)
        api.state.pages = [fixture, Page(key: "browse:VLPLowned:", target: browseTarget("VLPLowned"), title: "Late nights", rows: (0..<8).map { Row(title: "Song \($0 + 1)", subtitle: "Artist name", play: songTarget, video: "fixture\($0)") }, play: songTarget, loading: false, more: false)]
        controller.refresh(); panel.navigate(Location.from(browseTarget("VLPLowned"), title: "Late nights")!)
        capture("playlist-dark.png", appearance: .darkAqua)
        verify(!panel.sections.isHidden && !panel.pagePlay.isHidden, "nested navigation must keep collection playback accessible")
        verify(panel.reconnectButton.frame.height == 28 && panel.reconnectButton.frame.width >= 100, "Connect needs a clear native hit area")
        for control in [panel.playButton, panel.previousButton, panel.nextButton, panel.shuffleButton, panel.addButton] as [NSButton] {
            let frame = control.convert(control.bounds, to: panel.view)
            verify(panel.view.bounds.contains(frame) && frame.width >= 28 && frame.height >= 28, "transport hit areas must be visible and usable")
        }
        let visualSearch = Location.from(encodeTarget("Search", ["query": "Daft Punk", "params": NSNull()]), title: "Search")!
        api.state.pages = [fixture, searchPage(visualSearch, loading: true)]; controller.refresh()
        panel.navigate(visualSearch)
        capture("search-loading-dark.png", appearance: .darkAqua)
        let visualRows = ["One More Time", "Digital Love", "Something About Us", "Around the World"].enumerated().map { index, title in
            Row(title: title, subtitle: "Daft Punk", play: songTarget, video: "fixture\(index)")
        } + [Row(title: "Discovery", subtitle: "Album · Daft Punk · 2001", browse: browseTarget("MPREfixture")), Row(title: "Daft Punk essentials", subtitle: "Playlist · 24 songs", browse: browseTarget("VLPLfixture"))]
        api.state.pages = [fixture, searchPage(visualSearch, rows: visualRows)]; controller.refresh()
        capture("search-dark.png", appearance: .darkAqua)
        panel.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let hoveredCell = panel.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as! MusicCell
        hoveredCell.showActions(true); hoveredCell.playActionButton.mouseEntered(with: hoverEvent)
        capture("search-actions-dark.png", appearance: .darkAqua)
        api.state.pages = [fixture, searchPage(visualSearch)]; controller.refresh()
        capture("search-empty-dark.png", appearance: .darkAqua)
    }
    api.state.pages = [fixture]; api.state.track = nil; api.state.shuffle = false; controller.refresh()
    verify(panel.shuffleButton.isEnabled && panel.shuffleButton.title == "Shuffle Off", "shuffle must be understandable before first playback")
    api.state.shuffle = true; controller.refresh()
    verify(panel.shuffleButton.title == "Shuffle On" && panel.shuffleButton.isOn)
    panel.navigate(.library(0), remember: false)
    let shuffleCell = panel.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as! MusicCell
    verify(shuffleCell.playActionButton.toolTip == "Shuffle Late nights", "collection Play must expose the global shuffle mode")
    shuffleCell.playActionButton.performClick(nil)
    verify(api.last("play")?["source"] as? String == "Late nights", "playback must carry its collection context")
    panel.sections.selectedSegment = 0; panel.changeSection(panel.sections)
    verify(!panel.browserExpanded, "pressing the selected root launcher must collapse it")
    panel.sections.selectedSegment = 0; panel.changeSection(panel.sections)
    verify(panel.browserExpanded && panel.rows.count == fixture.rows.count, "the same launcher must re-expand from the backend cache")
    let expandedMemory = memorySample()
    api.state.pages = nil
    panel.closed(); panel.opened()
    let idleRequests = api.sent.count
    for _ in 0..<20 { panel.closed(); panel.opened() }
    verify(api.sent.dropFirst(idleRequests).allSatisfy { $0["op"] as? String == "popover" }, "compact cycles must not trigger browsing or playback")
    verify(panel.rows.isEmpty && panel.pages.isEmpty && controller.state.pages == nil, "closed catalogue must have no second native owner")
    let circle = SymbolButton("play.fill", "Play", primary: true)
    circle.frame = NSRect(x: 0, y: 0, width: 40, height: 48)
    verify(circle.circleBounds.width == circle.circleBounds.height && circle.circleBounds.midX == circle.bounds.midX && circle.circleBounds.midY == circle.bounds.midY, "primary fill must stay circular despite macOS alignment-inset differences")
    panel.closed(); window.orderOut(nil)
    let result: [String: Any] = ["result": "pass", "checks": ["prelaunch_wake", "one_status_item", "native_popover", "shuffle", "seek", "editable_only", "captured_song", "1000_scrollable_rows", "visible_cell_reuse", "refresh_preserves_content", "loading_can_pause", "search_dedup", "stale_result_navigation", "signed_out_gating", "actionable_signin", "reconnect_progress", "connecting_transport_gating", "single_profile_label", "missing_profile_not_substituted", "first_load_exposes_cancel", "warm_open_no_reload", "position_ticks_no_reload", "reopen_preserves_destination", "back_restores_search", "search_section_state", "selection_is_not_playback", "seek_tracking_stability", "seek_accounting_for_track_change", "volume_tracking_stability", "mute_restores_volume", "current_song_uses_transport", "inline_account", "search_focus_from_account", "control_hit_areas", "search_descendant_section_state", "library_section_sizing", "connect_hit_area", "inline_collection_play", "single_collection_navigation_row", "normalization_state_dispatch", "row_add_captures_song", "stale_row_action_account_boundary", "search_tab_navigation", "search_preserves_typed_spaces", "search_loading_viewport_stable", "search_history_preserves_draft", "marked_text_not_submitted", "marked_text_survives_snapshot", "search_back_resumes_debounce", "search_focus_resumes_debounce", "search_exits_add_without_write", "row_availability_without_reload", "reused_button_hover_reset"], "warm_open_ms": warmOpenMilliseconds, "warm_open_reloads": warmReloadDelta, "render_1000_rows_ms": renderMilliseconds, "draw_1000_rows_ms": drawMilliseconds, "instantiated_rows": liveRows, "player_library_height_pt": playerLibraryHeight, "collection_height_pt": collectionHeight, "compact_height_pt": compactHeight,
        "expanded_fixture_memory": expandedMemory, "collapsed_fixture_memory": memorySample(),
        "latency_ui_checks": ["stable_seek_geometry", "expanded_compact_title_fit", "collection_row_action_fit", "explicit_row_intent", "late_seek_echo", "failed_seek_restores_position", "coalesced_volume_drag", "late_volume_echo"],
        "recovery_ui_checks": ["compact_button_space", "focused_space_connect", "search_editor_space", "search_focus_through_recovery", "music_table_space", "long_times_fit", "phase_accessibility_and_fit", "current_row_menu_phase", "setup_fix_selectable", "repair_preserves_selection", "library_retry_matches_message", "now_playing_publisher"],
        "compact_checks": ["compact_initial_no_browse", "close_reopen_collapses", "active_page_release", "one_snapshot_owner", "launcher_toggle", "quality_in_more", "source_context_dispatch", "shuffle_before_playback", "shuffle_visible_mode", "round_primary_fill"]]
    print(String(decoding: try! JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self))
    NSStatusBar.system.removeStatusItem(controller.status)
}
