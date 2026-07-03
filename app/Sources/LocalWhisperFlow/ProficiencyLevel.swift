import Foundation

/// Derives a coarse CEFR band from recent quiz accuracy + mistakes-per-100-words.
/// Pure and testable. Missing signals are neutral (stay B1).
enum ProficiencyLevel {
    static func estimate(quizAccuracy: Double?, mistakesPer100w: Double?) -> String {
        // Drop to A2 on any clear weak signal.
        if let a = quizAccuracy, a < 0.5 { return "A2" }
        if let m = mistakesPer100w, m >= 8 { return "A2" }
        // Rise to B2 only when both known signals are strong.
        if let a = quizAccuracy, a >= 0.85, let m = mistakesPer100w, m <= 3 { return "B2" }
        return "B1"
    }
}
