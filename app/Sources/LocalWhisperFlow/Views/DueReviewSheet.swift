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
                Text(grade == .again ? "soon" : hint(card, grade))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(grade == .again ? .secondary : (grade == .easy ? .green : Theme.accent))
        .keyboardShortcut(KeyEquivalent(Character(key)), modifiers: [])
    }
}
