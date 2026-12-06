import AppKit

/// Focused shell/appearance regressions. Uses the production popover and fake
/// backend, not a browser account. Event-routing tests are not hardware trials.
func finishSelfTest() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()
    verifyBridgeDispatch(invalidFirstReply: false)
    verifyBridgeDispatch(invalidFirstReply: true)
    let api = TestAPI()
    api.state.signed_in = true; api.state.account_checking = false
    api.state.account = "Fixture"; api.state.profile = "fixture"
    api.state.track = Song(id: "abcdefghijk", title: "Fixture track", artist: "Fixture artist")
    api.state.playing = true
    let rows = (1...4).map { Row(title: "Playlist \($0)", subtitle: "Fixture", browse: browseTarget("VLPL\($0)")) }
    api.state.pages = [Page(key: playlistKey, target: browseTarget(playlistID), title: "Playlists", rows: rows, loading: false, more: false)]
    let suite = "io.github.xon333.ytfast.self-test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("unknown-preset", forKey: "nativeTheme")
    let controller = MenuApp(api: api, testing: true, defaults: defaults)
    precondition(!controller.applicationShouldHandleReopen(app, hasVisibleWindows: false))
    controller.setup(); controller.refresh()
    let panel = controller.panel!
    precondition(controller.popover.behavior == .applicationDefined, "status toggle must have one dismissal owner")
    precondition(controller.dismissal.activeObserverCount == 0, "closed panel must have no dismissal monitors")
    // Outside app.run(), the menu-bar server still needs a run-loop turn
    // to place the status item. A zero-height anchor cannot show a popover.
    let deadline = Date().addingTimeInterval(3)
    while (controller.status.button?.window?.frame.height ?? 0) <= 0, Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    controller.applicationDidUpdate(Notification(name: NSApplication.didUpdateNotification))
    precondition(controller.popover.isShown, "early reopen must survive until the status anchor is ready")
    precondition(api.last("popover")?["visible"] as? Bool == true, "opening must enable position updates")
    let shownWindow = controller.panel.view.window
    precondition(!controller.applicationShouldHandleReopen(app, hasVisibleWindows: true))
    precondition(controller.popover.isShown && controller.panel.view.window === shownWindow, "reopen must preserve the visible popover")
    let button = controller.status.button!
    let before = api.sent.count
    for _ in 0..<20 {
        controller.dismissal.start()
        precondition(controller.dismissal.activeObserverCount == 4, "duplicate or missing dismissal observers")
        // Replay D1's ordering: outside-click processing before the anchor's
        // action. Both local and global routes must leave this click to it.
        // The menu-bar server can move an item while the test cycles it.
        // Each event carries the current screen location of the button.
        for eventWindow in [button.window, nil] {
            let frame = button.window!.convertToScreen(button.convert(button.bounds, to: nil))
            controller.dismissal.mouseDown(at: NSPoint(x: frame.midX, y: frame.midY), in: eventWindow)
        }
        precondition(controller.popover.isShown, "anchor mouse-down must not auto-close before its toggle")
        button.performClick(nil)
        precondition(!controller.popover.isShown && controller.dismissal.activeObserverCount == 0, "anchor action must close once and remove observers")
        button.performClick(nil)
        precondition(controller.popover.isShown, "next activation must reopen")
    }
    let visibilityChanges = api.sent.dropFirst(before)
    precondition(visibilityChanges.count == 40 && visibilityChanges.enumerated().allSatisfy { index, command in
        command["op"] as? String == "popover" && command["visible"] as? Bool == (index % 2 == 1)
    }, "panel toggles must dispatch one visibility change each")
    let window = panel.view.window!
    controller.dismissal.mouseDown(at: NSPoint(x: window.frame.midX, y: window.frame.midY), in: window)
    precondition(controller.popover.isShown, "inside click must preserve the panel")
    let child = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
    window.addChildWindow(child, ordered: .above)
    controller.dismissal.mouseDown(at: NSPoint(x: window.frame.midX, y: window.frame.midY), in: child)
    precondition(controller.popover.isShown, "attached child controls must not dismiss their owner")
    window.removeChildWindow(child); child.orderOut(nil)
    controller.dismissal.applicationActivated(processIdentifier: ProcessInfo.processInfo.processIdentifier)
    precondition(controller.popover.isShown, "activating this app must not dismiss its panel")
    let frame = button.window!.convertToScreen(button.convert(button.bounds, to: nil))
    let outside = NSPoint(x: frame.minX - 100, y: frame.minY - 100)
    controller.dismissal.mouseDown(at: outside, in: nil)
    precondition(!controller.popover.isShown && controller.dismissal.activeObserverCount == 0, "outside click must close and clean up")
    controller.showPopover()
    controller.dismissal.applicationActivated(processIdentifier: -1)
    precondition(!controller.popover.isShown, "switching to another app must close the panel")
    controller.showPopover()
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    precondition(!controller.popover.isShown, "Space change must close the panel")
    controller.showPopover(); panel.escape()
    precondition(!controller.popover.isShown && controller.dismissal.activeObserverCount == 0, "Escape must close and clean up")
    verifyThemes(controller, api: api, suite: suite)
    controller.dismissal.stop()
    NSStatusBar.system.removeStatusItem(controller.status)
    fputs("Native finish checks: PASS (bridge dispatch after valid and invalid polls, 20 anchor-order cycles, dismissal routes, observer cleanup, five theme menu actions, saved theme, light/dark chrome and contrast)\n", stderr)
}

