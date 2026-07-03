# localWhisperFlow v5 Learning Upgrade Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** AI-curated themed lessons (Claude Opus 4.8 via the user's Max subscription, Ollama fallback), bigger type + full keyboard control, and a progress strip — per `docs/superpowers/specs/2026-07-03-learning-upgrade-design.md`.

**Architecture:** A `LearningEngine` protocol with `ClaudeCodeEngine` (spawns the user's `claude` CLI headlessly — subscription auth, never an API key) and `OllamaEngine`. `LessonService` builds curated lessons (one-shot mega-prompt on Claude; two-stage batch pipeline on Ollama) into new SQLite tables. Learn tab gains a progress strip, lesson UI, and hidden-cards section.

**Tech Stack:** Swift 6 (SPM, `swiftLanguageMode(.v5)`), SwiftUI + AppKit, SQLite3 C API, `claude` CLI v2.1.199 at `~/.local/bin/claude`, Ollama at `localhost:11434`.

## Global Constraints

- Build: `cd "$HOME/local-whisper-flow/app" && swift build` — must stay clean.
- Never read or store an API key; ClaudeCodeEngine uses the CLI's own stored subscription login.
- Dictation cleanup path (`Orchestrator.process` → `ollama.cleanup`) must NOT be routed through EngineRouter — local always.
- All new SQLite DDL idempotent (`CREATE TABLE IF NOT EXISTS` / `ALTER TABLE` with errors ignored).
- LLM JSON is always parsed tolerantly (brace extraction + trailing-comma repair); parse failures fall back, never crash.
- Existing CLI tests must stay green: `selftest ../spike/testdata/nonnative.wav`, `quiztest`, `learntest`.
- Cards with `value_score < 40` are hidden, never deleted.
- App deploys via `app/build-app.sh` (signs with "LocalWhisperFlow Dev" cert — do not change signing).
- Working dir for all commands: `$HOME/local-whisper-flow/app` unless stated.

---

### Task 1: Settings additions (engine, UI scale) + shared LLMJSON helper

**Files:**
- Modify: `app/Sources/LocalWhisperFlow/Settings.swift`
- Create: `app/Sources/LocalWhisperFlow/LLMJSON.swift`
- Modify: `app/Sources/LocalWhisperFlow/QuizService.swift` (delegate parseTolerantly)
- Modify: `app/Sources/LocalWhisperFlow/CoachService.swift` (delegate parseTolerantly)

**Interfaces:**
- Produces: `Settings.learningEngine: String` ("ollama"|"claude", default "ollama"), `Settings.uiScale: Double` (1.0|1.15|1.3, default 1.15), `LLMJSON.decode<T: Decodable>(_ raw: String) -> T?`, `LLMJSON.extract(_ raw: String) -> String?`.

- [ ] **Step 1: Add settings fields.** In `Settings.swift`, after the `practiceReminderHours` property block, add:

```swift
    /// Which engine powers learning intelligence (lessons/quiz/coach).
    /// "claude" = user's Claude Code Max subscription via headless CLI. Never an API key.
    @Published var learningEngine: String {
        didSet { UserDefaults.standard.set(learningEngine, forKey: "learningEngine") }
    }
    /// App-wide type scale: 1.0 Comfortable, 1.15 Large (default), 1.3 XL.
    @Published var uiScale: Double {
        didSet { UserDefaults.standard.set(uiScale, forKey: "uiScale") }
    }
```

In `init()`, after the `practiceReminderHours` line, add:

```swift
        learningEngine = d.string(forKey: "learningEngine") ?? "ollama"
        uiScale = d.object(forKey: "uiScale") as? Double ?? 1.15
```

- [ ] **Step 2: Create `LLMJSON.swift`** (single tolerant-JSON home; the third copy would have been a DRY violation):

```swift
import Foundation

/// Tolerant JSON extraction for local/LLM output: cuts to the outermost
/// `{…}` (drops ``` fences, prose, padding) and repairs trailing commas.
enum LLMJSON {
    /// Extract + repair a JSON object string, or nil if no braces found.
    static func extract(_ raw: String) -> String? {
        guard let start = raw.firstIndex(of: "{"), let end = raw.lastIndex(of: "}"),
              start < end else { return nil }
        var json = String(raw[start...end])
        json = json.replacingOccurrences(
            of: #",\s*([\]}])"#, with: "$1", options: .regularExpression)
        return json
    }

    /// Extract, repair, and decode in one step.
    static func decode<T: Decodable>(_ raw: String) -> T? {
        guard let json = extract(raw), let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
```

- [ ] **Step 3: Delegate existing parsers.** In `QuizService.swift`, replace the body of `static func parseTolerantly(_ raw: String) -> Quiz?` with:

```swift
    static func parseTolerantly(_ raw: String) -> Quiz? {
        LLMJSON.decode(raw)
    }
```

In `CoachService.swift`, replace the body of `static func parseTolerantly(_ raw: String) -> (Feedback, String)?` with:

```swift
    static func parseTolerantly(_ raw: String) -> (Feedback, String)? {
        guard let json = LLMJSON.extract(raw), let data = json.data(using: .utf8),
              let feedback = try? JSONDecoder().decode(Feedback.self, from: data) else {
            return nil
        }
        return (feedback, json)
    }
```

- [ ] **Step 4: Build + existing tests still green**

Run: `swift build 2>&1 | tail -1` → Expected: `Build complete!`
Run: `.build/debug/LocalWhisperFlow quiztest | tail -1` → Expected: `QUIZ TEST PASSED (N questions)`
Run: `.build/debug/LocalWhisperFlow learntest | tail -1` → Expected: `LEARN TEST PASSED`

- [ ] **Step 5: Commit**

```bash
cd "$HOME/local-whisper-flow" && git add -A && git commit -m "feat: engine + uiScale settings, shared LLMJSON tolerant parser"
```

---

### Task 2: LearningEngine protocol, ClaudeCodeEngine, EngineRouter, `claudetest`

**Files:**
- Create: `app/Sources/LocalWhisperFlow/LearningEngine.swift`
- Modify: `app/Sources/LocalWhisperFlow/main.swift` (add `claudetest` subcommand)

**Interfaces:**
- Consumes: `OllamaClient.chat(system:user:model:jsonMode:timeout:)`, `Settings.shared.learningEngine`, `LWFError`.
- Produces:
  - `protocol LearningEngine { var name: String { get }; func complete(system: String, user: String) async throws -> String }`
  - `struct OllamaEngine: LearningEngine` (name "ollama")
  - `struct ClaudeCodeEngine: LearningEngine` (name "claude"), `static func findBinary() -> String?`, `static func version() -> String?`
  - `enum EngineRouter { static func current() -> LearningEngine }` (returns ClaudeCodeEngine iff selected AND binary found)

- [ ] **Step 1: Write the failing test** — in `main.swift`, insert before the `if args.count >= 2, args[1] == "learntest" {` block:

```swift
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
```

- [ ] **Step 2: Run to verify it fails to compile** (types don't exist yet)

Run: `swift build 2>&1 | grep -c "error"` → Expected: non-zero (cannot find `ClaudeCodeEngine`).

- [ ] **Step 3: Create `LearningEngine.swift`:**

```swift
import Foundation

/// Engine-agnostic text completion for LEARNING features (lessons, quiz,
/// coach). Dictation cleanup deliberately does NOT use this — it stays on
/// local Ollama for latency and privacy.
protocol LearningEngine {
    var name: String { get }
    func complete(system: String, user: String) async throws -> String
}

/// Local Ollama-backed engine (existing behavior, wrapped).
struct OllamaEngine: LearningEngine {
    let name = "ollama"
    func complete(system: String, user: String) async throws -> String {
        try await OllamaClient().chat(
            system: system, user: user, model: Settings.shared.ollamaModel).text
    }
}

/// Claude Opus 4.8 via the user's Claude Code CLI in headless print mode.
/// Auth = the CLI's stored Max-subscription login. NO API key is ever
/// read, stored, or sent by this app.
struct ClaudeCodeEngine: LearningEngine {
    let name = "claude"
    var timeout: TimeInterval = 180

    static func findBinary() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for p in ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"] {
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        // Login-shell lookup (aliases/PATH), best effort.
        let which = Process()
        which.executableURL = URL(fileURLWithPath: "/bin/zsh")
        which.arguments = ["-lc", "command -v claude"]
        let pipe = Pipe()
        which.standardOutput = pipe
        which.standardError = FileHandle.nullDevice
        try? which.run()
        which.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (out?.isEmpty == false && which.terminationStatus == 0) ? out : nil
    }

    static func version() -> String? {
        guard let bin = findBinary() else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = ["--version"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func complete(system: String, user: String) async throws -> String {
        guard let bin = Self.findBinary() else {
            throw LWFError("Claude Code CLI not found — install Claude Code or switch the lesson engine to Local in Settings")
        }
        let prompt = "<instructions>\n\(system)\n</instructions>\n\n\(user)"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = ["-p", prompt, "--output-format", "json", "--model", "opus"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()

        // Read to EOF off-thread (avoids 64KB pipe deadlock), with watchdog.
        let readTask = Task.detached { out.fileHandleForReading.readDataToEndOfFile() }
        let watchdog = Task {
            try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            if p.isRunning { p.terminate() }
        }
        let data = await readTask.value
        watchdog.cancel()
        p.waitUntilExit()

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LWFError("claude CLI returned non-JSON (\(data.count) bytes) — is it logged in? Run `claude` once in a terminal.")
        }
        if let isError = json["is_error"] as? Bool, isError {
            throw LWFError("claude CLI error: \((json["result"] as? String ?? "unknown").prefix(200))")
        }
        guard let result = json["result"] as? String, !result.isEmpty else {
            throw LWFError("claude CLI returned empty result")
        }
        return result
    }
}

/// Picks the engine for learning features based on Settings + availability.
enum EngineRouter {
    static func current() -> LearningEngine {
        if Settings.shared.learningEngine == "claude", ClaudeCodeEngine.findBinary() != nil {
            return ClaudeCodeEngine()
        }
        return OllamaEngine()
    }
}
```

- [ ] **Step 4: Run the test to verify it passes** (real subscription round-trip)

Run: `swift build 2>&1 | tail -1 && .build/debug/LocalWhisperFlow claudetest`
Expected output ends with: `CLAUDE TEST PASSED` (round-trip typically 2–8s).

- [ ] **Step 5: Commit**

```bash
cd "$HOME/local-whisper-flow" && git add -A && git commit -m "feat: LearningEngine protocol + ClaudeCodeEngine (subscription CLI) + claudetest"
```

---

### Task 3: LearnStore v5 — curation columns, lessons, practice log

**Files:**
- Modify: `app/Sources/LocalWhisperFlow/LearnStore.swift`
- Modify: `app/Sources/LocalWhisperFlow/main.swift` (extend `learntest`)

**Interfaces:**
- Consumes: existing `LearnStore`, `Flashcard`, `QuizService.Question`.
- Produces (exact signatures later tasks rely on):
  - `Flashcard` gains `var valueScore: Int?`, `var scoreReason: String?`, `var topicTag: String?`
  - `struct Lesson: Identifiable, Hashable { let id: Int64; let created: Date; let title: String; let explanation: String; let exercisesJSON: String; let engine: String; var completedAt: Date?; var exercises: [QuizService.Question] }`
  - `LearnStore.setCardScore(id: Int64, score: Int, reason: String, topic: String)`
  - `LearnStore.resetCardScore(id: Int64)`
  - `LearnStore.visibleCards() -> [Flashcard]` (score NULL or ≥ 40)
  - `LearnStore.hiddenCards() -> [Flashcard]` (score < 40)
  - `LearnStore.addLesson(title: String, explanation: String, exercisesJSON: String, engine: String, cardIDs: [Int64]) -> Int64` (`@discardableResult`)
  - `LearnStore.lessons() -> [Lesson]`
  - `LearnStore.lessonCards(lessonID: Int64) -> [Flashcard]`
  - `LearnStore.completeLesson(id: Int64)`
  - `LearnStore.deleteLessons()` (used by rebuild)
  - `LearnStore.logPractice(kind: String)` / `LearnStore.practiceDates() -> [Date]` / `LearnStore.lessonsCompletedCount() -> Int`

- [ ] **Step 1: Write the failing assertions** — in `main.swift` `learntest` block, after `print("speech match scoring ✓")` and before the temp-file cleanup, add:

```swift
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
```

- [ ] **Step 2: Verify compile failure**

Run: `swift build 2>&1 | grep -c error` → Expected: non-zero (`setCardScore` undefined).

- [ ] **Step 3: Implement.** In `LearnStore.swift`:

(a) Extend `Flashcard` — add after `var lastReview: Date?`:

```swift
    var valueScore: Int?
    var scoreReason: String?
    var topicTag: String?
```

(b) Add `Lesson` below `VocabEntry`:

```swift
/// AI-authored themed mini-lesson: rule explanation + linked cards + exercises.
struct Lesson: Identifiable, Hashable {
    let id: Int64
    let created: Date
    let title: String
    let explanation: String
    let exercisesJSON: String
    let engine: String        // "claude" | "ollama" | "test"
    var completedAt: Date?

    var exercises: [QuizService.Question] {
        guard let data = exercisesJSON.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([QuizService.Question].self, from: data)) ?? []
    }
}
```

(c) In `init`, after the vocab `guard sqlite3_exec` block, add migrations + tables:

```swift
        // v5 migrations — errors mean the column already exists.
        sqlite3_exec(db, "ALTER TABLE cards ADD COLUMN value_score INTEGER;", nil, nil, nil)
        sqlite3_exec(db, "ALTER TABLE cards ADD COLUMN score_reason TEXT;", nil, nil, nil)
        sqlite3_exec(db, "ALTER TABLE cards ADD COLUMN topic_tag TEXT;", nil, nil, nil)
        sqlite3_exec(db, """
        CREATE TABLE IF NOT EXISTS lessons (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            created REAL NOT NULL,
            title TEXT NOT NULL,
            explanation TEXT NOT NULL,
            exercises_json TEXT NOT NULL,
            engine TEXT NOT NULL DEFAULT 'ollama',
            completed_at REAL
        );
        """, nil, nil, nil)
        sqlite3_exec(db, """
        CREATE TABLE IF NOT EXISTS lesson_cards (
            lesson_id INTEGER NOT NULL,
            card_id INTEGER NOT NULL,
            position INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (lesson_id, card_id)
        );
        """, nil, nil, nil)
        sqlite3_exec(db, """
        CREATE TABLE IF NOT EXISTS practice_log (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            date REAL NOT NULL,
            kind TEXT NOT NULL
        );
        """, nil, nil, nil)
```

(d) Update `all()`’s SQL and row mapping to include the new columns:

```swift
            let sql = """
            SELECT id, created, front, back, explanation, topic, box, last_review,
                   value_score, score_reason, topic_tag
            FROM cards ORDER BY box ASC, COALESCE(last_review, 0) ASC;
            """
```

and in the row constructor after `lastReview:`:

```swift
                    valueScore: sqlite3_column_type(stmt, 8) == SQLITE_NULL
                        ? nil : Int(sqlite3_column_int(stmt, 8)),
                    scoreReason: sqlite3_column_text(stmt, 9).map { String(cString: $0) },
                    topicTag: sqlite3_column_text(stmt, 10).map { String(cString: $0) }
```

(e) Append the new API block at the end of the class:

```swift
    // MARK: v5 — curation

    func setCardScore(id: Int64, score: Int, reason: String, topic: String) {
        queue.sync {
            var stmt: OpaquePointer?
            let sql = "UPDATE cards SET value_score = ?, score_reason = ?, topic_tag = ? WHERE id = ?;"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Int32(score))
            sqlite3_bind_text(stmt, 2, reason, -1, Self.transient)
            sqlite3_bind_text(stmt, 3, topic, -1, Self.transient)
            sqlite3_bind_int64(stmt, 4, id)
            sqlite3_step(stmt)
        }
    }

    func resetCardScore(id: Int64) {
        queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "UPDATE cards SET value_score = NULL, score_reason = NULL WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, id)
            sqlite3_step(stmt)
        }
    }

    /// Cards the user should see: unscored, or scored ≥ 40.
    func visibleCards() -> [Flashcard] {
        all().filter { ($0.valueScore ?? 100) >= 40 }
    }

    /// AI-hidden cards (score < 40). Hidden, never deleted.
    func hiddenCards() -> [Flashcard] {
        all().filter { ($0.valueScore ?? 100) < 40 }
    }

    // MARK: v5 — lessons

    @discardableResult
    func addLesson(title: String, explanation: String, exercisesJSON: String,
                   engine: String, cardIDs: [Int64]) -> Int64 {
        queue.sync {
            var stmt: OpaquePointer?
            let sql = "INSERT INTO lessons (created, title, explanation, exercises_json, engine) VALUES (?,?,?,?,?);"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return -1 }
            sqlite3_bind_double(stmt, 1, Date().timeIntervalSince1970)
            sqlite3_bind_text(stmt, 2, title, -1, Self.transient)
            sqlite3_bind_text(stmt, 3, explanation, -1, Self.transient)
            sqlite3_bind_text(stmt, 4, exercisesJSON, -1, Self.transient)
            sqlite3_bind_text(stmt, 5, engine, -1, Self.transient)
            guard sqlite3_step(stmt) == SQLITE_DONE else { sqlite3_finalize(stmt); return -1 }
            sqlite3_finalize(stmt)
            let lid = sqlite3_last_insert_rowid(db)
            for (i, cid) in cardIDs.enumerated() {
                var link: OpaquePointer?
                guard sqlite3_prepare_v2(db, "INSERT OR IGNORE INTO lesson_cards (lesson_id, card_id, position) VALUES (?,?,?);", -1, &link, nil) == SQLITE_OK else { continue }
                sqlite3_bind_int64(link, 1, lid)
                sqlite3_bind_int64(link, 2, cid)
                sqlite3_bind_int(link, 3, Int32(i))
                sqlite3_step(link)
                sqlite3_finalize(link)
            }
            return lid
        }
    }

