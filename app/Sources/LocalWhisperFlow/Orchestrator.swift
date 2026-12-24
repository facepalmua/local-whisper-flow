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
    @Published var dashboardTab: Int = Tab.today

    let settings = Settings.shared
    let servers = ServerManager()
    private let recorder = AudioRecorder()
    private let whisper = WhisperClient()
    private let ollama = OllamaClient()
    private let coach = CoachService()
    private let hotkey = HotkeyManager()
    private(set) var history: HistoryStore?
    private(set) var learn: LearnStore?
    private(set) var course: CourseStore?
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
        course = try? CourseStore()
        listStore = try? ListStore()
        refreshHistory()
        reminder.start(learn: learn)

        hotkey.onPress = { [weak self] in Task { @MainActor in self?.keyDown() } }
        hotkey.onRelease = { [weak self] command in Task { @MainActor in self?.keyUp(command: command) } }
        hotkey.onToggle = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.status == .recording ? self.finishDictation(command: false) : self.startDictation()
            }
        }
        hotkey.start()

        recorder.onLost = { [weak self] in
            MainActor.assumeIsolated {
                self?.micNote = "The microphone was disconnected. The words before that are kept."
                self?.finishDictation(command: false)
            }
        }
        Task { await startServers() }
    }

    private var micNote: String?
    private var startingServers = false
    private var startProblem: String?

    /// Speech-to-text is all that dictation needs. The cleanup model may come later or
    /// not at all: the text is then tidied without it.
    private func startServers() async {
        guard !startingServers else { return }
        startingServers = true
        defer { startingServers = false }
        status = .startingServers
        if let err = await reviveWhisper() {
            startProblem = err + " — press the dictation key to try again."
            lastError = startProblem
            status = .error
            return
        }
        serversReady = true
        if lastError == startProblem { lastError = nil }
        status = .idle
        Task { await whisper.warmUp() }
        Task {
            if let err = await servers.ensureOllama() { lastError = err + ". Dictation works, without the cleanup." } else {
                await ollama.warmUp(model: settings.ollamaModel)
            }
        }
    }

    private func reviveWhisper() async -> String? {
        await servers.ensureWhisperServer(modelPath: settings.whisperModelPath, prompt: settings.customVocabulary)
    }

    func shutdown() {
        hotkey.stop()
        servers.shutdownSpawned()
    }

    func refreshHistory() {
        entries = history?.all() ?? []
    }

    // MARK: dictation pipeline

    /// The recording in progress: phrases, live words, and what was typed so far.
    private var live: LiveDictation?
    private var liveTimer: Timer?
    private var typedLive = ""          // text already typed into the target app
    private var liveBroken = false      // the user clicked, typed or switched apps: hands off their cursor
    private var wordsDone: Date?        // when the last spoken word was typed
    private var finishing: DictationSession?
    private var next: Next?             // the key went down while the last text was still being worked on
    private struct Next {
        let app: NSRunningApplication?
        var started = Date()
        var released: Release?      // the key is up again
        struct Release { let command: Bool, samples: Int, app: pid_t? }
    }
    private var releasePid: pid_t?      // the app in front when the key was released
    private var inputMonitor: Any?
    private var targetPid: pid_t?
    private var lastActivity = Date.distantPast
    /// Audio of a dictation that failed, so it can be retried instead of lost.
    @Published private(set) var failedAudio: URL?

    // Double-tap the dictation key for hands-free; one more tap stops.
    private var handsFree = false
    private var pressedAt = Date.distantPast
    private var tappedAt = Date.distantPast

    private func keyDown() {
        if handsFree {
            handsFree = false
            finishDictation(command: false)
            pressedAt = .distantPast
            return
        }
        let now = Date()
        handsFree = now.timeIntervalSince(tappedAt) < 0.45
        pressedAt = now
        startDictation()
        if status != .recording, next == nil { handsFree = false }
    }

    private func keyUp(command: Bool) {
        guard !handsFree, pressedAt != .distantPast else { return }
        tappedAt = Date().timeIntervalSince(pressedAt) < 0.3 ? Date() : .distantPast
        finishDictation(command: command)
    }

    private func startDictation() {
        guard serversReady else {
            overlay.showNote("Not ready yet: the speech engine is starting")
            Task { await startServers() }
            return
        }
        // An old error message must not swallow new words.
        guard status == .idle || status == .error else {
            guard status != .recording else { return }
            // Speaking again matters more than polishing the last text. Listen right away;
            // the words are worked on as soon as the last ones are in place.
            do { try recorder.start() } catch { return }
            next = Next(app: NSWorkspace.shared.frontmostApplication)
            finishing?.hurry()
            return
        }
        let front = next?.app ?? NSWorkspace.shared.frontmostApplication
        let released = next?.released
        next = nil
        coachJob?.cancel()      // it would keep the cleanup waiting; it runs again later
        targetApp = front?.localizedName
        targetPid = front?.processIdentifier
        typedLive = ""
        wordsDone = nil
        liveBroken = false
        let live = LiveDictation(session: makeSession(), transcribe: liveTranscribe())
        live.onText = { [weak self] in self?.heard($0, preview: $1) }
        self.live = live
        recorder.onLevel = { [weak self] level in
            DispatchQueue.main.async { self?.overlay.setLevel(level) }
        }
        do {
            try recorder.start()
        } catch {
            self.live = nil
            fail("Mic: \(error.localizedDescription)")
            return
        }
        status = .recording
        // After a quiet spell, wake both models while the user is still talking.
        if Date().timeIntervalSince(lastActivity) > 120 {
            Task { await whisper.warmUp() }
            if settings.cleanupEnabled { Task { await ollama.warmUp(model: settings.ollamaModel) } }
        }
        inputMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != TextInjector.eventMark else { return }
            MainActor.assumeIsolated {
                self?.liveBroken = true
                self?.finishing?.hurry()    // no correction any more, so nothing to wait for
            }
        }
        let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.status == .recording else { return }
                self.live?.tick(self.recorder.snapshot())
            }
        }
        RunLoop.main.add(timer, forMode: .common)   // keeps going while a menu is open
        liveTimer = timer
        if let released { finishDictation(command: released.command, earlier: released) }     // spoken and done meanwhile
    }

    /// The last text is in place: go on with words that were spoken meanwhile.
    private func afterProcessing() {
        stopWatchingInput()
        finishing = nil
        if next != nil { startDictation() }
    }

    /// One quick pass over the phrase being spoken.
    func liveTranscribe() -> LiveDictation.Transcribe {
        let s = settings, whisper = whisper
        return { samples, previous in
            s.dictated(try await whisper.transcribe(samples: samples, prompt: s.whisperPrompt(previous: previous)).text)
        }
    }

    /// The speech pipeline with the user's settings (also used by `pipetest`).
    func makeSession(appName: String? = nil) -> DictationSession {
        let s = settings, whisper = whisper, ollama = ollama
        let app = appName ?? targetApp
        let style = s.style(forApp: app)
        let names = s.glossary.terms.prefix(25).map(\.term)
        return DictationSession(
            speed: DictationSession.Speed(rawValue: s.speed) ?? .balanced, budget: 1.5,
            transcribe: { samples, previous in
                let r = try await ServerManager.recovering {
                    try await whisper.transcribe(samples: samples, prompt: s.whisperPrompt(previous: previous))
                } revive: { [weak self] in await self?.reviveWhisper() == nil }
                return (r.text, r.seconds)
            },
            fix: s.dictated, skipShort: s.fastShortDictation,
            clean: s.cleanupEnabled ? { text in
                let r = try await ollama.cleanup(
                    transcript: text, model: s.ollamaModel, appName: app, appStyle: style,
                    styleGuide: s.styleGuide, preserveStructure: text.contains("\n"),
                    names: names, fragment: true)
                return (r.text, r.seconds)
            } : nil)
    }

    /// New words: show them in the pill, and type the certain ones at the cursor.
    private func heard(_ certain: String, preview: String) {
        guard [.recording, .transcribing, .cleaning].contains(status) else { return }
        overlay.setPartial(preview)
        // Command mode is only an instruction, so nothing may be typed for it.
        guard settings.liveTyping, !hotkey.commandArmed, !liveBroken, !certain.contains("\n"), certain.count > typedLive.count else { return }
        guard inTargetApp, targetPid != ProcessInfo.processInfo.processIdentifier else { liveBroken = true; return }
        if let err = TextInjector.type(String(certain.dropFirst(typedLive.count))) {
            lastError = err
            liveBroken = true
        } else {
            typedLive = certain
            if status != .recording { wordsDone = Date(); status = .cleaning }
        }
    }

    private var inTargetApp: Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPid }

    /// May the typed words be corrected? Only if nothing else happened at the cursor.
    private var canRevise: Bool { canRevise(checkText: true) }
    private func canRevise(checkText: Bool) -> Bool {
        !liveBroken && inTargetApp && typedLive.count <= 1500 && (!checkText || TextInjector.isBeforeCursor(typedLive) != false)
    }

    /// `earlier`: the key was released while the last text was still being worked on.
    private func finishDictation(command: Bool, earlier: Next.Release? = nil) {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard status == .recording else {
            if let n = next, Date().timeIntervalSince(n.started) < 0.3 {
                next = nil              // a tap, not speech
                recorder.discard()
            } else {
                next?.released = .init(command: command, samples: recorder.snapshot().count, app: front)
            }
            return
        }
        let released = Date()
        liveTimer?.invalidate()
        let samples = Array(recorder.snapshot().prefix(earlier?.samples ?? .max))
        let wav = recorder.stop()?.url
        // No file (full disk) is no reason to drop the words: they are in memory.
        guard wav != nil || samples.count >= 4800, let live else {
            stopWatchingInput()
            status = .idle // too short — ignore silently
            return
        }
        self.live = nil
        releasePid = earlier.map(\.app) ?? front
        lastActivity = Date()
        status = .transcribing
        if command { live.onText = nil }        // an instruction: nothing more may be typed
        // With the words already in place the correction can take its time.
        live.session.patience = { [weak self] in
            guard let self, !typedLive.isEmpty else { return 1.5 }
            return liveBroken ? 0 : 5
        }
        finishing = command ? nil : live.session
        live.stop(samples)
        Task {
            await process(live: live, wav: wav, command: command, released: released)
            afterProcessing()
        }
    }

    private func stopWatchingInput() {
        if let m = inputMonitor { NSEvent.removeMonitor(m) }
        inputMonitor = nil
    }

    /// Run a saved recording again after a failure.
    func retryFailed() {
        guard let wav = failedAudio, status == .idle, let samples = try? AudioRecorder.readWAV(wav) else { return }
        failedAudio = nil
        typedLive = ""
        liveBroken = true
        let live = LiveDictation(session: makeSession(), transcribe: liveTranscribe())
        live.stop(samples)
        status = .transcribing
        Task {
            // The menu is in front, and some of the words may have been typed before the
            // failure: the clipboard is the only safe place.
            await process(live: live, wav: wav, command: false, released: Date(), retry: true)
            afterProcessing()
        }
    }

    private func process(live: LiveDictation, wav: URL?, command: Bool, released: Date, retry: Bool = false) async {
        do {
            if command {
                let out = try await live.session.finish()
                // Shift came late and some words were typed: take them back first.
                if !typedLive.isEmpty, canRevise { _ = await TextInjector.apply((typedLive.count, "")) { canRevise(checkText: false) } }
                if let wav { try? FileManager.default.removeItem(at: wav) }
                guard !out.raw.isEmpty else { status = .idle; return }
                await runCommand(instruction: out.raw, sttSeconds: out.sttSeconds)
                return
            }
            let out = try await live.session.finish()
            guard !out.raw.isEmpty else {
                if !typedLive.isEmpty, canRevise { _ = await TextInjector.apply((typedLive.count, "")) { canRevise(checkText: false) } }
                if let wav { try? FileManager.default.removeItem(at: wav) }
                status = .idle
                overlay.showNote("Heard no words. Is the microphone close enough?")   // not "Done"
                return
            }
            var text = out.text.trimmingCharacters(in: .whitespacesAndNewlines)
            var llmSeconds = out.llmSeconds
            // A list has to be formatted as a whole (possible only if the typed words can be replaced).
            if settings.smartLists, settings.cleanupEnabled, settings.speed != "instant", next == nil, typedLive.isEmpty || canRevise,
               DictationSession.looksLikeList(out.raw) {
                status = .cleaning
                // Not for ever: with a stuck model the app would ignore the key for minutes.
                if let r = await live.session.bounded(settings.speed == "polished" ? 60 : 12, { [self] in
                    try await ollama.cleanup(
                        transcript: out.raw, model: settings.ollamaModel, appName: targetApp,
                        appStyle: settings.style(forApp: targetApp), styleGuide: settings.styleGuide,
                        smartLists: true, preserveStructure: out.raw.contains("\n"))
                }),
                   QuickPolish.isPlausible(r.text, for: out.raw) {
                    text = settings.glossary.correct(r.text)
                    llmSeconds += r.seconds
                }
            }

            status = .injecting
            var problem: String?, note = micNote
            micNote = nil
            let sameApp = !retry && NSWorkspace.shared.frontmostApplication?.processIdentifier == (typedLive.isEmpty ? releasePid : targetPid)
            switch Delivery.plan(typed: typedLive, spoken: live.transcript.full, final: text, sameApp: sameApp, canRevise: sameApp && canRevise) {
            case .paste(let t), .append(let t):
                problem = TextInjector.inject(t)
            case .revise:
                // Turn the live words into the cleaned-up text.
                switch await TextInjector.apply(TextInjector.edit(from: typedLive, to: text), allowed: { canRevise(checkText: false) }) {
                case .done: break
                case .failed(let why): problem = why
                case .interrupted:
                    TextInjector.leaveOnClipboard(text)
                    note = "Correction stopped. The full text is copied: ⌘V"
                }
            case .hold(let t):
                TextInjector.leaveOnClipboard(t)
                note = retry ? "Your words are copied: ⌘V" : "You switched apps. The text is copied: ⌘V"
            case .nothing: break
            }
            lastError = problem // history is still recorded below
            // Words typed live: the wait ends with the last word, not with the correction.
            let complete = typedLive == live.transcript.full ? max(wordsDone ?? released, released) : Date()
            let wait = complete.timeIntervalSince(released)

            // Keep the audio so pronunciation can be analyzed later.
            let audioURL = Self.audioDir.appendingPathComponent("\(UUID().uuidString).wav")
            let kept = wav.map { (try? FileManager.default.moveItem(at: $0, to: audioURL)) != nil } ?? false

            var id: Int64?
            do {
                id = try history?.insert(
                    raw: out.raw, cleaned: text == out.raw ? nil : text, appName: targetApp,
                    sttSeconds: out.sttSeconds, llmSeconds: llmSeconds, audioPath: kept ? audioURL.path : nil,
                    waitSeconds: wait
                )
            } catch { lastError = "The text is in place, but not in History: \(error.localizedDescription)" }
            refreshHistory()
            status = .idle
            if let note { overlay.showNote(note) }

            // Coach only understands English — skip for e.g. Ukrainian dictation.
            if settings.coachEnabled, let id, Self.isMostlyEnglish(out.raw) {
                runCoach(id: id, transcript: out.raw)
            }
        } catch {
            // Never lose what was said: keep the audio and offer a retry.
            let kept = Self.audioDir.appendingPathComponent("failed-\(UUID().uuidString).wav")
            failedAudio = wav.flatMap { (try? FileManager.default.moveItem(at: $0, to: kept)) != nil ? kept : nil }
            fail(error.localizedDescription + (failedAudio == nil ? "" : " — your recording is saved; choose Retry in the menu bar."))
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
            let sameApp = NSWorkspace.shared.frontmostApplication?.processIdentifier == releasePid
            if sameApp { lastError = TextInjector.inject(result.text) } else { TextInjector.leaveOnClipboard(result.text) }
            _ = try? history?.insert(
                raw: "🗣 \(instruction)" + (selection.map { "\n[on selection: \($0.prefix(80))…]" } ?? ""),
                cleaned: result.text, appName: targetApp,
                sttSeconds: sttSeconds, llmSeconds: result.seconds, audioPath: nil
            )
            refreshHistory()
            status = .idle
            if !sameApp { overlay.showNote("You switched apps. The result is copied: ⌘V") }
        } catch {
            // The selection is untouched; keep the instruction, so it need not be spoken again.
            TextInjector.returnClipboard()
            _ = try? history?.insert(raw: "🗣 \(instruction)", cleaned: nil, appName: targetApp,
                                     sttSeconds: sttSeconds, llmSeconds: 0, audioPath: nil)
            refreshHistory()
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

    private var coachQueue: [(id: Int64, transcript: String)] = []
    private var coachRunning = false
    private var coachJob: Task<(CoachService.Feedback, String, Double), Error>?

    /// Background language-coach pass; never blocks dictation. One at a time, and it
    /// gives way: it shares the GPU, so the next dictation cancels it and it runs again later.
    func runCoach(id: Int64, transcript: String) {
        coachQueue.append((id, transcript))
        guard !coachRunning else { return }
        coachRunning = true
        Task {
            defer { coachRunning = false }
            while let item = coachQueue.first {
                while status != .idle { try? await Task.sleep(nanoseconds: 1_000_000_000) }
                let job = Task { try await coach.analyze(transcript: item.transcript, model: settings.ollamaModel) }
                // The subscription engine doesn't use the GPU, so it may finish.
                coachJob = settings.learningEngine == "claude" ? nil : job
                let result = await job.result
                coachJob = nil
                if job.isCancelled { continue }
                coachQueue.removeFirst()
                do {
                    let (feedback, json, _) = try result.get()
                    try history?.updateCoach(id: item.id, coachJSON: json)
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
    }

    private func fail(_ message: String) {
        lastError = message
        status = .error
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if self?.status == .error { self?.status = .idle }
        }
    }
}