private func verifyThemes(_ controller: MenuApp, api: TestAPI, suite: String) {
    let panel = controller.panel!
    func themeMenu() -> NSMenu { panel.makeMoreMenu().item(withTitle: "Theme")!.submenu! }
    func checked(_ preset: ThemePreset) -> Bool {
        themeMenu().items.filter { $0.state == .on }.map(\.title) == [preset.title]
    }
    func select(_ preset: ThemePreset) {
        let menu = themeMenu()
        menu.performActionForItem(at: menu.indexOfItem(withTitle: preset.title))
    }
    func verifySize(height: CGFloat) {
        panel.view.window?.contentView?.layoutSubtreeIfNeeded()
        let expected = NSSize(width: 360, height: height)
        let safe = panel.view.safeAreaRect.size
        verify(panel.preferredContentSize == expected && safe == expected,
            "\(NativeTheme.current.title) expected \(expected), requested \(panel.preferredContentSize), visible safe area \(safe)")
    }

    verify(checked(.systemGlass), "an unknown saved theme must fall back to System Glass")
    verify(themeMenu().items.map(\.title) == ["System Glass", "OLED Dark", "Graphite", "Paper Light", "High Contrast"])
    let app = NSApplication.shared
    let originalAppearance = app.appearance
    defer { app.appearance = originalAppearance }
    controller.showPopover()
    verify(controller.popover.isShown)
    for preset in ThemePreset.allCases {
        select(preset)
        verifySize(height: 196)
    }
    panel.navigate(.library(0), remember: false)
    panel.view.layoutSubtreeIfNeeded()
    panel.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    let reloaded = panel.reloadCount, sent = api.sent.count
    let linear = NSColorSpace(cgColorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!)!
    func luminance(_ color: NSColor) -> CGFloat {
        var value: CGFloat = 0
        panel.view.effectiveAppearance.performAsCurrentDrawingAppearance {
            let rgb = color.usingColorSpace(linear)!
            value = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
        }
        return value
    }
    func contrast(_ a: NSColor, _ b: NSColor) -> CGFloat {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
    let defaults = UserDefaults(suiteName: suite)!
    // Choose System Glass after a fixed preset to resume following the app.
    for preset: ThemePreset in [.oledDark, .graphite, .paperLight, .systemGlass, .highContrast] {
        select(preset)
        verify(checked(preset) && defaults.string(forKey: "nativeTheme") == preset.rawValue, "theme selection must save and check \(preset.title)")
        let glass = preset == .systemGlass || preset == .graphite
        verify(panel.view.isOpaque == (!glass || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency))
        for appearance: NSAppearance.Name in [.aqua, .darkAqua] {
            app.appearance = NSAppearance(named: appearance)
            let expected: NSAppearance.Name
            switch preset {
            case .systemGlass, .highContrast: expected = appearance
            case .oledDark, .graphite: expected = .darkAqua
            case .paperLight: expected = .aqua
            }
            let names: [NSAppearance.Name] = [.aqua, .darkAqua]
            func matches() -> Bool {
                panel.view.effectiveAppearance.bestMatch(from: names) == expected &&
                    controller.popover.effectiveAppearance.bestMatch(from: names) == expected
            }
            // The shipping observer can receive the appearance change on the next AppKit turn.
            let deadline = Date().addingTimeInterval(1)
            while !matches(), Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            }
            verify(matches(), "\(preset.title) under \(appearance) expected \(expected), panel \(panel.view.effectiveAppearance.name), popover \(controller.popover.effectiveAppearance.name)")
            panel.view.effectiveAppearance.performAsCurrentDrawingAppearance {
                let expectedTint = NativeTheme.accent.usingColorSpace(.sRGB)!.cgColor.components!
                for slider in [panel.seek, panel.volume] {
                    guard let tint = slider.trackFillColor, tint.type == .componentBased,
                          let rgba = tint.usingColorSpace(.sRGB)?.cgColor.components else {
                        verify(false, "slider needs a concrete tint in \(preset.title)"); return
                    }
                    verify(rgba.count == 4 && zip(rgba, expectedTint).allSatisfy { abs($0 - $1) < 0.001 },
                        "slider tint \(rgba) must match \(expectedTint) in \(preset.title)")
                }
            }
            if preset == .highContrast || preset == .oledDark {
                verify(contrast(panel.titleLabel.textColor!, NativeTheme.base) >= 7, "low title contrast in \(preset.title)")
                verify(contrast(panel.playButton.baseColor, NativeTheme.accent) >= 4.5, "low transport contrast in \(preset.title)")
            }
        }
        verify(panel.playButton.baseColor == NativeTheme.onAccent)
        verify(panel.browserExpanded && panel.location.key == playlistKey && panel.table.selectedRow == 1 && panel.reloadCount == reloaded)
        verifySize(height: 418)
    }
    verify(api.sent.count == sent, "theme changes must keep the active library and playback session")
    verify(controller.popover.isShown)
    controller.popover.performClose(nil)

    // Model a fresh process, with only the saved defaults surviving launch.
    NativeTheme.current = .systemGlass
    let restored = MenuApp(api: api, testing: true, defaults: UserDefaults(suiteName: suite)!)
    restored.setup()
    let restoredMenu = restored.panel.makeMoreMenu().item(withTitle: "Theme")!.submenu!
    verify(restoredMenu.item(withTitle: ThemePreset.highContrast.title)?.state == .on, "new controller must restore the saved theme")
    NSStatusBar.system.removeStatusItem(restored.status)
}

