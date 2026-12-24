import Foundation

/// One name the app must always spell correctly.
struct GlossaryTerm: Codable, Hashable, Identifiable {
    var id: String { term }
    var term: String
    /// Misheard spellings that are ALWAYS wrong ("base camp").
    var heardAs: [String] = []
    /// Real words that are wrong only next to these words:
    /// ["quick": ["wiki"]] turns "the quick wiki" into "the Quixly wiki".
    var nearby: [String: [String]] = [:]

    init(term: String, heardAs: [String] = [], nearby: [String: [String]] = [:]) {
        self.term = term; self.heardAs = heardAs; self.nearby = nearby
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        term = try c.decode(String.self, forKey: .term)
        heardAs = (try? c.decode([String].self, forKey: .heardAs)) ?? []
        nearby = (try? c.decode([String: [String]].self, forKey: .nearby)) ?? [:]
    }
}

/// Fixes names twice: it tells whisper what to listen for (prompt), then repairs
/// what still comes out wrong by comparing how words SOUND, not how they're spelled.
struct Glossary {
    var terms: [GlossaryTerm]

    static let defaults: [GlossaryTerm] = [
        .init(term: "Claude Code", heardAs: ["cloud code", "clod code", "claud code"]),
        .init(term: "CLAUDE.md", heardAs: ["cloud md", "cloudmd", "claude md"]),
        .init(term: "Basecamp"), .init(term: "WordPress"), .init(term: "SEO"),
        .init(term: "Ollama", heardAs: ["alamo", "o llama"]), .init(term: "LocalWhisperFlow"),
        .init(term: "GitHub"), .init(term: "SwiftUI"),
    ]

    static var fileURL: URL { Settings.appSupportDir.appendingPathComponent("glossary.json") }

    static func load(from url: URL = fileURL) -> Glossary {
        guard let data = try? Data(contentsOf: url),
              let terms = try? JSONDecoder().decode([GlossaryTerm].self, from: data) else {
            return Glossary(terms: defaults)
        }
        return Glossary(terms: terms)
    }

    func save(to url: URL = Glossary.fileURL) {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? e.encode(terms).write(to: url, options: .atomic)
    }

    /// Remember a correction the user made by hand.
    mutating func teach(heard: String, correct: String) {
        let h = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        let c = correct.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty, !c.isEmpty, h != c else { return }
        if let i = terms.firstIndex(where: { $0.term.caseInsensitiveCompare(c) == .orderedSame }) {
            if !terms[i].heardAs.contains(where: { $0.caseInsensitiveCompare(h) == .orderedSame }) { terms[i].heardAs.append(h) }
        } else {
            terms.append(GlossaryTerm(term: c, heardAs: [h]))
        }
    }

    /// Whisper follows a natural sentence far better than a bare word list.
    func whisperPrompt(extra: String = "", previous: String = "") -> String {
        let names = terms.map(\.term) + extra.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        var seen = Set<String>()
        let list = names.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }.prefix(40)
        let intro = list.isEmpty ? "" : "At work we talk about \(list.joined(separator: ", "))."
        return (intro + " " + previous.suffix(160)).trimmingCharacters(in: .whitespaces)
    }

    // MARK: correction

    /// Rough sound key: "Quixly", "quicksly" and "Quix ly" all share one key.
    static func soundKey(_ s: String) -> String {
        var t = s.lowercased().filter { $0.isLetter }
        for (a, b) in [("ck", "k"), ("ch", "@"), ("ph", "f"), ("x", "ks"), ("qu", "k"), ("q", "k"),
                       ("ce", "se"), ("ci", "si"), ("cy", "si"), ("c", "k"), ("@", "ch"), ("z", "s"),
                       ("ie", "i"), ("ee", "i"), ("ea", "i"), ("ey", "i"), ("y", "i"), ("oo", "u"), ("ou", "u")] {
            t = t.replacingOccurrences(of: a, with: b)
        }
        var out = ""
        for ch in t where out.last != ch { out.append(ch) }
        return out
    }

    func correct(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var out = text
        // 1. Exact misheard spellings, longest first.
        let aliases = terms.flatMap { t in t.heardAs.map { ($0, t.term) } }.sorted { $0.0.count > $1.0.count }
        for (heard, term) in aliases { out = Self.replace(out, pattern: Self.phrase(heard), with: term) }
        // 2. Ordinary words that are only wrong beside certain neighbours.
        for t in terms {
            for (heard, words) in t.nearby where !words.isEmpty {
                let next = words.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
                out = Self.replace(out, pattern: Self.phrase(heard) + #"(?=\s+(?:"# + next + #")\b)"#, with: t.term)
            }
        }
        // 3. Anything that sounds identical to a term, even split in two ("Qu ixly").
        return bySound(out)
    }

    private func bySound(_ text: String) -> String {
        var keys: [String: String] = [:]
        for t in terms where !t.term.contains(where: { $0 == "." || $0 == " " }) {
            let k = Self.soundKey(t.term)
            if k.count >= 5 { keys[k] = t.term }
        }
        guard !keys.isEmpty, let re = try? NSRegularExpression(pattern: #"[A-Za-z]+"#) else { return text }
        let ns = text as NSString
        let words = re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range)
        var edits: [(NSRange, String)] = []
        var i = 0
        while i < words.count {
            var matched = false
            for size in [2, 1] where i + size <= words.count {
                let first = words[i], last = words[i + size - 1]
                if size == 2, NSMaxRange(first) + 1 != last.location
                    || ![" ", "-"].contains(ns.substring(with: NSRange(location: NSMaxRange(first), length: 1))) { continue }
                let span = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
                let said = ns.substring(with: span)
                guard let term = keys[Self.soundKey(said)] else { continue }
                // "click see more" is an instruction, not a name.
                if size == 2, Self.isInstruction(said) { continue }
                if said != term { edits.append((span, term)) }
                i += size; matched = true
                break
            }
            if !matched { i += 1 }
        }
        let out = NSMutableString(string: text)
        for (r, term) in edits.reversed() { out.replaceCharacters(in: r, with: term) }
        return out as String
    }

    private static func isInstruction(_ s: String) -> Bool {
        ["click see", "click sea"].contains(s.lowercased())
    }
    private static func phrase(_ s: String) -> String {
        #"(?<![\w])"# + s.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"\s+"#) + #"(?![\w])"#
    }
    private static func replace(_ s: String, pattern: String, with: String) -> String {
        s.replacingOccurrences(of: pattern, with: NSRegularExpression.escapedTemplate(for: with), options: [.regularExpression, .caseInsensitive])
    }
}
