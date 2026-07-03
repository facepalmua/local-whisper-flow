import Foundation

struct CurationResult {
    let scored: Int
    let hidden: Int
    let lessonsBuilt: Int
    let engineUsed: String
    let notes: [String]
}

/// Builds AI-curated themed lessons from the user's mistake cards.
/// Claude engine: one mega-prompt does score + group + author.
/// Ollama engine (or Claude failure): two-stage batch pipeline.
final class LessonService {

    // MARK: payloads

    struct CardScore: Codable {
        let id: Int64
        let score: Int
        let reason: String?
        let topic: String?
    }
    struct LessonPayload: Codable {
        let title: String
        let explanation: String
        let card_ids: [Int64]?
        let exercises: [QuizService.Question]?
    }
    struct MegaPayload: Codable {
        let card_scores: [CardScore]?
        let lessons: [LessonPayload]?
    }
    struct ScoreBatch: Codable { let scores: [CardScore]? }

    // MARK: prompts

    static let criteria = """
    Score each card 0-100 for LEARNING VALUE using all four criteria:
    1. Repetition — mistakes made often (occurrence counts given) matter most.
    2. Authenticity — is it a real learner mistake? Score LOW (<40) anything that is \
    a speech-to-text artifact, punctuation/apostrophe quirk, or an overly pedantic \
    correction a native speaker wouldn't make.
    3. Business value — mistakes that hurt professional communication score higher.
    4. Rule generality — cards teaching a transferable rule (tenses, articles, \
    uncountables) beat one-off word choices.
    Also assign each card a short lowercase topic tag naming the rule (e.g. \
    "past tense", "uncountable nouns", "articles", "prepositions", "business phrasing").
    """

    func cardBlock(_ cards: [Flashcard], counts: [String: Int]) -> String {
        cards.map { c in
            let n = counts[c.front] ?? 1
            return "id=\(c.id) ×\(n) | said: \"\(c.front)\" → correct: \"\(c.back)\" (\(c.explanation))"
        }.joined(separator: "\n")
    }

    // MARK: entry point

    func buildLessons(store: LearnStore, history: [HistoryEntry],
                      engine: LearningEngine? = nil) async throws -> CurationResult {
        let chosen = engine ?? EngineRouter.current()
        var notes: [String] = []
        let cards = store.all()
        guard cards.count >= 3 else {
            throw LWFError("Need at least 3 cards to build lessons — dictate more first.")
        }
        let counts = Dictionary(store.allVocab().map { ($0.word, $0.occurrences) },
                                uniquingKeysWith: max)

        if chosen.name == "claude" {
            do {
                let r = try await claudePath(store: store, cards: cards, counts: counts, history: history)
                Self.log("claude path ok: \(r.scored) scored, \(r.lessonsBuilt) lessons")
                return r
            } catch {
                notes.append("Claude unavailable (\(error.localizedDescription.prefix(120))) — used local model")
                Self.log("claude path failed, falling back: \(error.localizedDescription)")
            }
        }
        let r = try await ollamaPath(store: store, cards: cards, counts: counts)
        return CurationResult(scored: r.scored, hidden: r.hidden, lessonsBuilt: r.lessonsBuilt,
                              engineUsed: r.engineUsed, notes: notes + r.notes)
    }

    // MARK: Claude one-shot

    private func claudePath(store: LearnStore, cards: [Flashcard],
                            counts: [String: Int], history: [HistoryEntry]) async throws -> CurationResult {
        let transcripts = history.prefix(15)
            .map { "- \($0.rawText.prefix(200))" }.joined(separator: "\n")
        let system = """
        You are an expert English teacher curating a personal course for a non-native \
        speaker (Ukrainian native, works in SEO/web) from their real dictation mistakes.
        \(Self.criteria)
        Then build 2-5 themed mini-lessons from cards scoring ≥40: group by topic, and for \
        each topic with at least 3 cards write: a title, a 3-6 sentence rule explanation in \
        simple English, the 4-6 best card ids, and 2-3 multiple-choice exercises (exactly 4 \
        options each, answer_index 0-based, short explanation).
        Focus topics the student asked for: \(Settings.shared.focusTopics).
        Respond with STRICT JSON only:
        {"card_scores":[{"id":1,"score":85,"reason":"...","topic":"past tense"}],
         "lessons":[{"title":"...","explanation":"...","card_ids":[1,2,3,4],
           "exercises":[{"question":"...","options":["a","b","c","d"],"answer_index":1,"explanation":"..."}]}]}
        """
        let user = """
        CARDS (id, occurrence count, what they said → correction):
        \(cardBlock(cards, counts: counts))

        RECENT RAW TRANSCRIPTS (their actual speech, for context):
        \(transcripts.isEmpty ? "(none)" : transcripts)
        """
        let raw = try await ClaudeCodeEngine().complete(system: system, user: user)
        guard let payload: MegaPayload = LLMJSON.decode(raw) else {
            Self.log("claude mega-payload unparseable (\(raw.count) chars):\n\(raw)")
            throw LWFError("Claude returned unparseable lesson JSON")
        }
        return apply(payload: payload, store: store, cards: cards, engineName: "claude")
    }

    // MARK: Ollama two-stage

