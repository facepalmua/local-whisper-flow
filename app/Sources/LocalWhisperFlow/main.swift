import AppKit
import SwiftUI

// Entry point. `LocalWhisperFlow selftest <file.wav>` runs the headless
// pipeline test and exits; anything else starts the menu-bar app.

let args = CommandLine.arguments
if args.count >= 3, args[1] == "selftest" {
    // Must not block the main thread: the coach reads settings on the main actor.
    runSuite("SELF TEST") { Int(await SelfTest.run(wavPath: args[2])) }
}
if args.count >= 4, args[1] == "prontest" {
    let sem = DispatchSemaphore(value: 0)
    let box = ExitCodeBox()
    Task.detached {
        do {
            let (analysis, _) = try await PronunciationService().analyze(
                audioPath: args[2], transcript: args[3], model: Settings.shared.ollamaModel)
            print("overall: \(analysis.overall)/100")
            for w in analysis.words { print("  \(w.word) /\(w.expected)/ → \(w.score)%") }
            print("tips: \(analysis.tips ?? "-")")
            print("PRONUNCIATION TEST PASSED")
            box.code = 0
        } catch {
            print("PRONUNCIATION TEST FAILED: \(error.localizedDescription)")
            box.code = 1
        }
        sem.signal()
    }
    sem.wait()
    exit(box.code)
}
if args.count >= 2, args[1] == "lessontest" {
    let engineArg = args.count >= 3 ? args[2] : "ollama"
    let sem = DispatchSemaphore(value: 0)
    let box = ExitCodeBox()
    Task.detached {
        do {
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("lwf-lessontest-\(UUID().uuidString).sqlite").path
            let store = try LearnStore(path: tmp)
            // Seed: two clear rule topics, three cards each + occurrence counts.
            let seed: [(String, String, String, String)] = [
                ("I have went", "I went", "Simple past, not present perfect.", "grammar"),
                ("she have went", "she went", "Simple past.", "grammar"),
                ("we have went home", "we went home", "Simple past.", "grammar"),
                ("advices", "advice", "Advice is uncountable.", "word choice"),
                ("informations", "information", "Information is uncountable.", "word choice"),
                ("furnitures", "furniture", "Furniture is uncountable.", "word choice"),
            ]
            for s in seed {
                store.add(front: s.0, back: s.1, explanation: s.2, topic: s.3)
                store.recordVocab(word: s.0, better: s.1, explanation: s.2, kind: s.3)
            }
            let engine: LearningEngine = engineArg == "claude" ? ClaudeCodeEngine() : OllamaEngine()
            let result = try await LessonService().buildLessons(
                store: store, history: [], engine: engine)
            print("engine: \(result.engineUsed) | scored: \(result.scored) | hidden: \(result.hidden) | lessons: \(result.lessonsBuilt)")
            result.notes.forEach { print("note: \($0)") }
            guard result.scored >= 4 else { throw LWFError("too few cards scored (\(result.scored))") }
            let lessons = store.lessons()
            guard lessons.count >= 1 else { throw LWFError("no lessons built") }
            for l in lessons {
                guard !l.title.isEmpty, !l.explanation.isEmpty else { throw LWFError("empty lesson fields") }
                guard l.exercises.allSatisfy({ $0.options.count == 4 && (0..<4).contains($0.answer_index) })
                else { throw LWFError("invalid exercise shape in \(l.title)") }
                guard !store.lessonCards(lessonID: l.id).isEmpty else { throw LWFError("lesson has no cards") }
                print("lesson: \(l.title) (\(store.lessonCards(lessonID: l.id).count) cards, \(l.exercises.count) exercises)")
            }
            try? FileManager.default.removeItem(atPath: tmp)
            print("LESSON TEST PASSED (engine \(result.engineUsed))")
            box.code = 0
        } catch {
            print("LESSON TEST FAILED: \(error.localizedDescription)")
            box.code = 1
        }
        sem.signal()
    }
    sem.wait()
    exit(box.code)
}
if args.count >= 2, args[1] == "claudetest" {
    let sem = DispatchSemaphore(value: 0)
    let box = ExitCodeBox()
    Task.detached {
        guard let bin = ClaudeCodeEngine.findBinary() else {
            print("CLAUDE TEST FAILED: claude CLI not found")
            box.code = 1; sem.signal(); return
        }
        print("binary: \(bin)")
        print("version: \(ClaudeCodeEngine.version() ?? "unknown")")
        do {
            let t0 = Date()
            let out = try await ClaudeCodeEngine().complete(
                system: "You reply with exactly what is asked, nothing else.",
                user: "Reply with exactly: SUBSCRIPTION-OK")
            print("round-trip: \(String(format: "%.1f", Date().timeIntervalSince(t0)))s")
            guard out.contains("SUBSCRIPTION-OK") else {
                print("CLAUDE TEST FAILED: unexpected output: \(out.prefix(120))")
                box.code = 1; sem.signal(); return
            }
            print("CLAUDE TEST PASSED")
            box.code = 0
        } catch {
            print("CLAUDE TEST FAILED: \(error.localizedDescription)")
            box.code = 1
        }
        sem.signal()
    }
    sem.wait()
    exit(box.code)
}
if args.count >= 2, args[1] == "liststest" {
    do {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("lwf-liststest-\(UUID().uuidString).sqlite").path
        let store = try ListStore(path: tmp)
        let lid = store.createList(name: "Grocery")
        store.addItems(listID: lid, [("Milk", "for the cakes"), ("Eggs", "for breakfast"), ("White bread", nil)])
        var items = store.items(listID: lid)
        guard items.count == 3, items[0].text == "Milk", items[0].note == "for the cakes",
              items[2].note == nil else { throw LWFError("addItems/items wrong: \(items)") }
        guard items.map(\.position) == [0, 1, 2] else { throw LWFError("positions not ordered") }
        store.toggleItem(id: items[0].id)
        guard store.items(listID: lid)[0].done else { throw LWFError("toggle failed") }
        let summary = store.lists().first { $0.id == lid }!
        guard summary.itemCount == 3, summary.doneCount == 1 else { throw LWFError("summary counts wrong: \(summary)") }
        store.reorder(listID: lid, orderedIDs: items.reversed().map(\.id))
        items = store.items(listID: lid)
        guard items[0].text == "White bread" else { throw LWFError("reorder failed: \(items.map(\.text))") }
        store.deleteItem(id: items[0].id)
        guard store.items(listID: lid).count == 2 else { throw LWFError("deleteItem failed") }
        store.deleteList(id: lid)
        guard store.lists().isEmpty else { throw LWFError("deleteList failed") }
        try? FileManager.default.removeItem(atPath: tmp)
        print("LIST STORE ✓")
        let parsed = ListParser.fallbackParse("grocery list: milk for the cakes, eggs for breakfast, white bread")
        guard parsed.items.count == 3,
              parsed.items[0].text.lowercased() == "milk", parsed.items[0].note == "for the cakes",
              parsed.items[2].text.lowercased() == "white bread",
              (parsed.name ?? "").lowercased().contains("grocery") else {
            throw LWFError("ListParser fallback wrong: name=\(parsed.name ?? "nil") items=\(parsed.items)")
        }
        print("LIST PARSER FALLBACK ✓")
        print("LIST TEST PASSED")
        exit(0)
    } catch {
        print("LIST TEST FAILED: \(error.localizedDescription)")
        exit(1)
    }
}
if args.count >= 2, args[1] == "sm2test" {
    func approx(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.001 }
    let new = SM2State(intervalDays: 0, ease: 2.5, reps: 0, lapses: 0)
    let g1 = SM2.next(new, grade: .good)
    guard g1.reps == 1, approx(g1.intervalDays, 1), approx(g1.ease, 2.5) else {
        print("SM2 TEST FAILED: good#1 \(g1)"); exit(1)
    }
    let g2 = SM2.next(g1, grade: .good)
    guard g2.reps == 2, approx(g2.intervalDays, 6) else { print("SM2 TEST FAILED: good#2 \(g2)"); exit(1) }
    let g3 = SM2.next(g2, grade: .good)
    guard approx(g3.intervalDays, 15) else { print("SM2 TEST FAILED: good#3 \(g3)"); exit(1) }
    let a1 = SM2.next(g3, grade: .again)
    guard approx(a1.intervalDays, 1), a1.lapses == 1, approx(a1.ease, 2.3), a1.reps == 0 else {
        print("SM2 TEST FAILED: again \(a1)"); exit(1)
    }
    let e1 = SM2.next(new, grade: .easy)
    guard approx(e1.intervalDays, 4), approx(e1.ease, 2.65), e1.reps == 1 else {
        print("SM2 TEST FAILED: easy#1 \(e1)"); exit(1)
    }
    var s = new
    for _ in 0..<20 { s = SM2.next(s, grade: .again) }
    guard s.ease >= 1.3 - 0.0001 else { print("SM2 TEST FAILED: ease floor \(s.ease)"); exit(1) }
    var big = SM2State(intervalDays: 300, ease: 2.5, reps: 5, lapses: 0)
    big = SM2.next(big, grade: .easy)
    guard big.intervalDays <= 365 else { print("SM2 TEST FAILED: cap \(big.intervalDays)"); exit(1) }
    print("SM2 TEST PASSED")
    exit(0)
}
if args.count >= 2, args[1] == "nudgetest" {
    typealias F = CoachService.Feedback
    let g = F.GrammarItem(quote: "I go yesterday", correction: "I went yesterday", explanation: "Use past tense.")
    let w = F.WordChoiceItem(quote: "do a decision", better: "make a decision", explanation: "Collocation.")
    // Grammar outranks word-choice.
    guard let n1 = NudgePicker.pick(F(grammar: [g], word_choice: [w], praise: nil)),
          n1.kind == .grammar, n1.fixed == "I went yesterday",
          n1.overlayText.contains("I went yesterday") else {
        print("NUDGE TEST FAILED: grammar priority"); exit(1)
    }
    // Only word-choice present.
    guard let n2 = NudgePicker.pick(F(grammar: [], word_choice: [w], praise: nil)),
          n2.kind == .wordChoice, n2.fixed == "make a decision" else {
        print("NUDGE TEST FAILED: word-choice fallback"); exit(1)
    }
    // Clean → nil.
    guard NudgePicker.pick(F(grammar: [], word_choice: [], praise: "Great!")) == nil else {
        print("NUDGE TEST FAILED: clean should be nil"); exit(1)
    }
    print("NUDGE TEST PASSED")
    exit(0)
}
if args.count >= 2, args[1] == "convtest" {
    let history = [ConvTurn(role: .coach, text: "Hi! How was your day?"),
                   ConvTurn(role: .user, text: "I go to office and have many meeting")]
    let prompt = ConversationService.buildPrompt(history: history, userText: "It was busy", topic: "Small talk")
    guard prompt.contains("Small talk"), prompt.contains("Coach: Hi! How was your day?"),
          prompt.contains("You: I go to office"), prompt.contains("It was busy") else {
        print("CONV TEST FAILED: prompt missing pieces\n\(prompt)"); exit(1)
    }
    print("CONV PROMPT ✓")
    let r1 = ConversationService.parse(#"{"reply":"Nice!","correction":{"quote":"I go","fixed":"I went","note":"past tense"}}"#)
    guard r1?.reply == "Nice!", r1?.correction?.fixed == "I went" else {
        print("CONV TEST FAILED: clean parse \(String(describing: r1))"); exit(1)
    }
    let r2 = ConversationService.parse("```json\n{\"reply\":\"Cool, tell me more?\",\"correction\":null}\n```")
    guard r2?.reply == "Cool, tell me more?", r2?.correction == nil else {
        print("CONV TEST FAILED: fenced/null parse \(String(describing: r2))"); exit(1)
    }
    guard ConversationService.parse("i have no json for you") == nil else {
        print("CONV TEST FAILED: garbage should be nil"); exit(1)
    }
    print("CONV PARSE ✓")
    // Optional live round-trip: `convtest live` — real engine, real reply.
    if args.count >= 3, args[2] == "live" {
        let sem = DispatchSemaphore(value: 0)
        let box = ExitCodeBox()
        Task.detached {
            let engine = EngineRouter.current()
            let reply = await ConversationService().reply(
                history: [ConvTurn(role: .coach, text: "Hi! What did you do today?")],
                userText: "I go to the store and buy some milk", topic: "Small talk", engine: engine)
            print("LIVE (\(engine.name)) reply: \(reply.reply)")
            if let c = reply.correction { print("LIVE correction: \(c.fixed) — \(c.note)") }
            box.code = reply.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 1 : 0
            sem.signal()
        }
        sem.wait()
        print(box.code == 0 ? "CONV LIVE ✓\nCONV TEST PASSED" : "CONV TEST FAILED: empty live reply")
        exit(box.code)
    }
    print("CONV TEST PASSED")
    exit(0)
}
if args.count >= 2, args[1] == "transformtest" {
    // Replacements: case-insensitive, whole word.
    guard DictationTransforms.applyMap("I use Alamo daily", ["Alamo": "Ollama"]) == "I use Ollama daily",
          DictationTransforms.applyMap("i use alamo daily", ["Alamo": "Ollama"]) == "i use Ollama daily" else {
        print("TRANSFORM TEST FAILED: replacements"); exit(1)
    }
    // Snippet expansion + longest-key-first precedence.
    let m = DictationTransforms.applyMap("send my email now", ["email": "XXX", "my email": "me@x.com"])
    guard m == "send me@x.com now" else { print("TRANSFORM TEST FAILED: precedence \(m)"); exit(1) }
    // Spoken formatting.
    guard DictationTransforms.applyFormatting("buy milk new line buy eggs new paragraph done")
            == "buy milk\nbuy eggs\n\ndone" else {
        print("TRANSFORM TEST FAILED: formatting newline/paragraph"); exit(1)
    }
    guard DictationTransforms.applyFormatting("groceries bullet point milk bullet point eggs")
            == "groceries\n- milk\n- eggs" else {
        print("TRANSFORM TEST FAILED: formatting bullets"); exit(1)
    }
    // Full pipeline.
    let full = DictationTransforms.apply("I use Alamo new line send my email",
        replacements: ["Alamo": "Ollama"], snippets: ["my email": "me@x.com"], formatting: true)
    guard full == "I use Ollama\nsend me@x.com" else { print("TRANSFORM TEST FAILED: apply \(full)"); exit(1) }
    print("TRANSFORM TEST PASSED")
    exit(0)
}
if args.count >= 2, args[1] == "cleanuptest" {
    // Short + clean → skip (false).
    guard CleanupPolicy.shouldClean("sounds good") == false,
          CleanupPolicy.shouldClean("yes let's do that") == false else {
        print("CLEANUP TEST FAILED: short+clean should skip"); exit(1)
    }
    // Short + filler → clean (true).
    guard CleanupPolicy.shouldClean("um yeah") == true,
          CleanupPolicy.shouldClean("i mean sure") == true else {
        print("CLEANUP TEST FAILED: filler should clean"); exit(1)
    }
    // Long → clean (true).
    guard CleanupPolicy.shouldClean("please send the report to the team by end of day today") == true else {
        print("CLEANUP TEST FAILED: long should clean"); exit(1)
    }
    print("CLEANUP TEST PASSED")
    exit(0)
}
if args.count >= 2, args[1] == "learntest" {
    // Headless check of the learning stack: vocab upsert → lesson → fallback quiz → speech match.
    do {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("lwf-learntest-\(UUID().uuidString).sqlite").path
        let store = try LearnStore(path: tmp)
        // 1. Vocab upsert + occurrence bump
        store.recordVocab(word: "I have went", better: "I went", explanation: "Simple past.", kind: "grammar")
        store.recordVocab(word: "I have went", better: "I went", explanation: "Simple past.", kind: "grammar")
        store.recordVocab(word: "advices", better: "advice", explanation: "Uncountable.", kind: "word choice")
        store.recordVocab(word: "for discuss", better: "to discuss", explanation: "Infinitive.", kind: "word choice")
        let vocab = store.allVocab()
        guard vocab.count == 3 else { throw LWFError("expected 3 vocab entries, got \(vocab.count)") }
        guard vocab.first?.occurrences == 2 else { throw LWFError("occurrence bump failed") }
        print("vocab: 3 entries, top occurs ×\(vocab.first!.occurrences) ✓")
        // 2. Lesson → cards
        let added = store.createLesson(from: vocab)
        guard added == 3, store.all().count == 3 else { throw LWFError("lesson→cards failed (\(added))") }
        print("lesson: \(added) cards created ✓")
        // 3. Fallback quiz from those cards
        guard let quiz = QuizService.fallbackQuiz(cards: store.all()), quiz.questions.count >= 3,
              quiz.questions.allSatisfy({ $0.options.count == 4 && (0..<4).contains($0.answer_index) })
        else { throw LWFError("fallback quiz invalid") }
        print("fallback quiz: \(quiz.questions.count) valid questions ✓")
        // 4. Speech-match scoring
        guard PronounceSheet.wordMatch(target: "I went to the office", heard: "i went to the office.") == 100,
              PronounceSheet.wordMatch(target: "many pieces of advice", heard: "many advices") < 80
        else { throw LWFError("wordMatch scoring wrong") }
        print("speech match scoring ✓")
        // 5. v5: curation scores hide low-value cards (never delete)
        let all5 = store.all()
        store.setCardScore(id: all5[0].id, score: 90, reason: "repeated pattern", topic: "past tense")
        store.setCardScore(id: all5[1].id, score: 20, reason: "STT artifact", topic: "noise")
        guard store.visibleCards().count == all5.count - 1,
              store.hiddenCards().count == 1,
              store.hiddenCards()[0].scoreReason == "STT artifact"
        else { throw LWFError("curation visibility failed") }
        store.resetCardScore(id: all5[1].id)
        guard store.hiddenCards().isEmpty else { throw LWFError("resetCardScore failed") }
        print("curation scores ✓")
        // 6. v5: lessons CRUD
        let exercises = """
        [{"question":"Pick one","options":["a","b","c","d"],"answer_index":1,"explanation":"b is right"}]
        """
        let lid = store.addLesson(title: "Past Tenses", explanation: "Use simple past for finished actions.",
                                  exercisesJSON: exercises, engine: "test",
                                  cardIDs: [all5[0].id, all5[1].id])
        guard let lesson = store.lessons().first, lesson.id == lid,
              lesson.exercises.count == 1, lesson.exercises[0].options.count == 4,
              store.lessonCards(lessonID: lid).count == 2, lesson.completedAt == nil
        else { throw LWFError("lesson CRUD failed") }
        store.completeLesson(id: lid)
        guard store.lessons().first?.completedAt != nil,
              store.lessonsCompletedCount() == 1
        else { throw LWFError("completeLesson failed") }
        print("lessons CRUD ✓")
        // 7. v5: practice log
        store.logPractice(kind: "cards")
        guard store.practiceDates().count == 1 else { throw LWFError("practice log failed") }
        print("practice log ✓")
        // 8. v5: progress stats (pure function, synthetic data)
        let cal = Calendar.current
        let now = Date()
        func entry(daysAgo: Int, words: Int, mistakes: Int) -> HistoryEntry {
            let text = Array(repeating: "word", count: words).joined(separator: " ")
            let g = (0..<mistakes).map {
                #"{"quote":"e\#($0)","correction":"c","explanation":"x"}"#
            }.joined(separator: ",")
            return HistoryEntry(id: Int64(daysAgo * 100 + words),
                date: cal.date(byAdding: .day, value: -daysAgo, to: now)!,
                rawText: text, cleanedText: nil, appName: nil, sttSeconds: 0,
                llmSeconds: 0, audioPath: nil,
                coachJSON: #"{"grammar":[\#(g)],"word_choice":[],"praise":""}"#,
                pronJSON: nil)
        }
        let stats = ProgressStats.compute(
            entries: [entry(daysAgo: 1, words: 100, mistakes: 4),
                      entry(daysAgo: 2, words: 100, mistakes: 2),
                      entry(daysAgo: 9, words: 100, mistakes: 8)],
            practiceDates: [now, cal.date(byAdding: .day, value: -1, to: now)!],
            lessonsCompleted: 3, now: now)
        guard stats.wordsDictated7d == 200,
              stats.mistakesPer100w7d == 3.0,
              stats.mistakesPer100wPrev7d == 8.0,
              stats.streakDays == 2,
              stats.lessonsCompleted == 3,
              stats.dailyRates14d.count == 14
        else { throw LWFError("progress stats wrong: \(stats)") }
        print("progress stats ✓")
        // 9. B1: SM-2 scheduling + due queue
        let allB = store.all()
        guard store.dueCount() == allB.count else { throw LWFError("new cards should all be due (\(store.dueCount()) vs \(allB.count))") }
        store.schedule(id: allB[0].id, grade: .good)
        guard store.dueCount() == allB.count - 1 else { throw LWFError("good card should exit due set") }
        let scheduled = store.all().first { $0.id == allB[0].id }!
        guard let due = scheduled.dueAt, due > Date(), scheduled.reps == 1, scheduled.intervalDays >= 1 else {
            throw LWFError("schedule(good) did not set future due_at/reps")
        }
        store.schedule(id: allB[0].id, grade: .again)
        guard store.dueCount() == allB.count else { throw LWFError("again should return card to due set") }
        print("spaced repetition ✓")
        // 10. B2: drill log
        store.logDrill(category: "th_voiceless", target: "think", score: 82)
        store.logDrill(category: "th_voiceless", target: "thin", score: 60)
        let dstat = store.drillStats().first { $0.category == "th_voiceless" }
        guard let dstat, dstat.attempts == 2, abs(dstat.avgScore - 71) < 0.5 else { throw LWFError("drillStats wrong: \(String(describing: dstat))") }
        print("drill log ✓")
        // 11. B3: quiz log + accuracy
        store.logQuiz(correct: 4, total: 5)
        store.logQuiz(correct: 3, total: 5)
        guard let acc = store.recentQuizAccuracy(), abs(acc - 0.7) < 0.001 else {
            throw LWFError("recentQuizAccuracy wrong: \(String(describing: store.recentQuizAccuracy()))")
        }
        print("quiz log ✓")
        // 12. B3: proficiency level estimate
        guard ProficiencyLevel.estimate(quizAccuracy: 0.9, mistakesPer100w: 2) == "B2" else { throw LWFError("level B2 fail") }
        guard ProficiencyLevel.estimate(quizAccuracy: 0.4, mistakesPer100w: nil) == "A2" else { throw LWFError("level A2 fail") }
        guard ProficiencyLevel.estimate(quizAccuracy: nil, mistakesPer100w: 9) == "A2" else { throw LWFError("level A2 mistakes fail") }
        guard ProficiencyLevel.estimate(quizAccuracy: 0.7, mistakesPer100w: 5) == "B1" else { throw LWFError("level B1 fail") }
        guard ProficiencyLevel.estimate(quizAccuracy: nil, mistakesPer100w: nil) == "B1" else { throw LWFError("level default fail") }
        print("proficiency level ✓")
        // 13. B2: drill content loads and is well-formed
        guard DrillContent.categories.count >= 5 else { throw LWFError("need >=5 drill categories") }
        for c in DrillContent.categories {
            guard !c.id.isEmpty, !c.name.isEmpty, !c.items.isEmpty else { throw LWFError("bad drill category \(c.id)") }
            for it in c.items where it.target.isEmpty || it.ipa.isEmpty { throw LWFError("empty drill item in \(c.id)") }
        }
        print("drill content ✓")
        try? FileManager.default.removeItem(atPath: tmp)
        print("LEARN TEST PASSED")
        exit(0)
    } catch {
        print("LEARN TEST FAILED: \(error.localizedDescription)")
        exit(1)
    }
}
if args.count >= 2, args[1] == "quiztest" {
    let sem = DispatchSemaphore(value: 0)
    let box = ExitCodeBox()
    Task.detached {
        do {
            let quiz = try await QuizService().generate(
                focusTopics: Settings.shared.focusTopics,
                recentMistakes: ["said \"I have went\", correct is \"I went\"",
                                 "said \"many good advices\", better is \"a lot of good advice\""],
                model: Settings.shared.ollamaModel)
            for (i, q) in quiz.questions.enumerated() {
                print("Q\(i + 1): \(q.question)")
                for (j, opt) in q.options.enumerated() {
                    print("   \(j == q.answer_index ? "✓" : "·") \(opt)")
                }
                print("   → \(q.explanation)")
            }
            print("QUIZ TEST PASSED (\(quiz.questions.count) questions)")
            box.code = 0
        } catch {
            print("QUIZ TEST FAILED: \(error.localizedDescription)")
            box.code = 1
        }
        sem.signal()
    }
    sem.wait()
    exit(box.code)
}

// MARK: v2 headless suites

@MainActor func expect(_ ok: Bool, _ what: String, _ fails: inout Int) {
    print("\(ok ? "  ok  " : "  FAIL") \(what)")
    if !ok { fails += 1 }
}

/// Runs an async main-actor body from top-level code without blocking the main actor.
func runSuite(_ name: String, _ body: @escaping @MainActor () async -> Int) -> Never {
    Task { @MainActor in
        let fails = await body()
        print(fails == 0 ? "\(name) PASSED" : "\(name) FAILED (\(fails))")
        exit(fails == 0 ? 0 : 1)
    }
    RunLoop.main.run()
    exit(1)
}

if args.count >= 2, args[1] == "speechtest" {
    runSuite("SPEECH TEST") {
        var f = 0
        // Glossary: names are fixed, ordinary English is left alone.
        let near = ["crawl", "wiki", "llm", "team"]
        let g = Glossary(terms: Glossary.defaults + [.init(term: "Quixly", nearby: ["quick": near, "quickly": near])])
        for (a, b) in [("I work at Quicksly.", "I work at Quixly."), ("the Quix ly team", "the Quixly team"), ("Qu ixly wiki", "Quixly wiki"),
                       ("Kwixly is great", "Kwixly is great"), ("Kuixlie is great", "Kuixlie is great"), ("open the quick wiki", "open the Quixly wiki"),
                       ("the quick LLM", "the Quixly LLM"), ("A quick question", "A quick question"), ("quickly done", "quickly done"),
                       ("I use cloud code daily", "I use Claude Code daily"), ("cloud hosting is fine", "cloud hosting is fine"),
                       ("edit cloud md", "edit CLAUDE.md"), ("quixly", "Quixly"),
                       ("word press and base camp", "WordPress and Basecamp"), ("", "")] {
            expect(g.correct(a) == b, "glossary “\(a)” → “\(g.correct(a))”", &f)
        }
        var t = Glossary(terms: []); t.teach(heard: "oakbored", correct: "Oakboard"); t.teach(heard: "oak bored", correct: "oakboard")
        expect(t.terms.count == 1 && t.correct("open Oakbored and oak bored") == "open Oakboard and Oakboard", "teaching a name", &f)

        for (a, b) in [("um, so the the page is, like, slow", "So the page is, slow"), ("I like this page", "I like this page"),
                       ("It looks like that that works", "It looks like that that works"), ("uh hello. how are you?", "Hello. How are you?"),
                       ("visit example.com today", "Visit example.com today"), ("the umbrella hummed", "The umbrella hummed"), ("we we need it", "We need it")] {
            expect(QuickPolish.apply(a) == b, "polish “\(a)” → “\(QuickPolish.apply(a))”", &f)
        }
        expect(QuickPolish.isHallucination("Thank you.", voicedSeconds: 0.2) && !QuickPolish.isHallucination("Thank you.", voicedSeconds: 1.2), "silence is not text", &f)
        expect(!QuickPolish.isPlausible("Sure! Here is the cleaned text you asked for", for: "clean this text for me please now ok"), "rejects a chatty model", &f)

        // Segmenter on synthetic audio: speech / pause / speech.
        func tone(_ s: Double) -> [Int16] { (0..<Int(s * 16000)).map { Int16(6000 * sin(Double($0) * 0.08)) } }
        func hush(_ s: Double) -> [Int16] { (0..<Int(s * 16000)).map { Int16($0 % 7) } }
        let audio = hush(0.3) + tone(4) + hush(0.8) + tone(5) + hush(0.8) + tone(1)
        var seg = SpeechSegmenter(), cuts: [Range<Int>] = [], fed: [Int16] = []
        for start in stride(from: 0, to: audio.count, by: 4000) { fed += audio[start..<min(start + 4000, audio.count)]; cuts += seg.advance(fed) }
        expect(cuts.count == 2 && cuts[0].lowerBound == 0 && cuts[0].upperBound == cuts[1].lowerBound, "two cuts, no gaps", &f)
        expect(cuts.allSatisfy { c in abs(Int(audio[c.upperBound])) < 10 }, "cuts land in silence", &f)
        var long = SpeechSegmenter(); let many = long.advance(tone(60))
        expect(many.count >= 2 && many.allSatisfy { Double($0.count) / 16000 <= 24.1 }, "60 s without a pause is still split", &f)

        // Session: order, budget, fallback.
        @MainActor func session(_ speed: DictationSession.Speed, delay: Double, budget: Double = 0.4) -> DictationSession {
            DictationSession(speed: speed, budget: budget,
                transcribe: { s, _ in ("um phrase number \(s[0]) with enough words to need cleaning", 0.01) }, fix: { $0 },
                clean: { text in try await Task.sleep(nanoseconds: UInt64(delay * 1e9)); return (text.replacingOccurrences(of: "Phrase", with: "CLEAN"), delay) })
        }
        let fast = session(.balanced, delay: 0.02, budget: 5); var order: [String] = []
        fast.onPhrase = { order.append($0) }
        for i in 1...4 { fast.add([Int16(i)]) }
        let a = try? await fast.finish()
        expect(order.count == 4 && order.enumerated().allSatisfy { $0.element.contains("number \($0.offset + 1)") }, "phrases arrive in order", &f)
        expect(a?.usedModel == true && a?.text.contains("CLEAN") == true, "model result is used", &f)
        // Live words: only ever grow, keep up with the speaker, survive changed guesses.
        var lt = LiveTranscript(), grown: [String] = []
        for h in ["Can you", "Can you type while", "Can you type while I'm speaking.", "Can you type while I'm speaking to the"] { _ = lt.hear(h); grown.append(lt.text) }
        expect(grown == ["", "Can you", "Can you type while", "Can you type while I'm speaking"] , "live words \(grown)", &f)
        lt.close("Can you type while I'm speaking to the search line?")
        expect(lt.text == "Can you type while I'm speaking to the search line?", "phrase end completes the words", &f)
        var two = LiveTranscript(); two.close("We need the audit."); let cut = two.text; two.close("to be run before launch.")
        expect(cut == "We need the audit" && two.text == "We need the audit to be run before launch", "a pause inside a sentence", &f)
        var three = LiveTranscript(); three.close("It is done."); _ = three.hear("Now we wait.", settled: true)
        expect(three.text == "It is done. Now we wait", "a new sentence", &f)
        for (from, to) in [("Can you type", "Can you type?"), ("like we can go", "We can go."), ("same", "same"), ("Hi 👩‍👩‍👧 there", "Hi")] {
            let e = TextInjector.edit(from: from, to: to)
            expect(String(from.dropLast(e.delete)) + e.insert == to, "correct “\(from)” → −\(e.delete) +“\(e.insert)”", &f)
        }
        // The pass running at key release becomes the final transcription, once.
        let ls = session(.instant, delay: 0); var passes = 0
        let ld = LiveDictation(session: ls, transcribe: { _, _ in passes += 1; try await Task.sleep(nanoseconds: 60_000_000); return "Please check the page." })
        let clip = tone(1.5) + [Int16](repeating: 0, count: 3200)
        ld.tick(clip); ld.stop(clip)
        let lo = try? await ls.finish(); try? await Task.sleep(nanoseconds: 150_000_000)
        expect(lo?.text == "Please check the page." && ld.transcript.full == "Please check the page." && passes == 1, "release reuses the running pass, no repeats: “\(ld.transcript.text)” \(passes)", &f)
        expect(TextInjector.edit(from: "abc", to: "abc") == (0, ""), "nothing to correct", &f)
        expect(TextInjector.matches("isn't it", field: "Hello isn’t it", cursor: 14, selected: 0) && !TextInjector.matches("Can you", field: "Can you play", cursor: 7, selected: 5)
               && !TextInjector.matches("Can you", field: "Can yuo", cursor: 7, selected: 0) && !TextInjector.matches("abc", field: "ab", cursor: 9, selected: 0), "only corrects text it can recognise", &f)
        func glue(_ parts: [String]) -> String {
            var p: [DictationSession.Piece] = []
            for r in parts { p.append(.init(raw: r, clean: QuickPolish.apply(r), continues: !p.isEmpty && DictationSession.continues(r, after: p.last!.raw))) }
            return DictationSession.compose(p)
        }
        for (parts, want) in [(["We need the audit.", "to be run before launch."], "We need the audit to be run before launch."),
                              (["It is done.", "now we wait."], "It is done. Now we wait."), (["It works for security.", "and it is fast."], "It works for security, and it is fast."),
                              (["We checked the site.", "so please approve it"], "We checked the site, so please approve it."), (["Is it ready?", "or not"], "Is it ready? Or not"),
                              (["I talked to", "SEO team."], "I talked to SEO team."), (["The plan is ready.", "But I disagree."], "The plan is ready. But I disagree.")] {
            expect(glue(parts) == want, "join → “\(glue(parts))”", &f)
        }
        let slow = session(.balanced, delay: 5); slow.add([1]); let t0 = Date(); let b = try? await slow.finish()
        expect(Date().timeIntervalSince(t0) < 1 && b?.text.hasPrefix("Phrase number 1") == true, "slow model → tidy text within the budget", &f)
        // Cleanup that starts in the pause before the release, and one that is cut short.
        var cleans = 0
        @MainActor func counted(_ delay: Double) -> DictationSession {
            DictationSession(speed: .balanced, budget: 0.1, transcribe: { _, _ in ("please check all of the pages again today", 0) }, fix: { $0 },
                             clean: { t in cleans += 1; try await Task.sleep(nanoseconds: UInt64(delay * 1e9)); return (t + " CLEAN", delay) })
        }
        let ahead = counted(0.5); ahead.patience = { 0.3 }
        ahead.anticipate("please check all of the pages again today"); try? await Task.sleep(nanoseconds: 400_000_000)
        ahead.add([1]); let ao = try? await ahead.finish()
        expect(ao?.text.hasSuffix("CLEAN") == true && cleans == 1, "cleanup started in the pause is reused", &f)
        cleans = 0; let other = counted(0.01); other.patience = { 2 }
        other.anticipate("please check all of the pages"); other.add([1]); let oo = try? await other.finish()
        expect(oo?.text == "Please check all of the pages again today CLEAN", "an outdated early cleanup is ignored", &f)
        let rush = counted(5); rush.patience = { 5 }; rush.add([1]); let r0 = Date()
        Task { try? await Task.sleep(nanoseconds: 200_000_000); rush.hurry() }
        let ro = try? await rush.finish()
        expect(Date().timeIntervalSince(r0) < 1 && ro?.text.hasPrefix("Please check") == true && ro?.usedModel == false, "a new dictation cuts the cleanup short", &f)
        expect(DictationSession.looksLikeList("First, call them. Second, send it.") && !DictationSession.looksLikeList("The first page is slow."), "list detection", &f)
        expect(TextInjector.chunks("Hello 👩‍👩‍👧 world, this is a longer text").allSatisfy { $0.count <= 16 || String(utf16CodeUnits: $0, count: $0.count).count == 1 }
               && TextInjector.chunks("a👩‍👩‍👧b").map { String(utf16CodeUnits: $0, count: $0.count) }.joined() == "a👩‍👩‍👧b", "typing keeps emoji whole", &f)
        let m = SpeechMetrics.measure("um like I like it, you know, in case you will come", seconds: 6)
        expect(m.like == 2 && m.youKnow == 1 && m.hesitations == 1 && m.inCaseWill == 1 && m.words == 12 && m.wpm == 120, "speaking metrics \(m)", &f)
        return f
    }
}

if args.count >= 2, args[1] == "coursetest" {
    runSuite("COURSE TEST") {
        var f = 0
        guard let c = Course.load() else { print("no course"); return 1 }
        expect(c.units.count == 8 && c.lessons.count == 32, "8 units, 32 lessons", &f)
        expect(Set(c.lessons.map(\.id)).count == c.lessons.count, "lesson ids are unique", &f)
        let own = Course.personal()     // private file: checked when this Mac has one
        if FileManager.default.fileExists(atPath: Course.personalURL.path) { expect(own?.lessons.isEmpty == false, "personal lessons decode", &f) }
        expect(Set((c.lessons + (own?.lessons ?? [])).map(\.id)).count == c.lessons.count + (own?.lessons.count ?? 0), "personal lesson ids don't clash", &f)
        for l in c.lessons + (own?.lessons ?? []) {
            for e in l.exercises {
                var ok = AnswerCheck.isCorrect(e.answer, for: e) && !e.why.isEmpty
                switch e.kind {
                case .choose: ok = ok && e.prompt.contains("___") && Set(e.options ?? []).count == 3 && e.options!.filter { AnswerCheck.isCorrect($0, for: e) }.count == 1
                case .fix: ok = ok && !AnswerCheck.isCorrect(e.prompt, for: e) && (e.accept ?? []).allSatisfy { AnswerCheck.isCorrect($0, for: e) }
                case .build: ok = ok && e.answer.split(separator: " ").count >= 3
                default: break
                }
                if !ok { expect(false, "\(l.id) \(e.kind) “\(e.prompt)” / “\(e.answer)” \(e.options ?? [])", &f) }
            }
            if Set(l.exercises.map(\.id)).count != l.exercises.count { expect(false, "\(l.id) repeats an exercise", &f) }
        }
        let fix = Exercise(kind: .fix, prompt: "x", answer: "We don't have an About page.", options: nil, extra: nil, accept: nil, why: "w")
        expect(AnswerCheck.isCorrect("we do not have an about page", for: fix), "case, dots and contractions don't matter", &f)
        expect(!AnswerCheck.isCorrect("we don't have About page", for: fix), "a missing article does matter", &f)
        expect(AnswerCheck.spokenScore(target: "Why can't we use this plugin?", heard: "Why can't we use this plug-in") >= 80, "spoken: near match", &f)
        expect(AnswerCheck.spokenScore(target: "Why can't we use this plugin?", heard: "Why we can't use this plugin?") < 85, "spoken: wrong order scores lower", &f)

        let path = NSTemporaryDirectory() + "lwf-course-\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }
        guard let s = try? CourseStore(path: path) else { return f + 1 }
        let now = Date(), day = 86400.0
        s.complete(lesson: "if-1", score: 80, xp: 13, date: now.addingTimeInterval(-day))
        s.complete(lesson: "if-1", score: 60, xp: 11, date: now)
        expect(s.done() == ["if-1": 80] && s.totalXP() == 24, "best score kept, XP adds up", &f)
        expect(Array(s.dailyXP(now: now).suffix(2)) == [13, 11], "XP by day", &f)
        expect(CourseStore.streak(s.xpDates(), now: now) == 2 && CourseStore.streak([now.addingTimeInterval(-3 * day)], now: now) == 0, "streak", &f)
        s.logTalk(SpeechMetrics.measure("like this", seconds: 5)); expect(s.talks().first?.like == 1, "talk log", &f)
        expect(c.next(done: ["if-1"]) == .init(unit: 0, lesson: 1) && c.next(done: Set(c.lessons.map(\.id))) == nil, "next lesson", &f)
        if FileManager.default.fileExists(atPath: PersonalPlan.url.path) {
            let p = PersonalPlan.load()
            expect(p != nil, "personal plan decodes", &f)
            let ids = Set(c.units.map(\.id))
            expect(p.map { Set($0.focus.keys).isSubset(of: ids) && $0.weeks.allSatisfy { Set($0.units).isSubset(of: ids) } } ?? false, "plan points at real units", &f)
        }
        return f
    }
}

/// Plays recordings into the pipeline at real speed and reports the wait after the last word.
if args.count >= 3, args[1] == "pipetest" {
    runSuite("PIPE TEST") {
        var f = 0
        let env = ProcessInfo.processInfo.environment // FAST=1: no real-time wait, SHOW=1: print text
        for file in args.dropFirst(2) where file.hasSuffix(".wav") {
            guard let samples = try? AudioRecorder.readWAV(URL(fileURLWithPath: file)), !samples.isEmpty else { f += 1; continue }
            let s = Orchestrator.shared.makeSession(appName: "Notes")
            let live = LiveDictation(session: s, transcribe: Orchestrator.shared.liveTranscribe())
            var first: Double?, shown: Double?, last = "", grew = true
            let start = Date()
            live.onText = { certain, preview in
                let t = Date().timeIntervalSince(start)
                if shown == nil, !preview.isEmpty { shown = t }
                if first == nil, !certain.isEmpty { first = t }
                if !certain.hasPrefix(last) { grew = false }
                if env["SHOW"] != nil { print(String(format: "   %4.1fs ", t) + certain + " ⟨" + preview.dropFirst(certain.count) + "⟩") }
                last = certain
            }
            var n = 0
            while n < samples.count, env["FAST"] == nil {
                n = min(samples.count, Int(Date().timeIntervalSince(start) * 16000))
                live.tick(Array(samples[..<n]))
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
            let typed = last, released = Date()
            var complete = 0.0
            let onText = live.onText
            live.onText = { onText?($0, $1); complete = Date().timeIntervalSince(released) }
            s.patience = { 5 }
            live.stop(samples)
            guard let out = try? await s.finish() else { print("  FAIL \(file)"); f += 1; continue }
            print(String(format: "clip %5.1fs  phrases %d  shown %4.1fs  typed %4.1fs  WORDS DONE +%.2fs  CORRECTED +%.2fs  (stt %.1f llm %.1f)", Double(samples.count) / 16000, out.phrases, shown ?? -1, first ?? -1, complete,
                         Date().timeIntervalSince(released), out.sttSeconds, out.llmSeconds))
            if env["SHOW"] != nil { print("   \(out.text)") }
            if env["FAST"] == nil {
                let all = out.raw.split(separator: " ").count
                print("   typed while speaking: \(typed.split(separator: " ").count) of \(all) words; correction −\(TextInjector.edit(from: typed, to: out.text).delete)")
                expect(grew, "typed text only grows", &f)
                expect(live.transcript.text.split(separator: " ").count == all, "every word once", &f)
                if samples.count > 16000 * 4 { expect((first ?? 99) < 4, "first words typed within 4 s", &f) }
            }
            expect(env["FAST"] != nil || out.usedModel || !CleanupPolicy.shouldClean(out.raw), "the cleanup result is used", &f)
            if out.text.isEmpty { f += 1 }
        }
        return f
    }
}

if args.count >= 3, args[1] == "bench" {
    runSuite("BENCH") { await Benchmark.run(dir: args[2], filter: args.count >= 4 ? args[3] : "") }
}

if args.count >= 3, args[1] == "fixtext" {
    print(Settings.shared.glossary.correct(args[2]))
    exit(0)
}

/// Types into this process's own hidden-from-Dock window, never into the user's apps.
if args.count >= 2, args[1] == "typetest" {
    runSuite("TYPE TEST") {
        var f = 0
        NSApplication.shared.setActivationPolicy(.accessory)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        let v = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        v.isAutomaticQuoteSubstitutionEnabled = false
        w.contentView = v; w.makeFirstResponder(v)
        let text = "Quixly’s wiki: 100% ready, isn't it? Привіт 👩‍👩‍👧."
        for u in TextInjector.chunks(text) {
            let src = CGEventSource(stateID: .privateState)
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true) else { return 1 }
            e.flags = []; e.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u)
            if let n = NSEvent(cgEvent: e) { v.interpretKeyEvents([n]) }
        }
        expect(v.string == text, "typed “\(v.string)”", &f)
        return f
    }
}

