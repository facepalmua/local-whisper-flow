import SwiftUI

/// The learner's own numbers, what to work on each week, and whether it's working.
struct PlanView: View {
    @EnvironmentObject var orch: Orchestrator
    @ObservedObject var model = CourseModel.shared
    @State private var talking = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let p = model.plan {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(p.level).font(Theme.round(26, .heavy)).foregroundStyle(Theme.text)
                        Text(p.summary).font(Theme.scaled(16)).lineSpacing(4).foregroundStyle(Theme.text)
                        Text(p.source).font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 14, alignment: .top)], spacing: 14) {
                        ForEach(p.metrics) { m in
                            Card(padding: 16) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(m.label).font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
                                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                                        Text(m.value).font(Theme.round(26, .heavy)).foregroundStyle(Theme.text)
                                        Text("goal \(m.target)").font(Theme.round(13)).foregroundStyle(Theme.good)
                                    }
                                    .lineLimit(1).minimumScaleFactor(0.8)
                                    Text(m.note).font(Theme.scaled(13)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true).frame(minHeight: 54, alignment: .top)
                                }
                            }
                        }
                    }
                } else {
                    Text("Your progress").font(Theme.round(26, .heavy)).foregroundStyle(Theme.text)
                }

                week
                talks

                if let p = model.plan {
                    Text("Week by week").font(Theme.round(20, .heavy)).foregroundStyle(Theme.text)
                    Card {
                        VStack(alignment: .leading, spacing: 16) {
                            ForEach(p.weeks) { w in
                                HStack(alignment: .top, spacing: 12) {
                                    Image(systemName: finished(w) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(finished(w) ? Theme.good : Theme.textMuted)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(w.title).font(Theme.round(16)).foregroundStyle(Theme.text)
                                        Text(w.action).font(Theme.scaled(14)).foregroundStyle(Theme.textMuted).fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                        }
                    }
                    Text("What already works").font(Theme.round(20, .heavy)).foregroundStyle(Theme.text)
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(p.strengths, id: \.self) { Label($0, systemImage: "star.fill").font(Theme.scaled(14)).foregroundStyle(Theme.text) }
                        }
                    }
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(28).frame(maxWidth: .infinity)
        }
        .background(Theme.canvas)
        .onAppear { model.refresh() }
        .sheet(isPresented: $talking, onDismiss: model.refresh) { TalkCheckView() }
    }

    private func finished(_ w: PersonalPlan.Week) -> Bool {
        let lessons = model.course?.units.filter { w.units.contains($0.id) }.flatMap(\.lessons) ?? []
        return !lessons.isEmpty && lessons.allSatisfy { model.done[$0.id] != nil }
    }

    private var week: some View {
        let goal = Settings.shared.dailyGoal, top = max(goal, model.week.max() ?? 0, 1)
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                Text("XP this week").font(Theme.round(16)).foregroundStyle(Theme.text)
                HStack(alignment: .bottom, spacing: 12) {
                    ForEach(model.week.indices, id: \.self) { i in
                        let day = Calendar.current.date(byAdding: .day, value: i - 6, to: Date())!
                        VStack(spacing: 5) {
                            Text(model.week[i] > 0 ? "\(model.week[i])" : " ").font(Theme.round(12)).foregroundStyle(Theme.text)
                            RoundedRectangle(cornerRadius: 6).fill(model.week[i] >= goal ? Theme.sun : model.week[i] > 0 ? Theme.accent : Theme.line)
                                .frame(height: max(6, 80 * CGFloat(model.week[i]) / CGFloat(top)))
                            Text(day.formatted(.dateTime.weekday(.abbreviated))).font(Theme.scaled(12)).foregroundStyle(Theme.textMuted)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 125, alignment: .bottom)
            }
        }
    }

    private var talks: some View {
        Card {
            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("“Like” per 1,000 words, in your talks").font(Theme.round(16)).foregroundStyle(Theme.text)
                    if model.talks.isEmpty {
                        Text("No talks yet. Record one now to set your starting point.").font(Theme.scaled(14)).foregroundStyle(Theme.textMuted)
                    } else {
                        HStack(alignment: .bottom, spacing: 8) {
                            ForEach(model.talks) { t in
                                let v = 1000 * Double(t.like) / Double(max(t.words, 1))
                                VStack(spacing: 3) {
                                    Text("\(Int(v.rounded()))").font(Theme.round(12)).foregroundStyle(Theme.text)
                                    RoundedRectangle(cornerRadius: 4).fill(Theme.accent).frame(width: 22, height: max(4, min(70, v * 1.4)))
                                }
                            }
                        }
                    }
                }
                Spacer()
                Button("1-minute talk") { talking = true }.buttonStyle(ChunkyButton())
            }
        }
    }
}
