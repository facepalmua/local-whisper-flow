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
    /// Called after each finished phrase with everything that is now certain, i.e.
    /// without the last full stop: the next phrase may continue that sentence.
    /// Every call, and the final text, starts with the text of the call before.
    var onText: ((String) -> Void)?

    private var sttChain: Task<Void, Error>?
    private var cleanChain: Task<Void, Never>?
    private var pieces: [Piece] = []
    private var emitted = 0
    private var ready: Set<Int> = []
    private var stt = 0.0, llm = 0.0
    private var closed = false      // set when the budget ran out: late results are ignored

    init(speed: Speed, budget: Double = 2.0, transcribe: @escaping Transcribe,
         fix: @escaping (String) -> String, clean: Clean?) {
        self.speed = speed; self.budget = budget
        self.transcribe = transcribe; self.fix = fix; self.clean = clean
    }

    func add(_ samples: [Int16], voicedSeconds: Double = .infinity) {
        let before = sttChain
        sttChain = Task { @MainActor [weak self] in
            try await before?.value
            guard let self else { return }
            // Without its full stop, the context tells whisper the sentence may go on.
            let r = try await transcribe(samples, Self.open(pieces.last?.raw ?? ""))
            stt += r.seconds
            let raw = fix(r.text)
            if Self.trace { print("   raw| \(raw)") }
            guard !QuickPolish.isHallucination(raw, voicedSeconds: voicedSeconds) else { return }
            let i = pieces.count
            pieces.append(Piece(raw: raw, clean: QuickPolish.apply(raw),
                                continues: i > 0 && Self.continues(raw, after: pieces[i - 1].raw)))
            scheduleClean(i)
        }
    }

    private func scheduleClean(_ i: Int) {
        guard speed != .instant, let clean, CleanupPolicy.shouldClean(pieces[i].raw) else { finish(i); return }
        let before = cleanChain
        cleanChain = Task { @MainActor [weak self] in
            await before?.value
            guard let self, !closed, !Task.isCancelled else { return }
            let input = pieces[i].clean
            if let r = try? await clean(input), !closed {
                llm += r.seconds
                if QuickPolish.isPlausible(r.text, for: input) {
                    pieces[i].clean = fix(r.text)
                    pieces[i].usedModel = true
                }
            }
            if !closed { finish(i) }
        }
    }

    private func finish(_ i: Int) {
        ready.insert(i)
        var moved = false
        while ready.contains(emitted) { emitted += 1; moved = true }
        if moved { onText?(Self.open(Self.compose(Array(pieces[..<emitted])))) }
    }

    /// Wait for the remaining work (bounded in `balanced`) and return everything.
    func finish() async throws -> Output {
        try await sttChain?.value
        if let chain = cleanChain {
            if speed == .balanced {
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { await chain.value }
                    let limit = budget
                    group.addTask { try? await Task.sleep(nanoseconds: UInt64(limit * 1e9)) }
                    await group.next()
                    closed = true
                    chain.cancel()          // also aborts the HTTP request
                    group.cancelAll()
                }
            } else {
                await chain.value
            }
        }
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
