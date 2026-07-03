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
