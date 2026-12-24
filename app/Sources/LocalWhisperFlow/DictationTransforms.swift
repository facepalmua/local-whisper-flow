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
    /// One pass over the text, so an inserted value is never replaced again.
    static func applyMap(_ text: String, _ map: [String: String]) -> String {
        var values: [String: String] = [:]
        for key in map.keys.sorted() {
            let k = key.trimmingCharacters(in: .whitespaces).lowercased()
            if !k.isEmpty { values[k] = map[key] }
        }
        guard !values.isEmpty else { return text }
        let any = values.keys.sorted { ($0.count, $1) > ($1.count, $0) }.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        guard let re = try? NSRegularExpression(pattern: #"(?<!\w)(?:"# + any + #")(?!\w)"#, options: .caseInsensitive) else { return text }
        let out = NSMutableString(string: text)
        for m in re.matches(in: text, range: NSRange(location: 0, length: out.length)).reversed() {
            if let value = values[out.substring(with: m.range).lowercased()] { out.replaceCharacters(in: m.range, with: value) }
        }
        return out as String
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
            // Whisper punctuates the command itself ("milk. New line. Eggs"): that goes too.
            let pattern = "[\\s,]*\\b" + NSRegularExpression.escapedPattern(for: phrase) + "\\b[\\s,.;:!?]*"
            out = out.replacingOccurrences(
                of: pattern,
                with: NSRegularExpression.escapedTemplate(for: repl),
                options: [.regularExpression, .caseInsensitive])
        }
        out = out.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return out.trimmingCharacters(in: trim ? .whitespacesAndNewlines : .whitespaces)
    }
}
