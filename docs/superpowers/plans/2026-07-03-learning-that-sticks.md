# Learning That Sticks (Direction B) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** SM-2 spaced-repetition review with a daily due queue, curated Ukrainian→English pronunciation drills, and CEFR-adaptive quizzes — per `docs/superpowers/specs/2026-07-03-learning-that-sticks-design.md`.

**Architecture:** A pure `SM2` scheduler + `ProficiencyLevel` estimator (zero I/O, unit-tested). `LearnStore` gains spaced-repetition columns, a `drill_log` and `quiz_log` table, and query/schedule methods. Learn tab gains a due-review banner and a pronunciation-drills card; the reminder popup drives the due queue; quiz generation takes a level. Drills reuse the existing `AudioRecorder` + `PronunciationService` sidecar.

**Tech Stack:** Swift 6 (SPM, `swiftLanguageMode(.v5)`), SwiftUI + AppKit, SQLite3 C API, existing whisper-server/Ollama/pyenv.

## Global Constraints

- Build dir: `$HOME/local-whisper-flow/app`; `swift build` must stay clean.
- All new SQLite DDL idempotent (`ALTER TABLE` errors ignored; `CREATE TABLE IF NOT EXISTS`).
- New card columns have safe defaults so existing cards migrate to "new / due now".
- SM-2: ease floored at **1.3**, interval capped at **365** days.
- Hidden cards (`value_score < 40`) never appear in due queue.
- Drills degrade gracefully when `PronunciationService.isAvailable == false` (section hidden).
- Existing headless tests stay green: `selftest ../spike/testdata/nonnative.wav`, `quiztest`, `learntest`, `lessontest ollama`, `claudetest`.
- Deploy: `app/build-app.sh` (signs "LocalWhisperFlow Dev", **no** `codesign --deep`).
- Do NOT touch dictation cleanup, coach, or lesson generation.

---

### Task 1: SM2 scheduler (pure) + `sm2test`

**Files:**
- Create: `app/Sources/LocalWhisperFlow/SM2.swift`
- Modify: `app/Sources/LocalWhisperFlow/main.swift` (add `sm2test` subcommand)

**Interfaces:**
- Consumes: nothing.
- Produces:
  - `enum SM2Grade { case again, good, easy }`
  - `struct SM2State { var intervalDays: Double; var ease: Double; var reps: Int; var lapses: Int }`
  - `enum SM2 { static let minEase = 1.3; static func next(_ s: SM2State, grade: SM2Grade) -> SM2State }`

- [ ] **Step 1: Write the failing test** — in `main.swift`, insert before `if args.count >= 2, args[1] == "learntest" {`:

```swift
if args.count >= 2, args[1] == "sm2test" {
    func approx(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.001 }
    let new = SM2State(intervalDays: 0, ease: 2.5, reps: 0, lapses: 0)
    // good on a new card → interval 1, reps 1
    let g1 = SM2.next(new, grade: .good)
    guard g1.reps == 1, approx(g1.intervalDays, 1), approx(g1.ease, 2.5) else {
        print("SM2 TEST FAILED: good#1 \(g1)"); exit(1)
    }
    // good again → interval 6
    let g2 = SM2.next(g1, grade: .good)
    guard g2.reps == 2, approx(g2.intervalDays, 6) else { print("SM2 TEST FAILED: good#2 \(g2)"); exit(1) }
    // good third → round(6 * 2.5) = 15
    let g3 = SM2.next(g2, grade: .good)
    guard approx(g3.intervalDays, 15) else { print("SM2 TEST FAILED: good#3 \(g3)"); exit(1) }
    // again → interval resets to 1, lapses+1, ease drops 0.2
    let a1 = SM2.next(g3, grade: .again)
    guard approx(a1.intervalDays, 1), a1.lapses == 1, approx(a1.ease, 2.3), a1.reps == 0 else {
        print("SM2 TEST FAILED: again \(a1)"); exit(1)
    }
    // easy on new → interval 4, ease +0.15
    let e1 = SM2.next(new, grade: .easy)
    guard approx(e1.intervalDays, 4), approx(e1.ease, 2.65), e1.reps == 1 else {
        print("SM2 TEST FAILED: easy#1 \(e1)"); exit(1)
    }
    // ease floor: many agains never drop below 1.3
    var s = new
    for _ in 0..<20 { s = SM2.next(s, grade: .again) }
    guard s.ease >= 1.3 - 0.0001 else { print("SM2 TEST FAILED: ease floor \(s.ease)"); exit(1) }
    // interval cap 365
    var big = SM2State(intervalDays: 300, ease: 2.5, reps: 5, lapses: 0)
    big = SM2.next(big, grade: .easy)
    guard big.intervalDays <= 365 else { print("SM2 TEST FAILED: cap \(big.intervalDays)"); exit(1) }
    print("SM2 TEST PASSED")
    exit(0)
}
```

- [ ] **Step 2: Verify it fails to compile**

Run: `swift build 2>&1 | grep -c "error:"` → Expected: non-zero (`SM2` undefined).

- [ ] **Step 3: Create `SM2.swift`:**

```swift
import Foundation

/// Anki-style SM-2 spaced repetition. Pure — no I/O, fully unit-testable.
enum SM2Grade { case again, good, easy }

struct SM2State: Equatable {
    var intervalDays: Double
    var ease: Double
    var reps: Int
    var lapses: Int
}

enum SM2 {
    static let minEase = 1.3
    static let maxInterval = 365.0

    static func next(_ s: SM2State, grade: SM2Grade) -> SM2State {
        var out = s
        switch grade {
        case .again:
            out.reps = 0
            out.lapses += 1
            out.ease = max(minEase, s.ease - 0.20)
            out.intervalDays = 1
        case .good:
            out.reps = s.reps + 1
            out.ease = s.ease
            switch s.reps {
            case 0: out.intervalDays = 1
            case 1: out.intervalDays = 6
            default: out.intervalDays = (s.intervalDays * s.ease).rounded()
            }
        case .easy:
            out.reps = s.reps + 1
            out.ease = s.ease + 0.15
            out.intervalDays = s.reps == 0 ? 4 : (s.intervalDays * s.ease * 1.3).rounded()
        }
        out.intervalDays = min(out.intervalDays, maxInterval)
        return out
    }
}
```

