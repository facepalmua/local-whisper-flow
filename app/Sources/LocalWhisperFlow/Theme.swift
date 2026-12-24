import AppKit
import SwiftUI

/// App-wide design tokens. Light, airy aesthetic (matching the reference apps):
/// a soft gray canvas, white elevated cards, one confident blue accent, and a
/// slightly larger SF Pro base size.
enum Theme {
    /// One value for light mode, one for dark.
    static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        func ns(_ v: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? ns(dark) : ns(light) })
    }

    static let accent = dynamic(0x4566EB, 0x6F8BFF)
    static let accentDeep = dynamic(0x2E47B8, 0x3F57C4)
    static let recording = dynamic(0xEF4444, 0xFF6B6B)

    static let canvas = dynamic(0xF4F5FA, 0x14161F)
    static let card = dynamic(0xFFFFFF, 0x1F2230)
    static let inset = dynamic(0xF0F2F8, 0x2A2E3F)
    static let line = dynamic(0xE1E4EE, 0x363B4F)
    static let text = dynamic(0x1A1C26, 0xF1F3FA)
    static let textMuted = dynamic(0x61667A, 0xA7ADC2)

    // Feedback: always shown with an icon and words, never colour alone.
    static let good = dynamic(0x1E8E4E, 0x5BD98C)
    static let goodFill = dynamic(0xDDF6E6, 0x17392A)
    static let bad = dynamic(0xC9302C, 0xFF8A85)
    static let badFill = dynamic(0xFDE5E3, 0x44211F)
    static let sun = dynamic(0xB86E00, 0xFFC24B)       // XP and streak

    /// Unit colours: (face, edge). White text on every face passes 4.5:1.
    static func unit(_ name: String) -> (face: Color, edge: Color) {
        let c: (UInt32, UInt32) = switch name {
        case "green": (0x1F8449, 0x145C32)
        case "coral": (0xC8453B, 0x8F2C24)
        case "violet": (0x7A4FD0, 0x553596)
        case "teal": (0x0F7C86, 0x09565D)
        case "amber": (0xA85F00, 0x764200)
        case "pink": (0xBE3F7D, 0x872A57)
        default: (0x4566EB, 0x2E47B8)
        }
        return (dynamic(c.0, c.0), dynamic(c.1, c.1))
    }

    static func round(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font {
        .system(size: size * Settings.shared.uiScale, weight: weight, design: .rounded)
    }

    /// Body size, a touch larger than the macOS default (13) per the brief.
    static var baseSize: CGFloat { 15 * Settings.shared.uiScale }

    static func scaled(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size * Settings.shared.uiScale, weight: weight)
    }
    /// Section header font — bold, clearly above body in the hierarchy.
    static var sectionTitle: Font { scaled(17, weight: .semibold) }
}

/// White elevated card for `GroupBox`. Applied once at the dashboard root via
/// `.groupBoxStyle(LWFCardStyle())` — every GroupBox becomes a soft floating
/// card with generous padding and a gentle shadow.
struct LWFCardStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            configuration.label
            configuration.content
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.card))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Theme.line)
        )
    }
}

/// A soft inner surface for inline blocks (raw/cleaned text, coach panels).
struct LWFSurface: ViewModifier {
    var tint: Color = Theme.inset
    var radius: CGFloat = 12
    func body(content: Content) -> some View {
        content
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(tint))
    }
}

extension View {
    func lwfSurface(tint: Color = Theme.inset, radius: CGFloat = 12) -> some View {
        modifier(LWFSurface(tint: tint, radius: radius))
    }
    /// Soft gray page background behind scrolling content.
    func lwfCanvas() -> some View {
        background(Theme.canvas)
    }
}

/// Chunky "pressable" button: a solid face on a darker edge that sinks on click.
struct ChunkyButton: ButtonStyle {
    var face: Color = Theme.unit("blue").face
    var edge: Color = Theme.unit("blue").edge
    var wide = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var still

    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed && !still
        configuration.label
            .font(Theme.round(15))
            .foregroundStyle(enabled ? .white : Theme.textMuted)
            .padding(.horizontal, 22).padding(.vertical, 12)
            .frame(maxWidth: wide ? .infinity : nil)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(enabled ? face : Theme.inset))
            .offset(y: down ? 4 : 0)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(enabled ? edge : Theme.line).offset(y: 4))
            .padding(.bottom, 4)
            .contentShape(Rectangle())
    }
}

/// Outlined tile for answers and word chips.
struct TileButton: ButtonStyle {
    var selected = false
    var tint: Color = Theme.accent
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.round(16, .semibold))
            .foregroundStyle(selected ? tint : Theme.text)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(selected ? tint.opacity(0.13) : .clear))
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(selected ? tint : Theme.line, lineWidth: 2))
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(selected ? tint : Theme.line).offset(y: 3))
            .padding(.bottom, 3)
            .contentShape(Rectangle())
    }
}

/// Light gray capsule — secondary actions.
struct LWFSecondaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 16).padding(.vertical, 9)
            .background(Capsule().fill(Theme.inset))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
