import AppKit
import SwiftUI

// Entry point. `LocalWhisperFlow selftest <file.wav>` runs the headless
// pipeline test and exits; anything else starts the menu-bar app.

let args = CommandLine.arguments
if args.count >= 3, args[1] == "selftest" {
    let sem = DispatchSemaphore(value: 0)
    let box = ExitCodeBox()
    Task.detached {
        box.code = await SelfTest.run(wavPath: args[2])
        sem.signal()
    }
    sem.wait()
    exit(box.code)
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
        .defaultSize(width: 860, height: 560)
        .commands {
            CommandMenu("Go") {
                Button("History") { Orchestrator.shared.dashboardTab = 0 }.keyboardShortcut("1")
                Button("Learn") { Orchestrator.shared.dashboardTab = 1 }.keyboardShortcut("2")
                Button("Lists") { Orchestrator.shared.dashboardTab = 2 }.keyboardShortcut("3")
                Button("Settings") { Orchestrator.shared.dashboardTab = 3 }.keyboardShortcut("4")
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
