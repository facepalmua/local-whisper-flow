import SwiftUI

/// Home: one obvious next step, today's goal, and the whole course as a path.
struct TodayView: View {
    @EnvironmentObject var orch: Orchestrator
    @ObservedObject var model = CourseModel.shared
    @ObservedObject var settings = Settings.shared
    @State private var playing: Playing?
    @State private var talking = false
    @State private var guide: CourseUnit?

    struct Playing: Identifiable { var id: String { lesson.id }; let unit: CourseUnit; let lesson: CourseLesson }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                header
                nextStep
                if let c = model.course {
                    let own = model.mistakes?.units.count ?? 0
                    if own > 0 {
                        mistakes(Array(c.units.prefix(own)))
                        Text("The full course").font(Theme.round(20, .heavy)).foregroundStyle(Theme.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(Array(c.units.enumerated().dropFirst(own)), id: \.element.id) { i, unit in unitSection(i, unit, number: i - own + 1) }
                    Text("Finished units stay open. Replay any lesson to keep it fresh.")
                        .font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
                } else {
                    Card { Text("The course file is missing. Reinstall the app to restore it.") }
                }
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, 24).padding(.vertical, 26)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.canvas)
        .onAppear { model.refresh() }
        .sheet(item: $playing, onDismiss: model.refresh) { LessonPlayer(unit: $0.unit, lesson: $0.lesson) }
        .sheet(isPresented: $talking, onDismiss: model.refresh) { TalkCheckView() }
        .sheet(item: $guide) { GuideView(unit: $0) }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Pill(icon: "flame.fill", text: model.streak == 1 ? "1 day" : "\(model.streak) days", tint: Theme.unit("coral").face)
                .help("Days in a row with any practice")
            Pill(icon: "bolt.fill", text: "\(model.totalXP) XP")
            Pill(icon: "star.fill", text: "Level \(model.level)", tint: Theme.accent)
            Spacer()
            if model.dueCards > 0 {
                Button { orch.dashboardTab = Tab.practice } label: {
                    Pill(icon: "rectangle.stack.fill", text: "\(model.dueCards) to review", tint: Theme.accent)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var nextStep: some View {
        Card {
            HStack(spacing: 20) {
                Mascot(mood: model.today >= settings.dailyGoal ? .cheer : .calm, size: 92)
                VStack(alignment: .leading, spacing: 8) {
                    if let p = model.next, let unit = model.course?.units[p.unit] {
                        Text(model.today >= settings.dailyGoal ? "Goal reached. One more?" : unit.title)
                            .font(Theme.round(22, .heavy)).foregroundStyle(Theme.text)
                        Text("Lesson \(p.lesson + 1): \(unit.lessons[p.lesson].title) · about 3 minutes")
                            .font(Theme.scaled(14)).foregroundStyle(Theme.textMuted)
                        HStack(spacing: 12) {
                            Button("Start lesson") { playing = Playing(unit: unit, lesson: unit.lessons[p.lesson]) }
                                .buttonStyle(ChunkyButton()).keyboardShortcut(.defaultAction)
                            Button("1-minute talk") { talking = true }.buttonStyle(TileButton())
                        }
                    } else {
                        Text("You finished the course!").font(Theme.round(22, .heavy))
                        Text("Keep the habit with a one-minute talk each day.").foregroundStyle(Theme.textMuted)
                        Button("1-minute talk") { talking = true }.buttonStyle(ChunkyButton())
                    }
                }
                Spacer(minLength: 0)
                VStack(spacing: 5) {
                    GoalRing(value: model.today, goal: settings.dailyGoal, size: 72)
                    Text("\(model.today)/\(settings.dailyGoal) XP").font(Theme.round(12)).foregroundStyle(Theme.textMuted)
                }
            }
        }
    }

    /// The learner's own mistakes, in the order to fix them; one tap starts the next lesson.
    private func mistakes(_ units: [CourseUnit]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Your top mistakes").font(Theme.round(20, .heavy)).foregroundStyle(Theme.text)
                Text(model.mistakes?.title ?? "").font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
            }
            Card(padding: 6) {
                VStack(spacing: 0) {
                    ForEach(Array(units.enumerated()), id: \.element.id) { i, unit in
                        if i > 0 { Divider().padding(.leading, 58) }
                        MistakeRow(rank: i + 1, unit: unit, finished: unit.lessons.filter { model.done[$0.id] != nil }.count,
                                   guide: { guide = unit }) {
                            if let l = model.nextLesson(in: unit) { playing = Playing(unit: unit, lesson: l) }
                        }
                    }
                }
            }
        }
    }

