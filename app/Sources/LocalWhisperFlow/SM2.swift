import Foundation

/// Anki-style SM-2 spaced repetition. Pure — no I/O, fully unit-testable.
enum SM2Grade { case again, good, easy }

struct SM2State: Equatable {
    var intervalDays: Double
    var ease: Double
    var reps: Int
    var lapses: Int
}

enum SM2 {
    static let minEase = 1.3
    static let maxInterval = 365.0

    static func next(_ s: SM2State, grade: SM2Grade) -> SM2State {
        var out = s
        switch grade {
        case .again:
            out.reps = 0
            out.lapses += 1
            out.ease = max(minEase, s.ease - 0.20)
            out.intervalDays = 1
        case .good:
            out.reps = s.reps + 1
            out.ease = s.ease
            switch s.reps {
            case 0: out.intervalDays = 1
            case 1: out.intervalDays = 6
            default: out.intervalDays = (s.intervalDays * s.ease).rounded()
            }
        case .easy:
            out.reps = s.reps + 1
            out.ease = s.ease + 0.15
            out.intervalDays = s.reps == 0 ? 4 : (s.intervalDays * s.ease * 1.3).rounded()
        }
        out.intervalDays = min(out.intervalDays, maxInterval)
        return out
    }
}
