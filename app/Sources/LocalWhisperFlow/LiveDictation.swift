import Foundation

/// The words that are certain so far. `text` only ever grows, because it is typed
/// at the user's cursor while they are still speaking.
struct LiveTranscript {
    private(set) var text = ""
    private var heldStop = ""           // the last phrase's full stop: the next one may continue its sentence
    /// Everything, once nothing more is coming.
    var full: String { text + heldStop }
    private var previous: [String] = [] // last hypothesis for the open phrase
    private var used = 0                // words of the open phrase already in `text`

    private static func key(_ w: String) -> String { w.lowercased().filter { $0.isLetter || $0.isNumber } }
    private static func words(_ s: String) -> [String] { s.split(whereSeparator: \.isWhitespace).map(String.init) }

    /// A new guess for the open phrase. A word is certain once two guesses agree on
    /// it or two more words follow it; `settled` means the speaker has paused.
    /// Returns the preview: certain words plus the rest of the guess.
    mutating func hear(_ hypothesis: String, settled: Bool = false) -> String {
        let h = Self.words(hypothesis)
        var agree = 0
        while agree < min(previous.count, h.count), Self.key(previous[agree]) == Self.key(h[agree]) { agree += 1 }
        previous = h
        let certain = settled ? h.count : min(max(agree, h.count - 2), h.count - 1)
        if certain > used { append(h[used..<certain], last: certain == h.count) }
        return DictationSession.join([text, h.dropFirst(used).joined(separator: " ")])
    }

    /// The phrase is over and this is its final transcription.
    mutating func close(_ raw: String) {
        let w = Self.words(raw)
        if w.count > used { append(w[used...], last: true) }
        used = 0
        previous = []
    }

    private mutating func append(_ words: ArraySlice<String>, last: Bool) {
        var new = words.joined(separator: " ")
        if used == 0, !text.isEmpty {
            // Whisper capitalises every phrase; a lower-case start means the sentence went on.
            if new.first?.isUppercase == true { text += heldStop }
        }
        used += words.count
        heldStop = ""
        if last {
            let open = DictationSession.open(new)
            heldStop = new.hasSuffix(".") ? "." : ""
            new = open
        }
        text = DictationSession.join([text, new])
    }
}

/// Transcribes the open phrase again and again while the user is talking (the
/// model needs under a second per pass), and hands finished phrases to the session.
@MainActor
final class LiveDictation {
    typealias Transcribe = (_ samples: [Int16], _ previous: String) async throws -> String
    private struct Pass { let start: Int, end: Int, settled: Bool; let task: Task<String, Error> }

    let session: DictationSession
    /// `certain` only grows; `preview` also has the words that may still change.
    var onText: ((_ certain: String, _ preview: String) -> Void)?
    private(set) var transcript = LiveTranscript()
    private var segmenter = SpeechSegmenter()
    private let transcribe: Transcribe
    private var pass: Pass?             // running, or the last one that finished
    private var busy = false
    private var closing = 0             // phrases whose final transcription is still running
    private var stopped = false
    private static let rate = 16000

    init(session: DictationSession, transcribe: @escaping Transcribe) {
        self.session = session
        self.transcribe = transcribe
        session.onPhrase = { [weak self] raw in
            guard let self else { return }
            closing -= 1
            transcript.close(raw)
            // After the release the last words go out at once; the cleanup corrects them later.
            let now = stopped && closing == 0 ? transcript.full : transcript.text
            onText?(now, now)
        }
    }

    /// Call several times a second with everything recorded so far.
    func tick(_ samples: [Int16]) {
        let closed = segmenter.advance(samples)
        for r in closed { add(Array(samples[r]), known: closed.count == 1 ? heardAll(from: r.lowerBound, voiceEnd: segmenter.closedVoiceEnd) : nil) }
        let start = segmenter.segmentStart, end = samples.count, voice = segmenter.lastVoiced
        guard !busy, closing == 0, segmenter.voicedSeconds >= 0.35, end - start >= Self.rate * 8 / 10 else { return }
        let settled = end - voice >= Self.rate * 3 / 10
        if let p = pass, p.start == start {
            guard voice > p.end || (settled && !p.settled) else { return }     // nothing new to hear
            if voice > p.end { session.dropEarly() }
            guard end - p.end >= Self.rate / 4 else { return }
        }
        let audio = Array(samples[start...]), previous = DictationSession.open(session.lastRaw)
        let task = Task { try await self.transcribe(audio, previous) }
        pass = Pass(start: start, end: end, settled: settled, task: task)
        busy = true
        Task {
            let heard = try? await task.value
            busy = false
            // The phrase may have closed meanwhile: its final transcription wins.
            guard let heard, !stopped, closing == 0, segmenter.segmentStart == start,
                  !QuickPolish.isHallucination(heard, voicedSeconds: segmenter.voicedSeconds) else { return }
            let preview = transcript.hear(QuickPolish.apply(heard), settled: settled)
            onText?(transcript.text, preview)
            if settled, segmenter.lastVoiced <= end { session.anticipate(heard) }
        }
    }

    /// The key was released: queue the last phrase. `session.finish()` waits for it.
    func stop(_ samples: [Int16]) {
        tick(samples)
        stopped = true
        let start = segmenter.segmentStart
        guard segmenter.voicedSeconds >= 0.12, start < samples.count else { return }
        add(Array(samples[start...]), voicedSeconds: segmenter.voicedSeconds, known: heardAll(from: start, voiceEnd: segmenter.lastVoiced))
    }

    /// A pass that already heard the last word is the final transcription. Any other pass
    /// still running is in the way: the server does one at a time.
    private func heardAll(from start: Int, voiceEnd: Int) -> Task<String, Error>? {
        guard let pass else { return nil }
        if pass.start == start, pass.end >= voiceEnd { return pass.task }
        if busy { pass.task.cancel() }
        return nil
    }

    private func add(_ samples: [Int16], voicedSeconds: Double = .infinity, known: Task<String, Error>? = nil) {
        closing += 1
        session.add(samples, voicedSeconds: voicedSeconds, known: known)
    }
}