- [ ] **Step 4: Run the test**

Run: `swift build 2>&1 | tail -1 && .build/debug/LocalWhisperFlow sm2test` → Expected: `SM2 TEST PASSED`.

- [ ] **Step 5: Commit**

```bash
cd "$HOME/local-whisper-flow" && git add -A && git commit -m "feat: SM-2 spaced-repetition scheduler + sm2test"
```

---

### Task 2: LearnStore — SR columns, due queue, schedule, drill_log, quiz_log

**Files:**
- Modify: `app/Sources/LocalWhisperFlow/LearnStore.swift`
- Modify: `app/Sources/LocalWhisperFlow/main.swift` (extend `learntest`)

**Interfaces:**
- Consumes: `SM2`, `SM2State`, `SM2Grade`, `Flashcard`.
- Produces:
  - `Flashcard` gains `var dueAt: Date?`, `var intervalDays: Double`, `var ease: Double`, `var reps: Int`, `var lapses: Int`
  - `LearnStore.dueCards(now: Date = Date()) -> [Flashcard]`
  - `LearnStore.dueCount(now: Date = Date()) -> Int`
  - `LearnStore.schedule(id: Int64, grade: SM2Grade, now: Date = Date())`
  - `LearnStore.nextDueDate() -> Date?` (soonest future `due_at`, for "come back in Xh")
  - `LearnStore.logDrill(category: String, target: String, score: Int)`
  - `LearnStore.drillStats() -> [(category: String, avgScore: Double, attempts: Int)]`
  - `LearnStore.logQuiz(correct: Int, total: Int)`
  - `LearnStore.recentQuizAccuracy(lastN: Int = 5) -> Double?`

- [ ] **Step 1: Write the failing assertions** — in `main.swift` `learntest`, after `print("progress stats ✓")` and before the temp-file cleanup, add:

```swift
        // 9. B1: SM-2 scheduling + due queue
        let allB = store.all()
        // a brand-new card is due now
        guard store.dueCount() == allB.count else { throw LWFError("new cards should all be due (\(store.dueCount()) vs \(allB.count))") }
        // schedule one "good" → it leaves the due set, due_at in the future
        store.schedule(id: allB[0].id, grade: .good)
        guard store.dueCount() == allB.count - 1 else { throw LWFError("good card should exit due set") }
        let scheduled = store.all().first { $0.id == allB[0].id }!
        guard let due = scheduled.dueAt, due > Date(), scheduled.reps == 1, scheduled.intervalDays >= 1 else {
            throw LWFError("schedule(good) did not set future due_at/reps")
        }
        // "again" brings it back to due now
        store.schedule(id: allB[0].id, grade: .again)
        guard store.dueCount() == allB.count else { throw LWFError("again should return card to due set") }
        print("spaced repetition ✓")
        // 10. B2: drill log
        store.logDrill(category: "th_voiceless", target: "think", score: 82)
        store.logDrill(category: "th_voiceless", target: "thin", score: 60)
        let ds = store.drillStats().first { $0.category == "th_voiceless" }
        guard let ds, ds.attempts == 2, abs(ds.avgScore - 71) < 0.5 else { throw LWFError("drillStats wrong: \(String(describing: ds))") }
        print("drill log ✓")
        // 11. B3: quiz log + accuracy
        store.logQuiz(correct: 4, total: 5)
        store.logQuiz(correct: 3, total: 5)
        guard let acc = store.recentQuizAccuracy(), abs(acc - 0.7) < 0.001 else {
            throw LWFError("recentQuizAccuracy wrong: \(String(describing: store.recentQuizAccuracy()))")
        }
        print("quiz log ✓")
```

- [ ] **Step 2: Verify compile failure**

Run: `swift build 2>&1 | grep -c error:` → Expected: non-zero.

- [ ] **Step 3: Implement.** In `LearnStore.swift`:

(a) Extend `Flashcard` — add after `var topicTag: String?`:

```swift
    var dueAt: Date?
    var intervalDays: Double = 0
    var ease: Double = 2.5
    var reps: Int = 0
    var lapses: Int = 0
```

(b) In `init`, after the v5 migration block (the `ALTER TABLE cards ADD COLUMN topic_tag` line and the lessons/lesson_cards/practice_log creates), add:

```swift
        // B (learning-that-sticks) migrations.
        sqlite3_exec(db, "ALTER TABLE cards ADD COLUMN due_at REAL;", nil, nil, nil)
        sqlite3_exec(db, "ALTER TABLE cards ADD COLUMN interval_days REAL NOT NULL DEFAULT 0;", nil, nil, nil)
        sqlite3_exec(db, "ALTER TABLE cards ADD COLUMN ease REAL NOT NULL DEFAULT 2.5;", nil, nil, nil)
        sqlite3_exec(db, "ALTER TABLE cards ADD COLUMN reps INTEGER NOT NULL DEFAULT 0;", nil, nil, nil)
        sqlite3_exec(db, "ALTER TABLE cards ADD COLUMN lapses INTEGER NOT NULL DEFAULT 0;", nil, nil, nil)
        sqlite3_exec(db, """
        CREATE TABLE IF NOT EXISTS drill_log (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            category TEXT NOT NULL, target TEXT NOT NULL,
            score INTEGER NOT NULL, date REAL NOT NULL
        );
        """, nil, nil, nil)
        sqlite3_exec(db, """
        CREATE TABLE IF NOT EXISTS quiz_log (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            correct INTEGER NOT NULL, total INTEGER NOT NULL, date REAL NOT NULL
        );
        """, nil, nil, nil)
```

(c) Update `all()`'s SELECT and row mapping to include the new columns. Change the SQL to:

```swift
            let sql = """
            SELECT id, created, front, back, explanation, topic, box, last_review,
                   value_score, score_reason, topic_tag,
                   due_at, interval_days, ease, reps, lapses
            FROM cards ORDER BY box ASC, COALESCE(last_review, 0) ASC;
            """
```

