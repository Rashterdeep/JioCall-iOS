import Foundation

enum PhoneUtils {
    static func normalizeDigits(_ raw: String) -> String {
        var out = ""
        for ch in raw {
            if ch.isNumber || ch == "*" || ch == "#" || (ch == "+" && out.isEmpty) {
                out.append(ch)
            }
        }
        return out
    }

    static func extractNumber(fromSipUri uri: String) -> String {
        var value = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = value.firstIndex(of: "<"), let end = value.firstIndex(of: ">"), start < end {
            value = String(value[value.index(after: start)..<end])
        }
        let lower = value.lowercased()
        if lower.hasPrefix("sips:") {
            value = String(value.dropFirst(5))
        } else if lower.hasPrefix("sip:") {
            value = String(value.dropFirst(4))
        }
        if let at = value.firstIndex(of: "@") {
            value = String(value[..<at])
        }
        if let semi = value.firstIndex(of: ";") {
            value = String(value[..<semi])
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func extractDisplayName(fromSipUri uri: String) -> String {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let angle = trimmed.firstIndex(of: "<") else { return "" }
        let name = trimmed[..<angle]
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        return name
    }

    static func splitHostPort(_ value: String, defaultPort: Int) -> (String, Int) {
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        if lower.hasPrefix("sips:") { text = String(text.dropFirst(5)) }
        else if lower.hasPrefix("sip:") { text = String(text.dropFirst(4)) }
        if text.isEmpty { return ("", defaultPort) }

        if text.hasPrefix("[") {
            if let end = text.firstIndex(of: "]") {
                let host = String(text[text.index(after: text.startIndex)..<end])
                let rest = String(text[text.index(after: end)...])
                if rest.hasPrefix(":"), let port = Int(rest.dropFirst()) {
                    return (host, port)
                }
                return (host, defaultPort)
            }
        }
        if let colon = text.lastIndex(of: ":"), text.firstIndex(of: ":") == colon {
            if let port = Int(text[text.index(after: colon)...]) {
                return (String(text[..<colon]), port)
            }
        }
        return (text, defaultPort)
    }

    static func formatDuration(_ seconds: Int) -> String {
        let s = max(0, seconds)
        let h = s / 3600
        let m = (s % 3600) / 60
        let sec = s % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, sec)
        }
        return String(format: "%02d:%02d", m, sec)
    }

    static func matchesDigits(_ candidate: String, query: String) -> Bool {
        let q = query.filter { $0.isNumber }
        guard !q.isEmpty else { return false }
        let c = candidate.filter { $0.isNumber }
        return c.contains(q)
    }
}
