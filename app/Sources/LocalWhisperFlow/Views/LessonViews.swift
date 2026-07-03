import SwiftUI

/// Grid of lesson chips with completion state.
struct LessonChipsSection: View {
    let lessons: [Lesson]
    let cardCount: (Lesson) -> Int
    let onOpen: (Lesson) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 12)], spacing: 12) {
            ForEach(lessons) { lesson in
                Button { onOpen(lesson) } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill((lesson.completedAt != nil ? Color.green : Theme.accent).opacity(0.14))
                                .frame(width: 40, height: 40)
                            Image(systemName: lesson.completedAt != nil ? "checkmark.seal.fill" : "book.closed.fill")
                                .font(.system(size: 17, weight: .medium))
                                .foregroundStyle(lesson.completedAt != nil ? .green : Theme.accent)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(lesson.title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)
                            Text("\(cardCount(lesson)) cards · \(lesson.exercises.count) exercises")
                                .font(.caption)
                                .foregroundStyle(Theme.textMuted)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.black.opacity(0.05)))
                    .shadow(color: .black.opacity(0.05), radius: 7, y: 2)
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
