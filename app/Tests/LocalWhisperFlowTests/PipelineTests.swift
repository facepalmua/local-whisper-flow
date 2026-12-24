import AppKit
import AVFoundation
import Foundation
import Testing
@testable import LocalWhisperFlow

func tone(_ seconds: Double, level: Double = 6000) -> [Int16] {
    (0..<Int(seconds * 16000)).map { Int16(level * sin(Double($0) * 0.08)) }
}
func hush(_ seconds: Double) -> [Int16] { (0..<Int(seconds * 16000)).map { Int16($0 % 7) } }
func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

struct DeliveryTests {
    @Test func textNeverGoesToAnotherApp() {
        #expect(Delivery.plan(typed: "", spoken: "", final: "Hello.", sameApp: true, canRevise: true) == .paste("Hello."))
        #expect(Delivery.plan(typed: "", spoken: "", final: "Hello.", sameApp: false, canRevise: true) == .hold("Hello."))
        #expect(Delivery.plan(typed: "Hello", spoken: "Hello there.", final: "Hello, there.", sameApp: false, canRevise: true) == .hold(" there."))
        #expect(Delivery.plan(typed: "Hello there.", spoken: "Hello there.", final: "Hi.", sameApp: false, canRevise: true) == .nothing)
    }

    @Test func aMovedCursorOnlyGetsWhatIsMissing() {
        #expect(Delivery.plan(typed: "Hello", spoken: "Hello there.", final: "Hi.", sameApp: true, canRevise: false) == .append(" there."))
        #expect(Delivery.plan(typed: "Hello", spoken: "Hello there.", final: "Hi.", sameApp: true, canRevise: true) == .revise)
    }

    /// The user clicks into another window during a long correction.
    @MainActor @Test func backspacesStopWhenTheUserMoves() async {
        final class Count: @unchecked Sendable { var n = 0 }
        let pressed = Count()
        let finished = await TextInjector.erase(500, burst: 8, allowed: { pressed.n < 20 }) { pressed.n += 1 }
        #expect(!finished)
        #expect(pressed.n == 24)
        let all = Count()
        #expect(await TextInjector.erase(20, burst: 8, allowed: { true }) { all.n += 1 })
        #expect(all.n == 20)
    }
}

/// On a private pasteboard, never the user's clipboard.
@MainActor struct ClipboardTests {
    let pb = NSPasteboard(name: .init("lwf-test-\(UUID().uuidString)"))
    func copy(_ s: String) { pb.clearContents(); pb.setString(s, forType: .string) }
    var now: String? { pb.string(forType: .string) }

    @Test func aPasteGivesTheClipboardBack() {
        let loan = ClipboardLoan(pb)
        copy("mine"); loan.borrow(); loan.put("dictated")
        loan.borrow(); loan.put("dictated again")       // a second paste before the first was undone
        #expect(now == "dictated again")
        loan.giveBack()
        #expect(now == "mine")
    }

    @Test func commandModeGivesBackWhatWasThereBeforeTheSelection() {
        let loan = ClipboardLoan(pb)
        copy("mine"); loan.borrow()
        copy("the selection"); loan.markOurs()          // our Cmd+C
        loan.borrow(); loan.put("the rewritten selection")
        loan.giveBack()
        #expect(now == "mine")
    }

    @Test func aNewerCopyWins() {
        let loan = ClipboardLoan(pb)
        copy("old"); loan.borrow(); loan.put("dictated")
        copy("new"); loan.giveBack()
        #expect(now == "new")
        copy("old"); loan.borrow(); loan.put("dictated")
        copy("newer"); loan.borrow(); loan.put("dictated"); loan.giveBack()
        #expect(now == "newer")
    }

    @Test func textLeftForTheUserStays() async {
        let loan = ClipboardLoan(pb)
        copy("mine"); loan.borrow(); loan.put("a"); loan.giveBack(after: 0.05)
        loan.keep("paste me")
        await pause(0.15)
        #expect(now == "paste me")
    }
}

struct HotkeyTests {
    func right(_ raw: UInt) -> Bool { HotkeyManager.isDown(.init(rawValue: raw), .option, right: 0x40, left: 0x20) }
    @Test func onlyTheRightKeyCounts() {
        let option = NSEvent.ModifierFlags.option.rawValue
        #expect(right(option | 0x40))
        #expect(right(option | 0x60))
        #expect(!right(option | 0x20), "right key released while the left one is held")
        #expect(right(option), "a keyboard that doesn't tell left from right")
        #expect(!right(0))
    }
}

