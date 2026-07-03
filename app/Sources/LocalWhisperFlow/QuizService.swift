import Foundation

/// Generates a personalized multiple-choice English quiz from (a) the user's
/// real mistakes in dictation history and (b) their declared focus topics
/// (e.g. "conditional sentences, business English"). Graded locally.
struct QuizService {
    let ollama = OllamaClient()

    struct Question: Codable, Identifiable, Hashable {
        var id: Int { question.hashValue }
        let question: String
        let options: [String]
        let answer_index: Int
        let explanation: String

        init(question: String, options: [String], answer_index: Int, explanation: String) {
            self.question = question
            self.options = options
            self.answer_index = answer_index
            self.explanation = explanation
        }

        /// Lenient decoding — local models emit answer_index as "1" or 1,
        /// and sometimes omit the explanation.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            question = try c.decode(String.self, forKey: .question)
            options = try c.decode([String].self, forKey: .options)
            if let i = try? c.decode(Int.self, forKey: .answer_index) {
                answer_index = i
            } else if let s = try? c.decode(String.self, forKey: .answer_index), let i = Int(s) {
                answer_index = i
            } else {
                answer_index = -1 // filtered out later
            }
            explanation = (try? c.decode(String.self, forKey: .explanation)) ?? ""
        }
    }

    struct Quiz: Codable {
        let questions: [Question]
    }

    static let systemPrompt = """
    You are an English teacher creating a short practice quiz for a non-native \
    speaker (intermediate level). Create exactly 5 multiple-choice questions.

    Mix these sources:
    - The student's focus topics (given below) — at least 3 questions.
    - The student's real past mistakes (given below, if any) — test the corrected form.

    Question styles to mix: fill-in-the-blank sentences, "choose the correct \
    form", "which sentence is correct?", realistic business-communication \
    phrasing. Keep sentences practical — work, meetings, email, deadlines.

    Respond with STRICT JSON, exactly this shape:
    {
      "questions": [
        {
          "question": "If we ___ the deadline, the client will be unhappy.",
          "options": ["will miss", "miss", "missed", "would miss"],
          "answer_index": 1,
          "explanation": "First conditional: if + present simple, will + verb."
        }
      ]
    }

    Rules: exactly 4 options per question; answer_index is 0-based; one clearly
    correct answer; explanations under 25 words, simple English. JSON only.
    """

    /// `fallbackCards`: user's flashcards, used to build a deterministic local
    /// quiz when the LLM's output is unusable — the quiz never dead-ends.
    func generate(focusTopics: String, recentMistakes: [String], model: String,
                  fallbackCards: [Flashcard] = [], level: String = "B1") async throws -> Quiz {
        var user = "Focus topics: \(focusTopics)\n"
        if recentMistakes.isEmpty {
            user += "Past mistakes: (none recorded yet)"
        } else {
            user += "Past mistakes:\n" + recentMistakes.prefix(12).map { "- \($0)" }.joined(separator: "\n")
        }
        user += "\n\nTarget CEFR level: \(level). Write questions at this level for a non-native speaker, and include 1-2 slightly harder 'stretch' questions."

        // Claude engine (subscription) first when selected.
        if Settings.shared.learningEngine == "claude" {
            if let raw = try? await ClaudeCodeEngine().complete(system: Self.systemPrompt, user: user),
               let quiz = Self.parseTolerantly(raw) {
                let valid = quiz.questions.filter {
                    $0.options.count == 4 && (0..<4).contains($0.answer_index) && !$0.question.isEmpty
                }
                if valid.count >= 3 { return Quiz(questions: Array(valid.prefix(5))) }
            }
        }

        // Tolerant strategy: plain, then two JSON-mode retries. A malformed
        // question is DROPPED, not fatal — we accept any 3+ valid questions.
        for jsonMode in [false, true, true] {
            guard let result = try? await ollama.chat(
                system: Self.systemPrompt, user: user, model: model, jsonMode: jsonMode) else { continue }
            if let quiz = Self.parseTolerantly(result.text) {
                let valid = quiz.questions.filter {
                    $0.options.count == 4 && (0..<4).contains($0.answer_index) && !$0.question.isEmpty
                }
                if valid.count >= 3 { return Quiz(questions: Array(valid.prefix(5))) }
            }
            Self.logFailure(result.text, attempt: jsonMode ? "json" : "plain")
        }

        // Local fallback: build "which is correct?" questions from the user's own cards.
        if let quiz = Self.fallbackQuiz(cards: fallbackCards) { return quiz }
        throw LWFError("Quiz needs more material — dictate a few sentences first so the coach can collect your mistakes, then try again.")
    }

    /// Deterministic quiz from flashcards: correct answer = the card's fix,
    /// distractors = the mistake itself + other cards' texts.
    static func fallbackQuiz(cards: [Flashcard]) -> Quiz? {
        guard cards.count >= 3 else { return nil }
        let pool = cards.shuffled()
        let questions: [Question] = pool.prefix(5).map { card in
            var options = [card.back, card.front]
            let distractors = pool.filter { $0.id != card.id }.map(\.back)
                .filter { $0 != card.back }.prefix(2)
            options.append(contentsOf: distractors)
            while options.count < 4 { options.append(card.front + " ") } // degenerate but valid
            options = Array(options.prefix(4)).shuffled()
            return Question(
                question: "Which is the correct way to say it? (You once said: “\(card.front)”)",
                options: options,
                answer_index: options.firstIndex(of: card.back) ?? 0,
                explanation: card.explanation)
        }
        return Quiz(questions: questions)
    }

    /// Keep raw LLM output around for debugging bad generations.
    static func logFailure(_ raw: String, attempt: String) {
        let dir = Settings.appSupportDir.appendingPathComponent("logs")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let entry = "── \(Date()) [\(attempt)] ──\n\(raw)\n\n"
        let file = dir.appendingPathComponent("quiz-failures.log")
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(entry.data(using: .utf8)!)
            try? handle.close()
        } else {
            try? entry.write(to: file, atomically: true, encoding: .utf8)
        }
    }

    static func parseTolerantly(_ raw: String) -> Quiz? {
        LLMJSON.decode(raw)
    }

    /// Pull "wrong → right" strings out of history coach findings for the prompt.
    static func mistakesFromHistory(_ entries: [HistoryEntry]) -> [String] {
        var out: [String] = []
        for entry in entries {
            guard let fb = CoachService.decode(entry.coachJSON) else { continue }
            out += fb.grammar.map { "said \"\($0.quote)\", correct is \"\($0.correction)\"" }
            out += fb.word_choice.map { "said \"\($0.quote)\", better is \"\($0.better)\"" }
        }
        return Array(Set(out)).sorted()
    }
}
