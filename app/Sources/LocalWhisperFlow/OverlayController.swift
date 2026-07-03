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

    /// Flash a coach correction as an indigo pill; auto-hides after 6s.
    /// Never overrides an active recording pill.
    func showNudge(_ nudge: Nudge) {
        guard model.symbol != "mic.fill" else { return }
        hideTask?.cancel()
        show(text: nudge.overlayText, symbol: "pencil.and.outline", tint: .indigo)
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            self?.hide()
        }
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

    private var isRecording: Bool { model.symbol == "mic.fill" }

    var body: some View {
        HStack(spacing: 9) {
            // Leading indicator: pulsing dot while recording, glyph otherwise.
            if isRecording {
                Circle()
                    .fill(model.tint)
                    .frame(width: 9, height: 9)
                    .scaleEffect(pulse ? 1.0 : 0.55)
                    .opacity(pulse ? 1 : 0.5)
                    .animation(.easeInOut(duration: 0.65).repeatForever(autoreverses: true), value: pulse)
            } else {
                Image(systemName: model.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(model.tint)
            }
            Text(model.text)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(model.symbol == "pencil.and.outline" ? 2 : 1)
                .truncationMode(model.symbol == "pencil.and.outline" ? .tail : .head)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .overlay(
            Capsule().strokeBorder(
                isRecording ? model.tint.opacity(0.35) : Color.primary.opacity(0.08),
                lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { pulse = true }
    }
}
