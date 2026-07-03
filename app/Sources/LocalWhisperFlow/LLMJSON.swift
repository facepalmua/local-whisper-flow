import Foundation

/// Tolerant JSON extraction for local/LLM output: cuts to the outermost
/// `{…}` (drops ``` fences, prose, padding) and repairs trailing commas.
enum LLMJSON {
    /// Extract + repair a JSON object string, or nil if no braces found.
    static func extract(_ raw: String) -> String? {
        guard let start = raw.firstIndex(of: "{"), let end = raw.lastIndex(of: "}"),
              start < end else { return nil }
        var json = String(raw[start...end])
        json = json.replacingOccurrences(
            of: #",\s*([\]}])"#, with: "$1", options: .regularExpression)
        return json
    }

    /// Extract, repair, and decode in one step.
    static func decode<T: Decodable>(_ raw: String) -> T? {
        guard let json = extract(raw), let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
