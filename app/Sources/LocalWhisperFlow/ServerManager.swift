import Foundation

/// Ensures the two local inference servers are up:
///   whisper-server on 127.0.0.1:8910 (STT, model resident in RAM)
///   ollama on 127.0.0.1:11434 (LLM cleanup + coach)
/// If a server is already running (started by the user), it is left alone.
/// Servers we spawn are terminated when the app quits.
final class ServerManager {
    /// Do `work`; if it fails, bring the server back once and do it again.
    static func recovering<T>(_ work: () async throws -> T, revive: () async -> Bool) async throws -> T {
        do { return try await work() } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
            guard await revive() else { throw error }
            return try await work()
        }
    }

    static let whisperURL = URL(string: "http://127.0.0.1:8910")!
    static let ollamaURL = URL(string: "http://127.0.0.1:11434")!

    private var whisperProcess: Process?
    private var ollamaProcess: Process?

    /// Candidate install locations (Apple Silicon brew, Intel brew, PATH fallback).
    private func findBinary(_ name: String) -> String? {
        for dir in ["/opt/homebrew/bin", "/usr/local/bin"] {
            let p = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        // PATH lookup
        let which = Process()
        which.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        which.arguments = [name]
        let pipe = Pipe()
        which.standardOutput = pipe
        try? which.run()
        which.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (out?.isEmpty == false) ? out : nil
    }

    private func isUp(_ url: URL) async -> Bool {
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.5
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            return (resp as? HTTPURLResponse) != nil
        } catch { return false }
    }

    /// Poll until a server answers or the deadline passes.
    private func waitUp(_ url: URL, seconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if await isUp(url) { return true }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        return false
    }

    /// Returns nil on success, or a human-readable error.
    /// `prompt` = custom vocabulary hint (whisper's initial prompt).
    func ensureWhisperServer(modelPath: URL, prompt: String = "") async -> String? {
        if await isUp(Self.whisperURL) { return nil }
        guard let bin = findBinary("whisper-server") else {
            return "whisper-server not found — install with: brew install whisper-cpp"
        }
        guard FileManager.default.fileExists(atPath: modelPath.path) else {
            return "Whisper model missing at \(modelPath.path)"
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        var args = ["-m", modelPath.path, "--port", "8910", "--host", "127.0.0.1",
                    "-l", Settings.shared.language, "-bs", "1", "-bo", "1", "-nt"]
        let vocab = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !vocab.isEmpty {
            args += ["--prompt", "Vocabulary: \(vocab)."]
        }
        p.arguments = args
        // Default is 180 s: after three quiet minutes macOS evicted the model and
        // the next dictation paid seconds to page it back in.
        var env = ProcessInfo.processInfo.environment
        env["GGML_METAL_RESIDENCY_KEEP_ALIVE_S"] = "3600"
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "Failed to launch whisper-server: \(error.localizedDescription)" }
        whisperProcess = p
        return await waitUp(Self.whisperURL, seconds: 30)
            ? nil : "whisper-server did not come up on :8910"
    }

    func ensureOllama() async -> String? {
        if await isUp(Self.ollamaURL.appendingPathComponent("api/version")) { return nil }
        guard let bin = findBinary("ollama") else {
            return "ollama not found — install with: brew install ollama"
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = ["serve"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "Failed to launch ollama: \(error.localizedDescription)" }
        ollamaProcess = p
        return await waitUp(Self.ollamaURL.appendingPathComponent("api/version"), seconds: 20)
            ? nil : "ollama did not come up on :11434"
    }

    /// Restart whisper-server with a different model or vocabulary.
    /// Kills ANY whisper-server on the machine (ours or an orphan from a
    /// previous app run) — otherwise a model switch silently no-ops because
    /// the old server keeps holding :8910 with the old model.
    func restartWhisper(modelPath: URL, prompt: String = "") async -> String? {
        whisperProcess?.terminate()
        whisperProcess = nil
        let pkill = Process()
        pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        pkill.arguments = ["-f", "whisper-server"]
        try? pkill.run()
        pkill.waitUntilExit()
        // Wait for the port to actually free up.
        for _ in 0..<20 {
            if !(await isUp(Self.whisperURL)) { break }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return await ensureWhisperServer(modelPath: modelPath, prompt: prompt)
    }

    func shutdownSpawned() {
        whisperProcess?.terminate()
        ollamaProcess?.terminate()
    }
}
