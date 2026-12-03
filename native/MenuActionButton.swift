// Adapted from Mino's MenuActionButton (MIT, Copyright (c) 2024 NAD).
// https://github.com/nad-bit/Mino/blob/0ee56b782b60c47ae1313d3f2c5c07bfb7497d0e/SwiftApp/Sources/RepoMenuItemView.swift#L21-L88
// License: native/ThirdParty/Mino-LICENSE.txt (also included in the app bundle).
// YTfast adaptations: draw without a per-button layer, track the visible area of
// a key window, and reset hover when disabled, hidden, or detached.
import AppKit

class MenuActionButton: NSButton {
    private var trackingArea: NSTrackingArea?
    private(set) var isHovered = false

    var baseColor: NSColor = .secondaryLabelColor {
        didSet { if !isHovered { updateTint() } }
    }
    var hoverColor: NSColor = .labelColor {
        didSet { if isHovered { updateTint() } }
    }

    var buttonShape: NSBezierPath {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
    }

    override func drawFocusRingMask() { buttonShape.fill() }
    override var focusRingMaskBounds: NSRect { buttonShape.bounds }

    /// Keep a solid accent behind the icon or title while showing pointer feedback.
    func drawPrimaryBackground() {
        let shape = buttonShape
        (isEnabled ? NativeTheme.accent : NativeTheme.hover).setFill()
        shape.fill()
        if isEnabled && (isHovered || isHighlighted) {
            NativeTheme.onAccent.withAlphaComponent(isHighlighted ? 0.12 : 0.06).setFill()
            shape.fill()
        }
    }

    func drawActionBackground(selectedColor: NSColor?) {
        if let selectedColor {
            selectedColor.withAlphaComponent(isHighlighted ? 0.24 : (isHovered ? 0.2 : 0.15)).setFill()
        } else if isEnabled && (isHovered || isHighlighted) {
            (isHighlighted ? NativeTheme.text.withAlphaComponent(0.16) : NativeTheme.hover).setFill()
        } else { return }
        buttonShape.fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect]
        let area = NSTrackingArea(rect: .zero, options: options, owner: self, userInfo: nil)
        trackingArea = area; addTrackingArea(area)
        reconcileHoverState()
    }

    private func reconcileHoverState() {
        // Reused rows may move while the pointer stays still. Reconcile both
        // entry and exit, rather than retaining a ghost hover from the old row.
        if isEnabled, !isHiddenOrHasHiddenAncestor, let window, window.isKeyWindow,
           visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) {
            setHovered(true)
        } else { setHovered(false) }
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard isEnabled, !isHiddenOrHasHiddenAncestor else { return }
        setHovered(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        setHovered(false)
    }

    private func setHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        updateTint()
        needsDisplay = true
    }

    private func updateTint() {
        contentTintColor = isEnabled ? (isHovered ? hoverColor : baseColor) : NativeTheme.secondary
    }

    override var isEnabled: Bool {
        didSet {
            guard oldValue != isEnabled else { return }
            reconcileHoverState()
            updateTint()
        }
    }
    override var isHidden: Bool { didSet { if oldValue != isHidden { reconcileHoverState() } } }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); reconcileHoverState() }
}