/// Block the first bridge call until the event-tracking run loop services a
/// control and several wakes. Replies use the production queue and JSON codec.
private func verifyBridgeDispatch(invalidFirstReply: Bool) {
    let release = DispatchSemaphore(value: 0)
    var calls: [String] = []
    let api = CoreAPI { json in
        precondition(!Thread.isMainThread, "catalogue decoding and the Rust bridge must stay off AppKit")
        let request = try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
        calls.append(request["op"] as! String)
        if calls.count == 1 {
            verify(release.wait(timeout: .now() + 3) == .success, "UI blocked by the first poll")
            if invalidFirstReply { return Data() }
        }
        var state = State()
        state.position = Double(calls.count)
        return try! JSONEncoder().encode(state)
    }
    let controller = MenuApp(api: api, testing: true)
    controller.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
    onMainRunLoop {
        verify(controller.panel != nil && controller.state.position == 0, "the native player must start before the first reply")
        controller.refresh(); controller.refresh()
        controller.send(["op": "transport", "action": "pause"])
        release.signal()
    }
    let deadline = Date().addingTimeInterval(3)
    while controller.state.position != 3 && Date() < deadline {
        RunLoop.current.run(mode: .eventTracking, before: Date().addingTimeInterval(0.01))
    }
    precondition(controller.state.position == 3, "the final wake must reach the UI during tracking")
    precondition(calls == ["poll", "transport", "poll"], "commands must stay ordered and pending wakes must coalesce")
    NSStatusBar.system.removeStatusItem(controller.status)
}
