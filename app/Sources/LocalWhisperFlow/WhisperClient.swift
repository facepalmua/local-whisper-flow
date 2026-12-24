import Foundation

/// HTTP client for whisper-server's /inference endpoint (multipart WAV upload).
struct WhisperClient {
    var baseURL = ServerManager.whisperURL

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
        try await transcribe(wav: AudioRecorder.wavData(samples: samples, sampleRate: 16000), prompt: prompt)
    }

    /// Touch the model so macOS has it back in GPU memory before real speech arrives.
    func warmUp() async {
        _ = try? await transcribe(samples: [Int16](repeating: 0, count: 8000))
    }

    private func transcribe(wav: Data, prompt: String?) async throws -> Result {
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
        field("language", Settings.shared.language)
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
