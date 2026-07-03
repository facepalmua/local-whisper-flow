import Foundation

struct ParsedItem: Codable, Hashable { let text: String; let note: String? }
struct ParsedList: Codable { let name: String?; let items: [ParsedItem] }

/// Turns free text ("grocery list: milk for the cakes, eggs …") into a
/// structured list. Prefers the LLM engine; always has a deterministic fallback.
enum ListParser {
    static let systemPrompt = """
    You extract a list from the user's text. Return STRICT JSON only:
    {"name":"Grocery","items":[{"text":"Milk","note":"for the cakes"},{"text":"White bread"}]}
    Rules: "name" is a short list name if the text implies one (e.g. "grocery list" → "Grocery"), else null.
    Each item is one concrete thing; put any reason/detail in "note" (omit note if none).
    Do not invent items. JSON only.
    """

    static func parse(_ text: String, engine: LearningEngine? = nil) async -> ParsedList {
        let eng = engine ?? EngineRouter.current()
        if let raw = try? await eng.complete(system: systemPrompt, user: text),
           let parsed: ParsedList = LLMJSON.decode(raw),
           !parsed.items.isEmpty {
            return parsed
        }
        return fallbackParse(text)
    }

    /// Deterministic split — no engine. Drops a lead-in before the first colon,
    /// splits on newlines / bullets / commas / " and ", and peels a trailing note.
    static func fallbackParse(_ text: String) -> ParsedList {
        var body = text
        var name: String?
        if let colon = text.firstIndex(of: ":") {
            let lead = String(text[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
            body = String(text[text.index(after: colon)...])
            if let r = lead.range(of: #"(\w+)\s+list"#, options: .regularExpression) {
                name = lead[r].components(separatedBy: .whitespaces).first?.capitalized
            }
        }
        let rawItems = body
            .replacingOccurrences(of: #"[\n•\-;]+"#, with: ",", options: .regularExpression)
            .replacingOccurrences(of: #"\band\b"#, with: ",", options: .regularExpression)
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let items: [ParsedItem] = rawItems.map { raw in
            if let r = raw.range(of: #"\s+[—-]\s+"#, options: .regularExpression) {
                return ParsedItem(text: String(raw[..<r.lowerBound]).trimmingCharacters(in: .whitespaces),
                                  note: String(raw[r.upperBound...]).trimmingCharacters(in: .whitespaces))
            }
            if let r = raw.range(of: #"\s+for\s+"#, options: .regularExpression) {
                return ParsedItem(text: String(raw[..<r.lowerBound]).trimmingCharacters(in: .whitespaces),
                                  note: "for " + String(raw[r.upperBound...]).trimmingCharacters(in: .whitespaces))
            }
            if raw.hasSuffix(")"), let open = raw.lastIndex(of: "(") {
                let t = String(raw[..<open]).trimmingCharacters(in: .whitespaces)
                let n = String(raw[raw.index(after: open)..<raw.index(before: raw.endIndex)])
                return ParsedItem(text: t, note: n)
            }
            return ParsedItem(text: raw, note: nil)
        }
        return ParsedList(name: name, items: items)
    }
}
