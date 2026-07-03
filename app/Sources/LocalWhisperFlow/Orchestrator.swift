import AppKit
import Foundation

/// App status shown in the menu bar and dashboard.
enum LWFStatus: String {
    case startingServers = "Starting local AI servers…"
    case idle = "Ready — hold Right ⌥ or Right ⌃ to dictate"
    case recording = "Recording… release the key to finish"
    case transcribing = "Transcribing…"
    case cleaning = "Cleaning up…"
    case commanding = "Applying your command…"
    case injecting = "Inserting text…"
    case error = "Error"
}

/// Central state + the dictation pipeline:
/// hotkey → record → whisper-server → ollama cleanup → inject → history → coach.
@MainActor
final class Orchestrator: ObservableObject {
    static let shared = Orchestrator()

    @Published var status: LWFStatus = .startingServers {
        didSet { overlay.update(for: status) }
    }
    private let overlay = OverlayController()
    @Published var lastError: String?
    private var lastNudgeAt: Date?
    @Published var entries: [HistoryEntry] = []
    @Published var serversReady = false
    @Published var dashboardTab: Int = 0

    let settings = Settings.shared
    let servers = ServerManager()
    private let recorder = AudioRecorder()
    private let whisper = WhisperClient()
    private let ollama = OllamaClient()
    private let coach = CoachService()
    private let hotkey = HotkeyManager()
    private let stream = StreamManager()
    private(set) var history: HistoryStore?
    private(set) var learn: LearnStore?
    private(set) var listStore: ListStore?
    let reminder = ReminderScheduler()
    private var targetApp: String?

    /// Where dictation audio is kept (for pronunciation analysis).
    static var audioDir: URL {
        let dir = Settings.appSupportDir.appendingPathComponent("audio")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func boot() {
        do { history = try HistoryStore() } catch {
            lastError = "History DB failed: \(error.localizedDescription)"
        }
        learn = try? LearnStore()
        listStore = try? ListStore()
        refreshHistory()
        reminder.start(learn: learn)

        hotkey.onPress = { [weak self] in Task { @MainActor in self?.startDictation() } }
        hotkey.onRelease = { [weak self] command in
            Task { @MainActor in self?.finishDictation(command: command) }
        }
        hotkey.onToggle = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.status == .recording ? self.finishDictation(command: false) : self.startDictation()
            }
        }
        hotkey.start()
        stream.onPartial = { [weak self] partial in
            self?.overlay.setPartial(partial)
        }