    func lessons() -> [Lesson] {
        queue.sync {
            var stmt: OpaquePointer?
            let sql = "SELECT id, created, title, explanation, exercises_json, engine, completed_at FROM lessons ORDER BY completed_at IS NOT NULL, created DESC;"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            var out: [Lesson] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(Lesson(
                    id: sqlite3_column_int64(stmt, 0),
                    created: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                    title: String(cString: sqlite3_column_text(stmt, 2)),
                    explanation: String(cString: sqlite3_column_text(stmt, 3)),
                    exercisesJSON: String(cString: sqlite3_column_text(stmt, 4)),
                    engine: String(cString: sqlite3_column_text(stmt, 5)),
                    completedAt: sqlite3_column_type(stmt, 6) == SQLITE_NULL
                        ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 6))
                ))
            }
            return out
        }
    }

    func lessonCards(lessonID: Int64) -> [Flashcard] {
        let ids: [Int64] = queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT card_id FROM lesson_cards WHERE lesson_id = ? ORDER BY position;", -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, lessonID)
            var out: [Int64] = []
            while sqlite3_step(stmt) == SQLITE_ROW { out.append(sqlite3_column_int64(stmt, 0)) }
            return out
        }
        let byID = Dictionary(uniqueKeysWithValues: all().map { ($0.id, $0) })
        return ids.compactMap { byID[$0] }
    }

    func completeLesson(id: Int64) {
        queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "UPDATE lessons SET completed_at = ? WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, Date().timeIntervalSince1970)
            sqlite3_bind_int64(stmt, 2, id)
            sqlite3_step(stmt)
        }
    }

    /// Rebuild support: clears lessons + links (cards/scores untouched).
    func deleteLessons() {
        queue.sync {
            sqlite3_exec(db, "DELETE FROM lesson_cards;", nil, nil, nil)
            sqlite3_exec(db, "DELETE FROM lessons;", nil, nil, nil)
        }
    }

    func lessonsCompletedCount() -> Int {
        queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM lessons WHERE completed_at IS NOT NULL;", -1, &stmt, nil) == SQLITE_OK else { return 0 }
            defer { sqlite3_finalize(stmt) }
            return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : 0
        }
    }

    // MARK: v5 — practice log

    func logPractice(kind: String) {
        queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "INSERT INTO practice_log (date, kind) VALUES (?,?);", -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, Date().timeIntervalSince1970)
            sqlite3_bind_text(stmt, 2, kind, -1, Self.transient)
            sqlite3_step(stmt)
        }
    }

    func practiceDates() -> [Date] {
        queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT date FROM practice_log ORDER BY date DESC;", -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            var out: [Date] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0)))
            }
            return out
        }
    }
