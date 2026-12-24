import SwiftUI

/// "Wavy", the app's own character: a sound wave with a face.
struct Mascot: View {
    enum Mood { case calm, listening, cheer, oops }
    var mood: Mood = .calm
    var size: CGFloat = 84
    var level: Float = 0
    var color: Color = Theme.accent

    private var heights: [CGFloat] {
        switch mood {
        case .calm: [0.42, 0.78, 1, 0.78, 0.42]
        case .cheer: [0.86, 0.72, 1, 0.72, 0.86]
        case .oops: [0.3, 0.6, 0.82, 0.6, 0.3]
        case .listening: [0.42, 0.72, 0.9, 0.72, 0.42].map { $0 + CGFloat(level) * 0.3 }
        }
    }

    var body: some View {
        ZStack {
            HStack(spacing: size * 0.035) {
                ForEach(0..<5, id: \.self) { i in
                    Capsule().fill(color).frame(width: size * 0.17, height: size * min(1, heights[i]))
                }
            }
            VStack(spacing: size * 0.05) {
                HStack(spacing: size * 0.13) { eye; eye }
                mouth
            }
            .offset(y: -size * 0.02)
        }
        .frame(width: size, height: size)
        .animation(.spring(duration: 0.3), value: level)
        .accessibilityHidden(true)
    }

    private var eye: some View {
        ZStack {
            Circle().fill(.white).frame(width: size * 0.2)
            Circle().fill(Color(red: 0.1, green: 0.11, blue: 0.18)).frame(width: size * 0.1)
                .offset(y: mood == .oops ? size * 0.03 : mood == .cheer ? -size * 0.03 : 0)
        }
    }

    private var mouth: some View {
        Path { p in
            let w = size * 0.2
            let dip: CGFloat = mood == .oops ? -0.05 : mood == .cheer ? 0.14 : 0.08
            p.move(to: CGPoint(x: 0, y: size * 0.03))
            p.addQuadCurve(to: CGPoint(x: w, y: size * 0.03), control: CGPoint(x: w / 2, y: size * (0.03 + dip)))
        }
        .stroke(.white, style: StrokeStyle(lineWidth: size * 0.035, lineCap: .round))
        .frame(width: size * 0.2, height: size * 0.1)
    }
}

/// Live input meter: bars that follow the voice.
struct LevelBars: View {
    var level: Float
    var color: Color = Theme.recording
    var bars = 5
    var height: CGFloat = 18
    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<bars, id: \.self) { i in
                let shape = 1 - abs(CGFloat(i) - CGFloat(bars - 1) / 2) / CGFloat(bars)
                Capsule().fill(color).frame(width: 3, height: max(4, height * min(1, CGFloat(level) * 1.5) * shape))
            }
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.12), value: level)
        .accessibilityHidden(true)
    }
}

/// Ring with a label inside, used for the daily goal.
struct GoalRing: View {
    let value: Int, goal: Int
    var size: CGFloat = 64
    var body: some View {
        ZStack {
            Circle().stroke(Theme.line, lineWidth: size * 0.12)
            Circle().trim(from: 0, to: min(1, CGFloat(value) / CGFloat(max(goal, 1))))
                .stroke(Theme.sun, style: StrokeStyle(lineWidth: size * 0.12, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: value >= goal ? "checkmark" : "bolt.fill")
                .font(.system(size: size * 0.3, weight: .heavy)).foregroundStyle(Theme.sun)
        }
        .padding(size * 0.06)
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel("Daily goal: \(value) of \(goal) XP")
    }
}

struct Pill: View {
    let icon: String, text: String
    var tint: Color = Theme.sun
    var body: some View {
        Label { Text(text).foregroundStyle(Theme.text) } icon: { Image(systemName: icon).foregroundStyle(tint) }
            .font(Theme.round(14))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Theme.card, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 1.5))
    }
}

/// Plain card used on the new screens.
struct Card<Content: View>: View {
    var padding: CGFloat = 20
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.line, lineWidth: 1.5))
    }
}

/// "What you say → what to say", always labelled so colour isn't the only cue.
struct SaidBetter: View {
    let said: String, better: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label { Text(said).foregroundStyle(Theme.text) } icon: { Image(systemName: "xmark").foregroundStyle(Theme.bad) }
            Label { Text(better).fontWeight(.semibold).foregroundStyle(Theme.text) } icon: { Image(systemName: "checkmark").foregroundStyle(Theme.good) }
        }
        .font(Theme.scaled(14))
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement()
        .accessibilityLabel("Instead of: \(said). Say: \(better)")
    }
}

/// Speech-to-input for the app's own text fields: click, talk, click.
struct MicField: View {
    let title: String
    @Binding var text: String
    var onSubmit: () -> Void = {}
    @StateObject private var voice = VoiceInput()

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                TextField(title, text: $text, axis: .vertical).onSubmit(onSubmit)
                Button {
                    if voice.phase == .recording {
                        Task {
                            if let r = await voice.stop() {
                                let said = QuickPolish.apply(Settings.shared.glossary.correct(r.text), sentence: text.isEmpty)
                                text = DictationSession.join([text, said])
                            }
                        }
                    } else { voice.start() }
                } label: {
                    Group {
                        switch voice.phase {
                        case .idle: Image(systemName: "mic.fill")
                        case .recording: LevelBars(level: max(voice.level, 0.15), height: 14)
                        case .thinking: ProgressView().controlSize(.small)
                        }
                    }
                    .frame(width: 30, height: 30)
                    .background(Theme.inset, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(voice.phase == .thinking)
                .help(voice.phase == .recording ? "Stop and insert" : "Speak into this field")
                .accessibilityLabel(voice.phase == .recording ? "Stop and insert" : "Speak into this field")
            }
            if let p = voice.problem { Text(p).font(.caption).foregroundStyle(Theme.bad) }
        }
        .onDisappear { voice.cancel() }
    }
}

/// Wraps children onto new lines (word bank, chips).
struct Flow: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        place(subviews, width: proposal.width ?? 600).size
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, p) in zip(subviews, place(subviews, width: b.width).points) {
            v.place(at: CGPoint(x: b.minX + p.x, y: b.minY + p.y), proposal: .unspecified)
        }
    }
    private func place(_ views: Subviews, width: CGFloat) -> (points: [CGPoint], size: CGSize) {
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        var points: [CGPoint] = []
        for v in views {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += row + spacing; row = 0 }
            points.append(CGPoint(x: x, y: y))
            x += s.width + spacing; row = max(row, s.height); widest = max(widest, x - spacing)
        }
        return (points, CGSize(width: widest, height: y + row))
    }
}