and after the `topicTag:` line in the `Flashcard(...)` constructor add:

```swift
                    ,
                    dueAt: sqlite3_column_type(stmt, 11) == SQLITE_NULL
                        ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 11)),
                    intervalDays: sqlite3_column_double(stmt, 12),
                    ease: sqlite3_column_double(stmt, 13),
                    reps: Int(sqlite3_column_int(stmt, 14)),
                    lapses: Int(sqlite3_column_int(stmt, 15))
```

(Remove the now-duplicate trailing comma handling — ensure the constructor arg list is comma-correct: `topicTag:` no longer ends the arglist.)

(d) Append the new API at the end of the class:

```swift
    // MARK: B1 — spaced repetition

    /// Visible cards that are due (new = NULL due_at, or due_at <= now).
    func dueCards(now: Date = Date()) -> [Flashcard] {
        all().filter { ($0.valueScore ?? 100) >= 40 }
            .filter { $0.dueAt == nil || $0.dueAt! <= now }
            .sorted { ($0.dueAt ?? .distantPast) < ($1.dueAt ?? .distantPast) }
    }

    func dueCount(now: Date = Date()) -> Int { dueCards(now: now).count }

    /// Soonest future due date across visible cards (for "come back in Xh").
    func nextDueDate() -> Date? {
        all().compactMap(\.dueAt).filter { $0 > Date() }.min()
    }

    func schedule(id: Int64, grade: SM2Grade, now: Date = Date()) {
        guard let card = all().first(where: { $0.id == id }) else { return }
        let next = SM2.next(
            SM2State(intervalDays: card.intervalDays, ease: card.ease, reps: card.reps, lapses: card.lapses),
            grade: grade)
        let dueAt = now.addingTimeInterval(next.intervalDays * 86400)
        queue.sync {
            var stmt: OpaquePointer?
            let sql = "UPDATE cards SET interval_days=?, ease=?, reps=?, lapses=?, due_at=?, last_review=? WHERE id=?;"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, next.intervalDays)
            sqlite3_bind_double(stmt, 2, next.ease)
            sqlite3_bind_int(stmt, 3, Int32(next.reps))
            sqlite3_bind_int(stmt, 4, Int32(next.lapses))
            sqlite3_bind_double(stmt, 5, dueAt.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 6, now.timeIntervalSince1970)
            sqlite3_bind_int64(stmt, 7, id)
            sqlite3_step(stmt)
        }
    }

    // MARK: B2 — drill log

    func logDrill(category: String, target: String, score: Int) {
        queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "INSERT INTO drill_log (category, target, score, date) VALUES (?,?,?,?);", -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, category, -1, Self.transient)
            sqlite3_bind_text(stmt, 2, target, -1, Self.transient)
            sqlite3_bind_int(stmt, 3, Int32(score))
            sqlite3_bind_double(stmt, 4, Date().timeIntervalSince1970)
            sqlite3_step(stmt)
        }
    }

    func drillStats() -> [(category: String, avgScore: Double, attempts: Int)] {
        queue.sync {
            var stmt: OpaquePointer?
            let sql = "SELECT category, AVG(score), COUNT(*) FROM drill_log GROUP BY category;"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            var out: [(String, Double, Int)] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append((String(cString: sqlite3_column_text(stmt, 0)),
                            sqlite3_column_double(stmt, 1),
                            Int(sqlite3_column_int(stmt, 2))))
            }
            return out.map { (category: $0.0, avgScore: $0.1, attempts: $0.2) }
        }
    }

    // MARK: B3 — quiz log

    func logQuiz(correct: Int, total: Int) {
        queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "INSERT INTO quiz_log (correct, total, date) VALUES (?,?,?);", -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Int32(correct))
            sqlite3_bind_int(stmt, 2, Int32(total))
            sqlite3_bind_double(stmt, 3, Date().timeIntervalSince1970)
            sqlite3_step(stmt)
        }
    }

    /// Accuracy across the last N quizzes (0…1), or nil if none.
    func recentQuizAccuracy(lastN: Int = 5) -> Double? {
        queue.sync {
            var stmt: OpaquePointer?
            let sql = "SELECT correct, total FROM quiz_log ORDER BY date DESC LIMIT ?;"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Int32(lastN))
            var c = 0, t = 0
            while sqlite3_step(stmt) == SQLITE_ROW {
                c += Int(sqlite3_column_int(stmt, 0)); t += Int(sqlite3_column_int(stmt, 1))
            }
            return t > 0 ? Double(c) / Double(t) : nil
        }
    }
```

- [ ] **Step 4: Run the test**

Run: `swift build 2>&1 | tail -1 && .build/debug/LocalWhisperFlow learntest`
Expected: previous ✓ lines plus `spaced repetition ✓`, `drill log ✓`, `quiz log ✓`, ending `LEARN TEST PASSED`.

- [ ] **Step 5: Commit**

```bash
cd "$HOME/local-whisper-flow" && git add -A && git commit -m "feat: LearnStore — SR columns/due-queue/schedule, drill_log, quiz_log"
```

---

### Task 3: ProficiencyLevel + adaptive quiz wiring

**Files:**
- Create: `app/Sources/LocalWhisperFlow/ProficiencyLevel.swift`
- Modify: `app/Sources/LocalWhisperFlow/QuizService.swift`
- Modify: `app/Sources/LocalWhisperFlow/main.swift` (extend `learntest`)

**Interfaces:**
- Consumes: `QuizService.generate`, `QuizService.systemPrompt`.
- Produces:
  - `enum ProficiencyLevel { static func estimate(quizAccuracy: Double?, mistakesPer100w: Double?) -> String }` → `"A2"|"B1"|"B2"`
  - `QuizService.generate(focusTopics:recentMistakes:model:fallbackCards:level:)` (new trailing `level: String = "B1"`)

- [ ] **Step 1: Write the failing assertions** — in `main.swift` `learntest`, after `print("quiz log ✓")`:

