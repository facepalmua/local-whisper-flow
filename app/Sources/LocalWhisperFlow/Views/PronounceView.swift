import SwiftUI

/// Speaking exercise: the card shows the CORRECT phrase; the user says it out
/// loud; whisper transcribes and we score how closely the words matched.
/// Passing (≥80%) counts as "got it" for the card's Leitner box.
struct PronounceSheet: View {
    @Environment(\.dismiss) private var dismiss
    let cards: [Flashcard]
    let store: LearnStore?

    enum Phase { case ready, recording, checking, result(heard: String, score: Int) }
    @State private var index = 0
    @State private var phase: Phase = .ready
    @State private var passed = 0
    @State private var recorder = AudioRecorder()

    var body: some View {
        VStack(spacing: 18) {
            if index < cards.count {
                let card = cards[index]
                Text("Speaking practice · \(index + 1) of \(cards.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                VStack(spacing: 10) {
                    Text("Say this out loud:").font(.caption).foregroundStyle(.secondary)
                    Text("“\(card.back)”")
                        .font(.title2.weight(.semibold))
                        .multilineTextAlignment(.center)
                    if !card.explanation.isEmpty {
                        Text(card.explanation).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))

                switch phase {
                case .ready:
                    Button {
                        try? recorder.start()
                        phase = .recording
                    } label: {
                        Label("Record  R", systemImage: "mic.fill")
                            .frame(width: 160)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .keyboardShortcut("r", modifiers: [])

                case .recording:
                    Button {
                        phase = .checking
                        guard let (wav, _) = recorder.stop() else {
                            phase = .ready
                            return
                        }
                        Task {
                            defer { try? FileManager.default.removeItem(at: wav) }
                            let heard = (try? await WhisperClient().transcribe(wavFile: wav))?.text ?? ""
                            let score = Self.wordMatch(target: card.back, heard: heard)
                            store?.review(id: card.id, gotIt: score >= 80)
                            if score >= 80 { passed += 1 }
                            phase = .result(heard: heard, score: score)
                        }
                    } label: {
                        Label("Stop — I said it  R", systemImage: "stop.fill")
                            .frame(width: 160)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("r", modifiers: [])

                case .checking:
                    ProgressView()
                    Text("Checking what you said…").font(.caption).foregroundStyle(.secondary)

                case .result(let heard, let score):
                    VStack(spacing: 8) {
                        Text(score >= 80 ? "✓ Clear! (\(score)% match)" : "\(score)% match — try slower")
                            .font(.headline)
                            .foregroundStyle(score >= 80 ? .green : .orange)
                        Text("Heard: “\(heard.isEmpty ? "(nothing)" : heard)”")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 12) {
                        Button("Try again  A") { phase = .ready }
                            .keyboardShortcut("a", modifiers: [])
                        Button(index + 1 < cards.count ? "Next" : "Finish") {
                            index += 1
                            phase = .ready
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return, modifiers: [])
                    }
                }
            } else {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.teal)
                Text("Speaking session done — \(passed)/\(cards.count) clear")
                    .font(.title3.weight(.medium))
                Button("Close") { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(28)
        .frame(width: 500, height: 420)
        .onDisappear {
            _ = recorder.stop()
            ReminderScheduler.markPracticed()
            store?.logPractice(kind: "speaking")
        }
    }

    /// Word-level overlap between what was asked and what whisper heard, 0-100.
    static func wordMatch(target: String, heard: String) -> Int {
        func tokens(_ s: String) -> [String] {
            s.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
        }
        let t = tokens(target)
        let h = tokens(heard)
        guard !t.isEmpty else { return 0 }
        var remaining = h
        var hit = 0
        for word in t {
            if let i = remaining.firstIndex(of: word) {
                hit += 1
                remaining.remove(at: i)
            }
        }
        return Int(round(100 * Double(hit) / Double(t.count)))
    }
}
