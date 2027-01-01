import Foundation

/// Ein erkannter Korrekturvorschlag („Falsch erkannt → Korrigierte Schreibweise“) für das 1-Tipp-Lernen.
public struct LearnedRuleSuggestion: Equatable, Identifiable, Sendable {
    public var id: String { "\(alias.lowercased())->\(canonical.lowercased())" }
    public let alias: String
    public let canonical: String

    public init(alias: String, canonical: String) {
        self.alias = alias
        self.canonical = canonical
    }
}

/// Extrahiert aus einer kleinen manuellen Textkorrektur gezielte Wörterbuch-Kandidaten (z. B. `Gitap` → `GitHub`).
/// Bleibt bei größeren Umformulierungen, reinen Einfügungen/Löschungen oder Satzanfangs-Großschreibung bewusst still.
public enum CorrectionLearner {
    public static let maxChangedSpans = 2
    public static let maxWordsPerSide = 3
    public static let maxTermLength = 48

    public static func suggestRules(
        original: String,
        edited: String,
        existing: Vocabulary = Vocabulary()
    ) -> [LearnedRuleSuggestion] {
        let origTrimmed = original.trimmingCharacters(in: .whitespacesAndNewlines)
        let editTrimmed = edited.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !origTrimmed.isEmpty, !editTrimmed.isEmpty, origTrimmed != editTrimmed else {
            return []
        }

        // Schnelles Zeichen-Fenster vor der Tokenisierung: bei langen Texten nur das geänderte Segment (auf Wortgrenzen erweitert) tokenisieren.
        let (origWindow, editWindow, approxTotalWords) = narrowedChangedWindow(origTrimmed, editTrimmed)
        let origTokens = tokenize(origWindow)
        let editTokens = tokenize(editWindow)
        guard !origTokens.isEmpty, !editTokens.isEmpty else { return [] }

        // Schutz gegen quadratischen Aufwand bei sehr langen Texten:
        // Gemeinsames Präfix und Suffix vor dem LCS-Diff abschneiden.
        var prefix = 0
        while prefix < origTokens.count && prefix < editTokens.count && origTokens[prefix] == editTokens[prefix] {
            prefix += 1
        }
        var origEnd = origTokens.count
        var editEnd = editTokens.count
        while origEnd > prefix && editEnd > prefix && origTokens[origEnd - 1] == editTokens[editEnd - 1] {
            origEnd -= 1
            editEnd -= 1
        }

        let origSlice = Array(origTokens[prefix..<origEnd])
        let editSlice = Array(editTokens[prefix..<editEnd])
        guard !origSlice.isEmpty, !editSlice.isEmpty else { return [] }
        // Bei sehr großen Umformulierungen (> 120 geänderte Tokens im Kernbereich) nie nerven.
        guard origSlice.count <= 120 && editSlice.count <= 120 else { return [] }

        let spans = computeReplacementSpans(original: origSlice, edited: editSlice)
        guard !spans.isEmpty, spans.count <= maxChangedSpans else { return [] }

        // Anteil der geänderten Wörter prüfen: bei echten Umformulierungen (> 45 % bei längeren Texten) still bleiben.
        let totalWordCount = max(origTokens.count, approxTotalWords)
        let changedOrigCount = spans.reduce(0) { $0 + $1.removed.count }
        if totalWordCount >= 6 && Double(changedOrigCount) / Double(totalWordCount) > 0.45 {
            return []
        }

        var suggestions: [LearnedRuleSuggestion] = []
        var seenIDs: Set<String> = []

        for span in spans {
            // Nur echte Ersetzungen (keine reinen Einfügungen oder Löschungen) und höchstens 3 Wörter pro Seite.
            guard !span.removed.isEmpty, !span.inserted.isEmpty else { continue }
            guard span.removed.count <= maxWordsPerSide, span.inserted.count <= maxWordsPerSide else {
                // Größere Umformulierung in einem Block -> komplett still bleiben.
                return []
            }

            let alias = span.removed.joined(separator: " ")
            let canonical = span.inserted.joined(separator: " ")
            guard isMeaningfulPair(
                removedTokens: span.removed,
                alias: alias,
                canonical: canonical
            ) else { continue }

            // Überspringen, falls das vorhandene Wörterbuch das Paar bereits exakt abdeckt.
            if existing.apply(to: alias) == canonical {
                continue
            }

            let suggestion = LearnedRuleSuggestion(alias: alias, canonical: canonical)
            if seenIDs.insert(suggestion.id).inserted {
                suggestions.append(suggestion)
            }
        }
        return suggestions
    }

    private struct DiffSpan {
        var removed: [String]
        var inserted: [String]
    }