```swift
        // 12. B3: proficiency level estimate
        guard ProficiencyLevel.estimate(quizAccuracy: 0.9, mistakesPer100w: 2) == "B2" else { throw LWFError("level B2 fail") }
        guard ProficiencyLevel.estimate(quizAccuracy: 0.4, mistakesPer100w: nil) == "A2" else { throw LWFError("level A2 fail") }
        guard ProficiencyLevel.estimate(quizAccuracy: nil, mistakesPer100w: 9) == "A2" else { throw LWFError("level A2 mistakes fail") }
        guard ProficiencyLevel.estimate(quizAccuracy: 0.7, mistakesPer100w: 5) == "B1" else { throw LWFError("level B1 fail") }
        guard ProficiencyLevel.estimate(quizAccuracy: nil, mistakesPer100w: nil) == "B1" else { throw LWFError("level default fail") }
        print("proficiency level ✓")
```

- [ ] **Step 2: Verify compile failure**

Run: `swift build 2>&1 | grep -c error:` → Expected: non-zero.

- [ ] **Step 3: Create `ProficiencyLevel.swift`:**

```swift
import Foundation

/// Derives a coarse CEFR band from recent quiz accuracy + mistakes-per-100-words.
/// Pure and testable. Missing signals are neutral (stay B1).
enum ProficiencyLevel {
    static func estimate(quizAccuracy: Double?, mistakesPer100w: Double?) -> String {
        // Drop to A2 on any clear weak signal.
        if let a = quizAccuracy, a < 0.5 { return "A2" }
        if let m = mistakesPer100w, m >= 8 { return "A2" }
        // Rise to B2 only when both known signals are strong.
        if let a = quizAccuracy, a >= 0.85, let m = mistakesPer100w, m <= 3 { return "B2" }
        return "B1"
    }
}
```

- [ ] **Step 4: Add the `level` param to QuizService.** In `QuizService.swift`, change the signature:

```swift
    func generate(focusTopics: String, recentMistakes: [String], model: String,
                  fallbackCards: [Flashcard] = [], level: String = "B1") async throws -> Quiz {
```

Then, immediately after the `user` string is built (after the `if recentMistakes.isEmpty { … } else { … }` block), insert:

```swift
        user += "\n\nTarget CEFR level: \(level). Write questions at this level for a non-native speaker, and include 1-2 slightly harder 'stretch' questions."
```

(The Claude-first block and the Ollama loop both use `user`, so both paths get the level automatically.)

- [ ] **Step 5: Run the test + quiz regression**

Run: `swift build 2>&1 | tail -1 && .build/debug/LocalWhisperFlow learntest | tail -1`
Expected: `LEARN TEST PASSED` (includes `proficiency level ✓`).
Run: `.build/debug/LocalWhisperFlow quiztest | tail -1`
Expected: `QUIZ TEST PASSED (N questions)` (quiztest calls `generate` without `level` → default B1, still works).

- [ ] **Step 6: Commit**

```bash
cd "$HOME/local-whisper-flow" && git add -A && git commit -m "feat: ProficiencyLevel estimate + adaptive quiz level param"
```

---

### Task 4: DrillContent (bundled minimal pairs) + load assertion

**Files:**
- Create: `app/Sources/LocalWhisperFlow/DrillContent.swift`
- Modify: `app/Sources/LocalWhisperFlow/main.swift` (extend `learntest`)

**Interfaces:**
- Produces:
  - `struct DrillItem: Hashable { let target: String; let ipa: String; let tip: String }`
  - `struct DrillCategory: Identifiable, Hashable { let id: String; let name: String; let phoneme: String; let items: [DrillItem] }`
  - `enum DrillContent { static let categories: [DrillCategory] }`

- [ ] **Step 1: Write the failing assertion** — in `main.swift` `learntest`, after `print("proficiency level ✓")`:

```swift
        // 13. B2: drill content loads and is well-formed
        guard DrillContent.categories.count >= 5 else { throw LWFError("need >=5 drill categories") }
        for c in DrillContent.categories {
            guard !c.id.isEmpty, !c.name.isEmpty, !c.items.isEmpty else { throw LWFError("bad drill category \(c.id)") }
            for it in c.items where it.target.isEmpty || it.ipa.isEmpty { throw LWFError("empty drill item in \(c.id)") }
        }
        print("drill content ✓")
```

- [ ] **Step 2: Verify compile failure**

Run: `swift build 2>&1 | grep -c error:` → Expected: non-zero.

- [ ] **Step 3: Create `DrillContent.swift`:**

