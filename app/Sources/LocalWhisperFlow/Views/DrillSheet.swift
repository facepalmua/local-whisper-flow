import SwiftUI

/// Pronunciation drill: read each target word, record, score via the sidecar.
struct DrillSheet: View {
    @Environment(\.dismiss) private var dismiss
    let category: DrillCategory
    let store: LearnStore?

    enum Phase { case ready, recording, scoring, result(Int) }
    @State private var index = 0
    @State private var phase: Phase = .ready
    @State private var recorder = AudioRecorder()
    @State private var passed = 0

    var body: some View {
        VStack(spacing: 18) {
            if index < category.items.count {
                let item = category.items[index]
                Text("\(category.name) · \(index + 1)/\(category.items.count)")
                    .font(.caption).foregroundStyle(.secondary)
                VStack(spacing: 8) {
                    Text(item.target).font(Theme.scaled(26, weight: .semibold))
                    Text("/\(item.ipa)/").font(Theme.scaled(15)).foregroundStyle(Theme.accent)
                    Text(item.tip).font(.callout).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(24).frame(maxWidth: .infinity)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))

                switch phase {
                case .ready:
                    Button { try? recorder.start(); phase = .recording } label: {
                        Label("Record  R", systemImage: "mic.fill").frame(width: 170)
                    }
                    .buttonStyle(.borderedProminent).tint(.red).keyboardShortcut("r", modifiers: [])
                case .recording:
                    Button {
                        phase = .scoring
                        guard let (wav, _) = recorder.stop() else { phase = .ready; return }
                        Task {
                            defer { try? FileManager.default.removeItem(at: wav) }
                            do {
                                let (analysis, _) = try await PronunciationService().analyze(
                                    audioPath: wav.path, transcript: item.target,
                                    model: Settings.shared.ollamaModel)
                                store?.logDrill(category: category.id, target: item.target, score: analysis.overall)
                                if analysis.overall >= 70 { passed += 1 }
                                phase = .result(analysis.overall)
                            } catch { phase = .result(-1) }
                        }
                    } label: {
                        Label("Stop — I said it  R", systemImage: "stop.fill").frame(width: 170)
                    }
                    .buttonStyle(.borderedProminent).keyboardShortcut("r", modifiers: [])
                case .scoring:
                    ProgressView(); Text("Scoring…").font(.caption).foregroundStyle(.secondary)
                case .result(let score):
                    if score < 0 {
                        Text("Couldn't score that — try again.").foregroundStyle(.orange)
                    } else {
                        Text(score >= 70 ? "✓ Clear! \(score)/100" : "\(score)/100 — try the tip again")
                            .font(.headline).foregroundStyle(score >= 70 ? .green : .orange)
                    }
                    HStack(spacing: 12) {
                        Button("Try again  A") { phase = .ready }.keyboardShortcut("a", modifiers: [])
                        Button(index + 1 < category.items.count ? "Next  ⏎" : "Finish  ⏎") {
                            index += 1; phase = .ready
                        }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: [])
                    }
                }
            } else {
                Image(systemName: "checkmark.seal.fill").font(.system(size: 40)).foregroundStyle(.green)
                Text("Done — \(passed)/\(category.items.count) clear").font(.title3.weight(.medium))
                Button("Close") { dismiss() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(28).frame(width: 500, height: 440)
        .onDisappear { _ = recorder.stop() }
    }
}
