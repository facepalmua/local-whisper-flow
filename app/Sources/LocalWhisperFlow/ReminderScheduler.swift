import AppKit
import SwiftUI

/// The "push me to practice" feature: on a configurable interval, a floating
/// panel appears with the number of cards waiting; Practice-now runs the
/// flashcard session right inside the panel.
@MainActor
final class ReminderScheduler {
    private var timer: Timer?
    private var panel: NSPanel?
    private weak var learn: LearnStore?

    private static let lastPracticeKey = "lastPracticeAt"
    private static let snoozeKey = "reminderSnoozeUntil"

    static func markPracticed() {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastPracticeKey)
    }

    func start(learn: LearnStore?) {
        self.learn = learn
        timer?.invalidate()
        // Check every 10 minutes whether a reminder is due.
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkDue() }
        }
    }

    private func checkDue() {
        let settings = Settings.shared
        guard settings.practiceRemindersEnabled, panel == nil else { return }
        let d = UserDefaults.standard
        let now = Date().timeIntervalSince1970
        guard now > d.double(forKey: Self.snoozeKey) else { return }
        let last = d.double(forKey: Self.lastPracticeKey)
        guard now - last > settings.practiceReminderHours * 3600 else { return }
        let cards = learn?.dueCards() ?? []
        guard !cards.isEmpty else { return } // nothing due right now
        show(cards: cards)
    }

    private func show(cards: [Flashcard]) {
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 200),
            styleMask: [.titled, .closable, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered, defer: false)
        p.level = .floating
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces]

        let view = ReminderPanelView(
            cards: cards,
            store: learn,
            onSnooze: { [weak self] in
                UserDefaults.standard.set(
                    Date().timeIntervalSince1970 + 3600, forKey: Self.snoozeKey)
                self?.close()
            },
            onNotToday: { [weak self] in
                UserDefaults.standard.set(
                    Calendar.current.startOfDay(for: Date().addingTimeInterval(86400))
                        .timeIntervalSince1970,
                    forKey: Self.snoozeKey)
                self?.close()
            },
            onDone: { [weak self] in
                Self.markPracticed()
                self?.close()
            })
        p.contentView = NSHostingView(rootView: view)

        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: f.maxX - 490, y: f.maxY - 240))
        }
        p.orderFrontRegardless()
        panel = p
    }

    private func close() {
        panel?.orderOut(nil)
        panel = nil
    }
}

/// Panel content: nudge → embedded practice session.
struct ReminderPanelView: View {
    let cards: [Flashcard]
    let store: LearnStore?
    let onSnooze: () -> Void
    let onNotToday: () -> Void
    let onDone: () -> Void

    @State private var practicing = false

    var body: some View {
        Group {
            if practicing {
                VStack(spacing: 0) {
                    DueReviewSheet(cards: Array(cards.prefix(20)), store: store)
                    // Embedded in a panel, PracticeSheet's own dismiss is inert —
                    // this button closes the panel and records the practice.
                    Button("Done — close") { onDone() }
                        .padding(.bottom, 10)
                }
            } else {
                VStack(spacing: 14) {
                    Label("Practice time!", systemImage: "graduationcap.fill")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.teal)
                    Text("\(cards.count) card\(cards.count == 1 ? "" : "s") due for review. Two minutes now beats zero minutes later. 💪")
                        .font(.callout)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 10) {
                        Button("Not today") { onNotToday() }
                        Button("Snooze 1h") { onSnooze() }
                        Button("Practice now") { practicing = true }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.return, modifiers: [])
                    }
                }
                .padding(24)
            }
        }
        .frame(width: practicing ? 480 : 460, height: practicing ? 460 : 200)
    }
}