    private func ollamaPath(store: LearnStore, cards: [Flashcard],
                            counts: [String: Int]) async throws -> CurationResult {
        let ollama = OllamaClient()
        let model = Settings.shared.ollamaModel
        var notes: [String] = []
        var scores: [CardScore] = []

        // Stage 1: score in batches of 15, tolerant, 2 attempts per batch.
        for batch in stride(from: 0, to: cards.count, by: 15).map({ Array(cards[$0..<min($0 + 15, cards.count)]) }) {
            let system = """
            You score English-mistake flashcards for a non-native learner.
            \(Self.criteria)
            Respond with STRICT JSON only:
            {"scores":[{"id":1,"score":85,"reason":"...","topic":"past tense"}]}
            """
            let user = "CARDS:\n\(cardBlock(batch, counts: counts))"
            var parsed: ScoreBatch?
            for jsonMode in [false, true] {
                if let r = try? await ollama.chat(system: system, user: user, model: model, jsonMode: jsonMode),
                   let p: ScoreBatch = LLMJSON.decode(r.text), p.scores?.isEmpty == false {
                    parsed = p
                    break
                }
            }
            if let s = parsed?.scores { scores.append(contentsOf: s) }
            else { notes.append("one score batch unparseable — \(batch.count) cards left unscored") }
        }

        // Persist scores.
        let validIDs = Set(cards.map(\.id))
        for s in scores where validIDs.contains(s.id) {
            store.setCardScore(id: s.id, score: max(0, min(100, s.score)),
                               reason: s.reason ?? "", topic: s.topic ?? "general")
        }

        // Stage 2: one lesson per topic with ≥3 surviving cards (code picks the cards).
        let survivors = store.visibleCards().filter { $0.valueScore != nil }
        let byTopic = Dictionary(grouping: survivors, by: { $0.topicTag ?? "general" })
            .filter { $0.value.count >= 3 }
        var built = 0
        for (topic, group) in byTopic.sorted(by: { $0.value.count > $1.value.count }).prefix(5) {
            let chosenCards = group.sorted { ($0.valueScore ?? 0) > ($1.valueScore ?? 0) }.prefix(6)
            let system = """
            You write ONE themed mini-lesson for a non-native English learner about: \(topic).
            Respond with STRICT JSON only:
            {"title":"...","explanation":"3-6 sentences, simple English, explain the rule",
             "exercises":[{"question":"...","options":["a","b","c","d"],"answer_index":1,"explanation":"..."}]}
            Provide 2-3 exercises, exactly 4 options each, answer_index 0-based.
            """
            let user = "The learner's actual mistakes on this topic:\n" +
                chosenCards.map { "- said \"\($0.front)\", correct \"\($0.back)\"" }.joined(separator: "\n")
            var lessonPayload: LessonPayload?
            for jsonMode in [false, true] {
                if let r = try? await ollama.chat(system: system, user: user, model: model, jsonMode: jsonMode),
                   let p: LessonPayload = LLMJSON.decode(r.text), !p.title.isEmpty {
                    lessonPayload = p
                    break
                }
            }
            guard let lp = lessonPayload else {
                notes.append("lesson for topic '\(topic)' unparseable — skipped")
                continue
            }
            let exercises = (lp.exercises ?? []).filter {
                $0.options.count == 4 && (0..<4).contains($0.answer_index)
            }
            let json = String(data: (try? JSONEncoder().encode(exercises)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
            store.addLesson(title: lp.title, explanation: lp.explanation,
                            exercisesJSON: json, engine: "ollama",
                            cardIDs: chosenCards.map(\.id))
            built += 1
        }
        return CurationResult(scored: scores.count, hidden: store.hiddenCards().count,
                              lessonsBuilt: built, engineUsed: "ollama", notes: notes)
    }

    // MARK: shared apply + logging

    private func apply(payload: MegaPayload, store: LearnStore,
                       cards: [Flashcard], engineName: String) -> CurationResult {
        let validIDs = Set(cards.map(\.id))
        var scored = 0
        for s in payload.card_scores ?? [] where validIDs.contains(s.id) {
            store.setCardScore(id: s.id, score: max(0, min(100, s.score)),
                               reason: s.reason ?? "", topic: s.topic ?? "general")
            scored += 1
        }
        var built = 0
        var notes: [String] = []
        for lp in payload.lessons ?? [] {
            let ids = (lp.card_ids ?? []).filter { validIDs.contains($0) }
            let exercises = (lp.exercises ?? []).filter {
                $0.options.count == 4 && (0..<4).contains($0.answer_index)
            }
            guard !lp.title.isEmpty, !ids.isEmpty else {
                notes.append("dropped malformed lesson '\(lp.title)'")
                continue
            }
            let json = String(data: (try? JSONEncoder().encode(exercises)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
            store.addLesson(title: lp.title, explanation: lp.explanation,
                            exercisesJSON: json, engine: engineName, cardIDs: ids)
            built += 1
        }
        if scored == 0 { notes.append("no card scores in payload") }
        return CurationResult(scored: scored, hidden: store.hiddenCards().count,
                              lessonsBuilt: built, engineUsed: engineName, notes: notes)
    }

    static func log(_ message: String) {
        let dir = Settings.appSupportDir.appendingPathComponent("logs")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let entry = "── \(Date()) ──\n\(message)\n\n"
        let file = dir.appendingPathComponent("lessons.log")
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(entry.data(using: .utf8)!)
            try? handle.close()
        } else {
            try? entry.write(to: file, atomically: true, encoding: .utf8)
        }
    }
}
