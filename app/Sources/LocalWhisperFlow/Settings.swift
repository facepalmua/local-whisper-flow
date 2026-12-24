import Foundation

/// UserDefaults-backed app settings, shown in SettingsView.
final class Settings: ObservableObject {
    static let shared = Settings()

    @Published var whisperModel: String {
        didSet { UserDefaults.standard.set(whisperModel, forKey: "whisperModel") }
    }
    @Published var ollamaModel: String {
        didSet { UserDefaults.standard.set(ollamaModel, forKey: "ollamaModel") }
    }
    @Published var cleanupEnabled: Bool {
        didSet { UserDefaults.standard.set(cleanupEnabled, forKey: "cleanupEnabled") }
    }
    @Published var coachEnabled: Bool {
        didSet { UserDefaults.standard.set(coachEnabled, forKey: "coachEnabled") }
    }
    /// Flash the top correction in the overlay right after dictation.
    @Published var nudgeEnabled: Bool {
        didSet { UserDefaults.standard.set(nudgeEnabled, forKey: "nudgeEnabled") }
    }
    /// Skip the LLM cleanup for short, clean utterances (faster paste).
    @Published var fastShortDictation: Bool {
        didSet { UserDefaults.standard.set(fastShortDictation, forKey: "fastShortDictation") }
    }
    /// "instant" | "balanced" | "polished" (see DictationSession.Speed)
    @Published var speed: String {
        didSet { UserDefaults.standard.set(speed, forKey: "speed") }
    }
    /// Type each phrase into the focused field while the user is still talking.
    @Published var liveTyping: Bool {
        didSet { UserDefaults.standard.set(liveTyping, forKey: "liveTyping") }
    }
    /// "system" | "light" | "dark"
    @Published var appearance: String {
        didSet { UserDefaults.standard.set(appearance, forKey: "appearance") }
    }
    /// XP per day the user aims for.
    @Published var dailyGoal: Int {
        didSet { UserDefaults.standard.set(dailyGoal, forKey: "dailyGoal") }
    }
    /// Names and their usual mishearings (App Support/glossary.json).
    @Published var glossary: Glossary {
        didSet { if glossary.terms != oldValue.terms { glossary.save() } }
    }

    /// Names, replacements and spoken punctuation applied to raw speech.
    func dictated(_ text: String) -> String {
        DictationTransforms.apply(glossary.correct(text), replacements: replacements, snippets: snippets, formatting: spokenFormatting, trim: false)
    }

    func whisperPrompt(previous: String = "") -> String {
        // The prompt is English; for other languages it would bias the output.
        language == "uk" ? String(previous.suffix(160)) : glossary.whisperPrompt(extra: customVocabulary, previous: previous)
    }

    /// "rightOption" (hold) | "shiftCapsLock" (toggle) | "both"
    @Published var hotkeyMode: String {
        didSet { UserDefaults.standard.set(hotkeyMode, forKey: "hotkeyMode") }
    }
    /// Names/terms whisper should recognize (passed as its initial prompt).
    @Published var customVocabulary: String {
        didSet { UserDefaults.standard.set(customVocabulary, forKey: "customVocabulary") }
    }
    /// Topics the user wants the quiz to focus on.
    @Published var focusTopics: String {
        didSet { UserDefaults.standard.set(focusTopics, forKey: "focusTopics") }
    }
    /// Whisper language: "en", "auto" (detect), or a code like "uk".
    @Published var language: String {
        didSet { UserDefaults.standard.set(language, forKey: "language") }
    }
    /// The user's personal writing style, always applied to cleanup.
    @Published var styleGuide: String {
        didSet { UserDefaults.standard.set(styleGuide, forKey: "styleGuide") }
    }
    /// Format dictated enumerations as Markdown bullet lists.
    @Published var smartLists: Bool {
        didSet { UserDefaults.standard.set(smartLists, forKey: "smartLists") }
    }
    /// Practice reminders (the "push me" modal).
    @Published var practiceRemindersEnabled: Bool {
        didSet { UserDefaults.standard.set(practiceRemindersEnabled, forKey: "practiceRemindersEnabled") }
    }
    @Published var practiceReminderHours: Double {
        didSet { UserDefaults.standard.set(practiceReminderHours, forKey: "practiceReminderHours") }
    }
    /// Which engine powers learning intelligence (lessons/quiz/coach).
    /// "claude" = user's Claude Code Max subscription via headless CLI. Never an API key.
    @Published var learningEngine: String {
        didSet { UserDefaults.standard.set(learningEngine, forKey: "learningEngine") }
    }
    /// App-wide type scale: 1.0 Comfortable, 1.15 Large (default), 1.3 XL.
    @Published var uiScale: Double {
        didSet { UserDefaults.standard.set(uiScale, forKey: "uiScale") }
    }
    /// Always-applied text fixes: misheard phrase → correction.
    @Published var replacements: [String: String] {
        didSet {
            if let data = try? JSONEncoder().encode(replacements) {
                UserDefaults.standard.set(String(data: data, encoding: .utf8), forKey: "replacements")
            }
        }
    }
    /// Trigger phrase → expansion.
    @Published var snippets: [String: String] {
        didSet {
            if let data = try? JSONEncoder().encode(snippets) {
                UserDefaults.standard.set(String(data: data, encoding: .utf8), forKey: "snippets")
            }
        }
    }
    /// Honor spoken structural commands ("new line", "bullet point", …).
    @Published var spokenFormatting: Bool {
        didSet { UserDefaults.standard.set(spokenFormatting, forKey: "spokenFormatting") }
    }
    /// Per-app tone rules: app name → style instruction.
    @Published var appStyles: [String: String] {
        didSet {
            if let data = try? JSONEncoder().encode(appStyles) {
                UserDefaults.standard.set(String(data: data, encoding: .utf8), forKey: "appStyles")
            }
        }
    }

