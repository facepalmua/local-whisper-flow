import Foundation

/// The single most useful correction from a coach pass, formatted for the
/// floating overlay. Pure + testable.
struct Nudge: Equatable {
    enum Kind: Equatable { case grammar, wordChoice }
    let quote: String
    let fixed: String
    let note: String
    let kind: Kind

    /// Compact overlay line, e.g. "I went yesterday  ✎ use past for yesterday".
    var overlayText: String {
        let base = note.isEmpty ? fixed : "\(fixed)  ✎ \(note)"
        return base.count > 110 ? String(base.prefix(109)) + "…" : base
    }
}

enum NudgePicker {
    /// Grammar outranks word-choice (matters more day to day); nil if clean.
    static func pick(_ f: CoachService.Feedback) -> Nudge? {
        if let g = f.grammar.first {
            return Nudge(quote: g.quote, fixed: g.correction, note: g.explanation, kind: .grammar)
        }
        if let w = f.word_choice.first {
            return Nudge(quote: w.quote, fixed: w.better, note: w.explanation, kind: .wordChoice)
        }
        return nil
    }
}
