import Foundation

/// Phoneme-level pronunciation feedback: Python sidecar (wav2vec2 phoneme
/// recognition + espeak expected phonemes) scores each word, then the local
/// LLM turns the worst ones into friendly, human tips.
///
/// Calibration note: even perfect audio scores ~85 overall with a few words
/// in the 40-70 range (coarticulation vs citation-form phonemes), so scores
/// are APPROXIMATE — only clearly-low words (<60) become tips.
struct PronunciationService {
    static let pythonPath = Settings.appSupportDir
        .appendingPathComponent("pyenv/bin/python").path
    static let scriptPath = Settings.appSupportDir
        .appendingPathComponent("analyze_pronunciation.py").path

    static var isAvailable: Bool {
        FileManager.default.isExecutableFile(atPath: pythonPath)
            && FileManager.default.fileExists(atPath: scriptPath)
    }

    struct WordScore: Codable, Hashable {
        let word: String
        let expected: String
        let score: Int
    }

    struct Analysis: Codable {
        let overall: Int
        let words: [WordScore]
        var tips: String?
    }

    /// Runs the sidecar (30-60s on first call while torch warms up) + LLM tips.
    func analyze(audioPath: String, transcript: String, model: String) async throws -> (Analysis, String) {
        guard Self.isAvailable else {
            throw LWFError("Pronunciation engine not installed (pyenv missing in Application Support)")
        }
        guard FileManager.default.fileExists(atPath: audioPath) else {
            throw LWFError("Audio file no longer exists")
        }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: Self.pythonPath)
        p.arguments = [Self.scriptPath, audioPath, transcript]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "")
        env["PHONEMIZER_ESPEAK_LIBRARY"] = "/opt/homebrew/lib/libespeak-ng.dylib"
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice

        try p.run()
        let data = try await Task.detached { // don't block the caller's thread
            p.waitUntilExit()
            return out.fileHandleForReading.readDataToEndOfFile()
        }.value

        guard var analysis = try? JSONDecoder().decode(Analysis.self, from: data) else {
            let raw = String(data: data, encoding: .utf8) ?? ""
            throw LWFError("pronunciation sidecar failed: \(raw.prefix(200))")
        }

        // LLM tips for clearly-low words only.
        let worst = analysis.words.filter { $0.score < 60 }.prefix(4)
        if worst.isEmpty {
            analysis.tips = analysis.overall >= 80
                ? "Your pronunciation was clear — no words stood out as hard to recognize. 🎉"
                : "No single word stood out, but overall clarity was a bit low — try speaking slightly slower and closer to the microphone."
        } else {
            let list = worst.map { "\"\($0.word)\" (expected IPA: /\($0.expected)/, acoustic match \($0.score)%)" }
                .joined(separator: ", ")
            let result = try await OllamaClient().chat(
                system: """
                You are a pronunciation coach for a non-native English speaker (Ukrainian native). \
                You get words from their speech that an acoustic model matched poorly, with the \
                expected IPA. Give ONE short practical tip per word: how to pronounce it, what \
                sound speakers of Slavic languages typically get wrong (th sounds, w vs v, \
                short/long vowels, word stress). Simple English, max 25 words per tip, \
                bullet list. Be encouraging, note the scores are approximate.
                """,
                user: "Words: \(list)\nFull sentence: \(transcript)",
                model: model
            )
            analysis.tips = result.text
        }

        let json = String(data: try JSONEncoder().encode(analysis), encoding: .utf8) ?? "{}"
        return (analysis, json)
    }

    static func decode(_ json: String?) -> Analysis? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(Analysis.self, from: data)
    }
}