    private static let tokenRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "[\\p{L}\\p{N}]+(?:[-'][\\p{L}\\p{N}]+)*"
    )

    private static func narrowedChangedWindow(_ a: String, _ b: String) -> (String, String, Int) {
        let approxWords = a.split(whereSeparator: \.isWhitespace).count
        // Kurze Texte direkt komplett verarbeiten
        guard a.count > 240 || b.count > 240 else {
            return (a, b, approxWords)
        }
        var aStart = a.startIndex
        var bStart = b.startIndex
        while aStart < a.endIndex && bStart < b.endIndex && a[aStart] == b[bStart] {
            aStart = a.index(after: aStart)
            bStart = b.index(after: bStart)
        }
        // Auf Wortgrenze nach links erweitern
        while aStart > a.startIndex && !a[a.index(before: aStart)].isWhitespace {
            aStart = a.index(before: aStart)
        }
        while bStart > b.startIndex && !b[b.index(before: bStart)].isWhitespace {
            bStart = b.index(before: bStart)
        }

        var aEnd = a.endIndex
        var bEnd = b.endIndex
        while aEnd > aStart && bEnd > bStart {
            let prevA = a.index(before: aEnd)
            let prevB = b.index(before: bEnd)
            if a[prevA] == b[prevB] {
                aEnd = prevA
                bEnd = prevB
            } else {
                break
            }
        }
        // Auf Wortgrenze nach rechts erweitern
        while aEnd < a.endIndex && !a[aEnd].isWhitespace {
            aEnd = a.index(after: aEnd)
        }
        while bEnd < b.endIndex && !b[bEnd].isWhitespace {
            bEnd = b.index(after: bEnd)
        }

        return (String(a[aStart..<aEnd]), String(b[bStart..<bEnd]), approxWords)
    }

    private static func tokenize(_ text: String) -> [String] {
        // Wörter aus Buchstaben/Zahlen inklusive innerer Bindestriche (z. B. E-Mail, Unter-Thread).
        guard let regex = tokenRegex else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            Range(match.range, in: text).map { String(text[$0]) }
        }
    }

    private static func computeReplacementSpans(original a: [String], edited b: [String]) -> [DiffSpan] {
        let m = a.count
        let n = b.count
        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        for i in stride(from: m - 1, through: 0, by: -1) {
            for j in stride(from: n - 1, through: 0, by: -1) {
                if a[i] == b[j] {
                    dp[i][j] = dp[i + 1][j + 1] + 1
                } else {
                    dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                }
            }
        }

        var spans: [DiffSpan] = []
        var curRemoved: [String] = []
        var curInserted: [String] = []

        func flush() {
            if !curRemoved.isEmpty || !curInserted.isEmpty {
                spans.append(DiffSpan(removed: curRemoved, inserted: curInserted))
                curRemoved.removeAll()
                curInserted.removeAll()
            }
        }

        var i = 0
        var j = 0
        while i < m || j < n {
            if i < m && j < n && a[i] == b[j] {
                flush()
                i += 1
                j += 1
            } else if j < n && (i == m || dp[i][j + 1] >= dp[i + 1][j]) {
                curInserted.append(b[j])
                j += 1
            } else {
                curRemoved.append(a[i])
                i += 1
            }
        }
        flush()
        return spans
    }

    private static let commonFunctionWords: Set<String> = [
        // Deutsch: häufige Artikel, Pronomen, Präpositionen, Konjunktionen und Hilfsverben
        "der", "die", "das", "den", "dem", "des",
        "ein", "eine", "einen", "einem", "einer", "eines",
        "ich", "du", "er", "sie", "es", "wir", "ihr", "man", "sich",
        "und", "oder", "aber", "denn", "doch", "weil", "dass", "wenn", "als", "wie",
        "in", "im", "an", "am", "auf", "aus", "bei", "für", "mit", "nach", "ohne", "über", "unter", "von", "vom", "vor", "zu", "zum", "zur",
        "ist", "sind", "war", "waren", "bin", "bist", "hat", "haben", "wird", "werden",
        "nicht", "auch", "noch", "nur", "schon", "sehr", "hier", "dort", "dann", "jetzt",
        // Englisch: häufige Funktionswörter
        "the", "and", "for", "with", "that", "this", "from", "are", "was", "were", "have", "has", "not", "but", "you", "your",
    ]

    private static func isMeaningfulPair(removedTokens: [String], alias: String, canonical: String) -> Bool {
        guard alias != canonical else { return false }
        guard alias.count >= 2, canonical.count >= 2 else { return false }
        guard alias.count <= maxTermLength, canonical.count <= maxTermLength else { return false }

        // Normale Grammatik- oder Umformulierungs-Änderungen an reinen Funktionswörtern (z. B. „der“ -> „die“, „mit“ -> „ohne“)
        // dürfen niemals als globale Wörterbuch-Regel vorgeschlagen werden.
        if removedTokens.allSatisfy({ commonFunctionWords.contains($0.lowercased()) }) {
            return false
        }

        // Reine Groß-/Kleinschreibungs-Änderung:
        // Nur vorschlagen, wenn das Ziel eine echte Fach-/Eigen-Schreibweise besitzt
        // (Binnenmajuskel wie GitHub/iCloud/macOS oder Kürzel wie PDF/WLAN/PR),
        // aber NICHT bei simpler Satzanfangs-Großschreibung („hallo“ -> „Hallo“).
        if alias.lowercased() == canonical.lowercased() {
            return hasSpecialCasing(canonical)
        }
        return true
    }

    private static func hasSpecialCasing(_ term: String) -> Bool {
        let chars = Array(term)
        let letters = chars.filter(\.isLetter)
        guard letters.count >= 2 else { return false }
        let allUpper = letters.allSatisfy(\.isUppercase)
        if allUpper { return true }
        // Binnenmajuskel (Großbuchstabe nach dem ersten Zeichen, z. B. GitHub, iCloud, TestFlight)
        let hasInternalUpper = chars.dropFirst().contains { $0.isUppercase }
        return hasInternalUpper
    }
}