```swift
import Foundation

struct DrillItem: Hashable {
    let target: String   // word or short phrase to say
    let ipa: String
    let tip: String
}

struct DrillCategory: Identifiable, Hashable {
    let id: String
    let name: String
    let phoneme: String
    let items: [DrillItem]
}

/// Bundled Ukrainian→English minimal-pair drills. Static, deterministic, no LLM.
enum DrillContent {
    static let categories: [DrillCategory] = [
        DrillCategory(id: "th_voiceless", name: "TH (voiceless) — think, not sink", phoneme: "/θ/", items: [
            DrillItem(target: "think", ipa: "θɪŋk", tip: "Tongue tip lightly between your teeth, push air out — no voice."),
            DrillItem(target: "thin", ipa: "θɪn", tip: "Not 'tin' or 'sin' — tongue between teeth."),
            DrillItem(target: "three", ipa: "θriː", tip: "Start with the tongue between the teeth, then glide to 'r'."),
            DrillItem(target: "thing", ipa: "θɪŋ", tip: "'th' then a nasal '-ng'."),
            DrillItem(target: "month", ipa: "mʌnθ", tip: "End with the teeth-tongue 'th'."),
            DrillItem(target: "thank you", ipa: "θæŋk juː", tip: "'th' not 't' at the start."),
        ]),
        DrillCategory(id: "th_voiced", name: "TH (voiced) — this, not dis", phoneme: "/ð/", items: [
            DrillItem(target: "this", ipa: "ðɪs", tip: "Tongue between teeth but with voice — feel the buzz."),
            DrillItem(target: "that", ipa: "ðæt", tip: "Voiced 'th', not 'dat'."),
            DrillItem(target: "they", ipa: "ðeɪ", tip: "Not 'day' — tongue touches the teeth."),
            DrillItem(target: "brother", ipa: "ˈbrʌðər", tip: "The middle 'th' is voiced."),
            DrillItem(target: "weather", ipa: "ˈwɛðər", tip: "Voiced 'th' in the middle."),
            DrillItem(target: "there", ipa: "ðɛər", tip: "Voiced 'th', not 'zere' or 'dere'."),
        ]),
        DrillCategory(id: "w_v", name: "W vs V — west, not vest", phoneme: "/w/ vs /v/", items: [
            DrillItem(target: "west", ipa: "wɛst", tip: "Round your lips, no teeth — 'w' is not 'v'."),
            DrillItem(target: "vest", ipa: "vɛst", tip: "Top teeth on bottom lip for 'v'."),
            DrillItem(target: "wine", ipa: "waɪn", tip: "Lips rounded, no teeth."),
            DrillItem(target: "vine", ipa: "vaɪn", tip: "Teeth on lip — buzzed 'v'."),
            DrillItem(target: "very", ipa: "ˈvɛri", tip: "Start with teeth on lip, not rounded lips."),
            DrillItem(target: "would", ipa: "wʊd", tip: "Rounded lips, no teeth contact."),
        ]),
        DrillCategory(id: "vowel_length", name: "Vowel length — ship vs sheep", phoneme: "/ɪ/ vs /iː/", items: [
            DrillItem(target: "ship", ipa: "ʃɪp", tip: "Short, relaxed 'i'."),
            DrillItem(target: "sheep", ipa: "ʃiːp", tip: "Long, tense 'ee' — smile."),
            DrillItem(target: "live", ipa: "lɪv", tip: "Short 'i' (the verb)."),
            DrillItem(target: "leave", ipa: "liːv", tip: "Long 'ee'."),
            DrillItem(target: "full", ipa: "fʊl", tip: "Short 'u'."),
            DrillItem(target: "fool", ipa: "fuːl", tip: "Long 'oo'."),
        ]),
        DrillCategory(id: "r", name: "R — the English 'r'", phoneme: "/r/", items: [
            DrillItem(target: "red", ipa: "rɛd", tip: "Curl the tongue back; do NOT tap or roll it."),
            DrillItem(target: "right", ipa: "raɪt", tip: "Soft, un-rolled 'r'."),
            DrillItem(target: "car", ipa: "kɑːr", tip: "Light 'r' at the end (or silent in some accents)."),
            DrillItem(target: "world", ipa: "wɜːrld", tip: "'w' then a curled 'r' — hard cluster, go slow."),
            DrillItem(target: "problem", ipa: "ˈprɒbləm", tip: "Un-rolled 'r' after 'p'."),
            DrillItem(target: "sorry", ipa: "ˈsɒri", tip: "Single soft 'r', not rolled."),
        ]),
        DrillCategory(id: "ng", name: "NG ending — thing, not thin", phoneme: "/ŋ/", items: [
            DrillItem(target: "thing", ipa: "θɪŋ", tip: "Back of tongue up; no hard 'g' at the end."),
            DrillItem(target: "working", ipa: "ˈwɜːrkɪŋ", tip: "'-ing' is a soft nasal, not 'workin-g'."),
            DrillItem(target: "meeting", ipa: "ˈmiːtɪŋ", tip: "Soft '-ng' ending."),
            DrillItem(target: "morning", ipa: "ˈmɔːrnɪŋ", tip: "Don't drop the 'g' sound to 'mornin'."),
            DrillItem(target: "long", ipa: "lɒŋ", tip: "Nasal ending, no hard 'g'."),
            DrillItem(target: "planning", ipa: "ˈplænɪŋ", tip: "Soft '-ng'."),
        ]),
        DrillCategory(id: "stress", name: "Word stress — business words", phoneme: "stress", items: [
            DrillItem(target: "develop", ipa: "dɪˈvɛləp", tip: "Stress the SECOND syllable: de-VEL-op."),
            DrillItem(target: "manage", ipa: "ˈmænɪdʒ", tip: "Stress the FIRST: MAN-age."),
            DrillItem(target: "analysis", ipa: "əˈnæləsɪs", tip: "Stress the SECOND: a-NAL-y-sis."),
            DrillItem(target: "colleague", ipa: "ˈkɒliːg", tip: "Stress the FIRST: COL-league."),
            DrillItem(target: "schedule", ipa: "ˈskɛdʒuːl", tip: "Stress the FIRST syllable."),
            DrillItem(target: "prioritize", ipa: "praɪˈɒrɪtaɪz", tip: "Stress the SECOND: pri-OR-i-tize."),
        ]),
    ]
}
```

- [ ] **Step 4: Run the test**

Run: `swift build 2>&1 | tail -1 && .build/debug/LocalWhisperFlow learntest | tail -1`
Expected: `LEARN TEST PASSED` (includes `drill content ✓`).

- [ ] **Step 5: Commit**

```bash
cd "$HOME/local-whisper-flow" && git add -A && git commit -m "feat: bundled Ukrainian→English pronunciation drill content"
```

---

### Task 5: DueReviewSheet (SM-2 review UI)

**Files:**
- Create: `app/Sources/LocalWhisperFlow/Views/DueReviewSheet.swift`

**Interfaces:**
- Consumes: `Flashcard`, `LearnStore.schedule(id:grade:)`, `LearnStore.nextDueDate()`, `SM2`, `SM2State`, `SM2Grade`, `Theme`, `ReminderScheduler.markPracticed()`, `LearnStore.logPractice(kind:)`.
- Produces: `struct DueReviewSheet: View { let cards: [Flashcard]; let store: LearnStore? }`

- [ ] **Step 1: Create `DueReviewSheet.swift`:**

