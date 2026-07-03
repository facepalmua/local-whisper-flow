import Foundation

struct ConvTurn: Equatable {
    enum Role: Equatable { case user, coach }
    let role: Role
    let text: String
}

struct Correction: Codable, Equatable {
    let quote: String
    let fixed: String
    let note: String
}

struct ConversationReply: Codable, Equatable {
    let reply: String
    let correction: Correction?
}

/// Turn-based English conversation practice. Engine-agnostic: folds the running
/// dialogue into ONE prompt per turn (works with single-shot Ollama + Claude CLI).
struct ConversationService {
    static let systemPrompt = """
    You are a warm, encouraging English conversation partner for a non-native \
    speaker. Keep every reply to 1-3 short sentences and ALWAYS end with a \
    question so the conversation keeps going. Correct at most ONE important \
    mistake per turn (grammar or word choice). This is spoken dictation, so \
    IGNORE punctuation, capitalization, apostrophes and filler words — never \
    correct those. Respond with STRICT JSON, exactly this shape:
    {"reply":"your spoken reply","correction":{"quote":"what they said","fixed":"better version","note":"short why, under 15 words"}}
    Set "correction" to null when the learner's English was already fine. JSON only.
    """

    /// Pure: renders history + topic + the new user line into an engine prompt.
    static func buildPrompt(history: [ConvTurn], userText: String, topic: String?) -> String {
        var lines = ["Topic: \((topic?.isEmpty == false) ? topic! : "free conversation")"]
        if history.isEmpty {
            lines.append("The conversation is just starting.")
        } else {
            lines.append("Conversation so far:")
            for t in history { lines.append("\(t.role == .coach ? "Coach" : "You"): \(t.text)") }
        }
        lines.append("The learner just said: \"\(userText)\"")
        lines.append("Reply now as Coach (JSON only).")
        return lines.joined(separator: "\n")
    }

    /// Tolerant parse; nil if unusable (missing/empty reply).
    static func parse(_ raw: String) -> ConversationReply? {
        guard let r: ConversationReply = LLMJSON.decode(raw),
              !r.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return r
    }

    /// Full round-trip. On unparseable output, wraps the raw text as a plain
    /// reply (no correction) so the conversation never dead-ends.
    func reply(history: [ConvTurn], userText: String, topic: String?,
               engine: LearningEngine) async -> ConversationReply {
        let prompt = Self.buildPrompt(history: history, userText: userText, topic: topic)
        guard let raw = try? await engine.complete(system: Self.systemPrompt, user: prompt) else {
            return ConversationReply(reply: "Sorry, I didn't catch that — could you try again?", correction: nil)
        }
        if let parsed = Self.parse(raw) { return parsed }
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return ConversationReply(reply: clean.isEmpty ? "Tell me more!" : clean, correction: nil)
    }
}
