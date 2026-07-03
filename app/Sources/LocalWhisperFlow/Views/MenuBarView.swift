import SwiftUI

struct MenuBarView: View {
    @EnvironmentObject var orch: Orchestrator
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: iconName)
                    .foregroundStyle(orch.status == .recording ? .red : .primary)
                Text(orch.status.rawValue)
                    .font(.callout)
            }
            // Live permission check — not a stale cached error.
            if !TextInjector.hasAccessibilityPermission {
                Label("Accessibility not granted — text can't be inserted. Fix in Dashboard → Settings.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if let err = orch.lastError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(3)
            }

            Divider()

            Button("Open Dashboard") {
                openWindow(id: "dashboard")
                NSApp.activate(ignoringOtherApps: true)
            }
            .keyboardShortcut("d")

            Button("Quit LocalWhisperFlow") {
                orch.shutdown()
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .padding(12)
        .frame(width: 280)
    }

    var iconName: String {
        switch orch.status {
        case .recording: "mic.fill"
        case .transcribing, .cleaning, .injecting: "waveform"
        case .error: "exclamationmark.triangle"
        default: "mic"
        }
    }
}
