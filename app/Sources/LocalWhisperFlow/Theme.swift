import SwiftUI

/// Type-scale helper. Reads the live user setting so any view rendered
/// after a change picks up the new scale.
enum Theme {
    static func scaled(_ size: CGFloat) -> Font {
        .system(size: size * Settings.shared.uiScale)
    }
}