```swift
import SwiftUI

/// Daily spaced-repetition review. Front → reveal → Again/Good/Easy, each
/// showing the next interval it would schedule. Reschedules via SM-2.
struct DueReviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let cards: [Flashcard]
    let store: LearnStore?

    @State private var index = 0
    @State private var revealed = false
    @State private var reviewed = 0

    var body: some View {
        VStack(spacing: 18) {
            if index < cards.count {
                let card = cards[index]
                Text("Review \(index + 1) of \(cards.count)")
                    .font(.caption).foregroundStyle(.secondary)

                VStack(spacing: 12) {
                    Text("You said:").font(.caption).foregroundStyle(.secondary)
                    Text("“\(card.front)”")
                        .font(Theme.scaled(19)).multilineTextAlignment(.center)
                    if revealed {
                        Divider()
                        Text("“\(card.back)”")
                            .font(Theme.scaled(19, weight: .semibold))
                            .foregroundStyle(.green).multilineTextAlignment(.center)
                        Text(card.explanation)
                            .font(.callout).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(24).frame(maxWidth: .infinity)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))

                if !revealed {
                    Button("Show answer  ␣") { revealed = true }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.space, modifiers: [])
                } else {
                    HStack(spacing: 10) {
                        gradeButton(card, .again, "Again", "1")
                        gradeButton(card, .good, "Good", "2")
                        gradeButton(card, .easy, "Easy", "3")
                    }
                }
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 40)).foregroundStyle(.green)
                Text("Reviewed \(reviewed) card\(reviewed == 1 ? "" : "s")")
                    .font(.title3.weight(.medium))
                if let next = store?.nextDueDate() {
                    Text("Come back \(next, format: .relative(presentation: .named)).")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: [])
            }
        }
        .padding(28).frame(width: 500, height: 420)
        .onDisappear { store?.logPractice(kind: "review"); ReminderScheduler.markPracticed() }
    }

    private func hint(_ card: Flashcard, _ grade: SM2Grade) -> String {
        let n = SM2.next(SM2State(intervalDays: card.intervalDays, ease: card.ease,
                                  reps: card.reps, lapses: card.lapses), grade: grade).intervalDays
        return n < 1 ? "<1d" : "\(Int(n))d"
    }

    private func gradeButton(_ card: Flashcard, _ grade: SM2Grade, _ label: String, _ key: String) -> some View {
        Button {
            store?.schedule(id: card.id, grade: grade)
            reviewed += 1
            revealed = false
            index += 1
        } label: {
            VStack(spacing: 2) {
                Text("\(label)  \(key)").fontWeight(.medium)
                Text(hint(card, grade)).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(grade == .again ? .bordered : .borderedProminent)
        .tint(grade == .again ? .secondary : (grade == .easy ? .green : Theme.accent))
        .keyboardShortcut(KeyEquivalent(Character(key)), modifiers: [])
    }
}
```

- [ ] **Step 2: Build (no runtime test — SwiftUI view; verified in Task 8 integration)**

Run: `swift build 2>&1 | tail -1` → Expected: `Build complete!`

- [ ] **Step 3: Commit**

```bash
cd "$HOME/local-whisper-flow" && git add -A && git commit -m "feat: DueReviewSheet — SM-2 daily review UI"
```

---

### Task 6: DrillSheet (record + score pronunciation)

**Files:**
- Create: `app/Sources/LocalWhisperFlow/Views/DrillSheet.swift`

**Interfaces:**
- Consumes: `DrillCategory`, `DrillItem`, `AudioRecorder`, `PronunciationService`, `LearnStore.logDrill(category:target:score:)`, `Settings.shared.ollamaModel`, `Theme`.
- Produces: `struct DrillSheet: View { let category: DrillCategory; let store: LearnStore? }`

- [ ] **Step 1: Create `DrillSheet.swift`:**

```swift
import SwiftUI

/// Pronunciation drill: read each target word, record, score via the sidecar.
struct DrillSheet: View {
    @Environment(\.dismiss) private var dismiss
    let category: DrillCategory
    let store: LearnStore?

    enum Phase { case ready, recording, scoring, result(Int) }
    @State private var index = 0
    @State private var phase: Phase = .ready
    @State private var recorder = AudioRecorder()
    @State private var passed = 0

    var body: some View {
        VStack(spacing: 18) {
            if index < category.items.count {
                let item = category.items[index]
                Text("\(category.name) · \(index + 1)/\(category.items.count)")
                    .font(.caption).foregroundStyle(.secondary)
                VStack(spacing: 8) {
                    Text(item.target).font(Theme.scaled(26, weight: .semibold))
                    Text("/\(item.ipa)/").font(Theme.scaled(15)).foregroundStyle(Theme.accent)
                    Text(item.tip).font(.callout).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(24).frame(maxWidth: .infinity)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))

                switch phase {
                case .ready:
                    Button { try? recorder.start(); phase = .recording } label: {
                        Label("Record  R", systemImage: "mic.fill").frame(width: 170)
                    }
                    .buttonStyle(.borderedProminent).tint(.red).keyboardShortcut("r", modifiers: [])
                case .recording:
                    Button {
                        phase = .scoring
                        guard let (wav, _) = recorder.stop() else { phase = .ready; return }
                        Task {
                            defer { try? FileManager.default.removeItem(at: wav) }
                            do {
                                let (analysis, _) = try await PronunciationService().analyze(
                                    audioPath: wav.path, transcript: item.target,
                                    model: Settings.shared.ollamaModel)
                                store?.logDrill(category: category.id, target: item.target, score: analysis.overall)
                                if analysis.overall >= 70 { passed += 1 }
                                phase = .result(analysis.overall)
                            } catch { phase = .result(-1) }
                        }
                    } label: {
                        Label("Stop — I said it  R", systemImage: "stop.fill").frame(width: 170)
                    }
                    .buttonStyle(.borderedProminent).keyboardShortcut("r", modifiers: [])
                case .scoring:
                    ProgressView(); Text("Scoring…").font(.caption).foregroundStyle(.secondary)
                case .result(let score):
                    if score < 0 {
                        Text("Couldn't score that — try again.").foregroundStyle(.orange)
                    } else {
                        Text(score >= 70 ? "✓ Clear! \(score)/100" : "\(score)/100 — try the tip again")
                            .font(.headline).foregroundStyle(score >= 70 ? .green : .orange)
                    }
                    HStack(spacing: 12) {
                        Button("Try again  A") { phase = .ready }.keyboardShortcut("a", modifiers: [])
                        Button(index + 1 < category.items.count ? "Next  ⏎" : "Finish  ⏎") {
                            index += 1; phase = .ready
                        }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: [])
                    }
                }
            } else {
                Image(systemName: "checkmark.seal.fill").font(.system(size: 40)).foregroundStyle(.green)
                Text("Done — \(passed)/\(category.items.count) clear").font(.title3.weight(.medium))
                Button("Close") { dismiss() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(28).frame(width: 500, height: 440)
        .onDisappear { _ = recorder.stop() }
    }
}
```

