import AppKit

enum ThemePreset: String, CaseIterable {
    case systemGlass, oledDark, graphite, paperLight, highContrast

    var title: String {
        switch self {
        case .systemGlass: return "System Glass"
        case .oledDark: return "OLED Dark"
        case .graphite: return "Graphite"
        case .paperLight: return "Paper Light"
        case .highContrast: return "High Contrast"
        }
    }

    var appearance: NSAppearance {
        let system = NSApplication.shared.effectiveAppearance
        switch self {
        // A status item's appearance can follow the menu bar and wallpaper.
        // Use the application's appearance for panel chrome and its content.
        case .systemGlass, .highContrast: return system
        // AppKit selects the accessibility variants of Aqua and Dark Aqua
        // when Increase Contrast is active. Their variant names are for matching.
        case .oledDark, .graphite: return NSAppearance(named: .darkAqua) ?? system
        case .paperLight: return NSAppearance(named: .aqua) ?? system
        }
    }
}

private func rgb(_ value: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
            green: CGFloat((value >> 8) & 255) / 255,
            blue: CGFloat(value & 255) / 255, alpha: 1)
}

private struct Palette {
    let base, surface, text, accent, success: NSColor

    static let glassLight = Palette(base: rgb(0xebecee), surface: .white.withAlphaComponent(0.54),
        text: .labelColor, accent: .controlAccentColor, success: rgb(0x267143))
    static let glassDark = Palette(base: rgb(0x252629), surface: .white.withAlphaComponent(0.08),
        text: .labelColor, accent: .controlAccentColor, success: .systemGreen)

    // Oxocarbon base00/base06/base12/base13 with an OLED black root.
    // nyoom-engineering/oxocarbon.nvim @ cd6523a (MIT), ThirdParty/Oxocarbon-LICENSE.txt.
    static let oled = Palette(base: .black, surface: rgb(0x161616), text: .white,
        accent: rgb(0xff7eb6), success: rgb(0x42be65))
    static let graphite = Palette(base: rgb(0x292b2e), surface: rgb(0x43464b).withAlphaComponent(0.81),
        text: rgb(0xf4f5f6), accent: rgb(0xd0d5dc), success: rgb(0xabcebc))
    static let paper = Palette(base: rgb(0xf1ede5), surface: rgb(0xfffcf6), text: rgb(0x302d28),
        accent: rgb(0x715638), success: rgb(0x356345))
    static let contrastLight = Palette(base: .white, surface: .white, text: .black,
        accent: .black, success: rgb(0x005d35))
    static let contrastDark = Palette(base: .black, surface: .black, text: .white,
        accent: .white, success: rgb(0x94f5ad))
}

enum NativeTheme {
    static var current = ThemePreset.systemGlass
    private static var increaseContrast = false
    static var strongEdges: Bool { current == .highContrast || increaseContrast }

    private static func palette(for appearance: NSAppearance) -> Palette {
        switch current {
        case .oledDark: return .oled
        case .graphite: return .graphite
        case .paperLight: return .paper
        case .systemGlass, .highContrast:
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            if current == .highContrast { return dark ? .contrastDark : .contrastLight }
            return dark ? .glassDark : .glassLight
        }
    }

    // Cells, editors and buttons retain these colors across a preset change.
    // AppKit resolves them under the drawing view's effective appearance.
    private static func token(_ key: KeyPath<Palette, NSColor>) -> NSColor {
        NSColor(name: nil) { palette(for: $0)[keyPath: key] }
    }

    static let base = token(\.base)
    static let surface = token(\.surface)
    static let text = token(\.text)
    static let accent = token(\.accent)
    static let success = token(\.success)
    static let secondary = NSColor(name: nil) { palette(for: $0).text.withAlphaComponent(strongEdges ? 0.9 : 0.72) }
    static let border = NSColor(name: nil) { palette(for: $0).text.withAlphaComponent(strongEdges ? 0.66 : 0.17) }
    static let hover = NSColor(name: nil) { palette(for: $0).text.withAlphaComponent(strongEdges ? 0.20 : 0.10) }

    // The user's accent can range from yellow to purple. Choose the glyph
    // with the greater contrast against the resolved sRGB fill.
    static let onAccent = NSColor(name: nil) { appearance in
        guard let color = palette(for: appearance).accent.usingColorSpace(.sRGB) else { return .white }
        func linear(_ channel: CGFloat) -> CGFloat {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
        return luminance > 0.179 ? .black : .white
    }

    static func install(on panel: PlayerPanel) {
        let workspace = NSWorkspace.shared
        increaseContrast = workspace.accessibilityDisplayShouldIncreaseContrast
        let appearance = current.appearance
        panel.view.appearance = appearance
        if let root = panel.view as? ThemeSurface {
            let palette = palette(for: appearance)
            if workspace.accessibilityDisplayShouldReduceTransparency {
                root.fill = palette.base
            } else {
                switch current {
                case .systemGlass:
                    let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    root.fill = dark ? .black.withAlphaComponent(0.16) : .clear
                case .graphite:
                    root.fill = NSColor(white: 0.1, alpha: 0.5)
                default:
                    root.fill = palette.base
                }
            }
        }
        panel.titleLabel.textColor = text
        panel.artistLabel.textColor = secondary
        panel.search.textColor = text
        panel.search.backgroundColor = surface
        // These AppKit cells cache their rendered tint. A switch between two
        // dark presets must give the setter a different color value.
        panel.view.effectiveAppearance.performAsCurrentDrawingAppearance {
            let tint = accent.usingColorSpace(.sRGB) ?? accent
            switch current {
            case .systemGlass: panel.sections.selectedSegmentBezelColor = nil
            case .oledDark: panel.sections.selectedSegmentBezelColor = tint.withAlphaComponent(0.22)
            default: panel.sections.selectedSegmentBezelColor = tint
            }
            panel.seek.trackFillColor = tint
            panel.volume.trackFillColor = tint
        }

        func repaint(_ view: NSView) {
            view.needsDisplay = true
            view.subviews.forEach(repaint)
        }
        repaint(panel.view)
    }
}

/// The popover supplies glass from edge to edge, including its arrow.
/// Translucent presets tint that material. Solid presets cover it.
final class ThemeSurface: NSView {
    fileprivate var fill = NSColor.clear {
        didSet { needsDisplay = true }
    }
    override var isOpaque: Bool { fill.alphaComponent == 1 }
    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        dirtyRect.fill()
    }
}
