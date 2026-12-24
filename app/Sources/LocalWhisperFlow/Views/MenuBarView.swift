import SwiftUI

struct MenuBarView: View {
    @EnvironmentObject var orch: Orchestrator
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var course = CourseModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Status header
            HStack(spacing: 11) {
                Mascot(mood: orch.status == .recording ? .listening : orch.status == .error ? .oops : .calm, size: 40,
                       color: orch.status == .error ? Theme.recording : Theme.accent)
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
                    .foregroundStyle(Theme.bad)
                    .lineLimit(4)
                if orch.failedAudio != nil {
                    Button("Retry last recording") { orch.retryFailed() }
                }
            }

            // Hint
            HStack(spacing: 6) {
                Image(systemName: "keyboard")
                Text("Hold Right ⌥ or ⌃ to speak, double-tap for hands-free").font(.caption)
            }
            .foregroundStyle(.secondary)

            Divider()

            HStack(spacing: 12) {
                GoalRing(value: course.today, goal: Settings.shared.dailyGoal, size: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(course.today)/\(Settings.shared.dailyGoal) XP today").font(Theme.round(13))
                    Text(course.streak == 1 ? "1-day streak" : "\(course.streak)-day streak").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .onAppear { course.refresh() }

            Button {
                openWindow(id: "dashboard")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label("Open Dashboard", systemImage: "square.grid.2x2")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(ChunkyButton(wide: true))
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
}
