import AppKit

private enum PanelMessage: Equatable {
    case setup(SetupError), playback(String), error(String), notice(String), library(String, key: String)

    var title: String {
        switch self {
        case .setup(let issue): return "Playback needs \(issue.tool)."
        case .playback(let message), .error(let message), .notice(let message), .library(let message, _): return message
        }
    }

    var details: String {
        if case .setup(let issue) = self {
            return "Run this command in Terminal, then press Play.\n\(issue.command)\n\n\(issue.message)"
        }
        return title
    }
}

final class PlayerPanel: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    static let width: CGFloat = 360
    static let searchDelay: TimeInterval = 0.18
    let send: ([String: Any]) -> Void
    var sizeChanged: ((NSSize) -> Void)?
    var closeRequested: (() -> Void)?
    var themeSelected: ((ThemePreset) -> Void)?
    private(set) var state = State()
    private(set) var pages: [String: Page] = [:]
    private(set) var location = Location.library(0)
    private(set) var rows: [Row] = []
    private(set) var reloadCount = 0
    private(set) var showingAccount = false
    private(set) var browserExpanded = false
    private var accountReturnExpanded = false
    private var history: [Location] = []
    private var libraryIndex = 0
    private var visible = false
    private var browserDirty = true
    private var renderedLocation = ""
    private var restoreScroll = false
    private var searchWork: DispatchWorkItem?
    private var searchPending = false
    private var searchViewportHeight: CGFloat = 176
    private var noticeWork: DispatchWorkItem?
    private var detailsVisible = false
    private var pendingSong: Song?
    private var renderedSong: Song?
    private var seekSongID: String?
    private var lastAudibleVolume = 70.0
    private var lastSentVolume: Double?
    private var volumeTimer: Timer?
    private var elapsedWidth: NSLayoutConstraint!
    private var remainingWidth: NSLayoutConstraint!
    private var timeLabelLength = 0
    private var keyboardMonitor: Any?
    private var accountGeneration = 0
    private var browserError: String?
    private var messageDetailsVisible = false
    private var displayedMessage: PanelMessage?

    let titleLabel = NSTextField(labelWithString: "YTfast")
    let artistLabel = NSTextField(labelWithString: "Choose a song")
    let sourceLabel = NSTextField(labelWithString: "")
    let playButton = SymbolButton("play.fill", "Play", size: 38, pointSize: 16, primary: true)
    let previousButton = SymbolButton("backward.end.fill", "Previous", size: 28, pointSize: 13)
    let nextButton = SymbolButton("forward.end.fill", "Next", size: 28, pointSize: 13)
    let shuffleButton = ShuffleButton()
    let addButton = SymbolButton("plus", "Add to playlist", size: 28)
    let muteButton = SymbolButton("speaker.wave.2", "Mute", size: 24, pointSize: 12)
    let seek = ValueSlider(value: 0, maximum: 1)
    let volume = ValueSlider(value: 70, maximum: 100)
    let elapsed = NSTextField(labelWithString: "0:00")
    let remaining = NSTextField(labelWithString: "−0:00")
    let playbackStatus = NSTextField(labelWithString: "")
    private let sourceSeparator = NSTextField(labelWithString: "·")
    private let playbackSpinner = NSProgressIndicator()
    let search = NSSearchField()
    let searchButton = SymbolButton("magnifyingglass", "Search", size: 30)
    let sections = NSSegmentedControl(labels: ["Playlists", "Liked", "Albums"], trackingMode: .selectOne, target: nil, action: nil)
    let backButton = SymbolButton("chevron.left", "Back", size: 28)
    let pageTitle = NSTextField(labelWithString: "")
    let pagePlay = SymbolButton("play.fill", "Play this collection", size: 28)
    let refreshButton = SymbolButton("arrow.clockwise", "Refresh", size: 28)
    private let pageSpinner = NSProgressIndicator()
    let table = MusicTable()
    let scroll = NSScrollView()
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private let emptyIcon = NSImageView()
    let moreButton = NSButton(title: "Load more", target: nil, action: nil)
    let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let dismissButton = SymbolButton("xmark", "Dismiss", size: 22, pointSize: 10)
    let retryButton = NSButton(title: "Retry library", target: nil, action: nil)
    let messageDetailsButton = NSButton(title: "Details", target: nil, action: nil)
    let messageDetails = NSTextView()
    private let messageScroll = NSScrollView()
    let accountButton = SymbolButton("person.crop.circle", "Account", size: 26)
    let overflowButton = SymbolButton("ellipsis", "More", size: 26)


    let profilePicker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let profileLabel = NSTextField(labelWithString: "")
    let reconnectButton = ConnectButton()
    let browserButton = NSButton(title: "Sign in", target: nil, action: nil)
    private let accountTitle = NSTextField(labelWithString: "Connect YouTube Music")
    private let accountStatus = NSTextField(wrappingLabelWithString: "")
    private let accountSpinner = NSProgressIndicator()
    private let accountIcon = NSImageView()
    private let accessButton = NSButton(title: "Allow Full Disk Access…", target: nil, action: nil)
    private let detailsButton = NSButton(title: "Details", target: nil, action: nil)
    private let accountDetails = NSTextField(wrappingLabelWithString: "")

    private let content = NSStackView()
    private let player = ControlCard()
    private let transport = NSStackView()
    private let timeRow = NSStackView()
    private let utilityRow = NSStackView()
    private let tabs = NSStackView()
    private let navigationContent = NSView()
    private let context = NSStackView()
    private let browser = NSView()
    private let accountPane = ControlCard()
    private let messageRow = NSStackView()

    private let footer = NSStackView()
    private var browserHeight: NSLayoutConstraint!
    private var playerHeight: NSLayoutConstraint!
    private var permissionRequired: Bool {
        let reason = state.account.lowercased()
        return !state.signed_in && !state.account_checking &&
            ["permission", "not permitted", "access denied", "full disk", "readonly database"].contains { reason.contains($0) }
    }

    init(send: @escaping ([String: Any]) -> Void) {
        self.send = send
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = NSSize(width: Self.width, height: 400)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    deinit {
        searchWork?.cancel(); noticeWork?.cancel(); volumeTimer?.invalidate()
        if let keyboardMonitor { NSEvent.removeMonitor(keyboardMonitor) }
    }

    private func fixed(_ child: NSView, _ height: CGFloat) {
        child.translatesAutoresizingMaskIntoConstraints = false
        child.heightAnchor.constraint(equalToConstant: height).isActive = true
    }
    private func horizontal(_ stack: NSStackView, _ children: [NSView], spacing: CGFloat = 8) {
        stack.orientation = .horizontal; stack.alignment = .centerY; stack.spacing = spacing
        // A row fills its constrained width. AppKit's default gravity-area
        // distribution otherwise leaves flexible text/navigation at intrinsic width.
        stack.distribution = .fill
        for child in children { stack.addArrangedSubview(child) }
    }
    private func gap() -> NSView {
        let view = NSView()
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return view
    }
    private func spinner(_ indicator: NSProgressIndicator) {
        indicator.style = .spinning; indicator.controlSize = .small
        indicator.isDisplayedWhenStopped = false
        indicator.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([indicator.widthAnchor.constraint(equalToConstant: 12), indicator.heightAnchor.constraint(equalToConstant: 12)])
    }
    private func button(_ button: NSButton, _ action: Selector) {
        button.target = self; button.action = action
        if !(button is MenuActionButton) && !(button is ConnectButton) { button.bezelStyle = .rounded; button.controlSize = .regular; button.font = .systemFont(ofSize: 12) }
    }
    private func add(_ child: NSView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        content.addArrangedSubview(child)
        child.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
    }

    override func loadView() {
        let surface = ThemeSurface(frame: NSRect(origin: .zero, size: preferredContentSize))
        view = surface
        let safe = surface.safeAreaLayoutGuide
        content.orientation = .vertical; content.alignment = .leading; content.spacing = 8
        content.detachesHiddenViews = true; content.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(content)
        NSLayoutConstraint.activate([
            safe.widthAnchor.constraint(equalToConstant: Self.width),
            content.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 12),
            content.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -12),
            content.topAnchor.constraint(equalTo: safe.topAnchor, constant: 12),
            content.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -12)
        ])
        player.orientation = .vertical; player.alignment = .leading; player.spacing = 5
        player.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        artistLabel.font = .systemFont(ofSize: 12); artistLabel.textColor = .secondaryLabelColor
        sourceLabel.font = .systemFont(ofSize: 10, weight: .medium)
        sourceLabel.textColor = NativeTheme.secondary
        spinner(playbackSpinner)
        sourceSeparator.textColor = NativeTheme.secondary
        sourceSeparator.font = sourceLabel.font
        let statusRow = NSStackView()
        horizontal(statusRow, [playbackSpinner, playbackStatus, sourceSeparator, sourceLabel], spacing: 4)
        statusRow.detachesHiddenViews = true
        playbackStatus.font = .systemFont(ofSize: 10, weight: .medium)
        playbackStatus.setContentCompressionResistancePriority(.required, for: .horizontal)
        playbackStatus.setContentHuggingPriority(.required, for: .horizontal)
        sourceSeparator.setContentHuggingPriority(.required, for: .horizontal)
        sourceSeparator.setAccessibilityElement(false)
        sourceLabel.lineBreakMode = .byTruncatingTail
        sourceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let metadata = NSStackView(views: [titleLabel, artistLabel, statusRow])
        metadata.orientation = .vertical; metadata.alignment = .leading; metadata.spacing = 3
        metadata.setContentHuggingPriority(.defaultLow, for: .horizontal)
        metadata.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusRow.widthAnchor.constraint(lessThanOrEqualTo: metadata.widthAnchor).isActive = true
        for label in [titleLabel, artistLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.widthAnchor.constraint(equalTo: metadata.widthAnchor).isActive = true
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let heading = NSStackView()
        horizontal(transport, [previousButton, playButton, nextButton], spacing: 4)
        horizontal(heading, [metadata, transport], spacing: 12)
        metadata.widthAnchor.constraint(greaterThanOrEqualToConstant: 100).isActive = true
        fixed(heading, 56)
        button(playButton, #selector(performPlaybackAction(_:))); button(previousButton, #selector(previous(_:)))
        button(nextButton, #selector(next(_:))); button(shuffleButton, #selector(shuffle(_:)))
        button(addButton, #selector(addSong(_:))); button(muteButton, #selector(mute(_:)))
        shuffleButton.setAccessibilityRole(.checkBox)
        seek.target = self; seek.action = #selector(seekChanged(_:)); seek.setAccessibilityLabel("Playback position")
        seek.beganEditing = { [weak self] in self?.seekSongID = self?.state.track?.id }
        seek.endedEditing = { [weak self] in self?.commitSeek() }
        volume.target = self; volume.action = #selector(volumeChanged(_:)); volume.setAccessibilityLabel("Volume")
        volume.beganEditing = { [weak self] in self?.lastSentVolume = nil }
        volume.endedEditing = { [weak self] in self?.endVolumeDrag() }
        volume.widthAnchor.constraint(equalToConstant: 72).isActive = true
        for label in [elapsed, remaining] {
            label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
            label.textColor = NativeTheme.secondary
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        elapsed.alignment = .left; remaining.alignment = .right
        elapsedWidth = elapsed.widthAnchor.constraint(greaterThanOrEqualToConstant: 31)
        remainingWidth = remaining.widthAnchor.constraint(greaterThanOrEqualToConstant: 35)
        NSLayoutConstraint.activate([elapsedWidth, remainingWidth])
        horizontal(timeRow, [elapsed, seek, remaining], spacing: 4)
        seek.setContentHuggingPriority(.defaultLow, for: .horizontal)
        fixed(timeRow, 20)
        horizontal(utilityRow, [shuffleButton, addButton, gap(), muteButton, volume], spacing: 4)
        fixed(utilityRow, 28)
        for child in [heading, timeRow, utilityRow] {
            player.addArrangedSubview(child)
            child.widthAnchor.constraint(equalTo: player.widthAnchor, constant: -24).isActive = true
        }
        add(player); playerHeight = player.heightAnchor.constraint(equalToConstant: 134); playerHeight.isActive = true
        // Reuse the existing native controls as an always-visible launcher.
        // Only their destination expands; closing the popover returns here.
        button(searchButton, #selector(toggleSearch(_:)))
        button(accountButton, #selector(showAccount(_:)))
        button(overflowButton, #selector(showMore(_:)))
        horizontal(footer, [searchButton, sections, accountButton, overflowButton], spacing: 4)
        fixed(footer, 30); add(footer)
        search.placeholderString = "Search music"
        search.font = .systemFont(ofSize: 12); search.focusRingType = .exterior
        search.delegate = self; search.target = self; search.action = #selector(searchNow(_:))
        search.sendsWholeSearchString = true; search.setAccessibilityLabel("Search YouTube Music")
        if #available(macOS 26.0, *) { search.isAutomaticTextCompletionEnabled = false }
        search.contentType = nil
        if #available(macOS 15.2, *) { search.allowsWritingTools = false }
        fixed(search, 28); add(search)
        sections.selectedSegment = -1; sections.segmentDistribution = .fillEqually; sections.controlSize = .regular
        sections.segmentStyle = .capsule
        sections.font = .systemFont(ofSize: 12, weight: .medium)
        sections.target = self; sections.action = #selector(changeSection(_:))
        sections.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button(refreshButton, #selector(refreshPage(_:))); spinner(pageSpinner)
        button(backButton, #selector(back(_:))); button(pagePlay, #selector(playPage(_:)))
        pageTitle.font = .systemFont(ofSize: 12, weight: .semibold)
        pageTitle.lineBreakMode = .byTruncatingTail
        pageTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        horizontal(context, [backButton, pageTitle, gap()], spacing: 4)
        // Navigation belongs only to the expanded destination. The refresh
        // indicator still replaces its button without shifting content.
        for child in [context] {
            child.translatesAutoresizingMaskIntoConstraints = false; navigationContent.addSubview(child)
            NSLayoutConstraint.activate([
                child.leadingAnchor.constraint(equalTo: navigationContent.leadingAnchor),
                child.trailingAnchor.constraint(equalTo: navigationContent.trailingAnchor),
                child.centerYAnchor.constraint(equalTo: navigationContent.centerYAnchor)
            ])
        }
        let refreshSlot = NSView()
        for child in [refreshButton, pageSpinner] {
            child.translatesAutoresizingMaskIntoConstraints = false; refreshSlot.addSubview(child)
            NSLayoutConstraint.activate([
                child.centerXAnchor.constraint(equalTo: refreshSlot.centerXAnchor),
                child.centerYAnchor.constraint(equalTo: refreshSlot.centerYAnchor)
            ])
        }
        refreshSlot.widthAnchor.constraint(equalToConstant: 28).isActive = true
        refreshSlot.heightAnchor.constraint(equalToConstant: 28).isActive = true
        horizontal(tabs, [navigationContent, pagePlay, refreshSlot], spacing: 4)
        tabs.detachesHiddenViews = true
        navigationContent.setContentHuggingPriority(.defaultLow, for: .horizontal)
        navigationContent.heightAnchor.constraint(equalToConstant: 30).isActive = true
        fixed(tabs, 30); add(tabs)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("music"))
        table.addTableColumn(column); table.headerView = nil; table.rowHeight = 44
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.intercellSpacing = .zero; table.backgroundColor = .clear; table.style = .plain
        table.dataSource = self; table.delegate = self
        table.activate = { [weak self] in self?.activateSelectedRow() }
        table.togglePlayback = { [weak self] in self?.toggle(nil) }
        table.goBack = { [weak self] in self?.escape() }
        table.rowMenu = { [weak self] index in self?.makeRowMenu(index) }
        table.setAccessibilityLabel("Music")
        scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.drawsBackground = false; scroll.borderType = .noBorder
        emptyLabel.font = .systemFont(ofSize: 12); emptyLabel.textColor = NativeTheme.secondary
        emptyLabel.alignment = .center; emptyLabel.maximumNumberOfLines = 2
        emptyIcon.contentTintColor = .tertiaryLabelColor
        for child in [scroll, emptyIcon, emptyLabel, accountPane] { child.translatesAutoresizingMaskIntoConstraints = false; browser.addSubview(child) }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: browser.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: browser.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: browser.topAnchor), scroll.bottomAnchor.constraint(equalTo: browser.bottomAnchor),
            emptyLabel.leadingAnchor.constraint(equalTo: browser.leadingAnchor, constant: 20), emptyLabel.trailingAnchor.constraint(equalTo: browser.trailingAnchor, constant: -20),
            emptyLabel.topAnchor.constraint(equalTo: emptyIcon.bottomAnchor, constant: 10),
            emptyIcon.centerXAnchor.constraint(equalTo: browser.centerXAnchor), emptyIcon.centerYAnchor.constraint(equalTo: browser.centerYAnchor, constant: -15),
            emptyIcon.widthAnchor.constraint(equalToConstant: 28), emptyIcon.heightAnchor.constraint(equalToConstant: 28),
            accountPane.leadingAnchor.constraint(equalTo: browser.leadingAnchor), accountPane.trailingAnchor.constraint(equalTo: browser.trailingAnchor),
            accountPane.centerYAnchor.constraint(equalTo: browser.centerYAnchor)
        ])
        makeAccountPane()
        add(browser); browserHeight = browser.heightAnchor.constraint(equalToConstant: 176); browserHeight.isActive = true
        button(moreButton, #selector(loadMore(_:))); fixed(moreButton, 26); add(moreButton)
        messageLabel.font = .systemFont(ofSize: 11); messageLabel.maximumNumberOfLines = 2
        messageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button(dismissButton, #selector(dismissMessage(_:))); button(retryButton, #selector(refreshPage(_:)))
        button(messageDetailsButton, #selector(toggleMessageDetails(_:)))
        horizontal(messageRow, [messageLabel, messageDetailsButton, retryButton, dismissButton], spacing: 5)
        messageRow.detachesHiddenViews = true
        fixed(messageRow, 34); add(messageRow)
        messageDetails.isEditable = false; messageDetails.isSelectable = true
        messageDetails.isRichText = false
        messageDetails.font = .systemFont(ofSize: 12)
        messageDetails.textColor = NativeTheme.text
        messageDetails.backgroundColor = NativeTheme.surface
        messageDetails.textContainerInset = NSSize(width: 6, height: 6)
        messageDetails.autoresizingMask = [.width]
        messageDetails.isVerticallyResizable = true
        messageDetails.textContainer?.widthTracksTextView = true
        messageDetails.setAccessibilityLabel("Message details")
        messageScroll.documentView = messageDetails
        messageScroll.hasVerticalScroller = true; messageScroll.autohidesScrollers = true
        fixed(messageScroll, 86); add(messageScroll)
        browserDirty = true
        render()
    }

    private func makeAccountPane() {
        accountPane.orientation = .vertical; accountPane.alignment = .centerX; accountPane.spacing = 10
        accountPane.edgeInsets = NSEdgeInsets(top: 14, left: 12, bottom: 12, right: 12)
        accountPane.detachesHiddenViews = true
        accountTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        accountTitle.lineBreakMode = .byTruncatingTail
        accountStatus.font = .systemFont(ofSize: 11); accountStatus.textColor = NativeTheme.secondary
        accountStatus.alignment = .left; accountStatus.maximumNumberOfLines = 2
        accountStatus.preferredMaxLayoutWidth = 248
        fixed(accountStatus, 28)
        let heading = NSStackView(); spinner(accountSpinner)
        accountIcon.contentTintColor = NativeTheme.accent
        accountIcon.translatesAutoresizingMaskIntoConstraints = false
        accountIcon.widthAnchor.constraint(equalToConstant: 32).isActive = true
        accountIcon.heightAnchor.constraint(equalToConstant: 32).isActive = true
        let copy = NSStackView(views: [accountTitle, accountStatus])
        copy.orientation = .vertical; copy.alignment = .leading; copy.spacing = 4
        copy.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for label in [accountTitle, accountStatus] {
            label.widthAnchor.constraint(equalTo: copy.widthAnchor).isActive = true
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        horizontal(heading, [accountIcon, copy, accountSpinner], spacing: 10)
        // Preserve the spinner's slot so the caption keeps the same usable
        // width while connecting and can show both of its lines.
        heading.detachesHiddenViews = false
        accountPane.addArrangedSubview(heading)
        heading.widthAnchor.constraint(equalTo: accountPane.widthAnchor, constant: -24).isActive = true
        fixed(heading, 50)
        profilePicker.font = .systemFont(ofSize: 12); profilePicker.controlSize = .regular
        profilePicker.target = self; profilePicker.action = #selector(selectProfile(_:))
        profilePicker.setAccessibilityLabel("Browser profile")
        accountPane.addArrangedSubview(profilePicker)
        profilePicker.widthAnchor.constraint(equalTo: accountPane.widthAnchor, constant: -24).isActive = true
        profileLabel.font = .systemFont(ofSize: 11, weight: .medium)
        profileLabel.alignment = .center; profileLabel.lineBreakMode = .byTruncatingMiddle
        accountPane.addArrangedSubview(profileLabel)
        profileLabel.widthAnchor.constraint(equalTo: accountPane.widthAnchor, constant: -24).isActive = true
        button(reconnectButton, #selector(reconnect(_:))); button(browserButton, #selector(openSignIn(_:)))
        reconnectButton.bezelColor = NativeTheme.accent
        let actions = NSStackView(); horizontal(actions, [browserButton, reconnectButton], spacing: 10)
        accountPane.addArrangedSubview(actions)
        button(accessButton, #selector(openDiskAccess(_:))); accessButton.isBordered = false
        button(detailsButton, #selector(toggleDetails(_:))); detailsButton.isBordered = false
        let help = NSStackView(), helpLeft = gap(), helpRight = gap()
        horizontal(help, [helpLeft, accessButton, detailsButton, helpRight], spacing: 8)
        help.detachesHiddenViews = true
        helpLeft.widthAnchor.constraint(equalTo: helpRight.widthAnchor).isActive = true
        accountPane.addArrangedSubview(help)
        help.widthAnchor.constraint(equalTo: accountPane.widthAnchor, constant: -24).isActive = true
        accountDetails.font = .systemFont(ofSize: 10); accountDetails.textColor = NativeTheme.secondary
        accountDetails.maximumNumberOfLines = 4; accountDetails.isSelectable = true
        accountPane.addArrangedSubview(accountDetails)
        accountDetails.widthAnchor.constraint(equalTo: accountPane.widthAnchor, constant: -24).isActive = true
        fixed(accountDetails, 54)
    }

    func routeKeyDown(_ event: NSEvent) -> NSEvent? {
        guard visible, let window = view.window, event.window === window,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
        if event.keyCode == 49, state.signed_in, playButton.isEnabled, !browserExpanded, !showingAccount,
           window.firstResponder === window || window.firstResponder === view {
            toggle(nil); return nil
        }
        guard event.keyCode == 53 else { return event }
        // Escape cancels text composition before navigating away.
        if let editor = window.firstResponder as? NSTextView, editor.hasMarkedText() { return event }
        escape(); return nil
    }
    func opened() {
        _ = view; visible = true
        if keyboardMonitor == nil {
            keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.routeKeyDown(event)
            }
        }
        browserDirty = true
        render()
        send(["op": "popover", "visible": true])
        resumeBrowsing()
        let initialResponder = view.window?.firstResponder
        onMainRunLoop { [weak self] in
            guard let self, self.visible, let window = self.view.window,
                  window.firstResponder === initialResponder || window.firstResponder === window,
                  !(window.firstResponder is NSTextView) else { return }
            let destination: NSResponder = !self.state.signed_in || self.showingAccount ? self.reconnectButton
                : (self.browserExpanded ? self.table : (self.playButton.isEnabled ? self.playButton : self.searchButton))
            window.makeFirstResponder(destination)
        }
    }
    func closed() {
        visible = false
        seek.cancelConfirmation(); volume.cancelConfirmation()
        seekSongID = nil; volumeTimer?.invalidate(); volumeTimer = nil
        if browserExpanded { location.scroll = scroll.contentView.bounds.origin; restoreScroll = true }
        browserExpanded = false; showingAccount = false; browserDirty = true
        messageDetailsVisible = false
        searchWork?.cancel(); searchWork = nil
        pages.removeAll()
        if !rows.isEmpty { rows.removeAll(); table.reloadData(); reloadCount += 1 }
        view.window?.makeFirstResponder(nil)
        send(["op": "popover", "visible": false])
        if let keyboardMonitor { NSEvent.removeMonitor(keyboardMonitor); self.keyboardMonitor = nil }
        for indicator in [playbackSpinner, pageSpinner, accountSpinner] { indicator.stopAnimation(nil) }
    }
    func apply(_ next: State) {
        let connected = !state.signed_in && next.signed_in
        let boundary = state.profile != next.profile || (state.signed_in && !next.signed_in)
        let chromeChanged = state.shuffle != next.shuffle || state.account != next.account || state.account_checking != next.account_checking || state.account_unverified != next.account_unverified ||
            state.signed_in != next.signed_in || state.profiles != next.profiles ||
            state.error != next.error || state.setup_error != next.setup_error || state.playback_error != next.playback_error ||
            state.notice != next.notice || state.adding != next.adding
        let trackChanged = state.track?.id != next.track?.id
        let commandFailed = (state.error != next.error && next.error != nil) ||
            (state.playback_error != next.playback_error && next.playback_error != nil)
        if boundary || commandFailed || trackChanged { seek.cancelConfirmation() }
        if boundary || commandFailed { volume.cancelConfirmation() }
        let transportChanged = trackChanged || state.playbackDisplay.action != next.playbackDisplay.action || state.loading != next.loading || state.shuffle != next.shuffle
        let playerChanged = transportChanged || state.canPlay != next.canPlay || state.track != next.track || state.source != next.source ||
            state.playback_phase != next.playback_phase || state.playing != next.playing
        let positionChanged = state.position != next.position || state.duration != next.duration
        let volumeChanged = state.volume != next.volume
        let rowAvailabilityChanged = state.adding != next.adding || state.account_checking != next.account_checking || state.signed_in != next.signed_in
        let hasAudioChanged = (state.track != nil || state.loading) != (next.track != nil || next.loading)
        if trackChanged || (state.loading && !next.loading) || next.error != nil || next.setup_error != nil { pendingSong = nil }
        if boundary {
            accountGeneration += 1; browserError = nil
            seekSongID = nil
            searchWork?.cancel(); searchWork = nil; searchPending = false
            pages.removeAll(); history.removeAll(); location = .library(libraryIndex)
            if isViewLoaded { search.stringValue = "" }
            renderedLocation = ""; pendingSong = nil; detailsVisible = false; messageDetailsVisible = false
            browserExpanded = false
        }
        if !next.signed_in { pages.removeAll() }
        if connected { showingAccount = false; browserError = nil }
        if !visible, next.volume > 0 { lastAudibleVolume = next.volume }
        if next.notice != state.notice {
            noticeWork?.cancel()
            if let notice = next.notice, !next.adding, next.error == nil, next.setup_error == nil, next.playback_error == nil {
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.state.notice == notice, self.state.error == nil,
                          self.state.setup_error == nil, self.state.playback_error == nil else { return }
                    self.send(["op": "dismiss"])
                }
                noticeWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
            }
        }
        state = next
        // Pages have one native owner; transport snapshots need not retain a
        // second copy of the complete catalogue.
        state.pages = nil
        if let updates = next.pages {
            pages = next.signed_in && browserExpanded ? Dictionary(uniqueKeysWithValues: updates.map { ($0.key, $0) }) : [:]
            browserDirty = true
        }
        browserDirty = browserDirty || boundary || chromeChanged || hasAudioChanged
        if visible {
            // Progress updates leave the rest of the AppKit controls alone.
            if browserDirty || playerChanged || renderedSong != displayedSong { render() }
            else {
                if positionChanged { renderPosition() }
                if volumeChanged { renderReportedVolume() }
            }
            if transportChanged || rowAvailabilityChanged { updateVisibleRows() }
        }

    }
    private func busy(_ indicator: NSProgressIndicator, _ active: Bool) {
        indicator.isHidden = !active
        if active && visible { indicator.startAnimation(nil) } else { indicator.stopAnimation(nil) }
    }
    private var displayedSong: Song? { state.loading ? (pendingSong ?? state.track) : state.track }
    private func render() {
        let song = displayedSong
        renderedSong = song
        setText(titleLabel, song?.title ?? (state.loading ? "Starting playback…" : "YTfast"))
        setText(artistLabel, song?.artist ?? "Choose a song")
        titleLabel.toolTip = song?.title; artistLabel.toolTip = song?.artist
        setText(sourceLabel, state.source ?? "")
        sourceLabel.toolTip = state.source
        let display = state.playbackDisplay
        setText(playbackStatus, display.status)
        playbackStatus.textColor = state.loading || state.setup_error != nil || state.playback_error != nil ? NativeTheme.accent : NativeTheme.secondary
        playbackStatus.isHidden = display.status.isEmpty
        sourceLabel.isHidden = sourceLabel.stringValue.isEmpty
        sourceSeparator.isHidden = playbackStatus.isHidden || sourceLabel.isHidden
        playButton.setSymbol(display.action.symbol, display.action.title)
        playButton.isEnabled = state.canPlay
        previousButton.isEnabled = state.track != nil && !state.account_checking
        nextButton.isEnabled = state.track != nil && !state.account_checking
        shuffleButton.isOn = state.shuffle
        // The global mode is available before selecting any collection.
        shuffleButton.isEnabled = state.signed_in && !state.account_checking
        addButton.isEnabled = state.signed_in && state.track != nil && !state.loading && !state.adding
        addButton.setSymbol("plus", state.adding ? "Adding…" : "Add to playlist")
        renderPosition()
        busy(playbackSpinner, state.loading)
        renderReportedVolume()
        if browserDirty || renderedLocation != location.identity { renderBrowser() }
    }
    private func renderVolume(_ value: Double) {
        muteButton.setSymbol(VolumeSymbol.name(percent: value), value == 0 ? "Unmute" : "Mute")
        let label = "Volume \(Int(value.rounded()))%"
        if volume.toolTip != label { volume.toolTip = label }
    }
    private func renderReportedVolume() {
        if volume.accepts(state.volume) {
            if volume.doubleValue != state.volume { volume.doubleValue = state.volume }
            if state.volume > 0 { lastAudibleVolume = state.volume }
            renderVolume(state.volume)
        }
    }
    private func renderPosition() {
        let canSeek = state.track != nil && state.duration > 0 && !state.loading
        if seek.isEnabled != canSeek { seek.isEnabled = canSeek }
        guard seek.accepts(state.position, tolerance: 1) else { return }
        let maximum = max(1, state.duration)
        if seek.maxValue != maximum { seek.maxValue = maximum }
        if seek.doubleValue != state.position { seek.doubleValue = state.position }
        renderTimes(state.position)
    }
    private func renderTimes(_ position: Double) {
        let duration = seek.editing ? seek.maxValue : state.duration
        let total = timeLabel(duration)
        // Both endpoints can reach the full duration. Reserve that width once
        // so crossing an hour cannot move the slider underneath a drag.
        if timeLabelLength != total.count {
            let measure = NSTextField(labelWithString: total)
            measure.font = elapsed.font
            elapsedWidth.constant = max(31, ceil(measure.intrinsicContentSize.width))
            measure.stringValue = "−" + total
            remainingWidth.constant = max(35, ceil(measure.intrinsicContentSize.width))
            timeLabelLength = total.count
        }
        setText(elapsed, timeLabel(position)); setText(remaining, "−" + timeLabel(max(0, duration - position)))
        let value = duration > 0 ? "\(elapsed.stringValue) of \(total)" : elapsed.stringValue
        if seek.accessibilityValueDescription() != value { seek.setAccessibilityValueDescription(value) }
    }
    private func renderBrowser() {
        browserDirty = false
        let account = showingAccount || !state.signed_in
        let hasAudio = state.track != nil || state.loading
        player.isHidden = !state.signed_in && !hasAudio
        search.isHidden = account || !browserExpanded || !location.isSearch || location.song != nil
        tabs.isHidden = account || !browserExpanded
        browser.isHidden = !account && !browserExpanded
        search.isEnabled = state.signed_in; sections.isEnabled = state.signed_in
        searchButton.isEnabled = state.signed_in
        searchButton.isOn = !account && browserExpanded && (location.isSearch || history.contains { $0.isSearch })
        let page = pages[location.key]
        let nested = location.libraryIndex == nil || location.song != nil || !history.isEmpty
        context.isHidden = false; sections.isHidden = false
        backButton.isHidden = false
        backButton.setSymbol(nested ? "chevron.left" : "chevron.up", nested ? "Back" : "Collapse library")
        scroll.isHidden = account; accountPane.isHidden = !account
        accountButton.isHidden = !state.signed_in
        accountButton.isOn = showingAccount
        accountButton.setSymbol(showingAccount ? "music.note.list" : "person.crop.circle", showingAccount ? "Back to library" : "Account · \(state.account)")
        let pageRows = state.signed_in && browserExpanded ? page?.rows ?? [] : []
        let newRows = location.song == nil ? pageRows : pageRows.filter { $0.editable != nil }
        let moved = renderedLocation != location.identity
        if (moved && browserExpanded) || newRows != rows {
            let selected = table.selectedRow >= 0 && table.selectedRow < rows.count ? rows[table.selectedRow].identity : nil
            let origin = moved || restoreScroll ? location.scroll : scroll.contentView.bounds.origin
            rows = newRows; table.reloadData(); reloadCount += 1
            if !moved, let selected, let index = rows.firstIndex(where: { $0.identity == selected }) {
                table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            } else { table.deselectAll(nil) }
            table.layoutSubtreeIfNeeded()
            scroll.contentView.scroll(to: origin); scroll.reflectScrolledClipView(scroll.contentView)
            if !rows.isEmpty { restoreScroll = false }
        }
        renderedLocation = location.identity
        let emptySearch = location.isSearch && location.query.isEmpty
        let loading = browserExpanded && !emptySearch && (searchPending || page == nil || page?.loading == true)
        busy(pageSpinner, !account && loading)
        refreshButton.isEnabled = !loading; refreshButton.isHidden = loading
        pagePlay.isHidden = account || !browserExpanded || location.song != nil || page?.play == nil
        pagePlay.isEnabled = state.signed_in && !state.account_checking
        pagePlay.setSymbol(state.shuffle ? "shuffle" : "play.fill", "\(state.shuffle ? "Shuffle" : "Play") \(page?.title ?? location.title)")
        setText(pageTitle, location.song.map { "Add “\($0.title)”" } ?? (page?.title.isEmpty == false ? page!.title : location.title))
        pageTitle.toolTip = pageTitle.stringValue
        sections.selectedSegment = account || !browserExpanded || searchButton.isOn || location.song != nil ? -1 : libraryIndex
        moreButton.isHidden = account || !browserExpanded || page?.more != true
        moreButton.isEnabled = !loading; moreButton.title = loading ? "Loading…" : "Load more"
        emptyLabel.isHidden = account || !rows.isEmpty
        emptyIcon.isHidden = emptyLabel.isHidden
        emptyIcon.image = NSImage(systemSymbolName: loading ? "ellipsis" : (page?.message != nil ? "wifi.exclamationmark" : (location.query.isEmpty ? "music.note.list" : "magnifyingglass")), accessibilityDescription: nil)
        setText(emptyLabel, emptySearch ? "Search music" : loading ? (location.query.isEmpty ? "Loading…" : "Searching…") : (page?.message != nil ? "Couldn't load music" : (location.song != nil ? "No editable playlists" : (location.query.isEmpty ? "No music here yet" : "No results"))))
        renderMessage(page: account || !browserExpanded ? nil : page)
        if account { renderAccount() } else { busy(accountSpinner, false) }
        // A search keeps its viewport through debounce, loading and empty
        // results. Stale rows are still removed; typing never moves the footer
        // or the result targets up and down with each network response.
        let rowHeight = rows.isEmpty ? 104 : CGFloat(min(5, rows.count)) * 44
        browserHeight.constant = account ? (detailsVisible ? 258 : 196) : (location.isSearch ? searchViewportHeight : rowHeight)
        let heights: [(NSView, CGFloat)] = [(player, playerHeight.constant), (footer, 30), (search, 28), (tabs, 30), (browser, browserHeight.constant), (moreButton, 26), (messageRow, 34), (messageScroll, 86)]
        let shown = heights.filter { !$0.0.isHidden }
        let size = NSSize(width: Self.width, height: shown.reduce(24) { $0 + $1.1 } + CGFloat(max(0, shown.count - 1)) * 8)
        if preferredContentSize != size { preferredContentSize = size; sizeChanged?(size) }
    }
    private func renderMessage(page: Page?) {
        let message: PanelMessage?
        if let setup = state.setup_error { message = .setup(setup) }
        else if let failure = state.playback_error { message = .playback(failure) }
        else if let error = state.error { message = .error(error) }
        else if let notice = state.notice { message = .notice(notice) }
        else if let page, let error = page.message { message = .library(error, key: page.key) }
        else { message = nil }
        if displayedMessage != message { messageDetailsVisible = false; displayedMessage = message }
        messageRow.isHidden = message == nil
        setText(messageLabel, message?.title ?? ""); messageLabel.toolTip = message?.title
        let libraryFailure: Bool
        if case .library = message { libraryFailure = true } else { libraryFailure = false }
        retryButton.isHidden = !libraryFailure; retryButton.isEnabled = libraryFailure && page?.loading == false
        dismissButton.isHidden = libraryFailure
        if case .notice = message { messageDetailsButton.isHidden = true } else { messageDetailsButton.isHidden = false }
        let setup = state.setup_error != nil
        messageDetailsButton.title = messageDetailsVisible ? (setup ? "Hide fix" : "Hide details") : (setup ? "Show fix" : "Details")
        messageScroll.isHidden = !messageDetailsVisible
        let details = messageDetailsVisible ? message?.details ?? "" : ""
        if messageDetails.string != details { messageDetails.string = details; messageDetails.scrollToBeginningOfDocument(nil) }
    }
    @objc private func toggleMessageDetails(_ sender: Any?) {
        messageDetailsVisible.toggle(); browserDirty = true; render()
        view.window?.makeFirstResponder(messageDetailsVisible ? messageDetails as NSView : messageDetailsButton)
        if messageDetailsVisible, let issue = state.setup_error {
            let range = (messageDetails.string as NSString).range(of: issue.command)
            if range.location != NSNotFound { messageDetails.setSelectedRange(range) }
        }
    }
    private func renderAccount() {
        let selected = state.profiles.first { $0.id == state.profile }
        let missing = state.profile != nil && selected == nil
        let browserName = selected?.label.components(separatedBy: " · ").first ?? "your browser"
        let name = state.account.components(separatedBy: " · ").first ?? state.account
        let heading: String
        let status: String
        let symbol: String
        if browserError != nil {
            heading = "Couldn't open \(browserName)"; status = "Open the selected browser and sign in to YouTube Music."; symbol = "exclamationmark.circle"
        } else if state.account_checking {
            heading = "Connecting…"; status = "Checking your selected browser session."; symbol = "person.crop.circle"
        } else if state.signed_in {
            heading = name; status = "Connected to YouTube Music"; symbol = "checkmark.circle.fill"
        } else if state.account_unverified {
            heading = "Connection not verified"; status = "Reconnect to check this browser session."; symbol = "wifi.exclamationmark"
        } else if permissionRequired {
            heading = "Allow browser access"; status = "Enable YTfast in Full Disk Access, then reopen."; symbol = "lock.shield"
        } else if missing {
            heading = "Profile unavailable"; status = "Choose a listed profile or restore the selected one."; symbol = "person.crop.circle.badge.exclamationmark"
        } else if state.account.localizedCaseInsensitiveContains("keychain") {
            heading = "Unlock the browser session"; status = "Reconnect and allow the browser’s Safe Storage prompt."; symbol = "key"
        } else {
            heading = "Connect YouTube Music"; status = "Open \(browserName), sign in, then connect."; symbol = "music.note"
        }
        setText(accountTitle, heading); setText(accountStatus, status)
        accountTitle.toolTip = heading
        accountIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 26, weight: .regular))
        accountIcon.contentTintColor = state.signed_in ? NativeTheme.success : NativeTheme.accent
        busy(accountSpinner, state.account_checking)
        let choices = (missing ? [Profile(id: state.profile!, label: "Selected profile unavailable")] : []) + state.profiles
        if profilePicker.itemArray.compactMap({ $0.representedObject as? String }) != choices.map(\.id) ||
           profilePicker.itemTitles != choices.map(\.label) {
            profilePicker.removeAllItems()
            for profile in choices {
                profilePicker.addItem(withTitle: profile.label)
                profilePicker.lastItem?.representedObject = profile.id
                profilePicker.lastItem?.isEnabled = !missing || profile.id != state.profile
            }
        }
        if let selected = state.profile, let item = profilePicker.itemArray.first(where: { $0.representedObject as? String == selected }) { profilePicker.select(item) }
        profilePicker.isHidden = choices.count <= 1
        profilePicker.isEnabled = !state.account_checking && choices.count > 1
        profileLabel.isHidden = !profilePicker.isHidden
        setText(profileLabel, selected?.label ?? (missing ? "Selected profile unavailable" : (state.profiles.first?.label ?? "Chrome, Brave, Chromium or Helium")))
        profilePicker.menu?.autoenablesItems = false
        reconnectButton.title = state.account_checking ? "Connecting…" : (state.signed_in || state.profile != nil ? "Reconnect" : "Connect")
        reconnectButton.isEnabled = !state.account_checking
        browserButton.title = state.signed_in || state.account_unverified ? "Open browser" : "Sign in"
        accessButton.isHidden = !permissionRequired
        detailsButton.isHidden = browserError == nil && (state.signed_in || state.account_checking)
        detailsButton.title = detailsVisible ? "Hide details" : "Details"
        accountDetails.isHidden = !detailsVisible
        setText(accountDetails, browserError ?? state.account); accountDetails.toolTip = browserError ?? state.account
    }

    private func updateVisibleRows() {
        table.enumerateAvailableRowViews { [weak self] rowView, index in
            guard let self, self.rows.indices.contains(index), let cell = rowView.view(atColumn: 0) as? MusicCell else { return }
            self.configure(cell, index)
        }
    }
    private func configure(_ cell: MusicCell, _ index: Int) {
        let row = rows[index]
        cell.configure(row, adding: location.song != nil, current: row.video != nil && row.video == state.track?.id,
            action: state.playbackDisplay.action, loading: state.loading, enabled: state.signed_in && !state.account_checking && !state.adding, shuffled: state.shuffle)
        let generation = accountGeneration
        let operation = rowPlayOperation(row)
        cell.playAction = { [weak self] in self?.performRowAction(row, operation: operation, generation: generation) }
        cell.addAction = { [weak self] in self?.performRowAction(row, operation: "add", generation: generation) }
    }
    private func loadCurrent(force: Bool = false) {
        guard visible, browserExpanded, state.signed_in, !showingAccount,
              !location.isSearch || !location.query.isEmpty else { return }
        send(["op": "browse", "target": location.target, "force": force])
    }
    private func resumeBrowsing() {
        guard browserExpanded else { return }
        if searchPending { submitSearch() } else { loadCurrent() }
    }
    func navigate(_ next: Location, remember: Bool = true, load: Bool = true) {
        _ = view
        browserExpanded = true
        searchWork?.cancel(); searchWork = nil; searchPending = false
        if remember {
            location.scroll = scroll.contentView.bounds.origin; history.append(location)
            if history.count > 16 { history.removeFirst() }
        }
        if !location.isSearch, next.isSearch {
            searchViewportHeight = max(176, min(220, browserHeight?.constant ?? 176))
        }
        showingAccount = false; location = next; browserDirty = true; restoreScroll = true
        if next.isSearch && next.query.isEmpty { pages.removeAll(); send(["op": "collapse"]) }
        // Synchronize only on navigation. Backend updates must never replace
        // the field editor's raw draft, selection or marked text.
        if search.stringValue != next.searchText { search.stringValue = next.searchText }
        if let index = next.libraryIndex { libraryIndex = index }
        if visible { render() }
        if load { loadCurrent() }
    }
    @objc func changeSection(_ sender: NSSegmentedControl) {
        guard sender.selectedSegment >= 0 else { return }
        let index = sender.selectedSegment
        if browserExpanded && !showingAccount && location.song == nil && location.libraryIndex == index {
            collapseBrowser(); return
        }
        libraryIndex = index; history.removeAll()
        navigate(.library(libraryIndex), remember: false)
    }
    @objc func back(_ sender: Any?) {
        if showingAccount {
            showingAccount = false; browserExpanded = accountReturnExpanded
            browserDirty = true; render(); resumeBrowsing(); return
        }
        guard let previous = history.popLast() else {
            collapseBrowser()
            return
        }
        navigate(previous, remember: false)
    }
    func escape() {
        if messageDetailsVisible { toggleMessageDetails(nil); return }
        if showingAccount || browserExpanded { back(nil) } else { closeRequested?() }
    }
    func collapseBrowser() {
        if browserExpanded { location.scroll = scroll.contentView.bounds.origin; restoreScroll = true }
        browserExpanded = false; showingAccount = false; browserDirty = true
        searchWork?.cancel(); searchWork = nil
        pages.removeAll()
        view.window?.makeFirstResponder(playButton.isEnabled ? playButton : searchButton)
        if visible { render() }
        send(["op": "collapse"])
    }
    @objc func toggleSearch(_ sender: Any?) {
        if browserExpanded && !showingAccount && location.isSearch { collapseBrowser() }
        else { focusSearch() }
    }
    @objc func refreshPage(_ sender: Any?) { loadCurrent(force: true) }
    @objc func loadMore(_ sender: Any?) { send(["op": "more", "key": location.key]) }
    @objc func playPage(_ sender: Any?) {
        if let page = pages[location.key], let target = page.play {
            send(["op": "play", "target": target, "source": page.title.isEmpty ? location.title : page.title, "collection": true])
        }
    }
    @objc func toggle(_ sender: Any?) { send(["op": "transport", "action": "toggle"]) }
    @objc private func performPlaybackAction(_ sender: Any?) {
        let action = state.playbackDisplay.action == .play ? "play" : "pause"
        send(["op": "transport", "action": action])
    }
    @objc func previous(_ sender: Any?) { send(["op": "transport", "action": "previous"]) }
    @objc func next(_ sender: Any?) { send(["op": "transport", "action": "next"]) }
    @objc func shuffle(_ sender: Any?) { send(["op": "shuffle"]) }
    @objc func mute(_ sender: Any?) {
        let current = volume.doubleValue
        if current > 0 { lastAudibleVolume = current }
        volume.doubleValue = current > 0 ? 0 : lastAudibleVolume
        volumeChanged(volume)
    }
    @objc func seekChanged(_ sender: NSSlider) {
        renderTimes(sender.doubleValue)
        if !seek.editing, let video = state.track?.id {
            sendSeek(sender.doubleValue, video: video)
        }
    }
    private func commitSeek() {
        if let video = seekSongID, video == state.track?.id, !state.loading { sendSeek(seek.doubleValue, video: video) }
        else { renderPosition() }
        seekSongID = nil
    }
    private func sendSeek(_ value: Double, video: String) {
        seek.expect(value) { [weak self] in self?.renderPosition() }
        send(["op": "seek", "value": value, "video": video])
    }
    @objc func volumeChanged(_ sender: NSSlider) {
        guard visible else { return }
        let value = sender.doubleValue.rounded()
        renderVolume(value)
        if !volume.editing {
            volume.expect(value) { [weak self] in self?.renderReportedVolume() }
            sendVolume(value)
        } else { sendDragVolume() }
    }
    private func sendDragVolume() {
        let value = volume.doubleValue.rounded()
        guard volumeTimer == nil, value != lastSentVolume else { return }
        sendVolume(value)
        let timer = Timer(timeInterval: 0.05, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.volumeTimer = nil
            self.sendDragVolume()
        }
        RunLoop.main.add(timer, forMode: .common)
        volumeTimer = timer
    }
    private func endVolumeDrag() {
        volumeTimer?.invalidate(); volumeTimer = nil
        let value = volume.doubleValue.rounded()
        guard visible, lastSentVolume != nil || value != state.volume else { return }
        volume.expect(value) { [weak self] in self?.renderReportedVolume() }
        if lastSentVolume != value { sendVolume(value) }
    }
    private func sendVolume(_ value: Double) {
        lastSentVolume = value
        send(["op": "volume", "value": value])
    }
    @objc func dismissMessage(_ sender: Any?) { send(["op": "dismiss"]) }
    @objc func reconnect(_ sender: Any?) { guard !state.account_checking else { return }; browserError = nil; send(["op": "reconnect"]) }
    @objc func quit(_ sender: Any?) { send(["op": "quit"]) }
    @objc func addSong(_ sender: Any?) {
        guard let song = state.track, state.signed_in, !state.adding, !state.loading else { return }
        beginAdding(song)
    }
    private func beginAdding(_ song: Song) {
        var destination = Location.library(0); destination.song = song
        navigate(destination)
    }
    func activateSelectedRow() {
        let index = table.selectedRow
        guard rows.indices.contains(index), state.signed_in, !state.account_checking else { return }
        let row = rows[index]
        if let song = location.song, let playlist = row.editable {
            send(["op": "add", "playlist": playlist, "video": song.id]); back(nil)
        } else if let target = row.browse, let destination = Location.from(target, title: row.title) {
            navigate(destination)
        } else if row.play != nil {
            performRowAction(row, operation: rowPlayOperation(row), generation: accountGeneration)
        }
    }
    private func rowPlayOperation(_ row: Row) -> String {
        guard let video = row.video, video == state.track?.id else { return "play" }
        return state.playbackDisplay.action == .play ? "resume" : "pause"
    }
    private func play(_ row: Row, target: String) {
        if let video = row.video, video == state.track?.id { send(["op": "transport", "action": "play", "video": video]) }
        else {
            if let id = row.video { pendingSong = Song(id: id, title: row.title, artist: row.subtitle) }
            let source = row.browse != nil ? row.title : (pages[location.key]?.title.isEmpty == false ? pages[location.key]!.title : location.title)
            send(["op": "play", "target": target, "source": source, "collection": row.browse != nil])
        }
    }
    private func performRowAction(_ row: Row, operation: String, generation: Int) {
        guard generation == accountGeneration, state.signed_in, !state.account_checking, !state.adding else { return }
        switch operation {
        case "play": if let target = row.play { play(row, target: target) }
        case "pause", "resume":
            guard let video = row.video, video == state.track?.id else { return }
            send(["op": "transport", "action": operation == "resume" ? "play" : "pause", "video": video])
        case "add": if let id = row.video { beginAdding(Song(id: id, title: row.title, artist: row.subtitle)) }
        case "open": if let target = row.browse, let destination = Location.from(target, title: row.title) { navigate(destination) }
        default: break
        }
    }
    func makeRowMenu(_ index: Int) -> NSMenu? {
        guard rows.indices.contains(index), location.song == nil else { return nil }
        let row = rows[index], menu = NSMenu()
        menu.autoenablesItems = false
        menu.appearance = view.effectiveAppearance
        var choices: [(String, String)] = []
        if row.play != nil { choices.append((row.video != nil && row.video == state.track?.id ? state.playbackDisplay.action.title : (state.shuffle && row.browse != nil ? "Shuffle" : "Play"), rowPlayOperation(row))) }
        if row.browse != nil { choices.append(("Open", "open")) }
        if row.video != nil { choices.append(("Add to playlist…", "add")) }
        for (title, operation) in choices {
            let item = NSMenuItem(title: title, action: #selector(rowMenuAction(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = RowActionBox(row, operation: operation, generation: accountGeneration)
            item.isEnabled = state.signed_in && !state.account_checking && !state.adding
            menu.addItem(item)
        }
        return menu.items.isEmpty ? nil : menu
    }
    @objc func rowMenuAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? RowActionBox else { return }
        performRowAction(action.row, operation: action.operation, generation: action.generation)
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { MusicRowView() }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
        guard rows.indices.contains(index) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("music-cell")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? MusicCell ?? MusicCell()
        cell.identifier = identifier; configure(cell, index); return cell
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
        guard notification.object as AnyObject? === search,
              let editor = search.currentEditor() as? NSTextView else { return }
        editor.isAutomaticTextCompletionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isGrammarCheckingEnabled = false
        editor.isAutomaticDataDetectionEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.contentType = nil
        if #available(macOS 14.0, *) { editor.inlinePredictionType = .no }
        if #available(macOS 15.0, *) { editor.writingToolsBehavior = .none }
        editor.insertionPointColor = NativeTheme.accent
        editor.selectedTextAttributes = [.foregroundColor: NativeTheme.text, .backgroundColor: NativeTheme.accent.withAlphaComponent(0.3)]
    }

    func controlTextDidChange(_ notification: Notification) {
        guard notification.object as AnyObject? === search else { return }
        enterSearch(immediate: false)
    }
    private func enterSearch(immediate: Bool) {
        searchWork?.cancel(); searchWork = nil
        // Let the input method finish composing. A pending prior query is
        // resumed only after committed text arrives or browsing is resumed.
        if let editor = search.currentEditor() as? NSTextView, editor.hasMarkedText() { return }
        let draft = search.stringValue
        let query = String(draft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        guard !query.isEmpty else {
            searchPending = false
            if location.isSearch { navigate(.search(), remember: false, load: false) }
            return
        }
        guard state.signed_in else { return }
        let target = encodeTarget("Search", ["query": query, "params": NSNull()])
        guard var destination = Location.from(target, title: "Search") else { return }
        destination.searchText = draft
        let changed = location.key != destination.key
        if changed { navigate(destination, remember: !location.isSearch, load: false) }
        else { location.searchText = draft }
        if !changed && !searchPending { return }
        searchPending = true; browserDirty = true
        if visible { render() }
        if immediate { submitSearch() }
        else {
            let work = DispatchWorkItem { [weak self] in self?.submitSearch() }
            searchWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + Self.searchDelay, execute: work)
        }
    }
    private func submitSearch() {
        searchWork?.cancel(); searchWork = nil
        guard searchPending, !location.query.isEmpty else { return }
        searchPending = false; browserDirty = true
        if visible { render() }
        loadCurrent()
    }
    @objc func searchNow(_ sender: Any?) { enterSearch(immediate: true) }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === search, !textView.hasMarkedText() else { return false }
        if commandSelector == NSSelectorFromString("moveDown:") || commandSelector == NSSelectorFromString("insertNewline:") {
            searchNow(nil)
            if !rows.isEmpty {
                table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                table.scrollRowToVisible(0); view.window?.makeFirstResponder(table)
            }
            return true
        }
        if commandSelector == NSSelectorFromString("insertTab:"), !rows.isEmpty {
            if table.selectedRow < 0 { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
            table.scrollRowToVisible(table.selectedRow)
            view.window?.makeFirstResponder(table); return true
        }
        if commandSelector == NSSelectorFromString("cancelOperation:") { escape(); return true }
        return false
    }

    func focusSearch() {
        guard state.signed_in else { return }
        showingAccount = false; browserDirty = true
        // Restore any location beneath Add before choosing the Search launcher.
        while location.song != nil { navigate(history.popLast() ?? .library(libraryIndex), remember: false, load: false) }
        if !location.isSearch {
            history.removeAll()
            navigate(.search(), remember: false, load: false)
        } else { browserExpanded = true }
        resumeBrowsing()
        if visible { render(); view.window?.makeFirstResponder(search); search.selectText(nil) }
    }
    @objc func showAccount(_ sender: Any?) {
        if !showingAccount { accountReturnExpanded = browserExpanded }
        showingAccount.toggle(); detailsVisible = false; browserDirty = true
        if showingAccount { searchWork?.cancel(); searchWork = nil }
        else { browserExpanded = accountReturnExpanded }
        if visible { render() }
        if !showingAccount { resumeBrowsing() }
    }
    @objc private func selectProfile(_ sender: NSPopUpButton) {
        guard let id = sender.selectedItem?.representedObject as? String, id != state.profile else { return }
        send(["op": "profile", "id": id])
    }
    @objc private func toggleDetails(_ sender: Any?) { detailsVisible.toggle(); browserDirty = true; if visible { render() } }
    func makeMoreMenu() -> NSMenu {
        let menu = NSMenu(); menu.autoenablesItems = false
        let normalization = NSMenuItem(title: "Volume normalization", action: #selector(toggleNormalization(_:)), keyEquivalent: "")
        normalization.target = self; normalization.state = state.normalize ? .on : .off
        normalization.toolTip = "Lower unusually loud tracks without adding gain."
        menu.addItem(normalization)
        menu.appearance = view.effectiveAppearance
        let themes = NSMenu(title: "Theme")
        themes.appearance = menu.appearance
        for preset in ThemePreset.allCases {
            let item = themes.addItem(withTitle: preset.title, action: #selector(selectTheme(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = preset.rawValue
            item.state = preset == NativeTheme.current ? .on : .off
        }
        menu.addItem(withTitle: themes.title, action: nil, keyEquivalent: "").submenu = themes
        menu.addItem(.separator())
        let quality = NSMenuItem(title: state.format ?? "Audio quality unavailable", action: nil, keyEquivalent: "")
        quality.isEnabled = false; menu.addItem(quality); menu.addItem(.separator())
        for (title, action, key) in [("Open YouTube Music", #selector(openSignIn(_:)), ""), ("Full Disk Access…", #selector(openDiskAccess(_:)), ""), ("Quit YTfast", #selector(quit(_:)), "q")] {
            if !key.isEmpty { menu.addItem(.separator()) }
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key); item.target = self; menu.addItem(item)
        }
        return menu
    }
    @objc private func selectTheme(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String, let preset = ThemePreset(rawValue: value) else { return }
        themeSelected?(preset)
    }
    @objc func toggleNormalization(_ sender: Any?) { send(["op": "normalize", "enabled": !state.normalize]) }
    @objc private func showMore(_ sender: Any?) {
        makeMoreMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: overflowButton.bounds.maxY + 4), in: overflowButton)
    }
    @objc func openSignIn(_ sender: Any?) {
        browserError = nil; detailsVisible = false; browserDirty = true
        if visible { render() }
        let workspace = NSWorkspace.shared
        let supported = [
            (profilePrefix: "google/chrome/", bundleID: "com.google.Chrome"),
            (profilePrefix: "bravesoftware/brave-browser/", bundleID: "com.brave.Browser"),
            (profilePrefix: "chromium/", bundleID: "org.chromium.Chromium"),
            (profilePrefix: "net.imput.helium/", bundleID: "net.imput.helium")
        ]
        let selected = state.profile?.lowercased() ?? ""
        let preferred = supported.first { selected.hasPrefix($0.profilePrefix) } ?? supported[0]
        let url = URL(string: "https://music.youtube.com/")!
        let bundle = workspace.urlForApplication(withBundleIdentifier: preferred.bundleID)
            ?? (state.profile == nil ? supported.compactMap { workspace.urlForApplication(withBundleIdentifier: $0.bundleID) }.first : nil)
        guard let bundle else {
            showBrowserError("The selected browser is unavailable. Install it or select another listed profile.")
            return
        }
        let generation = accountGeneration
        workspace.open([url], withApplicationAt: bundle, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            guard let error else { return }
            let message = error.localizedDescription
            onMainRunLoop {
                guard let self, self.accountGeneration == generation else { return }
                self.showBrowserError(message)
            }
        }
    }
    private func showBrowserError(_ message: String) {
        browserError = message; detailsVisible = true; showingAccount = true; browserDirty = true
        if visible { render() }
    }
    @objc private func openDiskAccess(_ sender: Any?) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }
}