```

Note: `Flashcard` construction sites in `all()` are the only place the struct is built — the three new optional fields must be added there (step d covers it). `learntest`'s earlier existing steps construct none.

- [ ] **Step 4: Run the test to verify it passes**

Run: `swift build 2>&1 | tail -1 && .build/debug/LocalWhisperFlow learntest`
Expected: previous ✓ lines plus `curation scores ✓`, `lessons CRUD ✓`, `practice log ✓`, ending `LEARN TEST PASSED`.

- [ ] **Step 5: Commit**

```bash
cd "$HOME/local-whisper-flow" && git add -A && git commit -m "feat: LearnStore v5 — curation scores, lessons, practice log"
```

---

### Task 4: LessonService (Claude mega-prompt + Ollama two-stage) + `lessontest`

**Files:**
- Create: `app/Sources/LocalWhisperFlow/LessonService.swift`
- Modify: `app/Sources/LocalWhisperFlow/main.swift` (add `lessontest`)

**Interfaces:**
- Consumes: `LearningEngine`, `EngineRouter`, `LearnStore` v5 API (Task 3), `HistoryEntry`, `QuizService.Question`, `LLMJSON`, `Settings.shared.focusTopics`.
- Produces:
  - `struct CurationResult { let scored: Int; let hidden: Int; let lessonsBuilt: Int; let engineUsed: String; let notes: [String] }`
  - `final class LessonService { func buildLessons(store: LearnStore, history: [HistoryEntry], engine: LearningEngine? = nil) async throws -> CurationResult }` (engine nil → EngineRouter.current(); on Claude failure falls back to Ollama automatically and records a note)

- [ ] **Step 1: Write the failing test** — in `main.swift`, before the `claudetest` block:

```swift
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
```

- [ ] **Step 2: Verify compile failure**

Run: `swift build 2>&1 | grep -c error` → Expected: non-zero (`LessonService` undefined).

- [ ] **Step 3: Create `LessonService.swift`:**

```swift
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
            Self.log("claude mega-payload unparseable:\n\(raw.prefix(2000))")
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
```

Note: `QuizService.Question` needs `Encodable` for re-encoding exercises. It's declared `Codable` already — but with a custom `init(from:)` only, synthesized `encode(to:)` still exists. No change needed.

- [ ] **Step 4: Run tests — BOTH engines**

Run: `swift build 2>&1 | tail -1 && .build/debug/LocalWhisperFlow lessontest ollama`
Expected: `LESSON TEST PASSED (engine ollama)` (gemma2 run, ~30–90s).
Run: `.build/debug/LocalWhisperFlow lessontest claude`
Expected: `LESSON TEST PASSED (engine claude)` (one subscription call, ~15–60s).

- [ ] **Step 5: Commit**

```bash
cd "$HOME/local-whisper-flow" && git add -A && git commit -m "feat: LessonService — Claude mega-prompt + Ollama two-stage curation, lessontest"
```

---

### Task 5: ProgressStats

**Files:**
- Create: `app/Sources/LocalWhisperFlow/ProgressStats.swift`
- Modify: `app/Sources/LocalWhisperFlow/main.swift` (extend `learntest`)

**Interfaces:**
- Consumes: `HistoryEntry`, `CoachService.decode`.
- Produces:

```swift
struct ProgressStats {
    let wordsDictated7d: Int
    let mistakesPer100w7d: Double?      // nil if <50 words in window
    let mistakesPer100wPrev7d: Double?
    let streakDays: Int
    let lessonsCompleted: Int
    let dailyRates14d: [Double?]        // index 0 = 13 days ago … 13 = today
    static func compute(entries: [HistoryEntry], practiceDates: [Date],
                        lessonsCompleted: Int, now: Date = Date()) -> ProgressStats
}
```

- [ ] **Step 1: Write the failing assertions** — in `main.swift` `learntest`, after `print("practice log ✓")`:

```swift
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
```

- [ ] **Step 2: Verify compile failure**

Run: `swift build 2>&1 | grep -c error` → Expected: non-zero.

- [ ] **Step 3: Create `ProgressStats.swift`:**

```swift
import Foundation

