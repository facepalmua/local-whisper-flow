import SwiftUI

/// Talk for a minute, then see your habits counted: the number to push down is
/// "like" per 1,000 words. Counting is exact and offline.
struct TalkCheckView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model = CourseModel.shared
    @StateObject private var voice = VoiceInput()
    @State private var promptIndex: Int
    @State private var started: Date?
    @State private var outcome: (text: String, metrics: SpeechMetrics)?

    init(preview: (String, SpeechMetrics)? = nil) {
        _promptIndex = State(initialValue: Calendar.current.ordinality(of: .day, in: .year, for: Date()) ?? 0)
        _outcome = State(initialValue: preview.map { ($0.0, $0.1) })
    }

    static let generic = [
        "Explain what you worked on this week and why it matters.",
        "Describe a problem you solved. What was the result?",
        "Persuade a colleague to try a tool you like. End with a clear ask.",
        "Explain something technical to a client in plain words.",
        "Give an update: what is done, what is blocked, what you need.",
    ]
    private var prompts: [String] { model.plan?.talkPrompts ?? Self.generic }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("1-minute talk").font(Theme.round(22, .heavy)).foregroundStyle(Theme.text)
                Spacer()
                Button("Close") { dismiss() }.buttonStyle(.plain).foregroundStyle(Theme.textMuted).keyboardShortcut(.cancelAction)
            }
            .padding(24)
            if let o = outcome { results(o.text, o.metrics) } else { talk }
        }
        .frame(width: 640, height: 580)
        .background(Theme.canvas)
        .onDisappear { voice.cancel() }
    }

    private var talk: some View {
        VStack(spacing: 22) {
            Mascot(mood: voice.phase == .recording ? .listening : .calm, size: 120, level: voice.level)
            Text(prompts[promptIndex % prompts.count])
                .font(Theme.round(21)).foregroundStyle(Theme.text).multilineTextAlignment(.center).padding(.horizontal, 50)
            Text("When you feel “like” or “you know” coming, stay silent for a second instead.")
                .font(Theme.scaled(14)).foregroundStyle(Theme.textMuted).multilineTextAlignment(.center).padding(.horizontal, 60)
            Spacer()
            if voice.phase == .recording, let s = started {
                TimelineView(.periodic(from: s, by: 1)) { t in
                    let n = Int(t.date.timeIntervalSince(s))
                    Text(String(format: "%d:%02d", n / 60, n % 60)).font(Theme.round(28, .heavy)).monospacedDigit().foregroundStyle(Theme.text)
                }
            }
            if let p = voice.problem { Text(p).foregroundStyle(Theme.bad) }
            HStack(spacing: 14) {
                if voice.phase == .idle { Button("Other topic") { promptIndex += 1 }.buttonStyle(TileButton()) }
                Button(voice.phase == .recording ? "Finish" : voice.phase == .thinking ? "Counting…" : "Start talking") {
                    if voice.phase == .recording { Task { await finish() } } else { voice.start(); started = Date() }
                }
                .buttonStyle(ChunkyButton()).disabled(voice.phase == .thinking).keyboardShortcut(.defaultAction)
            }
            .padding(.bottom, 30)
        }
    }

    private func finish() async {
        // This prompt makes whisper keep fillers instead of quietly dropping them.
        guard let r = await voice.stop(prompt: "Um, so, like, you know, uh, I was, like, thinking about it.") else { return }
        let m = SpeechMetrics.measure(r.text, seconds: r.seconds)
        guard m.words >= 25 else { voice.problem = "Speak for at least 20 seconds so the count means something."; return }
        model.logTalk(m)
        outcome = (r.text, m)
    }

    private func results(_ text: String, _ m: SpeechMetrics) -> some View {
        let base = model.plan?.baseline
        return VStack(spacing: 18) {
            HStack(spacing: 14) {
                stat("\(Int(m.per1000(m.like).rounded()))", "“like” per 1,000 words", base.map { "your meetings: \(Int($0.likePer1000.rounded()))" })
                stat("\(Int(m.per1000(m.youKnow).rounded()))", "“you know” per 1,000", base.map { "your meetings: \(Int($0.youKnowPer1000.rounded()))" })
                stat("\(m.wpm)", "words per minute", base.map { "your meetings: \($0.wpm)" })
            }
            ScrollView { Text(highlight(text)).font(Theme.scaled(15)).lineSpacing(5).frame(maxWidth: .infinity, alignment: .leading).padding(16) }
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
            HStack(spacing: 14) {
                Button("Same topic again") { outcome = nil }.buttonStyle(TileButton())
                Button("Done · +15 XP") { dismiss() }.buttonStyle(ChunkyButton()).keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 24).padding(.bottom, 26)
    }

    private func stat(_ value: String, _ label: String, _ note: String?) -> some View {
        Card(padding: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(value).font(Theme.round(28, .heavy)).foregroundStyle(Theme.text)
                Text(label).font(Theme.scaled(13)).foregroundStyle(Theme.text)
                if let note { Text(note).font(Theme.scaled(12)).foregroundStyle(Theme.textMuted) }
            }
        }
    }

    private func highlight(_ text: String) -> AttributedString {
        var out = AttributedString(text)
        guard let re = try? NSRegularExpression(pattern: #"\b(?:like|you know|u+m+|u+h+)\b"#, options: .caseInsensitive) else { return out }
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let r = Range(m.range, in: text), let a = Range(r, in: out) else { continue }
            out[a].backgroundColor = Theme.badFill
            out[a].underlineStyle = .single
        }
        return out
    }
}