        Task {
            if let err = await servers.ensureWhisperServer(
                modelPath: settings.whisperModelPath, prompt: settings.customVocabulary) {
                lastError = err
                status = .error
                return
            }
            if let err = await servers.ensureOllama() {
                lastError = err
                status = .error
                return
            }
            serversReady = true
            status = .idle
            Task { await ollama.warmUp(model: settings.ollamaModel) }
        }
    }

    func shutdown() {
        hotkey.stop()
        servers.shutdownSpawned()
    }

    func refreshHistory() {
        entries = history?.all() ?? []
    }

    // MARK: dictation pipeline

    private func startDictation() {
        guard serversReady, status == .idle else { return }
        targetApp = NSWorkspace.shared.frontmostApplication?.localizedName
        do {
            try recorder.start()
            status = .recording
            stream.start(modelsDir: settings.modelsDir) // live partials in the overlay
        } catch {
            fail("Mic: \(error.localizedDescription)")
        }
    }

    private func finishDictation(command: Bool) {
        guard status == .recording else { return }
        stream.stop()
        guard let (wav, _) = recorder.stop() else {
            status = .idle // too short — ignore silently
            return
        }
        Task { await process(wav: wav, command: command) }
    }

    private func process(wav: URL, command: Bool) async {
        do {
            status = .transcribing
            let stt = try await whisper.transcribe(wavFile: wav)
            guard !stt.text.isEmpty else {
                try? FileManager.default.removeItem(at: wav)
                status = .idle
                return
            }
            if command {
                try? FileManager.default.removeItem(at: wav)
                await runCommand(instruction: stt.text, sttSeconds: stt.seconds)
                return
            }

            // Deterministic dictation transforms (fixes, snippets, formatting).
            let text = DictationTransforms.apply(
                stt.text, replacements: settings.replacements,
                snippets: settings.snippets, formatting: settings.spokenFormatting)

            var cleaned: String?
            var llmSeconds = 0.0
            if settings.cleanupEnabled,
               (settings.fastShortDictation ? CleanupPolicy.shouldClean(text) : true) {
                status = .cleaning
                let c = try await ollama.cleanup(
                    transcript: text, model: settings.ollamaModel,
                    appName: targetApp, appStyle: settings.style(forApp: targetApp),
                    styleGuide: settings.styleGuide, smartLists: settings.smartLists,
                    preserveStructure: text.contains("\n"))
                cleaned = c.text
                llmSeconds = c.seconds
            }

            status = .injecting
            let toInsert = cleaned ?? text
            if let err = TextInjector.inject(toInsert) {
                lastError = err // still record history below
            } else {
                lastError = nil // clear stale errors once injection works again
            }

            // Keep the audio so pronunciation can be analyzed later.
            let audioURL = Self.audioDir.appendingPathComponent("\(UUID().uuidString).wav")
            try? FileManager.default.moveItem(at: wav, to: audioURL)

            let id = try history?.insert(
                raw: text, cleaned: cleaned, appName: targetApp,
                sttSeconds: stt.seconds, llmSeconds: llmSeconds, audioPath: audioURL.path
            )
            refreshHistory()
            status = .idle

            // Coach only understands English — skip for e.g. Ukrainian dictation.
            if settings.coachEnabled, let id, Self.isMostlyEnglish(text) {
                runCoach(id: id, transcript: text)
            }
        } catch {
            try? FileManager.default.removeItem(at: wav)
            fail(error.localizedDescription)
        }
    }

    /// Command mode: the spoken text is an INSTRUCTION applied to the current
    /// selection (copy → transform → paste-over), or composes fresh text.
    private func runCommand(instruction: String, sttSeconds: Double) async {
        do {
            status = .commanding
            let selection = TextInjector.copySelection()
            let result = try await ollama.command(
                instruction: instruction, selection: selection, model: settings.ollamaModel)

            status = .injecting
            if let err = TextInjector.inject(result.text) {
                lastError = err
            } else {
                lastError = nil
            }
            _ = try history?.insert(
                raw: "🗣 \(instruction)" + (selection.map { "\n[on selection: \($0.prefix(80))…]" } ?? ""),
                cleaned: result.text, appName: targetApp,
                sttSeconds: sttSeconds, llmSeconds: result.seconds, audioPath: nil
            )
            refreshHistory()
            status = .idle
        } catch {
            fail(error.localizedDescription)
        }
    }

    static func isMostlyEnglish(_ text: String) -> Bool {
        let scalars = text.unicodeScalars
        guard !scalars.isEmpty else { return true }
        let nonLatin = scalars.filter { $0.value >= 0x0370 }.count // Greek/Cyrillic/CJK…
        return nonLatin * 3 < scalars.count
    }

    /// Pronunciation analysis for one history entry (user-triggered; slow).
    @Published var pronInFlight: Set<Int64> = []
    func runPronunciation(entry: HistoryEntry) {
        guard let audioPath = entry.audioPath, !pronInFlight.contains(entry.id) else { return }
        pronInFlight.insert(entry.id)
        Task {
            defer { pronInFlight.remove(entry.id) }
            do {
                let (_, json) = try await PronunciationService().analyze(
                    audioPath: audioPath, transcript: entry.rawText,
                    model: settings.ollamaModel)
                try history?.updatePron(id: entry.id, pronJSON: json)
                refreshHistory()
            } catch {
                lastError = "Pronunciation: \(error.localizedDescription)"
            }
        }
    }

    /// Background language-coach pass; never blocks dictation.
    func runCoach(id: Int64, transcript: String) {
        Task {
            do {
                let (feedback, json, _) = try await coach.analyze(
                    transcript: transcript, model: settings.ollamaModel)
                try history?.updateCoach(id: id, coachJSON: json)
                learn?.recordVocab(from: feedback) // vocabulary grows automatically
                refreshHistory()

                // Real-time nudge: flash the top correction, throttled to 45s.
                if settings.nudgeEnabled, let nudge = NudgePicker.pick(feedback),
                   lastNudgeAt.map({ Date().timeIntervalSince($0) > 45 }) ?? true {
                    lastNudgeAt = Date()
                    overlay.showNudge(nudge)
                }
            } catch {
                // Coach failures are non-fatal; surface quietly.
                lastError = "Coach: \(error.localizedDescription)"
            }
        }
    }

    private func fail(_ message: String) {
        lastError = message
        status = .error
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if self?.status == .error { self?.status = .idle }
        }
    }
}