- [ ] **Step 2: Build**

Run: `swift build 2>&1 | tail -1` → Expected: `Build complete!`

- [ ] **Step 3: Commit**

```bash
cd "$HOME/local-whisper-flow" && git add -A && git commit -m "feat: DrillSheet — record + score pronunciation drills"
```

---

### Task 7: Reminder popup drives the due queue

**Files:**
- Modify: `app/Sources/LocalWhisperFlow/ReminderScheduler.swift`

**Interfaces:**
- Consumes: `LearnStore.dueCards()`, `DueReviewSheet`.
- Produces: reminder shows/practices **due** cards (no behavior for callers changes).

- [ ] **Step 1: Point the reminder at due cards.** In `ReminderScheduler.swift` `checkDue()`, replace the line that fetches all cards for the reminder with the due set. Find:

```swift
        let cards = learn?.all() ?? []
        guard !cards.isEmpty else { return } // nothing to practice yet
        show(cards: cards)
```

Replace with:

```swift
        let cards = learn?.dueCards() ?? []
        guard !cards.isEmpty else { return } // nothing due right now
        show(cards: cards)
```

- [ ] **Step 2: Swap the embedded practice session to the due-review UI.** In `ReminderPanelView` (same file), find the practicing branch that shows `PracticeSheet(...)`:

```swift
                PracticeSheet(cards: Array(cards.prefix(10)), store: store)
```

Replace with:

```swift
                DueReviewSheet(cards: Array(cards.prefix(20)), store: store)
```

And update the nudge copy — find the panel's body text:

```swift
                    Text("You have \(cards.count) card\(cards.count == 1 ? "" : "s") waiting. Two minutes now beats zero minutes later. 💪")
```

Replace with:

```swift
                    Text("\(cards.count) card\(cards.count == 1 ? "" : "s") due for review. Two minutes now beats zero minutes later. 💪")
```

- [ ] **Step 3: Build + reminder still constructs**

Run: `swift build 2>&1 | tail -1` → Expected: `Build complete!`

- [ ] **Step 4: Commit**

```bash
cd "$HOME/local-whisper-flow" && git add -A && git commit -m "feat: reminder popup drives SM-2 due queue"
```

---

### Task 8: Learn tab — due banner, drills card, adaptive quiz wiring

**Files:**
- Modify: `app/Sources/LocalWhisperFlow/Views/LearnView.swift`

**Interfaces:**
- Consumes: `LearnStore` (dueCards/dueCount/nextDueDate/drillStats), `DueReviewSheet`, `DrillSheet`, `DrillContent`, `ProficiencyLevel`, `ProgressStats`, `Theme`, `PronunciationService.isAvailable`.
- Produces: (UI only).

- [ ] **Step 1: Add state.** In `LearnView`, after `@State private var showHidden = false` add:

```swift
    @State private var dueCards: [Flashcard] = []
    @State private var reviewing = false
    @State private var drillStats: [(category: String, avgScore: Double, attempts: Int)] = []
    @State private var openDrill: DrillCategory?
```

- [ ] **Step 2: Add the due banner** as the first child inside the outer `VStack(alignment: .leading, spacing: 20)` (before `if let s = stats { ProgressStripView(stats: s) }`):

```swift
                // ── Due review banner ──
                if !dueCards.isEmpty {
                    Button { reviewing = true } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "rectangle.stack.badge.play.fill").font(.title3)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Review \(dueCards.count) due card\(dueCards.count == 1 ? "" : "s")")
                                    .font(.system(size: 15, weight: .semibold))
                                Text("Spaced repetition keeps them in memory.").font(.caption).opacity(0.9)
                            }
                            Spacer()
                            Image(systemName: "arrow.right")
                        }
                        .foregroundStyle(.white)
                        .padding(16)
                        .background(
                            LinearGradient(colors: [Theme.accent, Theme.accentDeep], startPoint: .leading, endPoint: .trailing),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .shadow(color: Theme.accent.opacity(0.35), radius: 10, y: 4)
                    }
                    .buttonStyle(.plain)
                } else if let next = store?.nextDueDate() {
                    Text("✓ All caught up — next review \(next, format: .relative(presentation: .named))")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
```

- [ ] **Step 3: Add the Pronunciation drills card** — insert immediately after the Vocabulary GroupBox and before the Quiz GroupBox (find `// ── Quiz ──`):

```swift
                // ── Pronunciation drills ──
                if PronunciationService.isAvailable {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("Pronunciation drills", systemImage: "waveform.badge.mic")
                                .font(Theme.sectionTitle)
                            Text("Say each word aloud; the app scores your pronunciation of sounds Ukrainian speakers find tricky.")
                                .font(.caption).foregroundStyle(.secondary)
                            let recommended = recommendedCategory()
                            Button {
                                openDrill = recommended
                            } label: {
                                Label("Recommended: \(recommended.name)", systemImage: "sparkles")
                            }
                            .buttonStyle(LWFPrimaryButton())
                            // Per-category progress
                            ForEach(DrillContent.categories) { cat in
                                let stat = drillStats.first { $0.category == cat.id }
                                HStack {
                                    Button(cat.name) { openDrill = cat }
                                        .buttonStyle(.plain).foregroundStyle(Theme.accent)
                                    Spacer()
                                    if let stat {
                                        Text("\(Int(stat.avgScore))% · \(stat.attempts)×")
                                            .font(.caption).foregroundStyle(.secondary)
                                    } else {
                                        Text("not tried").font(.caption).foregroundStyle(.tertiary)
                                    }
                                }
                                .padding(.vertical, 1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(6)
                    }
                }
```