struct RecorderTests {
    /// 48 kHz stereo microphone buffers become 16 kHz mono without losing time.
    @Test func microphoneBuffersAreConverted() throws {
        let mic = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        let out = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true))
        let converter = try #require(AVAudioConverter(from: mic, to: out))
        var all: [Int16] = []
        for part in 0..<20 {
            let b = try #require(AVAudioPCMBuffer(pcmFormat: mic, frameCapacity: 4096)); b.frameLength = 4096
            for c in 0..<2 { for i in 0..<4096 { b.floatChannelData![c][i] = 0.5 * sin(Float(part * 4096 + i) * 2 * .pi * 440 / 48000) } }
            all += try #require(AudioRecorder.convert(b, with: converter))
        }
        #expect(abs(all.count - 20 * 4096 / 3) < 64)
        #expect(SpeechSegmenter.rms(all[2000...]) > 0.3)
    }

    @Test func aRecordingSurvivesTheFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lwf-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let s = tone(0.5) + [.min, .max, 0]
        try AudioRecorder.writeWAV(samples: s, sampleRate: 16000, to: url)
        #expect(try AudioRecorder.readWAV(url) == s)
    }
}

struct ServerTests {
    @Test func aDeadServerIsBroughtBackOnce() async throws {
        var tries = 0, revived = 0
        let text = try await ServerManager.recovering {
            tries += 1
            if tries == 1 { throw URLError(.cannotConnectToHost) }
            return "words"
        } revive: { revived += 1; return true }
        #expect(text == "words" && tries == 2 && revived == 1)
    }

