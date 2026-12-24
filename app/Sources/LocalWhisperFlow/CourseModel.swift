import AVFoundation
import Foundation
import SwiftUI

/// Sidebar sections. Raw values are what `Orchestrator.dashboardTab` stores.
enum Tab {
    static let today = 0, practice = 1, progress = 2, history = 3, lists = 4, settings = 5
    static let all: [(id: Int, title: String, icon: String)] = [
        (today, "Today", "house.fill"), (practice, "Practice", "dumbbell.fill"),
        (progress, "My plan", "chart.line.uptrend.xyaxis"), (history, "History", "clock.arrow.circlepath"),
        (lists, "Lists", "list.bullet"), (settings, "Settings", "gearshape.fill"),
    ]
}

/// Everything the learning screens show, refreshed after each lesson.
@MainActor
final class CourseModel: ObservableObject {
    static let shared = CourseModel()

    @Published private(set) var course: Course?
    @Published private(set) var plan: PersonalPlan?
    @Published private(set) var mistakes: Course?
    @Published private(set) var done: [String: Int] = [:]
    @Published private(set) var week: [Int] = Array(repeating: 0, count: 7)
    @Published private(set) var totalXP = 0
    @Published private(set) var streak = 0
    @Published private(set) var talks: [CourseStore.Talk] = []
    @Published private(set) var dueCards = 0

    let store: CourseStore?
    let learn: LearnStore?

    init(store: CourseStore? = try? CourseStore(), learn: LearnStore? = try? LearnStore()) {
        self.store = store
        self.learn = learn
        plan = PersonalPlan.load()
        mistakes = Course.personal()
        course = Course.load()?.ordered(by: plan)
        // The user's own mistakes come first.
        if let own = mistakes?.units { course?.units.insert(contentsOf: own, at: 0) }
        refresh()
    }

    var today: Int { week.last ?? 0 }
    var level: Int { totalXP / 100 + 1 }
    var next: Course.Position? { course?.next(done: Set(done.keys)) }

    func refresh() {
        guard let store else { return }
        done = store.done()
        week = store.dailyXP()
        totalXP = store.totalXP()
        streak = CourseStore.streak(store.xpDates() + (learn?.practiceDates() ?? []))
        talks = store.talks()
        dueCards = learn?.dueCount() ?? 0
    }

    /// First unfinished lesson of a unit, or the first one again when all are done.
    func nextLesson(in unit: CourseUnit) -> CourseLesson? { unit.lessons.first { done[$0.id] == nil } ?? unit.lessons.first }

    /// Next lesson, finished lessons and the first lesson of every unit are open.
    func isOpen(_ p: Course.Position) -> Bool {
        guard let c = course else { return false }
        return p.lesson == 0 || p == next || done[c.units[p.unit].lessons[p.lesson].id] != nil
            || done[c.units[p.unit].lessons[p.lesson - 1].id] != nil
    }

    /// 10 XP for finishing plus up to 5 for accuracy.
    static func xp(score: Int) -> Int { 10 + max(0, score - 50) / 10 }

    func finish(lesson: CourseLesson, score: Int) {
        store?.complete(lesson: lesson.id, score: score, xp: Self.xp(score: score))
        learn?.logPractice(kind: "course")
        refresh()
    }

    /// A mistake in a lesson comes back later as a spaced-repetition card.
    func remember(_ e: Exercise, unit: CourseUnit) {
        _ = learn?.add(front: e.cardFront, back: e.sentence, explanation: e.why, topic: "course:\(unit.id)")
    }

    func logTalk(_ m: SpeechMetrics) {
        store?.logTalk(m)
        store?.addXP(15, source: "talk")
        learn?.logPractice(kind: "talk")
        refresh()
    }
}

/// Speaks model sentences with the best installed English voice.
@MainActor
final class Speaker {
    static let shared = Speaker()
    private let synth = AVSpeechSynthesizer()
    private lazy var voice: AVSpeechSynthesisVoice? = {
        let us = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "en-US" }
        return us.filter { $0.quality != .default }.max { $0.quality.rawValue < $1.quality.rawValue }
            ?? AVSpeechSynthesisVoice(language: "en-US")
    }()

    func say(_ text: String, slow: Bool = false) {
        synth.stopSpeaking(at: .immediate)
        let u = AVSpeechUtterance(string: text)
        u.voice = voice
        u.rate = AVSpeechUtteranceDefaultSpeechRate * (slow ? 0.72 : 0.95)
        synth.speak(u)
    }
    func stop() { synth.stopSpeaking(at: .immediate) }
}

/// Records a short clip and returns the raw words. Shared by speaking exercises,
/// the talk check and the mic button on text fields.
@MainActor
final class VoiceInput: ObservableObject {
    enum Phase: Equatable { case idle, recording, thinking }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var level: Float = 0
    @Published var problem: String?
    private let recorder = AudioRecorder()

    func start() {
        guard phase == .idle else { return }
        guard Orchestrator.shared.status != .recording else { problem = "Finish your dictation first."; return }
        Speaker.shared.stop()
        problem = nil
        recorder.onLevel = { [weak self] l in DispatchQueue.main.async { self?.level = l } }
        do { try recorder.start(); phase = .recording } catch { problem = "Microphone: \(error.localizedDescription)" }
    }

    /// nil when nothing usable was heard.
    func stop(prompt: String? = nil) async -> (text: String, seconds: Double)? {
        guard phase == .recording else { return nil }
        level = 0
        guard let (wav, seconds) = recorder.stop() else {
            phase = .idle
            problem = "That was very short. Try again."
            return nil
        }
        phase = .thinking
        defer { phase = .idle; try? FileManager.default.removeItem(at: wav) }
        do {
            let r = try await WhisperClient().transcribe(wavFile: wav, prompt: prompt)
            guard !QuickPolish.isHallucination(r.text, voicedSeconds: seconds < 1 ? 0 : 1) else {
                problem = "I didn't hear any words. Try again a little louder."
                return nil
            }
            return (r.text, seconds)
        } catch {
            problem = "Speech recognition isn't answering. Check that the menu bar says Ready."
            return nil
        }
    }

    func cancel() {
        if phase == .recording, let (wav, _) = recorder.stop() { try? FileManager.default.removeItem(at: wav) }
        phase = .idle
        level = 0
    }
}
