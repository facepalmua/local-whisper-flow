import Foundation
import SQLite3

/// XP, finished lessons and speaking checks. Same SQLite file as the rest.
final class CourseStore {
    struct Talk: Identifiable, Hashable { let id: Int64; let date: Date; let words: Int; let seconds: Double; let like: Int; let youKnow: Int }

    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "lwf.course")
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(path: String? = nil) throws {
        let p = path ?? Settings.appSupportDir.appendingPathComponent("history.sqlite").path
        guard sqlite3_open(p, &db) == SQLITE_OK else { throw LWFError("Cannot open course DB at \(p)") }
        sqlite3_busy_timeout(db, 3000)
        let sql = """
        CREATE TABLE IF NOT EXISTS course_progress (
            lesson_id TEXT PRIMARY KEY, completed_at REAL NOT NULL, best INTEGER NOT NULL, times INTEGER NOT NULL DEFAULT 1);
        CREATE TABLE IF NOT EXISTS xp_log (id INTEGER PRIMARY KEY AUTOINCREMENT, date REAL NOT NULL, xp INTEGER NOT NULL, source TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS talk_log (
            id INTEGER PRIMARY KEY AUTOINCREMENT, date REAL NOT NULL, words INTEGER NOT NULL, seconds REAL NOT NULL,
            likes INTEGER NOT NULL, you_know INTEGER NOT NULL);
        """
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw LWFError("Cannot create course tables: \(String(cString: sqlite3_errmsg(db)))")
        }
    }
    deinit { sqlite3_close(db) }

    private func run(_ sql: String, _ bind: [Any], row: ((OpaquePointer) -> Void)? = nil) {
        queue.sync {
            var st: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return }
            defer { sqlite3_finalize(st) }
            for (i, v) in bind.enumerated() {
                let n = Int32(i + 1)
                switch v {
                case let s as String: sqlite3_bind_text(st, n, s, -1, Self.transient)
                case let d as Double: sqlite3_bind_double(st, n, d)
                case let k as Int: sqlite3_bind_int64(st, n, Int64(k))
                default: sqlite3_bind_null(st, n)
                }
            }
            while sqlite3_step(st) == SQLITE_ROW { row?(st) }
        }
    }

    func addXP(_ xp: Int, source: String, date: Date = Date()) {
        run("INSERT INTO xp_log (date, xp, source) VALUES (?,?,?);", [date.timeIntervalSince1970, xp, source])
    }

    func complete(lesson: String, score: Int, xp: Int, date: Date = Date()) {
        run("""
        INSERT INTO course_progress (lesson_id, completed_at, best) VALUES (?,?,?)
        ON CONFLICT(lesson_id) DO UPDATE SET best = max(best, excluded.best), times = times + 1;
        """, [lesson, date.timeIntervalSince1970, score])
        addXP(xp, source: "lesson", date: date)
    }

    func done() -> [String: Int] {
        var out: [String: Int] = [:]
        run("SELECT lesson_id, best FROM course_progress;", []) {
            out[String(cString: sqlite3_column_text($0, 0))] = Int(sqlite3_column_int($0, 1))
        }
        return out
    }

    /// XP per calendar day, oldest first, last element = today.
    func dailyXP(days: Int = 7, now: Date = Date()) -> [Int] {
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: 1 - days, to: cal.startOfDay(for: now))!
        var out = [Int](repeating: 0, count: days)
        run("SELECT date, xp FROM xp_log WHERE date >= ?;", [start.timeIntervalSince1970]) {
            let day = cal.startOfDay(for: Date(timeIntervalSince1970: sqlite3_column_double($0, 0)))
            let i = cal.dateComponents([.day], from: start, to: day).day ?? -1
            if out.indices.contains(i) { out[i] += Int(sqlite3_column_int($0, 1)) }
        }
        return out
    }

    func totalXP() -> Int {
        var n = 0
        run("SELECT coalesce(sum(xp),0) FROM xp_log;", []) { n = Int(sqlite3_column_int64($0, 0)) }
        return n
    }

    func xpDates() -> [Date] {
        var out: [Date] = []
        run("SELECT date FROM xp_log;", []) { out.append(Date(timeIntervalSince1970: sqlite3_column_double($0, 0))) }
        return out
    }

    func logTalk(_ m: SpeechMetrics, date: Date = Date()) {
        run("INSERT INTO talk_log (date, words, seconds, likes, you_know) VALUES (?,?,?,?,?);",
            [date.timeIntervalSince1970, m.words, m.seconds, m.like, m.youKnow])
    }

    func talks(limit: Int = 12) -> [Talk] {
        var out: [Talk] = []
        run("SELECT id, date, words, seconds, likes, you_know FROM talk_log ORDER BY id DESC LIMIT ?;", [limit]) {
            out.append(Talk(id: sqlite3_column_int64($0, 0), date: Date(timeIntervalSince1970: sqlite3_column_double($0, 1)),
                            words: Int(sqlite3_column_int($0, 2)), seconds: sqlite3_column_double($0, 3),
                            like: Int(sqlite3_column_int($0, 4)), youKnow: Int(sqlite3_column_int($0, 5))))
        }
        return out.reversed()
    }

    /// Days in a row with any practice, ending today or yesterday.
    static func streak(_ dates: [Date], now: Date = Date()) -> Int {
        let cal = Calendar.current
        let days = Set(dates.map { cal.startOfDay(for: $0) })
        var day = cal.startOfDay(for: now)
        if !days.contains(day) { day = cal.date(byAdding: .day, value: -1, to: day)! }
        var n = 0
        while days.contains(day) { n += 1; day = cal.date(byAdding: .day, value: -1, to: day)! }
        return n
    }
}
