import Foundation

/// Splits a growing recording into phrases at natural pauses, so each phrase can
/// be transcribed WHILE the user is still talking. Pure: feed samples, get ranges.
struct SpeechSegmenter {
    struct Config {
        var sampleRate = 16000
        var minSegment = 4.5      // don't cut before this much audio
        var pause = 0.65          // silence that ends a phrase
        var maxSegment = 24.0     // whisper's window is 30 s: force a cut before it
    }

    /// Below this level nothing counts as speech, however quiet the room is. It was 0.006,
    /// and a soft voice or a far microphone (0.003) was thrown away as silence.
    static let quietest: Float = 0.0015

    let config: Config
    private let frame: Int
    private(set) var segmentStart = 0       // sample index where the open phrase begins
    private var cursor = 0                  // samples analysed so far
    private var frames: [Float] = []        // RMS per frame of the open phrase
    private var floor: Float = 0.004        // running noise floor
    private var silentRun = 0
    private var voicedFrames = 0
    private(set) var lastVoiced = 0         // sample index where the last sound ended
    private(set) var closedVoiceEnd = 0     // the same, for the phrase that closed last

    init(config: Config = Config()) {
        self.config = config
        frame = config.sampleRate * 30 / 1000
    }

    /// Seconds of speech in the open phrase.
    var voicedSeconds: Double { Double(voicedFrames) * 0.03 }

    static func rms(_ s: ArraySlice<Int16>) -> Float {
        guard !s.isEmpty else { return 0 }
        var sum: Float = 0
        for v in s { let f = Float(v) / 32768; sum += f * f }
        return (sum / Float(s.count)).squareRoot()
    }

    /// Analyse everything new in `samples`; returns the phrases that just closed.
    mutating func advance(_ samples: [Int16]) -> [Range<Int>] {
        var closed: [Range<Int>] = []
        while cursor + frame <= samples.count {
            let level = Self.rms(samples[cursor..<(cursor + frame)])
            cursor += frame
            frames.append(level)
            // Floor falls fast and rises slowly, so speech never becomes "noise".
            floor = level < floor ? floor * 0.7 + level * 0.3 : min(floor * 1.002, 0.02)
            if level > max(floor * 3, Self.quietest) { voicedFrames += 1; silentRun = 0; lastVoiced = cursor } else { silentRun += 1 }

            let length = Double(cursor - segmentStart) / Double(config.sampleRate)
            if length >= config.minSegment, voicedSeconds >= 1, Double(silentRun) * 0.03 >= config.pause {
                // Cut in the middle of the pause: both phrases keep a little air.
                closed.append(close(at: cursor - silentRun * frame / 2))
            } else if length >= config.maxSegment {
                let tail = min(frames.count, 100) // quietest moment of the last 3 s
                let recent = frames.suffix(tail)
                let quietest = recent.enumerated().min { $0.element < $1.element }?.offset ?? tail - 1
                closed.append(close(at: cursor - (tail - quietest) * frame))
            }
        }
        return closed
    }

    private mutating func close(at end: Int) -> Range<Int> {
        let range = segmentStart..<max(end, segmentStart)
        segmentStart = range.upperBound
        closedVoiceEnd = min(lastVoiced, range.upperBound)
        let carried = max(0, (cursor - segmentStart) / frame)
        frames = Array(frames.suffix(carried))
        let threshold = max(floor * 3, Self.quietest)
        voicedFrames = frames.filter { $0 > threshold }.count
        silentRun = frames.reversed().prefix { $0 <= threshold }.count
        return range
    }
}
