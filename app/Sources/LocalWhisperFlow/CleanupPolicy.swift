import Foundation

/// Decides whether a transcript needs the LLM cleanup pass. Short, clean
/// utterances are injected raw (saves a 2-4s round-trip). Pure + testable.
enum CleanupPolicy {
    private static let fillers = ["um", "uh", "uhh", "umm", "er", "erm", "ah", "hmm"]

    /// True → run cleanup; false → inject raw as-is.
    static func shouldClean(_ text: String, maxShortWords: Int = 6) -> Bool {
        let words = text.split(whereSeparator: { $0.isWhitespace }).map {
            $0.lowercased().trimmingCharacters(in: .punctuationCharacters)
        }
        if words.count > maxShortWords { return true }
        let lower = text.lowercased()
        if lower.contains("you know") || lower.contains("i mean") { return true }
        if words.contains(where: { fillers.contains($0) }) { return true }
        return false
    }
}
