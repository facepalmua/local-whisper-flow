import SwiftUI

/// Multi-turn English conversation practice with the learning engine (Opus
/// preferred). Replies naturally, corrects one thing per turn; corrections
/// feed the vocab table and the session counts as practice.
struct ConversationView: View {
    @EnvironmentObject var orch: Orchestrator
    @Environment(\.dismiss) private var dismiss

    @State private var topic: String?
    @State private var started = false
    @State private var turns: [ConvTurn] = []
    @State private var corrections: [Int: Correction] = [:]  // user-turn index → correction
    @State private var input = ""
    @State private var thinking = false
    @State private var recorder = AudioRecorder()
    @State private var recording = false

    private let service = ConversationService()
    private var engine: LearningEngine { EngineRouter.current() }
    private var engineLabel: String { engine.name == "claude" ? "Opus" : "the local model" }

    private var topics: [String] {
        var t = ["Free chat", "Small talk", "Business meeting", "About my work"]
        if let focus = Settings.shared.focusTopics.split(separator: ",").first
            .map({ $0.trimmingCharacters(in: .whitespaces) }), !focus.isEmpty {
            t.append(focus.capitalized)
        }
        return t
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if !started { topicPicker } else { transcript; inputBar }
        }
        .frame(width: 560, height: 620)
        .background(Theme.canvas)
    }

    private var header: some View {
        HStack {
            Label("Conversation practice", systemImage: "bubble.left.and.bubble.right.fill").font(.headline)
            Spacer()
            Text("Chatting with \(engineLabel)").font(.caption).foregroundStyle(.secondary)
            Button("Done") { finish() }.keyboardShortcut(.cancelAction)
        }.padding(16)
    }

    private var topicPicker: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Pick something to talk about").font(Theme.sectionTitle)
            Text("Your coach chats with you and gently corrects one thing per reply.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(topics, id: \.self) { t in
                Button { start(topic: t) } label: {
                    HStack {
                        Text(t).foregroundStyle(Theme.text)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.black.opacity(0.05)))
                }.buttonStyle(.plain)
            }
            Spacer()
        }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(turns.enumerated()), id: \.offset) { idx, turn in
                        bubble(turn, correction: corrections[idx]).id(idx)
                    }
                    if thinking {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Coach is typing…").font(.caption).foregroundStyle(.secondary)
                        }.id(-1).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: turns.count) { _, _ in
                withAnimation { proxy.scrollTo(turns.count - 1, anchor: .bottom) }
            }
        }
    }

    @ViewBuilder
    private func bubble(_ turn: ConvTurn, correction: Correction?) -> some View {
        let isUser = turn.role == .user
        HStack {
            if isUser { Spacer(minLength: 40) }
            VStack(alignment: isUser ? .trailing : .leading, spacing: 5) {
                Text(turn.text)
                    .foregroundStyle(isUser ? Color.white : Theme.text)
                    .padding(.horizontal, 13).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(isUser ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.card)))
                if let c = correction {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("✎ \(c.fixed)").font(.caption.weight(.semibold)).foregroundStyle(Theme.accentDeep)
                        if !c.note.isEmpty { Text(c.note).font(.caption2).foregroundStyle(.secondary) }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.accent.opacity(0.10)))
                }
            }
            if !isUser { Spacer(minLength: 40) }
        }
    }

    private var inputBar: some View {
        HStack(spacing: 8) {
            TextField("Type your reply…", text: $input, axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(1...4)
                .onSubmit(send).disabled(thinking)
            Button { toggleRecord() } label: {
                Image(systemName: recording ? "stop.circle.fill" : "mic.fill")
            }.buttonStyle(LWFSecondaryButton()).disabled(thinking)
            Button("Send", action: send)
                .buttonStyle(LWFPrimaryButton())
                .disabled(thinking || input.trimmingCharacters(in: .whitespaces).isEmpty)
        }.padding(12)
    }

    // MARK: actions

    private func start(topic: String) {
        self.topic = (topic == "Free chat") ? nil : topic
        started = true
        thinking = true
        Task {
            let opener = await service.reply(history: [], userText: "(start the conversation)",
                                             topic: self.topic, engine: engine)
            await MainActor.run {
                turns.append(ConvTurn(role: .coach, text: opener.reply))  // ignore opener correction
                thinking = false
            }
        }
    }

    private func send() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !thinking else { return }
        input = ""
        let userIdx = turns.count
        let history = turns              // history = everything before this user line
        turns.append(ConvTurn(role: .user, text: text))
        thinking = true
        Task {
            let r = await service.reply(history: history, userText: text, topic: topic, engine: engine)
            await MainActor.run {
                if let c = r.correction { corrections[userIdx] = c }
                turns.append(ConvTurn(role: .coach, text: r.reply))
                thinking = false
            }
        }
    }

    private func toggleRecord() { recording ? stopRecord() : startRecord() }

    private func startRecord() {
        do { try recorder.start(); recording = true } catch { recording = false }
    }

    private func stopRecord() {
        recording = false
        guard let (wav, _) = recorder.stop() else { return }
        Task {
            defer { try? FileManager.default.removeItem(at: wav) }
            let text = (try? await WhisperClient().transcribe(wavFile: wav))?.text ?? ""
            await MainActor.run { if !text.isEmpty { input = text } }
        }
    }

    private func finish() {
        if turns.contains(where: { $0.role == .user }) {
            orch.learn?.logPractice(kind: "conversation")
            for c in corrections.values {
                orch.learn?.recordVocab(word: c.quote, better: c.fixed, explanation: c.note, kind: "conversation")
            }
        }
        dismiss()
    }
}
