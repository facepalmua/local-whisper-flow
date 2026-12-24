import SwiftUI

/// "Practice" tab: flashcards built from the user's real dictation mistakes,
/// plus a generated practice quiz for their focus topics.
struct LearnView: View {
    @EnvironmentObject var orch: Orchestrator
    @State private var cards: [Flashcard] = []
    @State private var vocab: [VocabEntry] = []
    @State private var store: LearnStore?
    @State private var generateMessage: String?
    @State private var lessonMessage: String?
    @State private var practicing = false
    @State private var speaking = false
    @State private var quizzing = false
    @State private var lessons: [Lesson] = []
    @State private var stats: ProgressStats?
    @State private var openLesson: Lesson?
    @State private var building = false
    @State private var buildMessage: String?
    @State private var showHidden = false
    @State private var dueCards: [Flashcard] = []
    @State private var reviewing = false
    @State private var drillStats: [(category: String, avgScore: Double, attempts: Int)] = []
    @State private var openDrill: DrillCategory?
    @State private var conversing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // ── Due review banner ──
                if !dueCards.isEmpty {
                    Button { reviewing = true } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "rectangle.stack.badge.play.fill").font(.title3)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Review \(dueCards.count) due card\(dueCards.count == 1 ? "" : "s")")
                                    .font(.system(size: 15, weight: .semibold))
                                Text("Spaced repetition keeps them in memory.").font(Theme.scaled(13)).opacity(0.9)
                            }
                            Spacer()
                            Image(systemName: "arrow.right")
                        }
                        .foregroundStyle(.white)
                        .padding(16)
                        .background(
                            Theme.unit("blue").face,
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                } else if let next = store?.nextDueDate() {
                    Text("✓ All caught up — next review \(next, format: .relative(presentation: .named))")
                        .font(.callout).foregroundStyle(Theme.textMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                // ── Progress strip ──
                if let s = stats { ProgressStripView(stats: s) }

                // ── Conversation practice ──
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Conversation practice", systemImage: "bubble.left.and.bubble.right.fill")
                            .font(Theme.sectionTitle)
                        Text("Chat with your coach — it replies and corrects you gently.")
                            .font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
                        Button("Start conversation") { conversing = true }
                            .buttonStyle(ChunkyButton())
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }

                // ── Lessons ──
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("My lessons", systemImage: "books.vertical")
                            .font(Theme.sectionTitle)
                        Text("AI-curated mini-lessons built from your real mistakes: rule explanation, your cards, exercises.")
                            .font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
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
                                        buildMessage = "Built \(r.lessonsBuilt) lesson\(r.lessonsBuilt == 1 ? "" : "s") with \(r.engineUsed == "claude" ? "Claude" : "the local model") — \(r.hidden) low-value cards hidden."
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
                            .buttonStyle(ChunkyButton())
                            .disabled(building || cards.count < 3)
                            if building { ProgressView().controlSize(.small) }
                            Text("engine: \(Settings.shared.learningEngine == "claude" ? "Claude (subscription)" : "Local (Ollama)")")
                                .font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
                        }
                        if let msg = buildMessage {
                            Text(msg).font(Theme.scaled(13)).foregroundStyle(.teal)
                        }
                        if cards.filter({ $0.valueScore == nil }).count >= 10 && !lessons.isEmpty {
                            Text("💡 You have 10+ new unscored cards — rebuild your lessons to include them.")
                                .font(Theme.scaled(13)).foregroundStyle(.orange)
                        }
                        if lessons.isEmpty {
                            Text("No lessons yet — dictate a few sentences, then press Build.")
                                .font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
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

                // ── Flashcards ──
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("My mistake cards", systemImage: "rectangle.on.rectangle.angled")
                            .font(Theme.sectionTitle)
                        Text("Flashcards created from mistakes the coach found in your dictations. Box 3 = almost learned.")
                            .font(Theme.scaled(13))
                            .foregroundStyle(Theme.textMuted)

                        HStack {
                            Button("Practice (\(cards.count))") { practicing = true }
                                .buttonStyle(ChunkyButton())
                                .disabled(cards.isEmpty)
                            Button {
                                speaking = true
                            } label: {
                                Label("Speak the cards", systemImage: "mic.badge.plus")
                            }
                            .buttonStyle(LWFSecondaryButton())
                            .disabled(cards.isEmpty)
                            Button("Create cards from mistakes") {
                                let added = store?.generateFromHistory(orch.entries) ?? 0
                                generateMessage = added > 0
                                    ? "Added \(added) new card\(added == 1 ? "" : "s")."
                                    : "No new mistakes found — dictate more, or you already have cards for everything."
                                reload()
                            }
                            .buttonStyle(LWFSecondaryButton())
                        }
                        if let msg = generateMessage {
                            Text(msg).font(Theme.scaled(13)).foregroundStyle(Theme.accent)
                        }

                        if !cards.isEmpty {
                            ForEach(cards.filter { ($0.valueScore ?? 100) >= 40 }.prefix(30)) { card in
                                HStack(alignment: .firstTextBaseline) {
                                    boxBadge(card.box)
                                    if let vs = card.valueScore {
                                        Text("\(vs)")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(vs >= 70 ? .green : .orange)
                                            .help(card.scoreReason ?? "")
                                    }
                                    VStack(alignment: .leading, spacing: 1) {
                                        HStack(spacing: 6) {
                                            Text(card.front).strikethrough().foregroundStyle(Theme.bad)
                                            Image(systemName: "arrow.right").font(Theme.scaled(12)).foregroundStyle(Theme.textMuted)
                                            Text(card.back).fontWeight(.medium).foregroundStyle(Theme.good)
                                        }
                                        Text(card.explanation).font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
                                    }
                                    Spacer()
                                    Button {
                                        store?.delete(id: card.id)
                                        reload()
                                    } label: { Image(systemName: "trash").font(Theme.scaled(13)) }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(Theme.textMuted)
                                }
                                .padding(.vertical, 2)
                            }
                        }
                        let hidden = cards.filter { ($0.valueScore ?? 100) < 40 }
                        if !hidden.isEmpty {
                            DisclosureGroup(isExpanded: $showHidden) {
                                ForEach(hidden) { card in
                                    HStack(spacing: 8) {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text("\(card.front) → \(card.back)")
                                                .font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
                                            Text(card.scoreReason ?? "low value")
                                                .font(Theme.scaled(12)).foregroundStyle(Theme.textMuted)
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
                                    .font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                // ── Vocabulary ──
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("My vocabulary", systemImage: "text.book.closed")
                            .font(Theme.sectionTitle)
                        Text("Words and phrases you misuse, collected automatically from every dictation. ×N = how often it happened.")
                            .font(Theme.scaled(13))
                            .foregroundStyle(Theme.textMuted)

                        Button("Create a lesson from my vocabulary") {
                            let added = store?.createLesson(from: vocab) ?? 0
                            lessonMessage = added > 0
                                ? "Lesson created — \(added) new card\(added == 1 ? "" : "s") added. Practice or speak them above!"
                                : "All vocabulary words already have cards."
                            reload()
                        }
                        .buttonStyle(LWFSecondaryButton())
                        .disabled(vocab.isEmpty)
                        if let msg = lessonMessage {
                            Text(msg).font(Theme.scaled(13)).foregroundStyle(Theme.accent)
                        }

                        if vocab.isEmpty {
                            Text("Nothing yet — dictate a few sentences and the coach will start collecting.")
                                .font(Theme.scaled(13))
                                .foregroundStyle(Theme.textMuted)
                        }
                        ForEach(vocab.prefix(25)) { v in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("×\(v.occurrences)")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(v.occurrences > 2 ? .red : .orange)
                                    .frame(width: 30, alignment: .leading)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 6) {
                                        Text(v.word).strikethrough().foregroundStyle(Theme.bad)
                                        Image(systemName: "arrow.right").font(Theme.scaled(12)).foregroundStyle(Theme.textMuted)
                                        Text(v.better).fontWeight(.medium).foregroundStyle(Theme.good)
                                        Text(v.kind).font(Theme.scaled(12)).foregroundStyle(Theme.textMuted)
                                    }
                                    Text(v.explanation).font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
                                }
                                Spacer()
                                Button {
                                    store?.deleteVocab(id: v.id)
                                    reload()
                                } label: { Image(systemName: "trash").font(Theme.scaled(13)) }
                                .buttonStyle(.plain)
                                .foregroundStyle(Theme.textMuted)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                // ── Pronunciation drills ──
                if PronunciationService.isAvailable {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("Pronunciation drills", systemImage: "waveform.badge.mic")
                                .font(Theme.sectionTitle)
                            Text("Say each word aloud; the app scores your pronunciation of sounds Ukrainian speakers find tricky.")
                                .font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
                            let recommended = recommendedCategory()
                            Button {
                                openDrill = recommended
                            } label: {
                                Label("Recommended: \(recommended.name)", systemImage: "sparkles")
                            }
                            .buttonStyle(ChunkyButton())
                            ForEach(DrillContent.categories) { cat in
                                let stat = drillStats.first { $0.category == cat.id }
                                HStack {
                                    Button(cat.name) { openDrill = cat }
                                        .buttonStyle(.plain).foregroundStyle(Theme.accent)
                                    Spacer()
                                    if let stat {
                                        Text("\(Int(stat.avgScore))% · \(stat.attempts)×")
                                            .font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
                                    } else {
                                        Text("not tried").font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
                                    }
                                }
                                .padding(.vertical, 1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(6)
                    }
                }

                // ── Quiz ──
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Practice quiz", systemImage: "checklist")
                            .font(Theme.sectionTitle)
                        Text("5 questions built from your focus topics (set in Settings: \"\(Settings.shared.focusTopics)\") and your real past mistakes.")
                            .font(Theme.scaled(13))
                            .foregroundStyle(Theme.textMuted)
                        Button("Start a quiz") { quizzing = true }
                            .buttonStyle(ChunkyButton())
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
            }
            .padding(24)
        }
        .background(Theme.canvas)
        .onAppear {
            if store == nil { store = try? LearnStore() }
            reload()
        }
        .sheet(isPresented: $practicing, onDismiss: reload) {
            PracticeSheet(cards: cards, store: store)
        }
        .sheet(isPresented: $speaking, onDismiss: reload) {
            PronounceSheet(cards: cards, store: store)
        }
        .sheet(isPresented: $quizzing, onDismiss: reload) {
            QuizSheet(store: store, fallbackCards: cards)
                .environmentObject(orch)
        }
        .sheet(item: $openLesson, onDismiss: reload) { lesson in
            LessonDetailSheet(lesson: lesson, store: store)
        }
        .sheet(isPresented: $reviewing, onDismiss: reload) {
            DueReviewSheet(cards: dueCards, store: store)
        }
        .sheet(item: $openDrill, onDismiss: reload) { cat in
            DrillSheet(category: cat, store: store)
        }
        .sheet(isPresented: $conversing, onDismiss: reload) {
            ConversationView().environmentObject(orch)
        }
    }

    private func recommendedCategory() -> DrillCategory {
        // Weakest drilled category by avg score; else the first category.
        if let worst = drillStats.min(by: { $0.avgScore < $1.avgScore }),
           let cat = DrillContent.categories.first(where: { $0.id == worst.category }) {
            return cat
        }
        return DrillContent.categories[0]
    }

    private func reload() {
        cards = store?.all() ?? []
        vocab = store?.allVocab() ?? []
        lessons = store?.lessons() ?? []
        stats = ProgressStats.compute(
            entries: orch.entries,
            practiceDates: store?.practiceDates() ?? [],
            lessonsCompleted: store?.lessonsCompletedCount() ?? 0)
        dueCards = store?.dueCards() ?? []
        drillStats = store?.drillStats() ?? []
    }

    private func boxBadge(_ box: Int) -> some View {
        Text("Box \(box)")
            .font(Theme.scaled(12))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background((box == 3 ? Color.green : box == 2 ? .orange : .red).opacity(0.18), in: Capsule())
    }
}

// MARK: - Flashcard practice

struct PracticeSheet: View {
    @Environment(\.dismiss) private var dismiss
    let cards: [Flashcard]
    let store: LearnStore?

    @State private var index = 0
    @State private var revealed = false
    @State private var gotItCount = 0

    var body: some View {
        VStack(spacing: 18) {
            if index < cards.count {
                let card = cards[index]
                Text("Card \(index + 1) of \(cards.count)")
                    .font(Theme.scaled(13))
                    .foregroundStyle(Theme.textMuted)

                VStack(spacing: 12) {
                    Text("You said:").font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
                    Text("“\(card.front)”")
                        .font(.title3)
                        .multilineTextAlignment(.center)

                    if revealed {
                        Divider()
                        Text("Better:").font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
                        Text("“\(card.back)”")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Theme.good)
                            .multilineTextAlignment(.center)
                        Text(card.explanation)
                            .font(.callout)
                            .foregroundStyle(Theme.textMuted)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))

                if !revealed {
                    Button("Show answer  ␣") { revealed = true }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.space, modifiers: [])
                } else {
                    HStack(spacing: 14) {
                        Button {
                            store?.review(id: card.id, gotIt: false)
                            advance()
                        } label: { Label("Again  A", systemImage: "arrow.counterclockwise") }
                        .keyboardShortcut("a", modifiers: [])
                        Button {
                            store?.review(id: card.id, gotIt: true)
                            gotItCount += 1
                            advance()
                        } label: { Label("Got it  ⏎", systemImage: "checkmark") }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return, modifiers: [])
                    }
                }
            } else {
                Image(systemName: "party.popper")
                    .font(.system(size: 40))
                    .foregroundStyle(.teal)
                Text("Session done — \(gotItCount)/\(cards.count) correct")
                    .font(.title3.weight(.medium))
                Button("Close") {
                    store?.logPractice(kind: "cards")
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(28)
        .frame(width: 480, height: 400)
    }

    private func advance() {
        revealed = false
        index += 1
    }
}

// MARK: - Quiz

struct QuizSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var orch: Orchestrator
    let store: LearnStore?
    var fallbackCards: [Flashcard] = []

    enum Phase { case generating, question, feedback, done, failed(String) }
    @State private var phase: Phase = .generating
    @State private var quiz: QuizService.Quiz?
    @State private var index = 0
    @State private var picked: Int?
    @State private var score = 0

    var body: some View {
        VStack(spacing: 16) {
            switch phase {
            case .generating:
                ProgressView()
                Text("Building your quiz from “\(Settings.shared.focusTopics)” and your past mistakes…")
                    .font(.callout)
                    .foregroundStyle(Theme.textMuted)
                    .multilineTextAlignment(.center)

            case .question, .feedback:
                if let q = quiz?.questions[index] {
                    Text("Question \(index + 1) of \(quiz!.questions.count) · Score \(score)")
                        .font(Theme.scaled(13))
                        .foregroundStyle(Theme.textMuted)
                    Text(q.question)
                        .font(.title3.weight(.medium))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)

                    VStack(spacing: 8) {
                        ForEach(q.options.indices, id: \.self) { i in
                            Button {
                                guard case .question = phase else { return }
                                picked = i
                                if i == q.answer_index { score += 1 }
                                phase = .feedback
                            } label: {
                                HStack {
                                    Text("⟨\(i + 1)⟩").font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
                                    Text(q.options[i]).frame(maxWidth: .infinity, alignment: .leading)
                                    if case .feedback = phase {
                                        if i == q.answer_index {
                                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.good)
                                        } else if i == picked {
                                            Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.bad)
                                        }
                                    }
                                }
                                .padding(10)
                                .background(optionBackground(i, q: q), in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                            .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [])
                        }
                    }
                    .padding(.horizontal)

                    if case .feedback = phase {
                        Text(q.explanation)
                            .font(.callout)
                            .foregroundStyle(Theme.textMuted)
                            .multilineTextAlignment(.center)
                        Button(index + 1 < quiz!.questions.count ? "Next question" : "See results") {
                            // A missed question becomes a flashcard automatically.
                            if picked != q.answer_index {
                                store?.add(front: q.options[picked ?? 0],
                                           back: q.options[q.answer_index],
                                           explanation: q.explanation,
                                           topic: "quiz")
                            }
                            picked = nil
                            if index + 1 < quiz!.questions.count {
                                index += 1
                                phase = .question
                            } else {
                                phase = .done
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return, modifiers: [])
                    }
                }

            case .done:
                Image(systemName: score >= 4 ? "trophy.fill" : "book.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.teal)
                Text("Score: \(score) / \(quiz?.questions.count ?? 5)")
                    .font(.title2.weight(.semibold))
                Text(score >= 4 ? "Excellent!" : "Missed questions were added to your flashcards — practice them and try again.")
                    .font(.callout)
                    .foregroundStyle(Theme.textMuted)
                    .multilineTextAlignment(.center)
                Button("Close") {
                    store?.logQuiz(correct: score, total: quiz?.questions.count ?? 0)
                    store?.logPractice(kind: "quiz")
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.cancelAction)

            case .failed(let message):
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 32))
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                Button("Close") { dismiss() }
            }
        }
        .padding(28)
        .frame(width: 520, height: 460)
        .task {
            do {
                let mistakes = QuizService.mistakesFromHistory(orch.entries)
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
                phase = .question
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private func optionBackground(_ i: Int, q: QuizService.Question) -> some ShapeStyle {
        if case .feedback = phase {
            if i == q.answer_index { return AnyShapeStyle(.green.opacity(0.15)) }
            if i == picked { return AnyShapeStyle(.red.opacity(0.15)) }
        }
        return AnyShapeStyle(.quaternary.opacity(0.5))
    }
}
