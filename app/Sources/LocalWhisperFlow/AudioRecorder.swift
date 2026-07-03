import AVFoundation
import Foundation

/// Captures the default input device with AVAudioEngine, converts to
/// 16 kHz mono Int16, and writes a WAV file whisper-server can ingest.
final class AudioRecorder {
    private let engine = AVAudioEngine()
    private var samples: [Int16] = []
    private var converter: AVAudioConverter?
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    private let lock = NSLock()
    private(set) var isRecording = false

    func start() throws {
        guard !isRecording else { return }
        samples.removeAll()

        let input = engine.inputNode
        let inputFormat = input.inputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0 else {
            throw LWFError("No input device (or Microphone permission denied)")
        }
        converter = AVAudioConverter(from: inputFormat, to: targetFormat)

        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            guard let self, let converter = self.converter else { return }
            let ratio = self.targetFormat.sampleRate / inputFormat.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: self.targetFormat, frameCapacity: capacity) else { return }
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
            guard err == nil, let ch = out.int16ChannelData else { return }
            let n = Int(out.frameLength)
            self.lock.lock()
            self.samples.append(contentsOf: UnsafeBufferPointer(start: ch[0], count: n))
            self.lock.unlock()
        }

        engine.prepare()
        try engine.start()
        isRecording = true
    }

    /// Stops capture and returns (wavURL, durationSeconds), or nil if too short.
    func stop() -> (url: URL, seconds: Double)? {
        guard isRecording else { return nil }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRecording = false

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
        try data.write(to: url)
    }
}
