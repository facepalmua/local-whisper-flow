import Foundation

/// Headless verification of every non-UI component:
///   servers → whisper STT → ollama cleanup → history insert → coach → history update
/// Run:  LocalWhisperFlow selftest /path/to/audio.wav
/// Exits 0 with a JSON report on success, 1 on any failure.
enum SelfTest {
    static func run(wavPath: String) async -> Int32 {
        var report: [String: Any] = [:]
        let settings = Settings.shared
        let servers = ServerManager()

        func fail(_ stage: String, _ message: String) -> Int32 {
            report["failed_stage"] = stage
            report["error"] = message
            print(jsonString(report))
            return 1
        }

        // Stage 1: servers
        if let err = await servers.ensureWhisperServer(modelPath: settings.whisperModelPath) {
            return fail("whisper-server", err)
        }
        if let err = await servers.ensureOllama() {
            return fail("ollama", err)
        }
        report["servers"] = "ok"

        // Stage 2: STT
        let wav = URL(fileURLWithPath: wavPath)
        guard FileManager.default.fileExists(atPath: wav.path) else {
            return fail("input", "no such file: \(wavPath)")
        }
        let stt: WhisperClient.Result
        do {
            stt = try await WhisperClient().transcribe(wavFile: wav)
        } catch { return fail("stt", error.localizedDescription) }
        guard !stt.text.isEmpty else { return fail("stt", "empty transcript") }
        report["raw"] = stt.text
        report["stt_seconds"] = round(stt.seconds * 100) / 100

        // Stage 3: cleanup
        let cleaned: OllamaClient.Result
        do {
            cleaned = try await OllamaClient().cleanup(transcript: stt.text, model: settings.ollamaModel)
        } catch { return fail("cleanup", error.localizedDescription) }
        guard !cleaned.text.isEmpty else { return fail("cleanup", "empty cleanup result") }
        report["cleaned"] = cleaned.text
        report["llm_seconds"] = round(cleaned.seconds * 100) / 100
        report["llm_model"] = settings.ollamaModel

        // Stage 4: history insert (temp DB so the test never pollutes real history)
        let tmpDB = FileManager.default.temporaryDirectory
            .appendingPathComponent("lwf-selftest-\(UUID().uuidString).sqlite").path
        let store: HistoryStore
        let rowID: Int64
        do {
            store = try HistoryStore(path: tmpDB)
            rowID = try store.insert(raw: stt.text, cleaned: cleaned.text, appName: "selftest",
                                     sttSeconds: stt.seconds, llmSeconds: cleaned.seconds, audioPath: nil)
        } catch { return fail("history-insert", error.localizedDescription) }
        guard store.all().count == 1 else { return fail("history-read", "expected 1 row") }
        report["history"] = "ok (row \(rowID))"

        // Stage 5: coach
        do {
            let (feedback, json, seconds) = try await CoachService()
                .analyze(transcript: stt.text, model: settings.ollamaModel)
            try store.updateCoach(id: rowID, coachJSON: json)
            guard store.all().first?.coachJSON != nil else {
                return fail("coach-persist", "coach JSON not stored")
            }
            report["coach_seconds"] = round(seconds * 100) / 100
            report["coach_grammar_findings"] = feedback.grammar.map {
                ["quote": $0.quote, "correction": $0.correction, "explanation": $0.explanation]
            }
            report["coach_word_choice_findings"] = feedback.word_choice.map {
                ["quote": $0.quote, "better": $0.better, "explanation": $0.explanation]
            }
            report["coach_praise"] = feedback.praise ?? ""
        } catch { return fail("coach", error.localizedDescription) }

        try? FileManager.default.removeItem(atPath: tmpDB)
        report["result"] = "ALL STAGES PASSED"
        print(jsonString(report))
        return 0
    }

    static func jsonString(_ dict: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}
