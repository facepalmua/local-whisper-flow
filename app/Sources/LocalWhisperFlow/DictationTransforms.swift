import Foundation

/// Deterministic, offline transforms applied to every transcript:
/// replacement map → snippet expansion → spoken formatting commands.
/// Pure + fully testable; no LLM, no network.
enum DictationTransforms {
    /// Ordered pipeline. Empty maps / disabled formatting are no-ops.
    static func apply(_ text: String, replacements: [String: String],
                      snippets: [String: String], formatting: Bool,
                      trim: Bool = true) -> String {
        var out = applyMap(text, replacements)
        out = applyMap(out, snippets)
        if formatting { out = applyFormatting(out, trim: trim) }
        return out
    }

    /// Whole-phrase, case-insensitive find→replace. Longest keys first so
    /// multi-word triggers beat their prefixes. Empty keys are skipped.
    static func applyMap(_ text: String, _ map: [String: String]) -> String {
        guard !map.isEmpty else { return text }
        var out = text
        for key in map.keys.sorted(by: { $0.count > $1.count }) {
            let trimmed = key.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, let val = map[key] else { continue }
            let pattern = "\\b" + NSRegularExpression.escapedPattern(for: key) + "\\b"
            out = out.replacingOccurrences(
                of: pattern,
                with: NSRegularExpression.escapedTemplate(for: val),
                options: [.regularExpression, .caseInsensitive])
        }
        return out
    }

    /// Multi-word structural commands only (low ambiguity). Longer phrases first.
    private static let commands: [(String, String)] = [
        ("new paragraph", "\n\n"),
        ("new line", "\n"),
        ("bullet point", "\n- "),
        ("new bullet", "\n- "),
    ]

    /// `trim: false` keeps a leading break when a phrase STARTS with "new line".
    static func applyFormatting(_ text: String, trim: Bool = true) -> String {
        var out = text
        for (phrase, repl) in commands {
            let pattern = "\\s*\\b" + NSRegularExpression.escapedPattern(for: phrase) + "\\b\\s*"
            out = out.replacingOccurrences(
                of: pattern,
                with: NSRegularExpression.escapedTemplate(for: repl),
                options: [.regularExpression, .caseInsensitive])
        }
        out = out.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return out.trimmingCharacters(in: trim ? .whitespacesAndNewlines : .whitespaces)
    }
}
