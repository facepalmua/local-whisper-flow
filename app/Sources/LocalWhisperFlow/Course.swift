import Foundation

/// The English course: units → short lessons → exercises. Loaded from JSON, so the
/// content can change without touching code. A private `plan.json` in App Support
/// adds the user's own numbers and quotes on top of the bundled course.
struct Course: Codable {
    var title: String
    var units: [CourseUnit]

    struct Position: Equatable { let unit: Int; let lesson: Int }

    var lessons: [CourseLesson] { units.flatMap(\.lessons) }

    static func load() -> Course? {
        for url in [Settings.appSupportDir.appendingPathComponent("course.json"),
                    Bundle.main.url(forResource: "course", withExtension: "json"),
                    // `swift build` binaries (tests, snapshots) read the repo copy.
                    URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                        .appendingPathComponent("../../Resources/course.json").standardizedFileURL].compactMap({ $0 }) {
            if let d = try? Data(contentsOf: url), let c = try? JSONDecoder().decode(Course.self, from: d) { return c }
        }
        return nil
    }

    /// Lessons made from the user's own mistakes. Private: lives in App Support only.
    static var personalURL: URL { Settings.appSupportDir.appendingPathComponent("my-mistakes.json") }
    static func personal(from url: URL = personalURL) -> Course? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Course.self, from: d)
    }

    /// A personal plan decides which unit comes first; units it omits go last.
    func ordered(by plan: PersonalPlan?) -> Course {
        guard let order = plan?.weeks.flatMap(\.units) else { return self }
        var c = self
        c.units = order.compactMap { id in units.first { $0.id == id } } + units.filter { !order.contains($0.id) }
        return c
    }

    /// First lesson not finished yet; nil when the whole course is done.
    func next(done: Set<String>) -> Position? {
        for (u, unit) in units.enumerated() {
            for (l, lesson) in unit.lessons.enumerated() where !done.contains(lesson.id) { return Position(unit: u, lesson: l) }
        }
        return nil
    }
}

struct CourseUnit: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let goal: String
    let icon: String        // SF Symbol
    let color: String       // palette name, see Theme.unit(_:)
    let rule: String
    let examples: [Pair]
    let lessons: [CourseLesson]
    var count: String?      // personal units: how often the mistake was heard

    struct Pair: Codable, Hashable { let said: String; let better: String }
}

struct CourseLesson: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let exercises: [Exercise]
}

struct Exercise: Codable, Hashable, Identifiable {
    enum Kind: String, Codable { case choose, fix, build, listen, speak }
    var id: String { kind.rawValue + prompt + answer }
    let kind: Kind
    let prompt: String              // sentence with ___, the wrong sentence, or a cue
    let answer: String
    var options: [String]?          // choose
    var extra: [String]?            // build: words that don't belong
    var accept: [String]?           // other correct answers
    let why: String

    var instruction: String {
        switch kind {
        case .choose: "Choose the right words"
        case .fix: "Make this sentence correct"
        case .build: "Put the words in order"
        case .listen: "Type what you hear"
        case .speak: "Say this out loud"
        }
    }

    /// The full correct sentence, used for audio and as the review card's back.
    var sentence: String { kind == .choose ? prompt.replacingOccurrences(of: "___", with: answer) : answer }
    /// Review card front: the learner's side of the pair.
    var cardFront: String { kind == .fix ? prompt : kind == .choose ? prompt : "Say it correctly: \(why)" }
}

/// Deterministic marking: no model, so feedback is instant and always the same.
enum AnswerCheck {
    private static let contractions = [
        "i'm": "i am", "you're": "you are", "we're": "we are", "they're": "they are", "it's": "it is", "he's": "he is",
        "she's": "she is", "that's": "that is", "there's": "there is", "what's": "what is", "don't": "do not",
        "doesn't": "does not", "didn't": "did not", "can't": "cannot", "won't": "will not", "isn't": "is not",
        "aren't": "are not", "wasn't": "was not", "weren't": "were not", "haven't": "have not", "hasn't": "has not",
        "shouldn't": "should not", "wouldn't": "would not", "couldn't": "could not", "i'll": "i will", "we'll": "we will",
        "you'll": "you will", "it'll": "it will", "they'll": "they will", "i've": "i have", "we've": "we have",
        "they've": "they have", "you've": "you have", "let's": "let us", "i'd": "i would", "we'd": "we would",
    ]

    static func normalize(_ s: String) -> [String] {
        s.lowercased().replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "can not", with: "cannot").replacingOccurrences(of: "-", with: "")
            .components(separatedBy: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789'").inverted)
            .filter { !$0.isEmpty }
            .flatMap { (contractions[$0] ?? $0).components(separatedBy: " ") }
    }

    static func isCorrect(_ given: String, for e: Exercise) -> Bool {
        let g = normalize(given)
        return ([e.answer] + (e.accept ?? [])).contains { normalize($0) == g }
    }

    /// Spoken answers: 0…100, in order, so "why we can't" does not pass for "why can't we".
    static func spokenScore(target: String, heard: String) -> Int {
        let t = normalize(target), h = normalize(heard)
        guard !t.isEmpty, !h.isEmpty else { return 0 }
        // Same words in another order is exactly the mistake the course is about.
        if t != h, t.sorted() == h.sorted() { return 60 }
        var row = [Int](repeating: 0, count: h.count + 1)
        for a in t {
            var diagonal = 0
            for (j, b) in h.enumerated() {
                let up = row[j + 1]
                row[j + 1] = a == b ? diagonal + 1 : max(up, row[j])
                diagonal = up
            }
        }
        return Int((200 * Double(row[h.count]) / Double(t.count + h.count)).rounded())
    }
}

/// Private overlay with the user's own data. Never part of the repository.
struct PersonalPlan: Codable {
    struct Metric: Codable, Hashable, Identifiable {
        var id: String { label }
        let label: String, value: String, target: String, note: String
    }
    struct Focus: Codable, Hashable { let count: String; let why: String; let examples: [CourseUnit.Pair] }
    struct Week: Codable, Hashable, Identifiable { var id: String { title }; let title: String; let units: [String]; let action: String }
    struct Baseline: Codable, Hashable { let likePer1000: Double; let youKnowPer1000: Double; let wpm: Int }

    let created: String
    let source: String
    let level: String
    let summary: String
    let strengths: [String]
    let metrics: [Metric]
    let focus: [String: Focus]      // by unit id
    let weeks: [Week]
    let talkPrompts: [String]
    let baseline: Baseline

    static var url: URL { Settings.appSupportDir.appendingPathComponent("plan.json") }
    static func load(from url: URL = PersonalPlan.url) -> PersonalPlan? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PersonalPlan.self, from: d)
    }
}