/// Motivation stats for the Learn tab's progress strip. Pure function —
/// fully testable with synthetic data.
struct ProgressStats {
    let wordsDictated7d: Int
    let mistakesPer100w7d: Double?
    let mistakesPer100wPrev7d: Double?
    let streakDays: Int
    let lessonsCompleted: Int
    let dailyRates14d: [Double?]   // index 0 = 13 days ago … 13 = today; nil = no dictation

    static func mistakes(in entry: HistoryEntry) -> Int {
        guard let fb = CoachService.decode(entry.coachJSON) else { return 0 }
        return fb.grammar.count + fb.word_choice.count
    }

    static func words(in entry: HistoryEntry) -> Int {
        entry.rawText.split(whereSeparator: \.isWhitespace).count
    }

    static func compute(entries: [HistoryEntry], practiceDates: [Date],
                        lessonsCompleted: Int, now: Date = Date()) -> ProgressStats {
        let cal = Calendar.current
        func rate(_ slice: [HistoryEntry]) -> Double? {
            let w = slice.reduce(0) { $0 + words(in: $1) }
            guard w >= 50 else { return nil }
            let m = slice.reduce(0) { $0 + mistakes(in: $1) }
            return (Double(m) / Double(w) * 100 * 10).rounded() / 10
        }
        let day7 = cal.date(byAdding: .day, value: -7, to: now)!
        let day14 = cal.date(byAdding: .day, value: -14, to: now)!
        let last7 = entries.filter { $0.date > day7 && $0.date <= now }
        let prev7 = entries.filter { $0.date > day14 && $0.date <= day7 }

        // Streak: consecutive days with practice, ending today or yesterday.
        let practiceDays = Set(practiceDates.map { cal.startOfDay(for: $0) })
        var streak = 0
        var cursor = cal.startOfDay(for: now)
        if !practiceDays.contains(cursor) {
            cursor = cal.date(byAdding: .day, value: -1, to: cursor)!
        }
        while practiceDays.contains(cursor) {
            streak += 1
            cursor = cal.date(byAdding: .day, value: -1, to: cursor)!
        }

        // 14-day daily rate series for the mini chart.
        var daily: [Double?] = []
        for i in stride(from: 13, through: 0, by: -1) {
            let dayStart = cal.startOfDay(for: cal.date(byAdding: .day, value: -i, to: now)!)
            let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart)!
            let slice = entries.filter { $0.date >= dayStart && $0.date < dayEnd }
            if slice.isEmpty { daily.append(nil) } else {
                let w = slice.reduce(0) { $0 + words(in: $1) }
                let m = slice.reduce(0) { $0 + mistakes(in: $1) }
                daily.append(w == 0 ? nil : Double(m) / Double(w) * 100)
            }
        }

