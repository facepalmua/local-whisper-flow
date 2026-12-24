import Foundation

/// Transcribes and cleans each phrase while the user is still speaking, so on
/// key release only the last phrase is left to do.
///
/// Phrases run through two ordered chains (speech-to-text, then cleanup). The
/// closures are injected, which keeps the timing and ordering logic testable.
@MainActor
final class DictationSession {
    enum Speed: String, CaseIterable {
        case instant    // offline tidy-up only
        case balanced   // model cleanup, but never wait longer than `budget`
        case polished   // always wait for the model
    }
    struct Piece {
        var raw: String
        var clean: String
        var usedModel = false
        /// The speaker only paused: this phrase belongs to the sentence before it.
        var continues = false
    }
    struct Output { let raw: String; let text: String; let sttSeconds: Double; let llmSeconds: Double; let usedModel: Bool; let phrases: Int }

    typealias Transcribe = (_ samples: [Int16], _ previous: String) async throws -> (text: String, seconds: Double)
    typealias Clean = (_ text: String) async throws -> (text: String, seconds: Double)

    private static let trace = ProcessInfo.processInfo.environment["SHOW"] != nil
    private let speed: Speed
    private let budget: Double
    private let transcribe: Transcribe
    private let fix: (String) -> String
    private let clean: Clean?
    private let skipShort: Bool     // short, clean phrases go in as they are
    /// Called for every phrase, in order, with its raw transcription ("" = nothing was said).
    var onPhrase: ((String) -> Void)?
    /// Raw text of the latest phrase, the context for the next one.
    var lastRaw: String { pieces.last?.raw ?? "" }

    private var sttChain: Task<Void, Error>?
    private var cleanChain: Task<Void, Never>?
    private var pieces: [Piece] = []
    private var stt = 0.0, llm = 0.0
    /// How long `balanced` may wait, asked when the last words are known.
    var patience: (() -> Double)?
    private var cleaning: [Task<Void, Never>] = []
    private var early: (input: String, task: Task<(text: String, seconds: Double), Error>)?
    private var hurried = false
    private var closed = false      // set when the budget ran out: late results are ignored

    init(speed: Speed, budget: Double = 2.0, transcribe: @escaping Transcribe,
         fix: @escaping (String) -> String, skipShort: Bool = true, clean: Clean?) {
        self.speed = speed; self.budget = budget; self.skipShort = skipShort
        self.transcribe = transcribe; self.fix = fix; self.clean = clean
    }

    /// `known` is a transcription of the same audio that is already done or under way.
    func add(_ samples: [Int16], voicedSeconds: Double = .infinity, known: Task<String, Error>? = nil) {
        let before = sttChain
        sttChain = Task { @MainActor [weak self] in
            try await before?.value
            guard let self else { return }
            let raw: String
            if let k = try? await known?.value {
                raw = k
            } else {
                // Without its full stop, the context tells whisper the sentence may go on.
                let r = try await transcribe(samples, Self.open(lastRaw))
                stt += r.seconds
                raw = fix(r.text)
            }
            if Self.trace { print("   raw| \(raw)") }
            guard !QuickPolish.isHallucination(raw, voicedSeconds: voicedSeconds) else { onPhrase?(""); return }
            let i = pieces.count
            pieces.append(Piece(raw: raw, clean: QuickPolish.apply(raw),
                                continues: i > 0 && Self.continues(raw, after: pieces[i - 1].raw)))
            onPhrase?(pieces[i].clean)
            scheduleClean(i)
        }
    }

    /// The speaker paused and may be done: clean this phrase now, before the key is released.
    func anticipate(_ raw: String) {
        let input = QuickPolish.apply(raw)
        guard speed != .instant, let clean, needsModel(raw), early?.input != input else { return }
        dropEarly()
        early = (input, Task { try await clean(input) })
    }

    /// They went on talking.
    func dropEarly() {
        early?.task.cancel()
        early = nil
    }

    /// Something more important came up: `finish()` returns with what is ready.
    func hurry() { hurried = true }

    private func needsModel(_ raw: String) -> Bool { !skipShort || CleanupPolicy.shouldClean(raw) }

    /// One more job for the model, given up after `seconds` or when the user hurries.
    func bounded<T: Sendable>(_ seconds: Double, _ work: @escaping @MainActor () async throws -> T) async -> T? {
        var result: T?, done = false
        let task = Task { @MainActor in result = try? await work(); done = true }
        let end = Date().addingTimeInterval(seconds)
        while !done, !hurried, Date() < end { try? await Task.sleep(nanoseconds: 15_000_000) }
        if !done { task.cancel() }
        return done ? result : nil
    }