    /// Style instruction for the frontmost app (exact match, then substring).
    func style(forApp app: String?) -> String? {
        guard let app else { return nil }
        if let exact = appStyles[app] { return exact }
        return appStyles.first { app.localizedCaseInsensitiveContains($0.key) }?.value
    }

    /// Directory that holds ggml-*.bin whisper models.
    var modelsDir: URL {
        if let custom = UserDefaults.standard.string(forKey: "modelsDir") {
            return URL(fileURLWithPath: custom)
        }
        return Self.appSupportDir.appendingPathComponent("models")
    }

    static var appSupportDir: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LocalWhisperFlow")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var whisperModelPath: URL {
        // English-only models carry the .en suffix; large-v3-turbo is multilingual.
        let file = whisperModel.hasPrefix("large")
            ? "ggml-\(whisperModel).bin"
            : "ggml-\(whisperModel).en.bin"
        return modelsDir.appendingPathComponent(file)
    }

    private init() {
        let d = UserDefaults.standard
        whisperModel = d.string(forKey: "whisperModel") ?? "large-v3-turbo"
        ollamaModel = d.string(forKey: "ollamaModel") ?? "gemma2:9b"
        cleanupEnabled = d.object(forKey: "cleanupEnabled") as? Bool ?? true
        coachEnabled = d.object(forKey: "coachEnabled") as? Bool ?? true
        nudgeEnabled = d.object(forKey: "nudgeEnabled") as? Bool ?? true
        fastShortDictation = d.object(forKey: "fastShortDictation") as? Bool ?? true
        speed = d.string(forKey: "speed") ?? "balanced"
        liveTyping = d.object(forKey: "liveTyping") as? Bool ?? true
        appearance = d.string(forKey: "appearance") ?? "system"
        dailyGoal = d.object(forKey: "dailyGoal") as? Int ?? 30
        glossary = Glossary.load()
        hotkeyMode = d.string(forKey: "hotkeyMode") ?? "both"
        customVocabulary = d.string(forKey: "customVocabulary")
            ?? "Ollama, qwen, Gemma, Whisper, Wispr Flow, LocalWhisperFlow, Clixsy, SEO, WordPress, Basecamp, SwiftUI"
        focusTopics = d.string(forKey: "focusTopics")
            ?? "conditional sentences, business English vocabulary"
        language = d.string(forKey: "language") ?? "en"
        smartLists = d.object(forKey: "smartLists") as? Bool ?? true
        practiceRemindersEnabled = d.object(forKey: "practiceRemindersEnabled") as? Bool ?? true
        practiceReminderHours = d.object(forKey: "practiceReminderHours") as? Double ?? 2
        learningEngine = d.string(forKey: "learningEngine") ?? "ollama"
        uiScale = d.object(forKey: "uiScale") as? Double ?? 1.15
        styleGuide = d.string(forKey: "styleGuide") ?? ""
        spokenFormatting = d.object(forKey: "spokenFormatting") as? Bool ?? true
        func decodeMap(_ key: String) -> [String: String] {
            guard let raw = d.string(forKey: key), let data = raw.data(using: .utf8),
                  let m = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
            return m
        }
        replacements = decodeMap("replacements")
        snippets = decodeMap("snippets")
        if let raw = d.string(forKey: "appStyles"),
           let data = raw.data(using: .utf8),
           let dict = try? JSONDecoder().decode([String: String].self, from: data) {
            appStyles = dict
        } else {
            appStyles = [
                "Slack": "casual and friendly, contractions are fine, short sentences",
                "Mail": "professional and polite business email tone",
                "Basecamp": "professional but warm, clear and structured",
            ]
        }
    }
}
