import Foundation

/// Instant, offline tidy-up (microseconds, no model): fillers, stutters, spacing,
/// capitals. It is both the "Instant" mode and the safety net when the local
/// model is too slow or returns something unusable.
enum QuickPolish {
    private static let keepDoubled: Set<String> = ["that", "had", "very", "really", "so", "no", "bye", "is",
                                                    // a code or phone number, not a stutter
                                                    "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]

    static func apply(_ text: String, sentence: Bool = true) -> String {
        var t = text
        func sub(_ pattern: String, _ with: String) {
            t = t.replacingOccurrences(of: pattern, with: with, options: [.regularExpression, .caseInsensitive])
        }
        sub(#"(^|[\s,])(?:u+m+|u+h+|e+r+m+|h+m+|uhm)\b[,.…]*"#, "$1")
        sub(#",\s*(?:like|you know|i mean)\s*,"#, ",")          // only when set off by commas
        sub(#"(^|[.!?]\s+)(?:like|you know|i mean),\s*"#, "$1")
        t = dedupe(t)
        sub(#"[ \t]+([,.;:!?])"#, "$1")
        sub(#",(?:\s*,)+"#, ",")
        sub(#"(^|\n)[\s,]+(?=\w)"#, "$1")
        sub(#"[ \t]{2,}"#, " ")
        t = t.trimmingCharacters(in: .whitespaces)
        return sentence ? capitalised(t) : t
    }

    /// "the the page" → "the page"; leaves legitimate doubles ("that that") alone.
    private static func dedupe(_ text: String) -> String {
        guard let re = try? NSRegularExpression(pattern: #"\b([A-Za-z']+)(?:,?[ ]+\1\b)+"#, options: .caseInsensitive) else { return text }
        var out = text
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let whole = Range(m.range, in: out), let word = Range(m.range(at: 1), in: out) else { continue }
            let w = String(out[word])
            if !keepDoubled.contains(w.lowercased()) { out.replaceSubrange(whole, with: w) }
        }
        return out
    }

    private static func capitalised(_ text: String) -> String {
        var chars = Array(text)
        var start = true
        for i in chars.indices {
            if start, chars[i].isLetter { chars[i] = Character(chars[i].uppercased()); start = false }
            else if ".!?\n".contains(chars[i]) {
                // "example.com" and "3.5" are not sentence ends.
                start = chars[i] == "\n" || i + 1 >= chars.count || chars[i + 1].isWhitespace
            } else if start, chars[i].isNumber { start = false }
        }
        return String(chars)
    }

    /// Whisper invents these on near-silence.
    static func isHallucination(_ text: String, voicedSeconds: Double) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        if t.isEmpty { return true }
        guard voicedSeconds < 0.8 else { return false }
        return ["thank you", "thanks for watching", "thank you for watching", "you", "bye",
                "blank_audio", "silence", "music", "please subscribe"].contains(t)
    }

    /// A cleanup model must return the same message, not an answer to it.
    static func isPlausible(_ output: String, for input: String) -> Bool {
        let o = output.count, i = max(input.count, 1)
        guard o > 0, Double(o) / Double(i) < 1.6, Double(o) / Double(i) > 0.35 || i < 40 else { return false }
        let head = output.lowercased().prefix(30)
        return !["sure", "here is", "here's the", "certainly", "<transcript", "i'm sorry", "as an ai"]
            .contains { head.hasPrefix($0) && !input.lowercased().hasPrefix($0) }
    }
}
