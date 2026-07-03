import SwiftUI

/// Four white stat cards + a 14-day mistakes-per-100-words mini chart.
struct ProgressStripView: View {
    let stats: ProgressStats

    var trend: (symbol: String, color: Color)? {
        guard let cur = stats.mistakesPer100w7d, let prev = stats.mistakesPer100wPrev7d else { return nil }
        if cur < prev { return ("arrow.down.right", .green) }   // fewer mistakes = good
        if cur > prev { return ("arrow.up.right", Theme.recording) }
        return ("arrow.right", .secondary)
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                tile(value: "\(stats.wordsDictated7d)", label: "words · 7 days")
                tile(value: stats.mistakesPer100w7d.map { String(format: "%.1f", $0) } ?? "—",
                     label: "mistakes / 100w", trend: trend)
                tile(value: "\(stats.streakDays)", label: "day streak",
                     emoji: stats.streakDays >= 3 ? "🔥" : nil)
                tile(value: "\(stats.lessonsCompleted)", label: "lessons done")
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("MISTAKES / 100 WORDS · LAST 14 DAYS")
                        .font(.system(size: 10, weight: .semibold)).kerning(0.6)
                        .foregroundStyle(Theme.textMuted)
                    Spacer()
                }
                chart
            }
            .padding(16)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
            .shadow(color: .black.opacity(0.05), radius: 10, y: 3)
        }
    }

    private func tile(value: String, label: String,
                      trend: (symbol: String, color: Color)? = nil,
                      emoji: String? = nil) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                Text(value)
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.accent)
                    .monospacedDigit()
                if let t = trend { Image(systemName: t.symbol).font(.system(size: 13, weight: .bold)).foregroundStyle(t.color) }
                if let e = emoji { Text(e).font(.system(size: 18)) }
            }
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textMuted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
        .shadow(color: .black.opacity(0.05), radius: 10, y: 3)
    }

    private var chart: some View {
        let maxRate = max(stats.dailyRates14d.compactMap { $0 }.max() ?? 1, 1)
        return HStack(alignment: .bottom, spacing: 5) {
            ForEach(Array(stats.dailyRates14d.enumerated()), id: \.offset) { _, rate in
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(rate == nil
                          ? Color.black.opacity(0.06)
                          : Theme.accent.opacity(0.85))
                    .frame(height: rate == nil ? 4 : max(6, CGFloat(rate! / maxRate) * 40))
                    .frame(maxWidth: .infinity, alignment: .bottom)
            }
        }
        .frame(height: 44, alignment: .bottom)
        .accessibilityLabel("Mistakes per 100 words, last 14 days")
    }
}
