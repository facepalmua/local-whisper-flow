import Foundation

/// Live partial transcription while the user speaks: runs `whisper-stream`
/// (small fast model, own mic capture) and surfaces its rolling text so the
/// overlay can show words as they're spoken. The FINAL transcript still comes
/// from the accurate batch pass (large-v3-turbo) — this is display-only.
final class StreamManager {
    private var process: Process?
    private var buffer = ""
    var onPartial: ((String) -> Void)?

    private func findBinary() -> String? {
        for dir in ["/opt/homebrew/bin", "/usr/local/bin"] {
            let p = "\(dir)/whisper-stream"
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    /// Best-effort: silently does nothing if whisper-stream or the model is missing.
    func start(modelsDir: URL) {
        guard process == nil, let bin = findBinary() else { return }
        // Prefer the smallest available model — partials must be fast, not smart.
        let model = ["ggml-base.en.bin", "ggml-small.en.bin"]
            .map { modelsDir.appendingPathComponent($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
        guard let model else { return }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = ["-m", model.path, "--step", "900", "--length", "6000", "-t", "4"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            guard let self, let chunk = String(data: handle.availableData, encoding: .utf8),
                  !chunk.isEmpty else { return }
            self.buffer += chunk
            if self.buffer.count > 8000 { self.buffer = String(self.buffer.suffix(4000)) }
            // whisper-stream repaints lines with ANSI control codes; take the
            // last printable fragment as the current partial.
            let cleaned = self.buffer
                .replacingOccurrences(of: #"\u{1B}\[[0-9;]*[A-Za-z]"#, with: "\n", options: .regularExpression)
                .replacingOccurrences(of: "\r", with: "\n")
            if let last = cleaned.split(separator: "\n")
                .map({ $0.trimmingCharacters(in: .whitespaces) })
                .last(where: { $0.count > 1 && !$0.hasPrefix("[") && !$0.contains("init:") }) {
                DispatchQueue.main.async { self.onPartial?(last) }
            }
        }
        do {
            try p.run()
            process = p
        } catch { /* partials are optional — ignore */ }
    }

    func stop() {
        (process?.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        process?.terminate()
        process = nil
        buffer = ""
    }
}
