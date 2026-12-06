// One native dropdown, one Rust player. All I/O stays on the backend runtime.
import AppKit
import MediaPlayer
import Darwin
import CoreFoundation

// Common-mode delivery keeps commands live during menu and slider tracking.
func onMainRunLoop(_ action: @escaping () -> Void) {
    let loop = CFRunLoopGetMain()
    CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue, action)
    CFRunLoopWakeUp(loop)
}
let wakeLock = NSLock()
var wakeQueued = false
var applicationDelegate: MenuApp?

@_cdecl("ytfast_native_wake")
func nativeWake() {
    wakeLock.lock()
    if wakeQueued { wakeLock.unlock(); return }
    wakeQueued = true; wakeLock.unlock()
    onMainRunLoop {
        wakeLock.lock(); wakeQueued = false; wakeLock.unlock()
        applicationDelegate?.refresh()
    }
}

private struct RemoteAvailability: Equatable {
    let canPlay: Bool
    let hasTrack: Bool
    let canSeek: Bool
    let shuffle: Bool
}

private struct MediaStamp {
    var song: Song; var playing: Bool; var position: Double; var duration: Double; var date: Date
}

final class MenuApp: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let api: PlayerAPI
    let testing: Bool
    private let defaults: UserDefaults?
    private static let themeKey = "nativeTheme"
    private(set) var state = State()
    private(set) var status: NSStatusItem!
    private(set) var panel: PlayerPanel!
    private(set) var dismissal: PopoverDismissal!
    let popover = NSPopover()
    private var appearanceObserver: NSKeyValueObservation?
    private var signals: [DispatchSourceSignal] = []
    private var mediaStamp: MediaStamp?
    private var remoteAvailability: RemoteAvailability?
    private var wantsPopover: Bool
    private var anchorObservers: [NSObjectProtocol] = []
    private var hasShownPopover = false
    private var shuttingDown = false
    private var refreshBusy = false
    private var refreshAgain = false
    init(api: PlayerAPI, testing: Bool = false, defaults: UserDefaults? = nil, showOnLaunch: Bool = false) {
        self.api = api
        self.testing = testing
        self.defaults = defaults ?? (testing ? nil : .standard)
        wantsPopover = showOnLaunch
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        setup(); refresh()
        if wantsPopover { showPopover() }
        if !testing { installMediaKeys(); installSignals(); scheduleMemorySample() }
    }
    func setup() {
        guard status == nil else { return }
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = NSImage(systemSymbolName: "music.note", accessibilityDescription: "YTfast")
        image?.isTemplate = true
        status.button?.image = image; status.button?.toolTip = "YTfast"
        status.button?.target = self; status.button?.action = #selector(togglePopover(_:))
        NativeTheme.current = defaults?.string(forKey: Self.themeKey).flatMap(ThemePreset.init(rawValue:)) ?? .systemGlass
        panel = PlayerPanel { [weak self] action in self?.send(action) }
        panel.sizeChanged = { [weak self] size in self?.popover.contentSize = size }
        panel.closeRequested = { [weak self] in self?.popover.performClose(nil) }
        panel.themeSelected = { [weak self] preset in self?.applyTheme(preset) }
        if #available(macOS 14.0, *) { popover.hasFullSizeContent = true }
        popover.contentViewController = panel; popover.contentSize = panel.preferredContentSize
        updateAppearance()
        // A status item's appearance reflects its menu-bar backdrop. The player
        // follows the app's light/dark setting even when that anchor is dark.
        appearanceObserver = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            self?.updateAppearance()
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displayOptionsChanged(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(displayOptionsChanged(_:)),
            name: NSColor.systemColorsDidChangeNotification, object: nil)
        popover.behavior = .applicationDefined; popover.animates = false; popover.delegate = self
        dismissal = PopoverDismissal(popover: popover, button: status.button!)
        if !testing { installApplicationMenu() }
    }
    func applyTheme(_ preset: ThemePreset) {
        defaults?.set(preset.rawValue, forKey: Self.themeKey)
        guard NativeTheme.current != preset else { return }
        NativeTheme.current = preset
        updateAppearance()
    }
    @objc private func displayOptionsChanged(_ notification: Notification) { updateAppearance() }
    private func updateAppearance() {
        popover.appearance = NativeTheme.current.appearance
        NativeTheme.install(on: panel)
    }
    func send(_ action: [String: Any]) {
        guard !shuttingDown else { return }
        api.send(action) { [weak self] next in
            guard let self, !self.shuttingDown, let next else { return }
            self.apply(next)
        }
    }
    func refresh() {
        guard status != nil, !shuttingDown else { return }
        if refreshBusy { refreshAgain = true; return }
        refreshBusy = true
        api.send(["op": "poll"]) { [weak self] next in
            guard let self, !self.shuttingDown else { return }
            if let next { self.apply(next) }
            self.refreshBusy = false
            if self.refreshAgain { self.refreshAgain = false; self.refresh() }
        }
    }
    func apply(_ next: State) {
        let trackChanged = state.track != next.track
        state = next; state.pages = nil; panel.apply(next)
        if trackChanged { status.button?.toolTip = next.track.map { "\($0.title) · \($0.artist)" } ?? "YTfast" }
        if !testing { updateNowPlaying() }
        if next.quit && !testing { shuttingDown = true; popover.close(); NSApplication.shared.terminate(nil) }
        else if next.show { onMainRunLoop { [weak self] in self?.showPopover() } }
    }
    @objc func togglePopover(_ sender: Any?) {
        if popover.isShown { popover.performClose(sender) } else { showPopover() }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPopover()
        return false
    }
    func applicationDidUpdate(_ notification: Notification) {
        if wantsPopover { showPopover() }
    }
    func showPopover() {
        guard !shuttingDown else { return }
        // The menu-bar server places the status window after launch. Retain
        // early Show/reopen requests until its button has a usable anchor.
        guard let button = status?.button, (button.window?.frame.height ?? 0) > 0 else {
            wantsPopover = true
            if anchorObservers.isEmpty, let button = status?.button {
                button.postsFrameChangedNotifications = true
                let center = NotificationCenter.default
                for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification, NSView.frameDidChangeNotification] {
                    anchorObservers.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak self, weak button] note in
                        guard let self, self.wantsPopover, let button, let changed = note.object as? NSObject,
                              changed === button.window || changed === button else { return }
                        onMainRunLoop { [weak self] in if self?.wantsPopover == true { self?.showPopover() } }
                    })
                }
            }
            return
        }
        removeAnchorObservers()
        wantsPopover = false
        guard !popover.isShown else { return }
        NSApplication.shared.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }
    func popoverWillShow(_ notification: Notification) {
        status.button?.highlight(true); panel.opened(); dismissal.start()
    }
    func popoverDidShow(_ notification: Notification) { hasShownPopover = true }
    private func removeAnchorObservers() {
        anchorObservers.forEach(NotificationCenter.default.removeObserver)
        anchorObservers.removeAll()
    }
    func popoverDidClose(_ notification: Notification) {
        dismissal.stop(); status.button?.highlight(false); panel.closed()
    }
    @objc private func focusSearch(_ sender: Any?) { showPopover(); panel.focusSearch() }
    @objc private func refreshLibrary(_ sender: Any?) { panel.refreshPage(sender) }
    @objc private func quit(_ sender: Any?) { send(["op": "quit"]) }

    private func installApplicationMenu() {
        // Accessory apps still need Edit commands for text-field shortcuts.
        let root = NSMenu()
        let application = NSMenuItem(); let appMenu = NSMenu()
        let quit = NSMenuItem(title: "Quit YTfast", action: #selector(quit(_:)), keyEquivalent: "q")
        quit.target = self; appMenu.addItem(quit); application.submenu = appMenu; root.addItem(application)
        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: ""); let edit = NSMenu(title: "Edit")
        for (title, selector, key) in [("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(NSMenuItem(title: title, action: NSSelectorFromString(selector), keyEquivalent: key))
        }
        editItem.submenu = edit; root.addItem(editItem)
        let viewItem = NSMenuItem(title: "Music", action: nil, keyEquivalent: ""); let music = NSMenu(title: "Music")
        let search = NSMenuItem(title: "Search", action: #selector(focusSearch(_:)), keyEquivalent: "f")
        search.target = self; music.addItem(search)
        let refresh = NSMenuItem(title: "Refresh", action: #selector(refreshLibrary(_:)), keyEquivalent: "r")
        refresh.target = self; music.addItem(refresh); viewItem.submenu = music; root.addItem(viewItem)
        NSApplication.shared.mainMenu = root
    }
    private func installMediaKeys() {
        let center = MPRemoteCommandCenter.shared()
        for (command, action) in [(center.playCommand, "play"), (center.pauseCommand, "pause"),
            (center.togglePlayPauseCommand, "toggle"), (center.nextTrackCommand, "next"), (center.previousTrackCommand, "previous")] {
            command.addTarget { [weak self] _ in
                onMainRunLoop { self?.send(["op": "transport", "action": action]) }
                return .success
            }
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            onMainRunLoop {
                guard let self, let video = self.state.track?.id else { return }
                self.send(["op": "seek", "value": position, "video": video])
            }
            return .success
        }
        center.changeShuffleModeCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            let wanted = event.shuffleType != .off
            onMainRunLoop { self?.send(["op": "shuffle", "enabled": wanted]) }
            return .success
        }
        remoteAvailability = nil
        updateNowPlaying()
    }
    func updateNowPlaying() {
        let available = RemoteAvailability(canPlay: state.canPlay, hasTrack: state.track != nil || state.loading,
            canSeek: state.track != nil && state.duration > 0 && !state.loading, shuffle: state.shuffle)
        if available != remoteAvailability {
            let center = MPRemoteCommandCenter.shared()
            if remoteAvailability?.canPlay != available.canPlay {
                for command in [center.playCommand, center.pauseCommand, center.togglePlayPauseCommand] {
                    command.isEnabled = available.canPlay
                }
            }
            if remoteAvailability?.hasTrack != available.hasTrack {
                for command in [center.nextTrackCommand, center.previousTrackCommand, center.changeShuffleModeCommand] {
                    command.isEnabled = available.hasTrack
                }
            }
            if remoteAvailability?.canSeek != available.canSeek {
                center.changePlaybackPositionCommand.isEnabled = available.canSeek
            }
            if remoteAvailability?.shuffle != available.shuffle {
                center.changeShuffleModeCommand.currentShuffleType = available.shuffle ? .items : .off
            }
            remoteAvailability = available
        }
        guard let song = state.track else {
            if mediaStamp != nil {
                let info = MPNowPlayingInfoCenter.default()
                info.nowPlayingInfo = nil; info.playbackState = .stopped; mediaStamp = nil
            }
            return
        }
        let playing = state.playing && !state.loading
        if let last = mediaStamp {
            let expected = last.position + (last.playing ? Date().timeIntervalSince(last.date) : 0)
            if last.song == song && last.playing == playing && last.duration == state.duration && abs(expected - state.position) < 2 { return }
        }
        let info = MPNowPlayingInfoCenter.default()
        info.nowPlayingInfo = [MPMediaItemPropertyTitle: song.title, MPMediaItemPropertyArtist: song.artist,
            MPMediaItemPropertyPlaybackDuration: state.duration, MPNowPlayingInfoPropertyElapsedPlaybackTime: state.position,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue]
        info.playbackState = playing ? .playing : .paused
        mediaStamp = MediaStamp(song: song, playing: playing, position: state.position, duration: state.duration, date: Date())
    }
    private func installSignals() {
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global(qos: .utility))
            source.setEventHandler { onMainRunLoop { NSApplication.shared.terminate(nil) } }
            source.resume(); signals.append(source)
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        removeAnchorObservers()
        shuttingDown = true; dismissal?.stop(); panel?.closed()
        if !testing {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            api.stop()
        }
    }
    private func scheduleMemorySample() {
        guard ProcessInfo.processInfo.environment["YTFAST_TEST_RUNTIME_ROOT"] != nil || ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true",
              let path = ProcessInfo.processInfo.environment["YTFAST_PROFILE_FILE"] else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
            let shown = self.hasShownPopover
            DispatchQueue.global(qos: .utility).async {
                var sample = memorySample()
                sample["popover_shown"] = shown
                if let data = try? JSONSerialization.data(withJSONObject: sample, options: .prettyPrinted) {
                    try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
                }
            }
        }
    }
}

func memorySample() -> [String: Any] {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return ["pid": getpid(), "task_info_ok": result == KERN_SUCCESS,
            "rss_bytes": info.resident_size, "physical_footprint_bytes": info.phys_footprint]
}

if CommandLine.arguments.contains("--self-test") {
    finishSelfTest()
    selfTest()
} else {
    let data = consume(ytfast_claim(nativeWake))
    let result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    if let code = result["exit"] as? Int {
        if let message = result["message"] as? String {
            if code == 0 { print(message) } else { fputs("YTfast: \(message)\n", stderr) }
        }
        exit(Int32(code))
    }
    func startupFailed(_ error: String) {
        fputs("YTfast: \(error)\n", stderr)
        let alert = NSAlert(); alert.messageText = "YTfast could not start"; alert.informativeText = error; alert.runModal()
        exit(1)
    }
    if let error = result["fatal"] as? String { startupFailed(error) }
    let api = CoreAPI()
    api.start(onFailure: startupFailed)
    let app = NSApplication.shared; app.setActivationPolicy(.accessory)
    applicationDelegate = MenuApp(api: api, showOnLaunch: result["show"] as? Bool == true)
    app.delegate = applicationDelegate; app.run()
}
