import SwiftUI

/// App-wide design tokens. Light, airy aesthetic (matching the reference apps):
/// a soft gray canvas, white elevated cards, one confident blue accent, and a
/// slightly larger SF Pro base size.
enum Theme {
    /// Confident royal-blue accent (like the reference fitness/skincare apps).
    static let accent = Color(red: 0.27, green: 0.40, blue: 0.92)      // ~#4566EB
    static let accentDeep = Color(red: 0.18, green: 0.28, blue: 0.72)  // gradient end
    static let recording = Color(red: 0.94, green: 0.27, blue: 0.27)   // ~#EF4444

    /// Soft gray page canvas that white cards float on.
    static let canvas = Color(red: 0.949, green: 0.949, blue: 0.969)   // ~#F2F2F7
    /// Card / surface fill.
    static let card = Color.white
    /// Primary and secondary text.
    static let text = Color(red: 0.10, green: 0.11, blue: 0.15)        // near-black slate
    static let textMuted = Color(red: 0.45, green: 0.47, blue: 0.52)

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
                .strokeBorder(Color.black.opacity(0.04))
        )
        .shadow(color: .black.opacity(0.06), radius: 14, y: 5)
    }
}

/// A soft inner surface for inline blocks (raw/cleaned text, coach panels).
struct LWFSurface: ViewModifier {
    var tint: Color = Color(red: 0.96, green: 0.96, blue: 0.98)
    var radius: CGFloat = 12
    func body(content: Content) -> some View {
        content
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(tint))
    }
}

extension View {
    func lwfSurface(tint: Color = Color(red: 0.96, green: 0.96, blue: 0.98), radius: CGFloat = 12) -> some View {
        modifier(LWFSurface(tint: tint, radius: radius))
    }
    /// Soft gray page background behind scrolling content.
    func lwfCanvas() -> some View {
        background(Theme.canvas)
    }
}

/// Filled accent capsule — the single primary CTA per screen.
struct LWFPrimaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 18).padding(.vertical, 10)
            .background(
                Capsule().fill(
                    LinearGradient(colors: [Theme.accent, Theme.accentDeep],
                                   startPoint: .top, endPoint: .bottom))
            )
            .shadow(color: Theme.accent.opacity(0.35), radius: 8, y: 3)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Light gray capsule — secondary actions.
struct LWFSecondaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 16).padding(.vertical, 9)
            .background(Capsule().fill(Color.black.opacity(0.055)))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