- [ ] **Step 4: Wire quiz level + logging.** The quiz is launched via `QuizSheet` (in LearnView). In `QuizSheet`'s `.task` where it calls `QuizService().generate(...)`, add the level argument and log on finish. Find:

```swift
                quiz = try await QuizService().generate(
                    focusTopics: Settings.shared.focusTopics,
                    recentMistakes: mistakes,
                    model: Settings.shared.ollamaModel,
                    fallbackCards: fallbackCards)
```

Replace with:

```swift
                let level = ProficiencyLevel.estimate(
                    quizAccuracy: store?.recentQuizAccuracy(),
                    mistakesPer100w: ProgressStats.compute(
                        entries: orch.entries, practiceDates: store?.practiceDates() ?? [],
                        lessonsCompleted: 0).mistakesPer100w7d)
                quiz = try await QuizService().generate(
                    focusTopics: Settings.shared.focusTopics,
                    recentMistakes: mistakes,
                    model: Settings.shared.ollamaModel,
                    fallbackCards: fallbackCards,
                    level: level)
```

Then in `QuizSheet`'s `.done` case `Button("Close")` (which currently calls `store?.logPractice(kind: "quiz")`), add quiz-result logging right before it:

```swift
                Button("Close") {
                    store?.logQuiz(correct: score, total: quiz?.questions.count ?? 0)
                    store?.logPractice(kind: "quiz")
                    dismiss()
                }
```

(Replace the existing `Button("Close") { store?.logPractice(kind: "quiz"); dismiss() }` in the `.done` case.)

- [ ] **Step 5: Add `recommendedCategory()` + sheets + reload.** Add this helper method to `LearnView` (next to `reload()`):

```swift
    private func recommendedCategory() -> DrillCategory {
        // Weakest drilled category by avg score; else the first category.
        if let worst = drillStats.min(by: { $0.avgScore < $1.avgScore }),
           let cat = DrillContent.categories.first(where: { $0.id == worst.category }) {
            return cat
        }
        return DrillContent.categories[0]
    }
```

Add sheets — after the existing `.sheet(item: $openLesson …)` modifier:

```swift
        .sheet(isPresented: $reviewing, onDismiss: reload) {
            DueReviewSheet(cards: dueCards, store: store)
        }
        .sheet(item: $openDrill, onDismiss: reload) { cat in
            DrillSheet(category: cat, store: store)
        }
```

Extend `reload()` — add at the end of its body:

```swift
        dueCards = store?.dueCards() ?? []
        drillStats = store?.drillStats() ?? []
```

- [ ] **Step 6: Build + full regression**

Run: `swift build 2>&1 | tail -1` → Expected: `Build complete!`
Run: `.build/debug/LocalWhisperFlow learntest | tail -1` → Expected: `LEARN TEST PASSED`
Run: `.build/debug/LocalWhisperFlow sm2test` → Expected: `SM2 TEST PASSED`
Run: `.build/debug/LocalWhisperFlow quiztest | tail -1` → Expected: `QUIZ TEST PASSED (N questions)`

- [ ] **Step 7: Commit**

```bash
cd "$HOME/local-whisper-flow" && git add -A && git commit -m "feat: Learn tab — due-review banner, pronunciation drills card, adaptive quiz"
```

---

### Task 9: Verify, deploy, docs

**Files:**
- Modify: `README.md`
- Deploy: `app/build-app.sh`

- [ ] **Step 1: Full headless suite**

```bash
cd "$HOME/local-whisper-flow/app"
swift build 2>&1 | tail -1
.build/debug/LocalWhisperFlow sm2test
.build/debug/LocalWhisperFlow learntest | tail -1
.build/debug/LocalWhisperFlow quiztest | tail -1
.build/debug/LocalWhisperFlow lessontest ollama | tail -1
.build/debug/LocalWhisperFlow selftest ../spike/testdata/nonnative.wav | python3 -c "import json,sys; print(json.load(sys.stdin).get('result'))"
```

Expected: `SM2 TEST PASSED`, `LEARN TEST PASSED`, `QUIZ TEST PASSED`, `LESSON TEST PASSED (engine ollama)`, `ALL STAGES PASSED`.

- [ ] **Step 2: README.** Under the Learn tab section, add: due-review banner (SM-2 spaced repetition, Again/Good/Easy), pronunciation drills (record + score, recommended category), adaptive quiz level. Add `sm2test` to the Testing list.

- [ ] **Step 3: Release build + deploy** (separate steps — codesign has run long inside a chained `build-app.sh` before; run the release build first, then sign without `--deep`):

```bash
cd "$HOME/local-whisper-flow"
swift build -c release --package-path app 2>&1 | tail -1
cp app/.build/release/LocalWhisperFlow LocalWhisperFlow.app/Contents/MacOS/LocalWhisperFlow
codesign --force -s "LocalWhisperFlow Dev" LocalWhisperFlow.app
pkill -f "LocalWhisperFlow.app" 2>/dev/null; sleep 1
rm -rf /Applications/LocalWhisperFlow.app && cp -R LocalWhisperFlow.app /Applications/
open /Applications/LocalWhisperFlow.app
```

Expected: app process running; whisper-server + ollama up.

- [ ] **Step 4: Manual smoke (user-assisted, report honestly):** Learn tab shows "Review N due cards" (all existing cards are new → due); run a review with 1/2/3 keys; open the recommended pronunciation drill and record one word (needs mic); start a quiz and confirm it still generates. Report results with real output.

- [ ] **Step 5: Commit**

```bash
cd "$HOME/local-whisper-flow" && git add -A && git commit -m "docs: Learning That Sticks — README, deploy"
```
