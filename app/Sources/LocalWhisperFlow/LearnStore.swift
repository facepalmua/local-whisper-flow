import Foundation
import SQLite3

/// A flashcard generated from the user's own mistakes (or quiz misses).
/// Simple Leitner system: box 1 = practice often, box 3 = almost learned.
struct Flashcard: Identifiable, Hashable {
    let id: Int64
    let created: Date
    let front: String        // what the user said (the mistake, in context)
    let back: String         // the correct version
    let explanation: String
    let topic: String        // "grammar" | "word choice" | quiz topic
    var box: Int             // 1…3
    var lastReview: Date?
    var valueScore: Int?     // 0-100 AI curation score; nil = unscored; <40 = hidden
    var scoreReason: String?
    var topicTag: String?
    var dueAt: Date?
    var intervalDays: Double = 0
    var ease: Double = 2.5
    var reps: Int = 0
    var lapses: Int = 0
}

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

/// A word/phrase the user keeps getting wrong, with how often it happened.
struct VocabEntry: Identifiable, Hashable {
    let id: Int64
    let word: String        // what the user says
    let better: String      // what a native speaker says
    let explanation: String
    let kind: String        // "grammar" | "word choice"
    let occurrences: Int
    let lastSeen: Date
}

/// Cards live in the same SQLite file as history (separate connection is fine).
final class LearnStore {
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "lwf.learn")
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(path: String? = nil) throws {
        let dbPath = path ?? Settings.appSupportDir.appendingPathComponent("history.sqlite").path
        guard sqlite3_open(dbPath, &db) == SQLITE_OK else {
            throw LWFError("Cannot open learn DB at \(dbPath)")
        }
        let create = """
        CREATE TABLE IF NOT EXISTS cards (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            created REAL NOT NULL,
            front TEXT NOT NULL,
            back TEXT NOT NULL,
            explanation TEXT NOT NULL DEFAULT '',
            topic TEXT NOT NULL DEFAULT 'grammar',
            box INTEGER NOT NULL DEFAULT 1,
            last_review REAL,
            UNIQUE(front, back) ON CONFLICT IGNORE
        );
        """
        guard sqlite3_exec(db, create, nil, nil, nil) == SQLITE_OK else {
            throw LWFError("Cannot create cards table: \(String(cString: sqlite3_errmsg(db)))")
        }
        let createVocab = """
        CREATE TABLE IF NOT EXISTS vocab (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            word TEXT NOT NULL,
            better TEXT NOT NULL,
            explanation TEXT NOT NULL DEFAULT '',
            kind TEXT NOT NULL DEFAULT 'word choice',
            occurrences INTEGER NOT NULL DEFAULT 1,
            created REAL NOT NULL,
            last_seen REAL NOT NULL,
            UNIQUE(word, better)
        );
        """
        guard sqlite3_exec(db, createVocab, nil, nil, nil) == SQLITE_OK else {
            throw LWFError("Cannot create vocab table: \(String(cString: sqlite3_errmsg(db)))")
        }
        // v5 migrations — errors mean the column already exists.
        sqlite3_exec(db, "ALTER TABLE cards ADD COLUMN value_score INTEGER;", nil, nil, nil)
        sqlite3_exec(db, "ALTER TABLE cards ADD COLUMN score_reason TEXT;", nil, nil, nil)
        sqlite3_exec(db, "ALTER TABLE cards ADD COLUMN topic_tag TEXT;", nil, nil, nil)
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
    }

    // MARK: vocabulary

    /// Record one misuse: new row, or occurrence bump for a known mistake.
    func recordVocab(word: String, better: String, explanation: String, kind: String) {
        queue.sync {
            var stmt: OpaquePointer?
            let sql = """
            INSERT INTO vocab (word, better, explanation, kind, created, last_seen)
            VALUES (?,?,?,?,?,?)
            ON CONFLICT(word, better) DO UPDATE SET
                occurrences = occurrences + 1, last_seen = excluded.last_seen;
            """
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            let now = Date().timeIntervalSince1970
            sqlite3_bind_text(stmt, 1, word, -1, Self.transient)
            sqlite3_bind_text(stmt, 2, better, -1, Self.transient)
            sqlite3_bind_text(stmt, 3, explanation, -1, Self.transient)
            sqlite3_bind_text(stmt, 4, kind, -1, Self.transient)
            sqlite3_bind_double(stmt, 5, now)
            sqlite3_bind_double(stmt, 6, now)
            sqlite3_step(stmt)
        }
    }

    /// Ingest all findings of one coach pass into the vocabulary.
    func recordVocab(from feedback: CoachService.Feedback) {
        for g in feedback.grammar {
            recordVocab(word: g.quote, better: g.correction, explanation: g.explanation, kind: "grammar")
        }
        for w in feedback.word_choice {
            recordVocab(word: w.quote, better: w.better, explanation: w.explanation, kind: "word choice")
        }
    }

    /// Most-frequent mistakes first — the words worth a lesson.
    func allVocab() -> [VocabEntry] {
        queue.sync {
            var stmt: OpaquePointer?
            let sql = """
            SELECT id, word, better, explanation, kind, occurrences, last_seen
            FROM vocab ORDER BY occurrences DESC, last_seen DESC;
            """
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            var out: [VocabEntry] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(VocabEntry(
                    id: sqlite3_column_int64(stmt, 0),
                    word: String(cString: sqlite3_column_text(stmt, 1)),
                    better: String(cString: sqlite3_column_text(stmt, 2)),
                    explanation: String(cString: sqlite3_column_text(stmt, 3)),
                    kind: String(cString: sqlite3_column_text(stmt, 4)),
                    occurrences: Int(sqlite3_column_int(stmt, 5)),
                    lastSeen: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 6))
                ))
            }
            return out
        }
    }

    func deleteVocab(id: Int64) {
        queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "DELETE FROM vocab WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, id)
            sqlite3_step(stmt)
        }
    }

    /// Turn vocabulary entries into flashcards ("a lesson"). Returns # created.
    func createLesson(from entries: [VocabEntry]) -> Int {
        var added = 0
        for v in entries where add(
            front: v.word, back: v.better, explanation: v.explanation, topic: "vocabulary") {
            added += 1
        }
        return added
    }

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
        // "Again" re-shows the card in the SAME session (Anki relearning): due
        // immediately. Good/Easy schedule the real future interval.
        let dueAt = grade == .again ? now : now.addingTimeInterval(next.intervalDays * 86400)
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
            var out: [(category: String, avgScore: Double, attempts: Int)] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append((category: String(cString: sqlite3_column_text(stmt, 0)),
                            avgScore: sqlite3_column_double(stmt, 1),
                            attempts: Int(sqlite3_column_int(stmt, 2))))
            }
            return out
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

    deinit { sqlite3_close(db) }

    /// Insert a card; duplicates (same front+back) are silently ignored.
    @discardableResult
    func add(front: String, back: String, explanation: String, topic: String) -> Bool {
        queue.sync {
            var stmt: OpaquePointer?
            let sql = "INSERT INTO cards (created, front, back, explanation, topic) VALUES (?,?,?,?,?);"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, Date().timeIntervalSince1970)
            sqlite3_bind_text(stmt, 2, front, -1, Self.transient)
            sqlite3_bind_text(stmt, 3, back, -1, Self.transient)
            sqlite3_bind_text(stmt, 4, explanation, -1, Self.transient)
            sqlite3_bind_text(stmt, 5, topic, -1, Self.transient)
            guard sqlite3_step(stmt) == SQLITE_DONE else { return false }
            return sqlite3_changes(db) > 0
        }
    }

    /// Build cards from every coach finding in history. Returns # of new cards.
    func generateFromHistory(_ entries: [HistoryEntry]) -> Int {
        var added = 0
        for entry in entries {
            guard let fb = CoachService.decode(entry.coachJSON) else { continue }
            for g in fb.grammar where add(
                front: g.quote, back: g.correction, explanation: g.explanation, topic: "grammar") {
                added += 1
            }
            for w in fb.word_choice where add(
                front: w.quote, back: w.better, explanation: w.explanation, topic: "word choice") {
                added += 1
            }
        }
        return added
    }

    /// Practice order: weakest box first, least-recently reviewed first.
    func all() -> [Flashcard] {
        queue.sync {
            var stmt: OpaquePointer?
            let sql = """
            SELECT id, created, front, back, explanation, topic, box, last_review,
                   value_score, score_reason, topic_tag,
                   due_at, interval_days, ease, reps, lapses
            FROM cards ORDER BY box ASC, COALESCE(last_review, 0) ASC;
            """
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            var out: [Flashcard] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(Flashcard(
                    id: sqlite3_column_int64(stmt, 0),
                    created: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                    front: String(cString: sqlite3_column_text(stmt, 2)),
                    back: String(cString: sqlite3_column_text(stmt, 3)),
                    explanation: String(cString: sqlite3_column_text(stmt, 4)),
                    topic: String(cString: sqlite3_column_text(stmt, 5)),
                    box: Int(sqlite3_column_int(stmt, 6)),
                    lastReview: sqlite3_column_type(stmt, 7) == SQLITE_NULL
                        ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7)),
                    valueScore: sqlite3_column_type(stmt, 8) == SQLITE_NULL
                        ? nil : Int(sqlite3_column_int(stmt, 8)),
                    scoreReason: sqlite3_column_text(stmt, 9).map { String(cString: $0) },
                    topicTag: sqlite3_column_text(stmt, 10).map { String(cString: $0) },
                    dueAt: sqlite3_column_type(stmt, 11) == SQLITE_NULL
                        ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 11)),
                    intervalDays: sqlite3_column_double(stmt, 12),
                    ease: sqlite3_column_double(stmt, 13),
                    reps: Int(sqlite3_column_int(stmt, 14)),
                    lapses: Int(sqlite3_column_int(stmt, 15))
                ))
            }
            return out
        }
    }

    /// Self-graded review: got it → box up (max 3), missed → back to box 1.
    func review(id: Int64, gotIt: Bool) {
        queue.sync {
            var stmt: OpaquePointer?
            let sql = gotIt
                ? "UPDATE cards SET box = MIN(box + 1, 3), last_review = ? WHERE id = ?;"
                : "UPDATE cards SET box = 1, last_review = ? WHERE id = ?;"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, Date().timeIntervalSince1970)
            sqlite3_bind_int64(stmt, 2, id)
            sqlite3_step(stmt)
        }
    }

    func delete(id: Int64) {
        queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "DELETE FROM cards WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, id)
            sqlite3_step(stmt)
        }
    }
}
