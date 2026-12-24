import Foundation

/// How the user SPEAKS, counted exactly (no AI): pace and the habits the course targets.
struct SpeechMetrics: Equatable {
    let words: Int
    let seconds: Double
    let like: Int
    let youKnow: Int
    let hesitations: Int
    let inCaseWill: Int     // "in case you will…" / "if we will…"

    var wpm: Int { seconds > 1 ? Int((Double(words) / seconds * 60).rounded()) : 0 }
    func per1000(_ n: Int) -> Double { words > 0 ? Double(n) / Double(words) * 1000 : 0 }

    static func measure(_ text: String, seconds: Double = 0) -> SpeechMetrics {
        func n(_ pattern: String) -> Int {
            guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return 0 }
            return re.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
        }
        return SpeechMetrics(
            words: n(#"[A-Za-z][A-Za-z'’]*"#), seconds: seconds,
            like: n(#"\blike\b"#), youKnow: n(#"\byou know\b"#), hesitations: n(#"\b(?:u+m+|u+h+|erm|uhm)\b"#),
            inCaseWill: n(#"\b(?:in case|if|when|until) (?:\w+ ){1,3}(?:will|would)\b"#))
    }
}