        return ProgressStats(
            wordsDictated7d: last7.reduce(0) { $0 + words(in: $1) },
            mistakesPer100w7d: rate(last7),
            mistakesPer100wPrev7d: rate(prev7),
            streakDays: streak,
            lessonsCompleted: lessonsCompleted,
            dailyRates14d: daily)
    }
}
```

- [ ] **Step 4: Run the test**

Run: `swift build 2>&1 | tail -1 && .build/debug/LocalWhisperFlow learntest`
Expected: `progress stats ✓` … `LEARN TEST PASSED`.

- [ ] **Step 5: Commit**

```bash
cd "$HOME/local-whisper-flow" && git add -A && git commit -m "feat: ProgressStats pure computation + tests"
```

---

### Task 6: Route coach + quiz through the selected engine

**Files:**
- Modify: `app/Sources/LocalWhisperFlow/CoachService.swift`
- Modify: `app/Sources/LocalWhisperFlow/QuizService.swift`

**Interfaces:**
- Consumes: `EngineRouter.current()`, `ClaudeCodeEngine`, existing tolerant parsing.
- Produces: unchanged public signatures (`CoachService.analyze(transcript:model:)`, `QuizService.generate(focusTopics:recentMistakes:model:fallbackCards:)`) — Claude is attempted first when selected; Ollama path unchanged as fallback.

- [ ] **Step 1: CoachService.** In `analyze(transcript:model:)`, insert at the top of the function body (before `let user = ...`):

```swift
        // Claude engine (subscription) first when selected; local path is fallback.
        if Settings.shared.learningEngine == "claude" {
            if let raw = try? await ClaudeCodeEngine().complete(
                system: Self.systemPrompt,
                user: "<transcript>\n\(transcript)\n</transcript>"),
               let (feedback, json) = Self.parseTolerantly(raw) {
                return (feedback, json, 0)
            }
        }
```

- [ ] **Step 2: QuizService.** In `generate(...)`, insert at the top of the function body (before `var user = ...` — note the user-prompt construction must move above it; build `user` first, then):

Replace the beginning of `generate` so it reads:

```swift
    func generate(focusTopics: String, recentMistakes: [String], model: String,
                  fallbackCards: [Flashcard] = []) async throws -> Quiz {
        var user = "Focus topics: \(focusTopics)\n"
        if recentMistakes.isEmpty {
            user += "Past mistakes: (none recorded yet)"
        } else {
            user += "Past mistakes:\n" + recentMistakes.prefix(12).map { "- \($0)" }.joined(separator: "\n")
        }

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
```

(the existing `for jsonMode in [false, true, true] { ... }` loop and fallback stay below, unchanged).

- [ ] **Step 3: Verify** — build + both engines still function:

Run: `swift build 2>&1 | tail -1` → `Build complete!`
Run: `.build/debug/LocalWhisperFlow quiztest | tail -1` → `QUIZ TEST PASSED (N questions)` (CLI defaults have learningEngine=ollama → exercises the unchanged local path).
Run: `defaults write com.bogdan.localwhisperflow learningEngine claude` then `... (skip — CLI test process uses its own defaults domain; claude path is exercised by lessontest claude and manual app use)`. No further command needed.

- [ ] **Step 4: Commit**

```bash
cd "$HOME/local-whisper-flow" && git add -A && git commit -m "feat: coach + quiz prefer Claude engine when selected"
```

---

### Task 7: Learn tab UI — progress strip, lessons, hidden cards, nudge

**Files:**
- Create: `app/Sources/LocalWhisperFlow/Views/ProgressStripView.swift`
- Create: `app/Sources/LocalWhisperFlow/Views/LessonViews.swift`
- Modify: `app/Sources/LocalWhisperFlow/Views/LearnView.swift`

**Interfaces:**
- Consumes: `ProgressStats`, `LearnStore` v5, `LessonService`, `CurationResult`, `Lesson`, `EngineRouter`, `orch.entries`, `PracticeSheet`, `QuizService.Question`.
- Produces: `ProgressStripView(stats: ProgressStats)`, `LessonChipsSection(lessons:onOpen:)`, `LessonDetailSheet(lesson:store:)`.

- [ ] **Step 1: Create `ProgressStripView.swift`** (read the `dataviz` skill before finalizing chart colors — noted for the implementer):

```swift
import SwiftUI

/// Four stat tiles + 14-day mistakes-per-100-words mini bar chart.
struct ProgressStripView: View {
    let stats: ProgressStats

    var trend: (symbol: String, color: Color)? {
        guard let cur = stats.mistakesPer100w7d, let prev = stats.mistakesPer100wPrev7d else { return nil }
        if cur < prev { return ("arrow.down.right", .green) }   // fewer mistakes = good
        if cur > prev { return ("arrow.up.right", .red) }
        return ("arrow.right", .secondary)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                tile(value: "\(stats.wordsDictated7d)", label: "words · 7d")
                tile(value: stats.mistakesPer100w7d.map { String(format: "%.1f", $0) } ?? "—",
                     label: "mistakes /100w", trend: trend)
                tile(value: "\(stats.streakDays)", label: "day streak",
                     emoji: stats.streakDays >= 3 ? "🔥" : nil)
                tile(value: "\(stats.lessonsCompleted)", label: "lessons done")
            }
            chart
        }
        .padding(12)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    }

    private func tile(value: String, label: String,
                      trend: (symbol: String, color: Color)? = nil,
                      emoji: String? = nil) -> some View {
        VStack(spacing: 2) {
            HStack(spacing: 3) {
                Text(value).font(.title3.weight(.semibold)).monospacedDigit()
                if let t = trend { Image(systemName: t.symbol).font(.caption).foregroundStyle(t.color) }
                if let e = emoji { Text(e).font(.caption) }
            }
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
    }

    private var chart: some View {
        let maxRate = max(stats.dailyRates14d.compactMap { $0 }.max() ?? 1, 1)
        return HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(stats.dailyRates14d.enumerated()), id: \.offset) { _, rate in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(rate == nil ? Color.secondary.opacity(0.15) : Color.teal.opacity(0.75))
                    .frame(height: rate == nil ? 3 : max(3, CGFloat(rate! / maxRate) * 34))
                    .frame(maxWidth: .infinity, alignment: .bottom)
            }
        }
        .frame(height: 36)
        .accessibilityLabel("Mistakes per 100 words, last 14 days")
    }
}
```

- [ ] **Step 2: Create `LessonViews.swift`:**

```swift
import SwiftUI

