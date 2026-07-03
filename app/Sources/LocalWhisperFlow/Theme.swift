import SwiftUI

/// App-wide design tokens. Apple-native by default: SF Pro system font, a
/// single cohesive accent (Wispr-style indigo), and a slightly larger base
/// size. Colors are semantic and adapt to light/dark automatically.
enum Theme {
    /// Brand accent — a vivid indigo close to Wispr Flow's, readable in both modes.
    static let accent = Color(red: 0.36, green: 0.34, blue: 0.86)      // ~#5C57DB
    /// Recording red (matches the design system's "recording red" note).
    static let recording = Color(red: 0.94, green: 0.27, blue: 0.27)   // ~#EF4444

    /// Body size, a touch larger than the macOS default (13) per the brief.
    static var baseSize: CGFloat { 15 * Settings.shared.uiScale }

    static func scaled(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size * Settings.shared.uiScale, weight: weight)
    }
}

/// Modern rounded-card container for `GroupBox`. Applied once at the dashboard
/// root via `.groupBoxStyle(LWFCardStyle())` — every existing GroupBox becomes
/// a soft card, replacing the dated inset-box look with zero per-call changes.
struct LWFCardStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            configuration.label
            configuration.content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07))
        )
        .shadow(color: .black.opacity(0.05), radius: 7, y: 2)
    }
}

/// A soft surface used for detail panels / inline blocks (Wispr-style).
struct LWFSurface: ViewModifier {
    var tint: Color = Color(nsColor: .controlBackgroundColor)
    var radius: CGFloat = 12
    func body(content: Content) -> some View {
        content
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(tint))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06))
            )
    }
}

extension View {
    func lwfSurface(tint: Color = Color(nsColor: .controlBackgroundColor), radius: CGFloat = 12) -> some View {
        modifier(LWFSurface(tint: tint, radius: radius))
    }
}