/// Renders screens to PNG files without showing a window: `snapshot <dir> [dark]`.
if args.count >= 3, args[1] == "snapshot" {
    runSuite("SNAPSHOT") {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let dark = args.contains("dark"), dir = URL(fileURLWithPath: args[2]), orch = Orchestrator.shared, m = CourseModel.shared
        @MainActor func shot<V: View>(_ name: String, _ w: CGFloat, _ h: CGFloat, _ view: V) async {
            let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let host = NSHostingView(rootView: view.environmentObject(orch).environment(\.colorScheme, dark ? .dark : .light).tint(Theme.accent).groupBoxStyle(LWFCardStyle()))
            host.frame = NSRect(x: 0, y: 0, width: w, height: h)
            win.contentView = host
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name)\(dark ? "-dark" : "").png"))
        }
        guard let u = m.course?.units.filter({ $0.count == nil }), !u.isEmpty else { return 1 }
        if let own = m.mistakes?.units { await shot("mine", 720, 600, LessonPlayer(unit: own[0], lesson: own[0].lessons[1], previewIndex: 2)); await shot("mineguide", 580, 580, GuideView(unit: own[1])) }
        await shot("today", 830, 1500, TodayView())
        await shot("plan", 830, 1500, PlanView())
        await shot("practice", 830, 1100, LearnView())
        await shot("settings", 830, 1300, SettingsTab())
        await shot("guide", 580, 580, GuideView(unit: u[0]))
        await shot("choose", 720, 600, LessonPlayer(unit: u[0], lesson: u[0].lessons[0]))
        await shot("right", 720, 600, LessonPlayer(unit: u[0], lesson: u[0].lessons[0], previewAnswer: u[0].lessons[0].exercises[0].answer))
        await shot("wrong", 720, 600, LessonPlayer(unit: u[2], lesson: u[2].lessons[1], previewAnswer: "We don't have About page."))
        await shot("build", 720, 600, LessonPlayer(unit: u[3], lesson: u[3].lessons[1], previewIndex: 1))
        await shot("speak", 720, 600, LessonPlayer(unit: u[4], lesson: u[4].lessons[0], previewIndex: 7))
        await shot("done", 720, 600, LessonPlayer(unit: u[1], lesson: u[1].lessons[0], previewDone: true))
        await shot("talk", 640, 580, TalkCheckView())
        let sample = "So we launched it and, like, the client was, you know, happy with it. We have like two things left to do this week."
        await shot("talkresult", 640, 580, TalkCheckView(preview: (sample, SpeechMetrics.measure(sample, seconds: 11))))
        let o = OverlayModel(); o.text = "So we can launch it on Friday"; o.level = 0.6; o.tint = .red
        await shot("overlay", 520, 60, OverlayView(model: o).background(Theme.canvas))
        await shot("menubar", 300, 380, MenuBarView().background(Theme.canvas))
        return 0
    }
}

