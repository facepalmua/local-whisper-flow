import AppKit
import SwiftUI

/// Floating status pill near the top of the screen: Listening… / Transcribing…
/// / Cleaning… / ✓ Inserted. Non-activating — never steals focus from the app
/// the user is dictating into.
@MainActor
final class OverlayController {
    private let model = OverlayModel()
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?

    func update(for status: LWFStatus) {
        hideTask?.cancel()
        switch status {
        case .recording:
            show(text: "Listening…", symbol: "mic.fill", tint: .red)
        case .transcribing:
            show(text: "Transcribing…", symbol: "waveform", tint: .orange)
        case .cleaning:
            show(text: "Cleaning up…", symbol: "sparkles", tint: .purple)
        case .commanding:
            show(text: "Applying your command…", symbol: "wand.and.stars", tint: .purple)
        case .injecting:
            show(text: "Inserting…", symbol: "text.cursor", tint: .blue)
        case .idle:
            // Came from a pipeline run? Flash success briefly, then hide.
            if model.visible {
                show(text: "Done", symbol: "checkmark.circle.fill", tint: .green)
                hideTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    guard !Task.isCancelled else { return }
                    self?.hide()
                }
            }
        case .error:
            show(text: "Error — see menu bar", symbol: "exclamationmark.triangle.fill", tint: .yellow)
            hideTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !Task.isCancelled else { return }
                self?.hide()
            }
        case .startingServers:
            break
        }
    }

    /// Live partial transcript while recording (streaming display).
    func setPartial(_ text: String) {
        guard model.visible, model.symbol == "mic.fill" else { return }
        model.text = text.count > 90 ? "…" + text.suffix(90) : text
    }

    private func show(text: String, symbol: String, tint: Color) {
        model.text = text
        model.symbol = symbol
        model.tint = tint
        model.visible = true
        ensurePanel().orderFrontRegardless()
    }

    private func hide() {
        model.visible = false
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 48),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary]
        p.contentView = NSHostingView(rootView: OverlayView(model: model))

        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: f.midX - 260, y: f.maxY - 68))
        }
        panel = p
        return p
    }
}

@MainActor
final class OverlayModel: ObservableObject {
    @Published var text = ""
    @Published var symbol = "mic.fill"
    @Published var tint: Color = .red
    @Published var visible = false
}

struct OverlayView: View {
    @ObservedObject var model: OverlayModel
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: model.symbol)
                .foregroundStyle(model.tint)
                .opacity(model.symbol == "mic.fill" && pulse ? 0.35 : 1)
                .animation(model.symbol == "mic.fill"
                           ? .easeInOut(duration: 0.7).repeatForever(autoreverses: true)
                           : .default, value: pulse)
            Text(model.text)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .truncationMode(.head)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.15)))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { pulse = true }
    }
}
