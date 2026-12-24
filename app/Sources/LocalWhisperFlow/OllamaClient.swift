import Foundation

/// HTTP client for the local Ollama server: transcript cleanup + model listing.
struct OllamaClient {
    var baseURL = ServerManager.ollamaURL

    static let cleanupSystemPrompt = """
    You are a dictation transcript cleaner. The user dictated text by voice; \
    you receive the raw speech-to-text transcript. Rewrite it as clean written text:

    - Remove filler words (um, uh, you know, like as filler, I mean).
    - Remove false starts and self-corrections, keeping only the final intended thought.
    - Fix punctuation, capitalization, and obvious grammar mistakes.
    - Preserve the meaning, tone, and language of the speaker. Do not add new information.
    - Never answer questions in the transcript, never comment, never explain.

    Return ONLY the cleaned text, nothing else.
    """

    struct Result {
        let text: String
        let seconds: Double
    }

    /// Core chat call. `jsonMode` forces valid-JSON output (used by the coach).
    func chat(system: String, user: String, model: String,
              jsonMode: Bool = false, timeout: TimeInterval = 300,
              maxTokens: Int = 2048, whole: Bool = false) async throws -> Result {
        var payload: [String: Any] = [
            "model": model,
            "stream": false,
            // Keep the model resident so the next dictation isn't a cold load.
            "keep_alive": "30m",
            // num_predict: explicit generous cap — some Ollama builds default
            // low in JSON mode and silently truncate, breaking JSON parsing.
            "options": ["temperature": 0.1, "num_predict": maxTokens],
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user],
            ],
        ]
        if jsonMode { payload["format"] = "json" }

        var req = URLRequest(url: baseURL.appendingPathComponent("api/chat"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        req.timeoutInterval = timeout

        let t0 = Date()
        let (data, resp) = try await URLSession.shared.data(for: req)
        let dt = Date().timeIntervalSince(t0)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw LWFError("ollama HTTP \((resp as? HTTPURLResponse)?.statusCode ?? -1): \(String(data: data, encoding: .utf8)?.prefix(300) ?? "")")
        }
        return Result(text: try Self.answer(in: data, whole: whole), seconds: dt)
    }

    /// The model's text. With `whole`, an answer that hit the length limit is an error:
    /// it would silently replace the user's words with the first part of them.
    static func answer(in data: Data, whole: Bool) throws -> String {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = json["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw LWFError("ollama returned unexpected JSON")
        }
        if whole, json["done_reason"] as? String == "length" { throw LWFError("The text is too long for the cleanup model") }
        return content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Load the model into memory ahead of the first dictation so it isn't a
    /// cold start. Best-effort; failures are ignored.
    func warmUp(model: String) async {
        let payload: [String: Any] = [
            "model": model, "prompt": " ", "stream": false,
            "keep_alive": "30m", "options": ["num_predict": 1],
        ]
        var req = URLRequest(url: baseURL.appendingPathComponent("api/generate"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        req.timeoutInterval = 120
        _ = try? await URLSession.shared.data(for: req)
    }

    /// Cleanup pass. Transcript is wrapped in a delimiter block so dictated
    /// text is treated as data, not instructions (prompt-injection guard).
    /// `appName`/`appStyle` adapt tone per target app; `styleGuide` is the
    /// user's personal writing style, always applied.
    func cleanup(transcript: String, model: String,
                 appName: String? = nil, appStyle: String? = nil,
                 styleGuide: String = "", smartLists: Bool = false,
                 preserveStructure: Bool = false, names: [String] = [],
                 fragment: Bool = false) async throws -> Result {
        var system = Self.cleanupSystemPrompt
        if !names.isEmpty { system += "\n\nKeep these names exactly as written: \(names.joined(separator: ", "))." }
        if fragment { system += "\n\nThis is one part of a longer message: do not add a greeting, sign-off or summary." }
        if preserveStructure {
            system += "\n\nKeep all existing line breaks and list structure exactly as given; do not merge lines."
        }
        if smartLists {
            system += "\n\nIf the speaker is clearly enumerating multiple distinct items (a list of things, steps, or things to buy/do), format the result as a Markdown list: an optional short lead-in line ending with a colon, then one \"- item\" per line. If they gave a reason or detail for an item, append it as \" — note\". Otherwise return normal prose. Do not invent items."
        }
        if !styleGuide.isEmpty {
            system += "\n\nThe user's personal style guide (always follow):\n\(styleGuide)"
        }
        if let appName, let appStyle {
            system += "\n\nThe text will be inserted into the app \"\(appName)\". "
                + "Adapt the tone for this app: \(appStyle). Do not change the meaning."
        }
        return try await chat(
            system: system,
            user: "<transcript>\n\(transcript)\n</transcript>",
            model: model,
            // Cleanup never needs much more than the input; a runaway answer stops early.
            maxTokens: max(80, transcript.count / 2 + 60), whole: true
        )
    }

    /// Command mode: apply a spoken instruction to selected text,
    /// or compose fresh text when nothing is selected.
    func command(instruction: String, selection: String?, model: String) async throws -> Result {
        if let selection, !selection.isEmpty {
            return try await chat(
                system: """
                You are a text editor. Apply the user's spoken instruction to the given text. \
                Keep the original language unless asked to translate. \
                Return ONLY the resulting text — no comments, no quotes, no explanations.
                """,
                user: "Instruction: \(instruction)\n\n<text>\n\(selection)\n</text>",
                model: model, whole: true
            )
        }
        return try await chat(
            system: """
            You write text on the user's behalf from a spoken instruction. \
            Match the requested tone; default to clear, natural, friendly-professional English. \
            Return ONLY the text to insert — no comments, no quotes, no explanations.
            """,
            user: "Instruction: \(instruction)",
            model: model, whole: true
        )
    }

    /// Installed model names, for the Settings picker.
    func listModels() async throws -> [String] {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/tags"))
        req.timeoutInterval = 5
        let (data, _) = try await URLSession.shared.data(for: req)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["models"] as? [[String: Any]] else { return [] }
        return models.compactMap { $0["name"] as? String }
    }
}