    private func unitSection(_ i: Int, _ unit: CourseUnit, number: Int) -> some View {
        let c = Theme.unit(unit.color)
        let finished = unit.lessons.filter { model.done[$0.id] != nil }.count
        return VStack(spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: unit.icon).font(.system(size: 22, weight: .bold)).frame(width: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text("UNIT \(number) · \(finished)/\(unit.lessons.count)").font(Theme.round(11)).kerning(0.6)
                    Text(unit.title).font(Theme.round(19, .heavy))
                    if let f = model.plan?.focus[unit.id] { Text(f.count).font(Theme.scaled(13)) }
                    else { Text(unit.goal).font(Theme.scaled(13)) }
                }
                Spacer()
                Button("Guide") { guide = unit }
                    .buttonStyle(.plain).font(Theme.round(14))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(.white.opacity(0.75), lineWidth: 2))
                    .contentShape(Rectangle())
            }
            .foregroundStyle(.white)
            .padding(18)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(c.face))
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(c.edge).offset(y: 5))

            VStack(spacing: 10) {
                ForEach(Array(unit.lessons.enumerated()), id: \.element.id) { l, lesson in
                    let p = Course.Position(unit: i, lesson: l)
                    PathNode(title: lesson.title, icon: Self.icons[l % Self.icons.count], color: c,
                             best: model.done[lesson.id], open: model.isOpen(p), current: p == model.next) {
                        playing = Playing(unit: unit, lesson: lesson)
                    }
                    .offset(x: Self.sway[l % Self.sway.count] * (i % 2 == 0 ? 1 : -1))
                }
            }
            .padding(.bottom, 8)
        }
    }

    private static let icons = ["ear.fill", "pencil", "puzzlepiece.fill", "mic.fill"]
    private static let sway: [CGFloat] = [0, 62, 38, -34]
}

struct MistakeRow: View {
    let rank: Int, unit: CourseUnit, finished: Int
    let guide: () -> Void, start: () -> Void

    var body: some View {
        let c = Theme.unit(unit.color)
        HStack(spacing: 14) {
            Text("\(rank)").font(Theme.round(16, .heavy)).foregroundStyle(.white)
                .frame(width: 32, height: 32).background(Circle().fill(c.face))
            VStack(alignment: .leading, spacing: 3) {
                Text(unit.title).font(Theme.round(16)).foregroundStyle(Theme.text)
                Text([unit.count, unit.goal].compactMap { $0 }.joined(separator: " · "))
                    .font(Theme.scaled(13)).foregroundStyle(Theme.textMuted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                ForEach(unit.lessons.indices, id: \.self) { Capsule().fill($0 < finished ? Theme.good : Theme.line).frame(width: 14, height: 6) }
            }
            .accessibilityElement().accessibilityLabel("\(finished) of \(unit.lessons.count) lessons done")
            Button(action: guide) { Image(systemName: "book.fill").foregroundStyle(Theme.textMuted).padding(6).contentShape(Rectangle()) }
                .buttonStyle(.plain).help("Read the rule").accessibilityLabel("Read the rule for \(unit.title)")
            Button(finished == unit.lessons.count ? "Again" : "Practise", action: start)
                .buttonStyle(ChunkyButton(face: c.face, edge: c.edge)).accessibilityLabel("Practise \(unit.title)")
        }
        .padding(.horizontal, 12).padding(.vertical, 12)
    }
}

struct PathNode: View {
    let title: String, icon: String
    let color: (face: Color, edge: Color)
    let best: Int?
    let open: Bool, current: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                ZStack {
                    if current { Circle().strokeBorder(color.face.opacity(0.35), lineWidth: 5).frame(width: 88, height: 88) }
                    Circle().fill(open ? color.edge : Theme.line).frame(width: 66, height: 66).offset(y: 5)
                    Circle().fill(open ? color.face : Theme.inset).frame(width: 66, height: 66)
                    Image(systemName: best != nil ? "checkmark" : open ? icon : "lock.fill")
                        .font(.system(size: 24, weight: .heavy))
                        .foregroundStyle(open ? .white : Theme.textMuted)
                }
                .frame(height: current ? 90 : 74)
                Text(best.map { "\(title) · \($0)%" } ?? title)
                    .font(Theme.round(13, current ? .heavy : .semibold))
                    .foregroundStyle(open ? Theme.text : Theme.textMuted)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(open)
        .accessibilityLabel("\(title), \(best != nil ? "finished" : open ? "ready" : "locked")")
    }
}

/// The rule in plain words, with the learner's own sentences when a plan exists.
struct GuideView: View {
    @Environment(\.dismiss) private var dismiss
    let unit: CourseUnit
    private var focus: PersonalPlan.Focus? { CourseModel.shared.plan?.focus[unit.id] }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(unit.title).font(Theme.round(25, .heavy)).foregroundStyle(Theme.text)
                    Text(unit.rule).font(Theme.scaled(16)).lineSpacing(4).foregroundStyle(Theme.text)
                    ForEach(unit.examples, id: \.self) { SaidBetter(said: $0.said, better: $0.better) }
                    if let f = focus {
                        Divider()
                        Text("From your own meetings").font(Theme.round(17))
                        Text(f.why).font(Theme.scaled(14)).foregroundStyle(Theme.textMuted)
                        ForEach(f.examples, id: \.self) { SaidBetter(said: $0.said, better: $0.better) }
                    }
                }
                .padding(28).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack { Spacer(); Button("Got it") { dismiss() }.buttonStyle(ChunkyButton()).keyboardShortcut(.defaultAction) }
                .padding(18).background(Theme.card)
        }
        .frame(width: 580, height: 580)
        .background(Theme.canvas)
    }
}
