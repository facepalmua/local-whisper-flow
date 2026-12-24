import AVFoundation
import Foundation

/// Captures the default input device with AVAudioEngine, converts to
/// 16 kHz mono Int16, and writes a WAV file whisper-server can ingest.
final class AudioRecorder {
    private let engine = AVAudioEngine()
    private var samples: [Int16] = []
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    private let lock = NSLock()
    private(set) var isRecording = false
    /// Input level 0…1, ~10×/s, on the audio thread (drives the overlay meter).
    var onLevel: ((Float) -> Void)?
    /// The microphone went away and no other could take over; what was said is still in `snapshot()`.
    var onLost: (() -> Void)?
    private var deviceWatch: NSObjectProtocol?

    deinit { if let deviceWatch { NotificationCenter.default.removeObserver(deviceWatch) } }

    /// Everything captured so far (safe to call while recording).
    func snapshot() -> [Int16] {
        lock.lock(); defer { lock.unlock() }
        return samples
    }

    func start() throws {
        guard !isRecording else { return }
        // Without permission macOS delivers silence, which looks like "nothing was said".
        if [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .audio)) {
            throw LWFError("Microphone permission denied — allow it in System Settings → Privacy & Security → Microphone")
        }
        lock.lock()
        samples.removeAll(keepingCapacity: true)
        lock.unlock()
        try attach()
        isRecording = true
        // Headphones connected or removed mid-sentence: the engine stops by itself.
        if deviceWatch == nil {
            deviceWatch = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
                guard let self, self.isRecording, !self.engine.isRunning else { return }
                self.engine.inputNode.removeTap(onBus: 0)
                do { try self.attach() } catch { self.onLost?() }
            }
        }
    }

    /// Listen to the current input device. Leaves no tap behind when it fails:
    /// a second tap on the same bus is an exception that ends the app.
    private func attach() throws {
        let input = engine.inputNode
        let inputFormat = input.inputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw LWFError("No input device")
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            guard let self, let chunk = Self.convert(buffer, with: converter) else { return }
            self.lock.lock()
            self.samples.append(contentsOf: chunk)
            self.lock.unlock()
            self.onLevel?(min(1, SpeechSegmenter.rms(chunk[...]) * 9))
        }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            throw error
        }
    }

    /// One microphone buffer in the format whisper needs.
    static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter) -> [Int16]? {
        let ratio = converter.outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else { return nil }
        var consumed = false
        var err: NSError?
        converter.convert(to: out, error: &err) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard err == nil, let ch = out.int16ChannelData else { return nil }
        return Array(UnsafeBufferPointer(start: ch[0], count: Int(out.frameLength)))
    }

    /// Stops capture without writing a file.
    func discard() {
        guard isRecording else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRecording = false
    }

    /// Stops capture and returns (wavURL, durationSeconds), or nil if too short.
    func stop() -> (url: URL, seconds: Double)? {
        guard isRecording else { return nil }
        discard()

        lock.lock()
        let pcm = samples
        lock.unlock()

        let seconds = Double(pcm.count) / 16000.0
        guard seconds >= 0.3 else { return nil } // accidental tap — ignore

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lwf-\(UUID().uuidString).wav")
        do {
            try Self.writeWAV(samples: pcm, sampleRate: 16000, to: url)
        } catch { return nil }
        return (url, seconds)
    }

    /// Minimal RIFF/WAVE writer: PCM 16-bit mono.
    static func writeWAV(samples: [Int16], sampleRate: Int, to url: URL) throws {
        try wavData(samples: samples, sampleRate: sampleRate).write(to: url)
    }

    static func wavData(samples: [Int16], sampleRate: Int) -> Data {
        var data = Data()
        let byteRate = sampleRate * 2
        let dataSize = samples.count * 2
        func put(_ s: String) { data.append(s.data(using: .ascii)!) }
        func put32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { data.append(contentsOf: $0) } }
        func put16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { data.append(contentsOf: $0) } }

        put("RIFF"); put32(36 + dataSize); put("WAVE")
        put("fmt "); put32(16); put16(1); put16(1)
        put32(sampleRate); put32(byteRate); put16(2); put16(16)
        put("data"); put32(dataSize)
        samples.withUnsafeBufferPointer { buf in
            data.append(UnsafeRawBufferPointer(buf).bindMemory(to: UInt8.self))
        }
        return data
    }

    /// 16-bit mono PCM samples of a WAV this app wrote (used by tests).
    static func readWAV(_ url: URL) throws -> [Int16] {
        let d = try Data(contentsOf: url)
        guard d.count > 44 else { return [] }
        return d.dropFirst(44).withUnsafeBytes { raw in
            (0..<(raw.count / 2)).map { Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) }
        }
    }
}
