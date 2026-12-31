import Foundation

/// Eine Ersetzungsregel für das persönliche Wörterbuch (kanonische Schreibweise + typische Hörfehler).
public struct VocabRule: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var canonical: String
    public var aliases: [String]

    public init(id: UUID = UUID(), canonical: String, aliases: [String] = []) {
        self.id = id
        self.canonical = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
        self.aliases = aliases
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

/// Persönliches Wörterbuch mit wortgrenzengenauer, umlautsicherer Einmal-Ersetzung (ohne Kaskaden).
public struct Vocabulary: Codable, Equatable, Sendable {
    public var rules: [VocabRule]

    public init(rules: [VocabRule] = []) {
        self.rules = rules
    }

    /// Wendet alle Regeln in einem einzigen Durchgang auf das Original an, damit Ersetzungen
    /// niemals weitere Regeln auslösen (längere Treffer gewinnen bei gleicher Startposition).
    public func apply(to text: String) -> String {
        guard !text.isEmpty, !rules.isEmpty else { return text }

        struct Candidate {
            let range: Range<String.Index>
            let replacement: String
            let length: Int
            let isAlias: Bool
        }

        var pairs: [(needle: String, replacement: String, isAlias: Bool)] = []
        for rule in rules {
            let target = rule.canonical.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !target.isEmpty else { continue }
            pairs.append((target, target, false))
            for alias in rule.aliases where !alias.isEmpty {
                pairs.append((alias, target, true))
            }
        }
        guard !pairs.isEmpty else { return text }

        let fullNSRange = NSRange(text.startIndex..<text.endIndex, in: text)
        var candidates: [Candidate] = []

        for pair in pairs {
            let escaped = NSRegularExpression.escapedPattern(for: pair.needle)
            let pattern = "(?<![\\p{L}\\p{N}_])\(escaped)(?![\\p{L}\\p{N}_])"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                continue
            }
            for match in regex.matches(in: text, options: [], range: fullNSRange) {
                guard let range = Range(match.range, in: text) else { continue }
                candidates.append(Candidate(
                    range: range,
                    replacement: pair.replacement,
                    length: text.distance(from: range.lowerBound, to: range.upperBound),
                    isAlias: pair.isAlias
                ))
            }
        }

        guard !candidates.isEmpty else { return text }

        // Früheste Position zuerst; bei gleicher Position gewinnt der längere Treffer, bei Gleichstand ein expliziter Alias.
        candidates.sort { a, b in
            if a.range.lowerBound != b.range.lowerBound {
                return a.range.lowerBound < b.range.lowerBound
            }
            if a.length != b.length {
                return a.length > b.length
            }
            return a.isAlias && !b.isAlias
        }

        var result = ""
        result.reserveCapacity(text.count)
        var cursor = text.startIndex

        for cand in candidates {
            if cand.range.lowerBound < cursor { continue }
            result.append(contentsOf: text[cursor..<cand.range.lowerBound])
            result.append(cand.replacement)
            cursor = cand.range.upperBound
        }
        result.append(contentsOf: text[cursor..<text.endIndex])
        return result
    }

    public static func load(from url: URL) throws -> Vocabulary {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return Vocabulary()
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(Vocabulary.self, from: data)
    }

    public func save(to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        try data.write(to: url, options: .atomic)
    }
}
