import SwiftUI

struct MenuBarView: View {
    @EnvironmentObject var orch: Orchestrator
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Status header
            HStack(spacing: 11) {
                ZStack {
                    Circle()
                        .fill(orch.status == .recording ? Theme.recording.gradient : Theme.accent.gradient)
                        .frame(width: 34, height: 34)
                    Image(systemName: iconName)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("Whisper Flow").font(.system(size: 14, weight: .semibold))
                    Text(orch.status.rawValue)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }

            if !TextInjector.hasAccessibilityPermission {
                Label("Accessibility not granted — open Settings to fix.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
            }
            if let err = orch.lastError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(3)
            }

            // Hint
            HStack(spacing: 6) {
                Image(systemName: "keyboard")
                Text("Hold Right ⌥ or ⌃ and speak").font(.caption)
            }
            .foregroundStyle(.secondary)

            Divider()

            Button {
                openWindow(id: "dashboard")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label("Open Dashboard", systemImage: "square.grid.2x2")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .controlSize(.large)
            .keyboardShortcut("d")

            Button {
                orch.shutdown()
                NSApp.terminate(nil)
            } label: {
                Label("Quit", systemImage: "power")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .keyboardShortcut("q")
        }
        .padding(16)
        .frame(width: 300)
    }

    var iconName: String {
        switch orch.status {
        case .recording: "mic.fill"
        case .transcribing, .cleaning, .commanding, .injecting: "waveform"
        case .error: "exclamationmark.triangle.fill"
        default: "mic"
        }
    }
}
