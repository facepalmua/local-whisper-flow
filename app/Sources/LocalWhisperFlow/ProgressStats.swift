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