    private func scheduleClean(_ i: Int) {
        guard speed != .instant, let clean, needsModel(pieces[i].raw) else { return }
        let ready = early?.input == pieces[i].clean ? early?.task : nil
        if ready == nil { dropEarly() } else { early = nil }
        let before = cleanChain
        let chain = Task { @MainActor [weak self] in
            await before?.value
            guard let self, !closed, !Task.isCancelled else { ready?.cancel(); return }
            let input = pieces[i].clean
            let result = await withTaskCancellationHandler {
                if let r = try? await ready?.value { return Optional(r) }
                return Task.isCancelled ? nil : try? await clean(input)
            } onCancel: { ready?.cancel() }
            if let r = result, !closed {
                llm += r.seconds
                if QuickPolish.isPlausible(r.text, for: input) {
                    pieces[i].clean = fix(r.text)
                    pieces[i].usedModel = true
                }
            }
        }
        cleanChain = chain
        cleaning.append(chain)
    }

    /// Wait for the remaining work (bounded in `balanced`) and return everything.
    func finish() async throws -> Output {
        try await sttChain?.value
        if let chain = cleanChain {
            var done = false
            Task { @MainActor in await chain.value; done = true }
            let end = speed == .polished ? Date.distantFuture : Date().addingTimeInterval(patience?() ?? budget)
            while !done, !hurried, Date() < end { try? await Task.sleep(nanoseconds: 15_000_000) }
            if !done { cleaning.forEach { $0.cancel() } }      // also aborts the HTTP requests
        }
        dropEarly()
        closed = true
        return Output(raw: Self.compose(pieces, \.raw), text: Self.compose(pieces),
                      sttSeconds: stt, llmSeconds: llm,
                      usedModel: pieces.contains { $0.usedModel }, phrases: pieces.count)
    }

    // MARK: joining phrases

    private nonisolated static let connectors: Set<String> = [
        "to", "and", "or", "nor", "not", "because", "which", "that", "who", "whose", "with", "without", "for", "of", "in", "on",
        "at", "by", "from", "than", "as", "into", "about", "after", "before", "until", "while", "where", "when", "if", "so", "but",
        "including", "instead", "rather", "even", "especially",
    ]
    /// These start plenty of real sentences, so whisper's own capital decides.
    private nonisolated static let ambiguous: Set<String> = ["and", "but", "so", "if", "when", "after", "before", "while", "for", "in", "on", "at", "by",
                                                 "from", "with", "without", "as", "about", "until", "that", "even", "instead", "who", "where",
                                                 "to", "because", "not", "of", "into", "especially"]

    nonisolated static func continues(_ raw: String, after previous: String) -> Bool {
        guard let first = raw.first, first.isLetter, let last = previous.last, !"?!\n:".contains(last) else { return false }
        if last != "." && last != "…" { return true }        // whisper itself left the sentence open
        let word = raw.prefix { $0.isLetter }.lowercased()
        return connectors.contains(word) && (first.isLowercase || !ambiguous.contains(word))
    }

    /// Text without a trailing full stop or comma.
    nonisolated static func open(_ s: String) -> String {
        var t = Substring(s)
        while let c = t.last, ".,…".contains(c) { t = t.dropLast() }
        return String(t)
    }

    nonisolated static func compose(_ pieces: [Piece], _ text: (Piece) -> String = { $0.clean }) -> String {
        var out = ""
        for p in pieces where !text(p).isEmpty {
            var t = text(p)
            if p.continues, !out.isEmpty {
                out = open(out)
                let lead = t.prefix { $0.isLetter }.lowercased()
                if ["and", "but", "so", "or", "because", "which"].contains(lead) {
                    let sentence = out.split(whereSeparator: { ".?!\n".contains($0) }).last?.split(separator: " ").count ?? 0
                    if sentence >= 22, lead != "or", lead != "which", lead != "because" {
                        out = join([out + ".", t.prefix(1).uppercased() + t.dropFirst()])
                        continue
                    }
                    out += ","
                }
                let word = t.prefix { !$0.isWhitespace }
                // Keep "I", "SEO", "WordPress"; lower only an ordinary capitalised word.
                if word.count > 1, !word.hasPrefix("I'"), !word.hasPrefix("I’"), p.raw.first?.isLowercase == true || connectors.contains(word.lowercased()),
                   word.dropFirst().allSatisfy({ !$0.isUppercase }) {
                    t = t.prefix(1).lowercased() + t.dropFirst()
                }
            }
            out = join([out, t])
        }
        // Dictated prose ends with a full stop; short commands and names don't need one.
        if pieces.count > 1, let last = out.last, last.isLetter || last.isNumber, out.split(separator: " ").count >= 8 { out += "." }
        return out
    }

    nonisolated static func join(_ parts: [String]) -> String {
        parts.filter { !$0.isEmpty }.reduce("") { acc, p in
            acc.isEmpty || acc.hasSuffix("\n") || p.hasPrefix("\n") ? acc + p : acc + " " + p
        }
    }

    /// Lists need the whole message at once, not phrase by phrase.
    nonisolated static func looksLikeList(_ text: String) -> Bool {
        let t = text.lowercased()
        if ["here's a list", "here is a list", "the following", "make a list", "shopping list", "bullet"].contains(where: t.contains) { return true }
        let steps = ["first", "second", "third", "firstly", "secondly", "step one", "step two", "number one", "number two"]
        return steps.filter { t.range(of: "\\b\($0)\\b", options: .regularExpression) != nil }.count >= 2
    }
}