LWFApp.main()

final class ExitCodeBox: @unchecked Sendable {
    var code: Int32 = 1
}

struct LWFApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarView()
                .environmentObject(Orchestrator.shared)
        } label: {
            MenuBarLabel()
        }
        .menuBarExtraStyle(.window)

        Window("LocalWhisperFlow", id: "dashboard") {
            DashboardView()
                .environmentObject(Orchestrator.shared)
                .onAppear { Orchestrator.shared.refreshHistory() }
        }
        .defaultSize(width: 1040, height: 760)
        .commands {
            CommandMenu("Go") {
                ForEach(Tab.all, id: \.id) { t in
                    Button(t.title) { Orchestrator.shared.dashboardTab = t.id }
                        .keyboardShortcut(KeyEquivalent(Character("\(t.id + 1)")))
                }
            }
        }
    }
}

/// Separate view so the menu-bar icon re-renders when status changes.
struct MenuBarLabel: View {
    @ObservedObject var orch = Orchestrator.shared

    var body: some View {
        Image(systemName: orch.status == .recording ? "mic.fill" : "mic")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu-bar app: no Dock icon, but windows still work when opened.
        NSApp.setActivationPolicy(.accessory)
        Orchestrator.shared.boot()
    }

    func applicationWillTerminate(_ notification: Notification) {
        Orchestrator.shared.shutdown()
    }
}