/// Grid of lesson chips with completion state.
struct LessonChipsSection: View {
    let lessons: [Lesson]
    let cardCount: (Lesson) -> Int
    let onOpen: (Lesson) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 8)], spacing: 8) {
            ForEach(lessons) { lesson in
                Button { onOpen(lesson) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Image(systemName: lesson.completedAt != nil
                                  ? "checkmark.seal.fill" : "book.closed.fill")
                                .foregroundStyle(lesson.completedAt != nil ? .green : .teal)
                            Text(lesson.title).fontWeight(.semibold).lineLimit(1)
                        }
                        Text("\(cardCount(lesson)) cards · \(lesson.exercises.count) exercises · \(lesson.engine == "claude" ? "Opus" : "local")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Lesson flow: explanation → flip through cards → exercises → complete.
struct LessonDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    let lesson: Lesson
    let store: LearnStore?
    var onComplete: () -> Void = {}

    enum Phase { case explain, cards(Int, revealed: Bool), exercise(Int, picked: Int?), done }
    @State private var phase: Phase = .explain
    @State private var score = 0
    private var cards: [Flashcard] { store?.lessonCards(lessonID: lesson.id) ?? [] }

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Label(lesson.title, systemImage: "book.closed.fill")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            switch phase {
            case .explain:
                ScrollView {
                    Text(lesson.explanation)
                        .font(Theme.scaled(15))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .background(.teal.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                }
                Button(cards.isEmpty ? "Start exercises  ⏎" : "Practice the cards  ⏎") {
                    phase = cards.isEmpty
                        ? (lesson.exercises.isEmpty ? .done : .exercise(0, picked: nil))
                        : .cards(0, revealed: false)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: [])

            case .cards(let i, let revealed):
                let card = cards[i]
                VStack(spacing: 10) {
                    Text("Card \(i + 1) of \(cards.count)").font(.caption).foregroundStyle(.secondary)
                    Text("“\(card.front)”").font(Theme.scaled(18)).strikethrough().foregroundStyle(.red)
                    if revealed {
                        Text("“\(card.back)”").font(Theme.scaled(18).weight(.semibold)).foregroundStyle(.green)
                        Text(card.explanation).font(.callout).foregroundStyle(.secondary)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
                if !revealed {
                    Button("Show  ␣") { phase = .cards(i, revealed: true) }
                        .keyboardShortcut(.space, modifiers: [])
                } else {
                    Button(i + 1 < cards.count ? "Next card  ⏎"
                           : (lesson.exercises.isEmpty ? "Finish  ⏎" : "Exercises  ⏎")) {
                        if i + 1 < cards.count { phase = .cards(i + 1, revealed: false) }
                        else if lesson.exercises.isEmpty { phase = .done }
                        else { phase = .exercise(0, picked: nil) }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: [])
                }

            case .exercise(let i, let picked):
                let q = lesson.exercises[i]
                Text("Exercise \(i + 1) of \(lesson.exercises.count)")
                    .font(.caption).foregroundStyle(.secondary)
                Text(q.question).font(Theme.scaled(15).weight(.medium)).multilineTextAlignment(.center)
                VStack(spacing: 6) {
                    ForEach(q.options.indices, id: \.self) { j in
                        Button {
                            guard picked == nil else { return }
                            if j == q.answer_index { score += 1 }
                            phase = .exercise(i, picked: j)
                        } label: {
                            HStack {
                                Text("⟨\(j + 1)⟩").font(.caption).foregroundStyle(.secondary)
                                Text(q.options[j]).frame(maxWidth: .infinity, alignment: .leading)
                                if let p = picked {
                                    if j == q.answer_index {
                                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                    } else if j == p {
                                        Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                                    }
                                }
                            }
                            .padding(9)
                            .background(background(j: j, picked: picked, answer: q.answer_index),
                                        in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(KeyEquivalent(Character("\(j + 1)")), modifiers: [])
                    }
                }
                if picked != nil {
                    Text(q.explanation).font(.callout).foregroundStyle(.secondary)
                    Button(i + 1 < lesson.exercises.count ? "Next  ⏎" : "Finish  ⏎") {
                        if i + 1 < lesson.exercises.count { phase = .exercise(i + 1, picked: nil) }
                        else { phase = .done }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: [])
                }

            case .done:
                Image(systemName: "checkmark.seal.fill").font(.system(size: 40)).foregroundStyle(.green)
                if !lesson.exercises.isEmpty {
                    Text("Exercises: \(score)/\(lesson.exercises.count) correct")
                        .font(.title3.weight(.medium))
                }
                Button("Mark lesson complete  ⏎") {
                    store?.completeLesson(id: lesson.id)
                    store?.logPractice(kind: "lesson")
                    ReminderScheduler.markPracticed()
                    onComplete()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: [])
            }
            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(width: 560, height: 500)
    }

    private func background(j: Int, picked: Int?, answer: Int) -> some ShapeStyle {
        guard let p = picked else { return AnyShapeStyle(.quaternary.opacity(0.5)) }
        if j == answer { return AnyShapeStyle(.green.opacity(0.15)) }
        if j == p { return AnyShapeStyle(.red.opacity(0.15)) }
        return AnyShapeStyle(.quaternary.opacity(0.5))
    }
}
```

- [ ] **Step 3: Rework `LearnView.swift`.** Changes (exact anchors):

(a) Add state at top of `LearnView` (after `@State private var quizzing = false`):

```swift
    @State private var lessons: [Lesson] = []
    @State private var stats: ProgressStats?
    @State private var openLesson: Lesson?
    @State private var building = false
    @State private var buildMessage: String?
    @State private var showHidden = false
```

(b) At the top of the outer `VStack(alignment: .leading, spacing: 20)`, insert before the "My mistake cards" GroupBox:

```swift
                // ── Progress strip ──
                if let s = stats { ProgressStripView(stats: s) }

                // ── Lessons ──
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("My lessons", systemImage: "books.vertical")
                            .font(.headline)
                        Text("AI-curated mini-lessons built from your real mistakes: rule explanation, your cards, exercises.")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button {
                                guard let store else { return }
                                building = true
                                buildMessage = nil
                                Task {
                                    do {
                                        store.deleteLessons()
                                        let r = try await LessonService().buildLessons(
                                            store: store, history: orch.entries)
                                        buildMessage = "Built \(r.lessonsBuilt) lesson\(r.lessonsBuilt == 1 ? "" : "s") with \(r.engineUsed == "claude" ? "Claude Opus 4.8" : "the local model") — \(r.hidden) low-value cards hidden."
                                            + (r.notes.isEmpty ? "" : " (\(r.notes.joined(separator: "; ")))")
                                    } catch {
                                        buildMessage = error.localizedDescription
                                    }
                                    building = false
                                    reload()
                                }
                            } label: {
                                Label(building ? "Building…" : "Build my lessons",
                                      systemImage: "wand.and.stars")
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(building || cards.count < 3)
                            if building { ProgressView().controlSize(.small) }
                            Text("engine: \(Settings.shared.learningEngine == "claude" ? "Claude Opus 4.8 (subscription)" : "Local (Ollama)")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if let msg = buildMessage {
                            Text(msg).font(.caption).foregroundStyle(.teal)
                        }
                        if cards.filter({ $0.valueScore == nil }).count >= 10 && !lessons.isEmpty {
                            Text("💡 You have 10+ new unscored cards — rebuild your lessons to include them.")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        if lessons.isEmpty {
                            Text("No lessons yet — dictate a few sentences, then press Build.")
                                .font(.caption).foregroundStyle(.tertiary)
                        } else {
                            LessonChipsSection(
                                lessons: lessons,
                                cardCount: { store?.lessonCards(lessonID: $0.id).count ?? 0 },
                                onOpen: { openLesson = $0 })
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
```

(c) In the cards GroupBox: change the card list source from `cards.prefix(30)` to visible cards with score badges, and append the hidden section. Replace `ForEach(cards.prefix(30)) { card in` with `ForEach(cards.filter { ($0.valueScore ?? 100) >= 40 }.prefix(30)) { card in` and inside the row's `HStack`, right after `boxBadge(card.box)`, add:

```swift
                                    if let vs = card.valueScore {
                                        Text("\(vs)")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(vs >= 70 ? .green : .orange)
                                            .help(card.scoreReason ?? "")
                                    }
```

After the `ForEach`'s closing brace (still inside the cards GroupBox VStack), add:

```swift
                        let hidden = cards.filter { ($0.valueScore ?? 100) < 40 }
                        if !hidden.isEmpty {
                            DisclosureGroup(isExpanded: $showHidden) {
                                ForEach(hidden) { card in
                                    HStack(spacing: 8) {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text("\(card.front) → \(card.back)")
                                                .font(.caption).foregroundStyle(.secondary)
                                            Text(card.scoreReason ?? "low value")
                                                .font(.caption2).foregroundStyle(.tertiary)
                                        }
                                        Spacer()
                                        Button("Restore") {
                                            store?.resetCardScore(id: card.id)
                                            reload()
                                        }
                                        .controlSize(.small)
                                    }
                                }
                            } label: {
                                Text("Low-value cards hidden by AI (\(hidden.count))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
```

(d) In `reload()`, add:

```swift
        lessons = store?.lessons() ?? []
        stats = ProgressStats.compute(
            entries: orch.entries,
            practiceDates: store?.practiceDates() ?? [],
            lessonsCompleted: store?.lessonsCompletedCount() ?? 0)
```

(e) After the existing `.sheet(isPresented: $quizzing ...)` modifier, add:

```swift
        .sheet(item: $openLesson, onDismiss: reload) { lesson in
            LessonDetailSheet(lesson: lesson, store: store)
        }
```

(f) Practice logging: in `PracticeSheet`, in the done branch's `Button("Close") { dismiss() }`, change to:

```swift
                Button("Close") {
                    store?.logPractice(kind: "cards")
                    dismiss()
                }
```

In `PronounceSheet` `.onDisappear`, after `ReminderScheduler.markPracticed()`, add `store?.logPractice(kind: "speaking")`. In `QuizSheet` `.done` case's `Button("Close")`, add `store?.logPractice(kind: "quiz")` before `dismiss()`.

- [ ] **Step 4: Build**

Run: `swift build 2>&1 | grep -E "error|Build" | head -5` → Expected `Build complete!` (Theme is created in Task 8 — if `Theme` unresolved here, add the one-liner from Task 8 Step 1 first; tasks 7+8 may be executed together).

- [ ] **Step 5: Commit**

```bash
cd "$HOME/local-whisper-flow" && git add -A && git commit -m "feat: Learn tab v5 — progress strip, lessons UI, hidden cards, nudge"
```

---

### Task 8: Type scale + keyboard control + Settings UI (engine connect)

**Files:**
- Create: `app/Sources/LocalWhisperFlow/Theme.swift`
- Modify: `app/Sources/LocalWhisperFlow/Views/DashboardView.swift`
- Modify: `app/Sources/LocalWhisperFlow/Views/LearnView.swift` (quiz/practice keyboard)
- Modify: `app/Sources/LocalWhisperFlow/Views/PronounceView.swift` (R key)
- Modify: `app/Sources/LocalWhisperFlow/main.swift` (⌘1/2/3 commands)
- Modify: `app/Sources/LocalWhisperFlow/Orchestrator.swift` (dashboardTab)

**Interfaces:**
- Produces: `Theme.scaled(_ size: CGFloat) -> Font`, `Orchestrator.dashboardTab: Int` (@Published).

- [ ] **Step 1: Create `Theme.swift`:**

```swift
import SwiftUI

/// Type-scale helper. Reads the live user setting so any view rendered
/// after a change picks up the new scale.
enum Theme {
    static func scaled(_ size: CGFloat) -> Font {
        .system(size: size * Settings.shared.uiScale)
    }
}
```

- [ ] **Step 2: Apply base scale + tab selection.** In `DashboardView.swift`:

(a) `DashboardView` gains `@ObservedObject var settings = Settings.shared` and the `TabView` becomes selection-bound and font-scaled:

```swift
struct DashboardView: View {
    @EnvironmentObject var orch: Orchestrator
    @ObservedObject var settings = Settings.shared

    var body: some View {
        TabView(selection: $orch.dashboardTab) {
            HistoryTab()
                .tabItem { Label("History", systemImage: "clock.arrow.circlepath") }
                .tag(0)
            LearnView()
                .tabItem { Label("Learn", systemImage: "graduationcap") }
                .tag(1)
            SettingsTab()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(2)
        }
        .environment(\.font, .system(size: 14 * settings.uiScale))
        .frame(minWidth: 760, minHeight: 480)
    }
}
```

(b) In `SettingsTab`'s `Form`, add a new first section:

```swift
            Section("Lesson engine (learning intelligence)") {
                Picker("Engine", selection: $settings.learningEngine) {
                    Text("Claude Opus 4.8 — my subscription").tag("claude")
                    Text("Local (Ollama) — fully offline").tag("ollama")
                }
                HStack {
                    Button("Connect & test Claude") {
                        connectMessage = "Testing…"
                        Task.detached {
                            let version = ClaudeCodeEngine.version()
                            do {
                                let out = try await ClaudeCodeEngine().complete(
                                    system: "Reply with exactly what is asked.",
                                    user: "Reply with exactly: OK")
                                let ok = out.contains("OK")
                                await MainActor.run {
                                    if ok {
                                        connectMessage = "✓ Connected — \(version ?? "Claude Code") via your subscription"
                                        settings.learningEngine = "claude"
                                    } else {
                                        connectMessage = "Unexpected reply — try again"
                                    }
                                }
                            } catch {
                                await MainActor.run {
                                    connectMessage = "✗ \(error.localizedDescription) — open Terminal, run `claude`, and log in once."
                                }
                            }
                        }
                    }
                    if let msg = connectMessage {
                        Text(msg).font(.caption)
                            .foregroundStyle(msg.hasPrefix("✓") ? .green : .orange)
                    }
                }
                Text("Claude engine sends your mistakes and transcript snippets to Anthropic for analysis and uses your Claude Max plan (never an API key). Dictation itself always stays on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Appearance") {
                Picker("Text size", selection: $settings.uiScale) {
                    Text("Comfortable").tag(1.0)
                    Text("Large").tag(1.15)
                    Text("Extra large").tag(1.3)
                }
                .pickerStyle(.segmented)
            }
```

and add state to `SettingsTab`: `@State private var connectMessage: String?`

- [ ] **Step 3: Keyboard on existing sheets.**

(a) `LearnView.swift` `QuizSheet` option buttons — add after `.buttonStyle(.plain)`:

```swift
                            .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [])
```

and prefix each option label with the hint: inside the label `HStack`, first element:

```swift
                                    Text("⟨\(i + 1)⟩").font(.caption).foregroundStyle(.secondary)
```

(b) `PracticeSheet` "Again" button: add `.keyboardShortcut("a", modifiers: [])` and change label to `Label("Again  A", systemImage: "arrow.counterclockwise")`. "Got it" already has ⏎ — change label to `Label("Got it  ⏎", systemImage: "checkmark")`. "Show answer" already has Space — change title to `"Show answer  ␣"`.

(c) `PronounceView.swift`: Record button gets `.keyboardShortcut("r", modifiers: [])` and label `Label("Record  R", systemImage: "mic.fill")`; Stop button `.keyboardShortcut("r", modifiers: [])` with label `Label("Stop — I said it  R", systemImage: "stop.fill")`; "Try again" gets `.keyboardShortcut("a", modifiers: [])`.

(d) `Orchestrator.swift`: add below `@Published var serversReady = false`:

```swift
    @Published var dashboardTab: Int = 0
```

(e) `main.swift`: after the `Window(...)` scene's `.defaultSize(...)`, add:

```swift
        .commands {
            CommandMenu("Go") {
                Button("History") { Orchestrator.shared.dashboardTab = 0 }.keyboardShortcut("1")
                Button("Learn") { Orchestrator.shared.dashboardTab = 1 }.keyboardShortcut("2")
                Button("Settings") { Orchestrator.shared.dashboardTab = 2 }.keyboardShortcut("3")
            }
        }
```

- [ ] **Step 4: Build + full regression**

Run: `swift build 2>&1 | tail -1` → `Build complete!`
Run: `.build/debug/LocalWhisperFlow learntest | tail -1` → `LEARN TEST PASSED`
Run: `.build/debug/LocalWhisperFlow selftest ../spike/testdata/nonnative.wav | python3 -c "import json,sys; print(json.load(sys.stdin)['result'])"` → `ALL STAGES PASSED`

- [ ] **Step 5: Commit**

```bash
cd "$HOME/local-whisper-flow" && git add -A && git commit -m "feat: type scale, keyboard control, Claude connect button, tab shortcuts"
```

---

### Task 9: Final verification, deploy, docs

**Files:**
- Modify: `README.md` (Learn tab v5 + engine section)
- Deploy: `app/build-app.sh`

- [ ] **Step 1: Full headless suite**

```bash
cd "$HOME/local-whisper-flow/app"
swift build 2>&1 | tail -1
.build/debug/LocalWhisperFlow claudetest
.build/debug/LocalWhisperFlow learntest | tail -1
.build/debug/LocalWhisperFlow quiztest | tail -1
.build/debug/LocalWhisperFlow lessontest ollama | tail -1
.build/debug/LocalWhisperFlow lessontest claude | tail -1
.build/debug/LocalWhisperFlow selftest ../spike/testdata/nonnative.wav | python3 -c "import json,sys; print(json.load(sys.stdin)['result'])"
```

Expected: every line PASSED / `ALL STAGES PASSED`.

- [ ] **Step 2: README.** Update the Dashboard section: add Learn tab description (progress strip, AI-curated lessons, hidden cards restore, keyboard map table, engine picker with subscription note). Add `claudetest` / `lessontest` to the Testing section.

- [ ] **Step 3: Deploy + launch**

```bash
./build-app.sh && open /Applications/LocalWhisperFlow.app && sleep 6 && pgrep -fl "LocalWhisperFlow.app/Contents"
```

Expected: app process running.

- [ ] **Step 4: Manual smoke list (user-assisted, report honestly):** Settings → Connect & test Claude shows ✓; switch Text size and confirm; Learn → Build my lessons (Claude) → lessons appear; open lesson → run a full keyboard-only pass (⏎/␣/1-4/A); hidden section shows scored-out cards with Restore; ⌘1/2/3 switch tabs.

- [ ] **Step 5: Commit**

```bash
cd "$HOME/local-whisper-flow" && git add -A && git commit -m "docs: v5 learning upgrade — README, deploy"
```
