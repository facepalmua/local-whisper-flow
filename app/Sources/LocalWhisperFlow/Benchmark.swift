import Foundation

/// `bench <dir> [filter]`: speed and word error rate on clips from `bench/make-audio.py`.
/// `LIVE=1` plays them at real speed through the dictation pipeline instead of sending
/// each clip once. Clips whose name starts with "u" are Ukrainian. Nothing is typed or saved.
enum Benchmark {
    static func words(_ s: String) -> [String] {
        s.lowercased().replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "plug-in", with: "plugin").replacingOccurrences(of: "homepage", with: "home page").replacingOccurrences(of: "-", with: " ")
            .filter { $0.isLetter || $0.isNumber || $0 == "'" || $0.isWhitespace }.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// Words to insert, delete or change to turn `heard` into `said`.
    static func errors(_ said: [String], _ heard: [String]) -> Int {
        var row = Array(0...heard.count)
        for (i, a) in said.enumerated() {
            var last = row[0]
            row[0] = i + 1
            for (j, b) in heard.enumerated() {
                let new = min(row[j + 1] + 1, row[j] + 1, last + (a == b ? 0 : 1))
                last = row[j + 1]
                row[j + 1] = new
            }
        }
        return row[heard.count]
    }

    private struct Tally { var errors = 0, words = 0, waits: [Double] = [], empty = 0 }

    @MainActor static func run(dir: String, filter: String) async -> Int {
        let live = ProcessInfo.processInfo.environment["LIVE"] != nil, show = ProcessInfo.processInfo.environment["SHOW"] != nil
        let folder = URL(fileURLWithPath: dir)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".wav") && (filter.isEmpty || $0.range(of: filter, options: .regularExpression) != nil) }.sorted()
        var all: [String: Tally] = [:]
        for name in names {
            let url = folder.appendingPathComponent(name)
            guard let samples = try? AudioRecorder.readWAV(url), let text = try? String(contentsOf: url.deletingPathExtension().appendingPathExtension("txt"), encoding: .utf8) else { continue }
            let uk = name.hasPrefix("u")
            let whisper = WhisperClient(language: uk ? "uk" : "en")
            let glossary = Glossary(terms: Glossary.defaults)       // the same on every Mac
            let prompt: (String) -> String = { uk ? String($0.suffix(160)) : glossary.whisperPrompt(previous: $0) }
            var heard = "", wait = 0.0
            do {
                if live { (heard, wait) = try await play(samples, whisper, prompt) } else {
                    let r = try await whisper.transcribe(samples: samples, prompt: prompt(""))
                    (heard, wait) = (r.text, r.seconds)
                }
            } catch { print("FAIL \(name): \(error.localizedDescription)"); return 1 }
            let said = words(text), e = errors(said, words(heard))
            if show, e > 0 { print("\(name) \(e)/\(said.count)  \(heard)") }
            let kind = name.dropLast(4).split(separator: "-").last.map(String.init) ?? ""
            for k in [(uk ? "Ukrainian " : "English ") + kind, "~ all"] {
                all[k, default: Tally()].errors += e
                all[k]!.words += said.count
                all[k]!.waits.append(wait)
                if heard.isEmpty { all[k]!.empty += 1 }
            }
        }
        print("\(live ? "live: wait from release to the last word" : "one request per clip"), \(names.count) clips")
        for (k, t) in all.sorted(by: { $0.key < $1.key }) {
            let w = t.waits.sorted()
            print("\(k.padding(toLength: 16, withPad: " ", startingAt: 0)) " + String(format: "errors %5.1f%% (%d of %d words)  lost clips %d  median %.2fs  p90 %.2fs",
                100 * Double(t.errors) / Double(max(t.words, 1)), t.errors, t.words, t.empty, w[w.count / 2], w[w.count * 9 / 10]))
        }
        return names.isEmpty ? 1 : 0
    }

    /// The clip at real speed, as if it came from the microphone.
    @MainActor private static func play(_ samples: [Int16], _ whisper: WhisperClient, _ prompt: @escaping (String) -> String) async throws -> (String, Double) {
        let session = DictationSession(speed: .instant, transcribe: { s, previous in
            let r = try await whisper.transcribe(samples: s, prompt: prompt(previous)); return (r.text, r.seconds)
        }, fix: { $0 }, clean: nil)
        let live = LiveDictation(session: session) { s, previous in try await whisper.transcribe(samples: s, prompt: prompt(previous)).text }
        let start = Date()
        var n = 0
        while n < samples.count {
            n = min(samples.count, Int(Date().timeIntervalSince(start) * 16000))
            live.tick(Array(samples[..<n]))
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        let released = Date()
        live.stop(samples)
        let out = try await session.finish()
        return (out.raw, Date().timeIntervalSince(released))
    }
}