    @Test func noEndlessRetries() async {
        var tries = 0
        await #expect(throws: LWFError.self) {
            try await ServerManager.recovering { tries += 1; throw LWFError("down") } revive: { true }
        }
        #expect(tries == 2)
        tries = 0
        await #expect(throws: URLError.self) {
            try await ServerManager.recovering { tries += 1; throw URLError(.cancelled) } revive: { true }
        }
        #expect(tries == 1, "a cancelled request is not a failure")
    }

    @Test func aCutOffAnswerNeverReplacesTheText() throws {
        let cut = Data(#"{"message":{"content":"The first half of"},"done_reason":"length"}"#.utf8)
        #expect(throws: LWFError.self) { try OllamaClient.answer(in: cut, whole: true) }
        #expect(try OllamaClient.answer(in: cut, whole: false) == "The first half of")
        let full = Data(#"{"message":{"content":" All of it. "},"done_reason":"stop"}"#.utf8)
        #expect(try OllamaClient.answer(in: full, whole: true) == "All of it.")
    }
}

@MainActor struct SessionTests {
    func session(skipShort: Bool = true, clean: @escaping DictationSession.Clean) -> DictationSession {
        DictationSession(speed: .balanced, budget: 1, transcribe: { _, _ in ("sounds good", 0) }, fix: { $0 }, skipShort: skipShort, clean: clean)
    }

    @Test func theShortPhraseSwitchWorks() async throws {
        var cleaned = 0
        let skip = session { cleaned += 1; return ($0, 0) }
        skip.add([1]); _ = try await skip.finish()
        #expect(cleaned == 0)
        let always = session(skipShort: false) { cleaned += 1; return ($0, 0) }
        always.add([1]); _ = try await always.finish()
        #expect(cleaned == 1)
    }

    @Test func aStuckModelIsGivenUp() async {
        let s = session { ($0, 0) }, start = Date()
        #expect(await s.bounded(0.2) { await pause(20); return 1 } == nil)
        #expect(await s.bounded(5) { 2 } == 2)
        #expect(Date().timeIntervalSince(start) < 3)
        Task { await pause(0.1); s.hurry() }
        #expect(await s.bounded(20) { await pause(20); return 3 } == nil, "speaking again ends the wait")
        #expect(Date().timeIntervalSince(start) < 6)
    }

    /// The pass made in the pause already heard the whole phrase: don't transcribe it twice.
    @Test func aPhraseHeardInThePauseIsNotTranscribedAgain() async throws {
        var final = 0
        let s = DictationSession(speed: .instant, transcribe: { _, _ in final += 1; return ("from the final pass", 0) }, fix: { $0 }, clean: nil)
        let live = LiveDictation(session: s) { _, _ in "from the live pass" }
        let audio = hush(0.3) + tone(5) + hush(1)
        for end in stride(from: 1600, through: audio.count, by: 1600) { live.tick(Array(audio[..<end])); await pause(0.004) }
        live.stop(audio)
        let out = try await s.finish()
        #expect(final == 0)
        #expect(out.raw == "from the live pass" && out.phrases == 1)
    }

    /// Words spoken after the last pass must not be lost with it.
    @Test func anOldPassIsNotTheFinalText() async throws {
        var cancelled = false
        let s = DictationSession(speed: .instant, transcribe: { _, _ in ("all of the words", 0) }, fix: { $0 }, clean: nil)
        let live = LiveDictation(session: s) { _, _ in
            do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { cancelled = true; throw error }
            return "some words"
        }
        let audio = hush(0.3) + tone(3)
        live.tick(Array(audio[..<20000])); await pause(0.05)
        live.stop(audio)
        let out = try await s.finish()
        await pause(0.05)
        #expect(out.raw == "all of the words")
        #expect(cancelled, "the useless pass makes room on the server")
    }
}

struct WhisperTests {
    @Test func shortClipsUseTheSmallWindow() {
        #expect(WhisperClient.window(seconds: 3, model: "large-v3-turbo", language: "en") == 768)
        #expect(WhisperClient.window(seconds: 10.1, model: "large-v3-turbo", language: "en") == nil)
        #expect(WhisperClient.window(seconds: 3, model: "small", language: "en") == nil, "measured with one model only")
        #expect(WhisperClient.window(seconds: 3, model: "large-v3-turbo", language: "uk") == nil)
    }

    @Test func loopsAreNotText() {
        #expect(WhisperClient.isRunaway(String(repeating: "and then we go ", count: 20), seconds: 9))
        #expect(WhisperClient.isRunaway(String(repeating: "a b c d ", count: 5), seconds: 1))
        #expect(!WhisperClient.isRunaway("Please check the staging site before we launch it on Friday.", seconds: 2.4))
        #expect(!WhisperClient.isRunaway("Yes.", seconds: 0.3))
        #expect(WhisperClient.isRunaway("Can you call me back? Can you call me back? Can you call me back?", seconds: 2))
        #expect(!WhisperClient.isRunaway("no no no no", seconds: 1.5))
        #expect(!WhisperClient.isRunaway("", seconds: 1))
    }
}

struct BenchmarkTests {
    @Test func wordErrors() {
        let said = Benchmark.words("The plug-in isn’t ready, call me.")
        #expect(said == ["the", "plugin", "isn't", "ready", "call", "me"])
        #expect(Benchmark.errors(said, said) == 0)
        #expect(Benchmark.errors(said, Benchmark.words("the plugin is ready call")) == 2)
        #expect(Benchmark.errors(said, []) == 6)
        #expect(Benchmark.errors([], ["a", "b"]) == 2)
    }
}

struct SegmenterTests {
    /// Syllables at `level` (RMS) over room noise, like speech: 0.25 s on, 0.1 s off.
    func speech(_ seconds: Double, level: Double, noise: Double) -> [Int16] {
        var rng = SystemRandomNumberGenerator()
        return (0..<Int(seconds * 16000)).map { i in
            let on = level > 0 && Double(i % 5600) < 4000
            let v = (on ? level * 1.414 * sin(Double(i) * 0.08) : 0) + noise * 1.732 * Double.random(in: -1...1, using: &rng)
            return Int16(max(-1, min(1, v)) * 32767)
        }
    }
    func voiced(_ s: [Int16]) -> Double { var seg = SpeechSegmenter(); _ = seg.advance(s); return seg.voicedSeconds }

    /// A soft voice or a far microphone: whisper reads it well, so it must get there.
    @Test(arguments: [0.05, 0.01, 0.004, 0.003]) func softSpeechIsSpeech(level: Double) {
        #expect(voiced(speech(3, level: level, noise: 0.0003)) > 1.2)
    }

    @Test(arguments: [0.0, 0.0003, 0.001, 0.004, 0.01]) func roomNoiseIsNot(noise: Double) {
        #expect(voiced(speech(4, level: 0, noise: noise)) < 0.12)
    }

    @Test func softSpeechIsStillCutAtPauses() {
        let a = speech(6, level: 0.003, noise: 0.0003) + speech(1, level: 0, noise: 0.0003) + speech(3, level: 0.003, noise: 0.0003)
        var seg = SpeechSegmenter()
        let cuts = seg.advance(a)
        #expect(cuts.count == 1)
        #expect(cuts.first.map { abs($0.upperBound - Int(6.5 * 16000)) < 8000 } == true)
    }
}
