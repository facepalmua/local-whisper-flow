import Foundation

/// Language-learning feedback for non-native English speakers.
/// Analyzes the RAW transcript (which preserves the speaker's actual mistakes)
/// and produces structured grammar / word-choice feedback with explanations.
struct CoachService {
    let ollama = OllamaClient()

    static let systemPrompt = """
    You are a friendly English coach helping a non-native speaker improve. \
    You receive a raw voice-dictation transcript. Analyze only the SPEAKER'S \
    English. IGNORE anything the speech-to-text engine produced, not the speaker: \
    punctuation, apostrophes and their spacing (like "that 's"), capitalization, \
    filler words, and oddly split or repeated words. Never flag punctuation or \
    apostrophe issues — the speaker cannot speak punctuation.

    Find:
    1. Grammar mistakes (verb tense, articles, prepositions, plurals, word order).
    2. Word-choice issues: words that are grammatically OK but a native speaker \
    would phrase differently (collocations, uncountable nouns, false friends).

    Respond with STRICT JSON, exactly this shape:
    {
      "grammar": [
        {"quote": "exact words from transcript", "correction": "fixed version", "explanation": "one short simple sentence why"}
      ],
      "word_choice": [
        {"quote": "exact words", "better": "natural phrasing", "explanation": "one short simple sentence why"}
      ],
      "praise": "one short encouraging sentence about what the speaker did well"
    }

    Rules: quote only words that actually appear in the transcript. Keep every \
    explanation under 20 words, simple English. If there are no mistakes, return \
    empty arrays and honest praise. JSON only, no other text.
    """

    struct Feedback: Codable {
        struct GrammarItem: Codable, Hashable {
            let quote: String
            let correction: String
            let explanation: String
        }
        struct WordChoiceItem: Codable, Hashable {
            let quote: String
            let better: String
            let explanation: String
        }
        let grammar: [GrammarItem]
        let word_choice: [WordChoiceItem]
        let praise: String?
    }

    /// Returns (feedback, rawJSON, seconds).
    ///
    /// Local models are sloppy JSON emitters, each in its own way (gemma2
    /// emits trailing commas in plain mode and pads endless whitespace in
    /// Ollama's JSON mode; others wrap output in ``` fences). Strategy:
    /// plain mode + tolerant extraction first, JSON mode as the retry.
    func analyze(transcript: String, model: String) async throws -> (Feedback, String, Double) {
        // Claude engine (subscription) first when selected; local path is fallback.
        if Settings.shared.learningEngine == "claude" {
            if let raw = try? await ClaudeCodeEngine().complete(
                system: Self.systemPrompt,
                user: "<transcript>\n\(transcript)\n</transcript>"),
               let (feedback, json) = Self.parseTolerantly(raw) {
                return (feedback, json, 0)
            }
        }
        let user = "<transcript>\n\(transcript)\n</transcript>"
        var totalSeconds = 0.0

        for jsonMode in [false, true] {
            let result = try await ollama.chat(
                system: Self.systemPrompt, user: user, model: model, jsonMode: jsonMode)
            totalSeconds += result.seconds
            if let (feedback, json) = Self.parseTolerantly(result.text) {
                return (feedback, json, totalSeconds)
            }
        }
        throw LWFError("coach output was not parseable JSON after retry")
    }

    /// Extract + repair a JSON object from messy LLM output.
    static func parseTolerantly(_ raw: String) -> (Feedback, String)? {
        guard let json = LLMJSON.extract(raw), let data = json.data(using: .utf8),
              let feedback = try? JSONDecoder().decode(Feedback.self, from: data) else {
            return nil
        }
        return (feedback, json)
    }

    static func decode(_ json: String?) -> Feedback? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(Feedback.self, from: data)
    }
}
