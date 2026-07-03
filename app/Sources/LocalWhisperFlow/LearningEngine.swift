import Foundation

/// Engine-agnostic text completion for LEARNING features (lessons, quiz,
/// coach). Dictation cleanup deliberately does NOT use this — it stays on
/// local Ollama for latency and privacy.
protocol LearningEngine {
    var name: String { get }
    func complete(system: String, user: String) async throws -> String
}

/// Local Ollama-backed engine (existing behavior, wrapped).
struct OllamaEngine: LearningEngine {
    let name = "ollama"
    func complete(system: String, user: String) async throws -> String {
        try await OllamaClient().chat(
            system: system, user: user, model: Settings.shared.ollamaModel).text
    }
}

/// Claude Opus 4.8 via the user's Claude Code CLI in headless print mode.
/// Auth = the CLI's stored Max-subscription login. NO API key is ever
/// read, stored, or sent by this app.
struct ClaudeCodeEngine: LearningEngine {
    let name = "claude"
    var timeout: TimeInterval = 180

    static func findBinary() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for p in ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"] {
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        // Login-shell lookup (aliases/PATH), best effort.
        let which = Process()
        which.executableURL = URL(fileURLWithPath: "/bin/zsh")
        which.arguments = ["-lc", "command -v claude"]
        let pipe = Pipe()
        which.standardOutput = pipe
        which.standardError = FileHandle.nullDevice
        try? which.run()
        which.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (out?.isEmpty == false && which.terminationStatus == 0) ? out : nil
    }

    static func version() -> String? {
        guard let bin = findBinary() else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = ["--version"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func complete(system: String, user: String) async throws -> String {
        guard let bin = Self.findBinary() else {
            throw LWFError("Claude Code CLI not found — install Claude Code or switch the lesson engine to Local in Settings")
        }
        let prompt = "<instructions>\n\(system)\n</instructions>\n\n\(user)"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = ["-p", prompt, "--output-format", "json", "--model", "opus"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()

        // Read to EOF off-thread (avoids 64KB pipe deadlock), with watchdog.
        let readTask = Task.detached { out.fileHandleForReading.readDataToEndOfFile() }
        let watchdog = Task {
            try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            if p.isRunning { p.terminate() }
        }
        let data = await readTask.value
        watchdog.cancel()
        p.waitUntilExit()

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LWFError("claude CLI returned non-JSON (\(data.count) bytes) — is it logged in? Run `claude` once in a terminal.")
        }
        if let isError = json["is_error"] as? Bool, isError {
            throw LWFError("claude CLI error: \((json["result"] as? String ?? "unknown").prefix(200))")
        }
        guard let result = json["result"] as? String, !result.isEmpty else {
            throw LWFError("claude CLI returned empty result")
        }
        return result
    }
}

/// Picks the engine for learning features based on Settings + availability.
enum EngineRouter {
    static func current() -> LearningEngine {
        if Settings.shared.learningEngine == "claude", ClaudeCodeEngine.findBinary() != nil {
            return ClaudeCodeEngine()
        }
        return OllamaEngine()
    }
}
