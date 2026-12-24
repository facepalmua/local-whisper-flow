import Foundation

/// HTTP client for whisper-server's /inference endpoint (multipart WAV upload).
struct WhisperClient {
    var baseURL = ServerManager.whisperURL
    var language: String?       // nil: the one from Settings

    struct Result {
        let text: String
        let seconds: Double
    }

    /// `prompt` is sent per request, so vocabulary changes apply instantly
    /// (no whisper-server restart).
    func transcribe(wavFile: URL, prompt: String? = nil) async throws -> Result {
        try await transcribe(wav: Data(contentsOf: wavFile), prompt: prompt)
    }

    func transcribe(samples: [Int16], prompt: String? = nil) async throws -> Result {
        let wav = AudioRecorder.wavData(samples: samples, sampleRate: 16000), seconds = Double(samples.count) / 16000
        guard let window = Self.window(seconds: seconds, model: Settings.shared.whisperModel, language: language ?? Settings.shared.language) else { return try await transcribe(wav: wav, prompt: prompt) }
        let quick = try await transcribe(wav: wav, prompt: prompt, window: window)
        guard Self.isRunaway(quick.text, seconds: seconds) else { return quick }
        let full = try await transcribe(wav: wav, prompt: prompt)
        return Result(text: full.text, seconds: quick.seconds + full.seconds)
    }

    /// Whisper always listens to 30 s, padded with silence, and that is most of the work.
    /// 768 steps (15 s) take half the time with the same words. Don't try other sizes
    /// without `bench`: 640, 800-900 and 1088-1100 give garbage with this model, and
    /// clips near the end of the window get invented endings, hence the 10 s limit.
    /// Ukrainian lost a word here and there, so only English uses it.
    static func window(seconds: Double, model: String, language: String) -> Int? {
        model.hasPrefix("large-v3-turbo") && language == "en" && seconds <= 10 ? 768 : nil
    }

    /// More words than anyone can say in that time, or a phrase said twice in a row: the
    /// small window sometimes loops. If the user really repeated it, the full pass says so.
    static func isRunaway(_ text: String, seconds: Double) -> Bool {
        let w = text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }
        if Double(w.count) > 6 * seconds + 6 { return true }
        for size in 3..<max(4, w.count / 2 + 1) {
            for i in 0..<max(0, w.count - 2 * size + 1) where w[i..<(i + size)] == w[(i + size)..<(i + 2 * size)] { return true }
        }
        return false
    }

    /// Touch the model so macOS has it back in GPU memory before real speech arrives.
    func warmUp() async {
        _ = try? await transcribe(samples: [Int16](repeating: 0, count: 8000))
    }

    private func transcribe(wav: Data, prompt: String?, window: Int? = nil) async throws -> Result {
        let boundary = "lwf-\(UUID().uuidString)"
        var req = URLRequest(url: baseURL.appendingPathComponent("inference"))
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 120

        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
        }
        field("response_format", "json")
        // Greedy + no timestamps: 4.2 s → 2.7 s on a 74 s clip (M1 Pro), same words.
        field("best_of", "1")
        field("beam_size", "1")
        field("no_timestamps", "true")
        if let window { field("audio_ctx", String(window)) }
        field("language", language ?? Settings.shared.language)
        field("prompt", prompt ?? Settings.shared.whisperPrompt())
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wav)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        req.httpBody = body

        let t0 = Date()
        let (data, resp) = try await URLSession.shared.data(for: req)
        let dt = Date().timeIntervalSince(t0)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw LWFError("whisper-server HTTP \((resp as? HTTPURLResponse)?.statusCode ?? -1): \(String(data: data, encoding: .utf8) ?? "")")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = json["text"] as? String else {
            throw LWFError("whisper-server returned unexpected JSON")
        }
        // whisper-server inserts hard newlines mid-sentence; collapse to spaces.
        let cleaned = text
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: " {2,}", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Result(text: cleaned, seconds: dt)
    }
}

struct LWFError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}
