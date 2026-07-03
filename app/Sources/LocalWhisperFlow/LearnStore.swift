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
            SELECT id, created, front, back, explanation, topic, box, last_review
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
                        ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7))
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
