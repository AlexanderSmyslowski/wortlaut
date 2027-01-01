import Foundation

/// Aufnahmemodus für iOS und macOS (Kurzdiktat vs. sichtbarer Besprechungs- & Begehungs-Modus).
public enum RecordingMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case quickDictation = "quick"
    case meeting = "meeting"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .quickDictation: return "Kurzdiktat"
        case .meeting: return "Besprechung"
        }
    }
}

/// Zeitmarke innerhalb einer Besprechung oder Begehung (z. B. beim Wechsel in einen neuen Bereich).
public struct MeetingMarker: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var offsetSeconds: TimeInterval
    public var title: String

    public init(id: UUID = UUID(), offsetSeconds: TimeInterval, title: String) {
        self.id = id
        self.offsetSeconds = max(0, offsetSeconds)
        self.title = title
    }
}

/// Gegliederter Abschnitt eines Besprechungs- oder Begehungsprotokolls.
public struct MeetingSection: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var startOffsetSeconds: TimeInterval
    public var title: String
    public var text: String

    public init(
        id: UUID = UUID(),
        startOffsetSeconds: TimeInterval,
        title: String,
        text: String
    ) {
        self.id = id
        self.startOffsetSeconds = max(0, startOffsetSeconds)
        self.title = title
        self.text = text
    }
}

/// Transkribierter Einzelabschnitt (Chunk) einer segmentierten Langzeit-Aufnahme.
public struct TranscribedMeetingChunk: Equatable, Sendable {
    public var offsetSeconds: TimeInterval
    public var durationSeconds: TimeInterval
    public var text: String
    public var segments: [TimedSegment]

    public init(
        offsetSeconds: TimeInterval,
        durationSeconds: TimeInterval,
        text: String,
        segments: [TimedSegment] = []
    ) {
        self.offsetSeconds = max(0, offsetSeconds)
        self.durationSeconds = max(0, durationSeconds)
        self.text = text
        self.segments = segments
    }
}

/// Strukturiertes, lokal erzeugtes Besprechungs- oder Begehungsprotokoll mit Markdown-Ausgabe.
public struct MeetingProtocol: Equatable, Codable, Sendable {
    public var title: String
    public var recordedAt: Date
    public var durationSeconds: TimeInterval
    public var languageCode: String
    public var consentConfirmed: Bool
    public var sections: [MeetingSection]

    public init(
        title: String,
        recordedAt: Date = Date(),
        durationSeconds: TimeInterval,
        languageCode: String,
        consentConfirmed: Bool,
        sections: [MeetingSection]
    ) {
        self.title = title
        self.recordedAt = recordedAt
        self.durationSeconds = max(0, durationSeconds)
        self.languageCode = languageCode
        self.consentConfirmed = consentConfirmed
        self.sections = sections
    }

    /// Benennt einen Abschnitt sicher um (verhindert Zeilenumbrüche oder Markdown-Steuerzeichen in Überschriften)
    /// und aktualisiert bei Bedarf gezielt die zugehörige `##`-Zeile in bestehendem Markdown, ohne manuelle Textkorrekturen zu überschreiben.
    /// Wurde die Überschrift im Markdown bereits manuell entfernt, bleibt der manuell bearbeitete Text unverändert erhalten.
    @discardableResult
    public mutating func renameSection(
        id: UUID,
        to newTitle: String,
        updatingMarkdown currentMarkdown: String? = nil
    ) -> String {
        guard let idx = sections.firstIndex(where: { $0.id == id }) else {
            return currentMarkdown ?? renderMarkdown()
        }
        let fallback = "Abschnitt \(idx + 1)"
        let oldHeading = MeetingTranscriptFormatter.sanitizeHeading(sections[idx].title, fallback: fallback)
        let newHeading = MeetingTranscriptFormatter.sanitizeHeading(newTitle, fallback: fallback)
        let stamp = Self.formatTimestamp(sections[idx].startOffsetSeconds)
        sections[idx].title = newHeading

        if let currentMarkdown {
            let oldLine = "## \(oldHeading) (\(stamp))"
            let newLine = "## \(newHeading) (\(stamp))"
            var lines = currentMarkdown.components(separatedBy: "\n")
            if let exactIndex = lines.firstIndex(of: oldLine) {
                lines[exactIndex] = newLine
                return lines.joined(separator: "\n")
            }
            // Falls die Überschrift manuell geändert wurde, aber der Zeitstempel `## ... (MM:SS)` noch eindeutig ist,
            // nur diese Überschriftzeile ersetzen und den restlichen Body-Text niemals verwerfen.
            let suffix = " (\(stamp))"
            let matchingIndices = lines.indices.filter { lineIdx in
                let line = lines[lineIdx]
                return line.hasPrefix("## ") && line.hasSuffix(suffix)
            }
            if matchingIndices.count == 1 {
                lines[matchingIndices[0]] = newLine
                return lines.joined(separator: "\n")
            }
            return currentMarkdown
        }
        return renderMarkdown()
    }

    /// Erzeugt ein klar gegliedertes, KI-fertiges Markdown-Protokoll.
    public func renderMarkdown(calendar: Calendar = .current) -> String {
        let safeTitle = MeetingTranscriptFormatter.sanitizeHeading(title, fallback: "Besprechung")
        let dateString = Self.formatDateTime(recordedAt, calendar: calendar)
        let durationString = Self.formatTimestamp(durationSeconds)
        let langUpper = languageCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()

        var lines: [String] = [
            "# \(safeTitle)",
            "",
            "- **Datum:** \(dateString)",
            "- **Dauer:** \(durationString)",
            "- **Sprache:** \(langUpper.isEmpty ? "DE" : langUpper)",
        ]
        if consentConfirmed {
            lines.append("- **Hinweis:** Alle Anwesenden wurden vor Beginn über die lokale Aufnahme informiert.")
        }

        if sections.isEmpty {
            lines.append("")
            lines.append("_Kein gesprochener Text erkannt._")
            return lines.joined(separator: "\n")
        }

        for (index, section) in sections.enumerated() {
            let fallback = "Abschnitt \(index + 1)"
            let heading = MeetingTranscriptFormatter.sanitizeHeading(section.title, fallback: fallback)
            let stamp = Self.formatTimestamp(section.startOffsetSeconds)
            let body = section.text.trimmingCharacters(in: .whitespacesAndNewlines)

            lines.append("")
            lines.append("## \(heading) (\(stamp))")
            lines.append("")
            lines.append(body.isEmpty ? "_Kein gesprochener Text in diesem Abschnitt._" : body)
        }

        return lines.joined(separator: "\n")
    }

    /// Formatiert Zeitmarken ruhig als `MM:SS` (ab 1 Stunde als `HH:MM:SS`).
    public static func formatTimestamp(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%02d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%02d:%02d", mins, secs)
    }

    /// Formatiert laufende Besprechungs-Dauer immer im Vollformat `HH:MM:SS` (z. B. `00:14:22`).
    public static func formatLongDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        return String(format: "%02d:%02d:%02d", hours, mins, secs)
    }

    /// Formatiert einen ruhigen Standard-Protokolltitel (`Besprechung · Heute, 14:22`).
    public static func defaultDisplayTitle(
        for date: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        "Besprechung · \(TranscriptionResult.recordingDisplayTitle(for: date, now: now, calendar: calendar))"
    }

    private static func formatDateTime(_ date: Date, calendar: Calendar) -> String {
        let df = DateFormatter()
        df.calendar = calendar
        df.locale = Locale(identifier: "de_DE")
        df.dateFormat = "dd.MM.yyyy, HH:mm"
        return df.string(from: date)
    }
}

/// Formatiert Besprechungs-Transkripte mit automatischer Absatztrennung bei längeren Sprechpausen und Abschnittsmarken.
public enum MeetingTranscriptFormatter {
    public static let defaultPauseThresholdSeconds: TimeInterval = 2.2
    public static let maxHeadingLength = 120

    /// Bereinigt Überschriften für sicheres Markdown (keine Zeilenumbrüche, keine führenden `#`, keine Steuerzeichen).
    public static func sanitizeHeading(_ raw: String, fallback: String) -> String {
        let noControls = raw.unicodeScalars.map { scalar -> String in
            if CharacterSet.newlines.contains(scalar) || CharacterSet.controlCharacters.contains(scalar) {
                return " "
            }
            return String(scalar)
        }.joined()
        var collapsed = noControls
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        while collapsed.hasPrefix("#") {
            collapsed.removeFirst()
            collapsed = collapsed.trimmingCharacters(in: .whitespaces)
        }
        // Verhindert Inline-HTML/Markdown-Formatbruch in Überschriften
        collapsed = collapsed
            .replacingOccurrences(of: "<", with: "‹")
            .replacingOccurrences(of: ">", with: "›")
            .replacingOccurrences(of: "`", with: "'")
        if collapsed.count > maxHeadingLength {
            collapsed = String(collapsed.prefix(maxHeadingLength)).trimmingCharacters(in: .whitespaces)
        }
        return collapsed.isEmpty ? fallback : collapsed
    }

    /// Gruppiert zeitgestempelte Segmente bei längeren Sprechpausen (`>= pauseThresholdSeconds`) zu Absätzen.
    public static func formatParagraphs(
        segments: [TimedSegment],
        fallbackText: String,
        vocabulary: Vocabulary = Vocabulary(),
        pauseThresholdSeconds: TimeInterval = defaultPauseThresholdSeconds
    ) -> String {
        let cleanedSegments = segments
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.startTime < $1.startTime }

        guard !cleanedSegments.isEmpty else {
            let trimmed = fallbackText.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "" : vocabulary.apply(to: trimmed)
        }

        let threshold = max(0.5, pauseThresholdSeconds)
        var paragraphs: [[String]] = [[]]
        var previousEnd: TimeInterval?

        for seg in cleanedSegments {
            let token = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { continue }
            if let prevEnd = previousEnd, (seg.startTime - prevEnd) >= threshold, !paragraphs[paragraphs.count - 1].isEmpty {
                paragraphs.append([])
            }
            paragraphs[paragraphs.count - 1].append(token)
            let segEnd = seg.startTime + max(0, seg.duration)
            previousEnd = max(previousEnd ?? segEnd, segEnd)
        }

        let rendered = paragraphs.compactMap { tokens -> String? in
            let joined = joinTokens(tokens)
            guard !joined.isEmpty else { return nil }
            return vocabulary.apply(to: joined)
        }
        return rendered.joined(separator: "\n\n")
    }

    /// Normalisiert Abschnittsmarken: startet immer bei `00:00`, sortiert aufsteigend und fasst Doppeltipps (< 1 s) zusammen.
    public static func normalizeMarkers(_ markers: [MeetingMarker]) -> [MeetingMarker] {
        let sorted = markers.sorted { lhs, rhs in
            if lhs.offsetSeconds != rhs.offsetSeconds {
                return lhs.offsetSeconds < rhs.offsetSeconds
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }

        var normalized: [MeetingMarker] = []
        for marker in sorted {
            let clamped = max(0, marker.offsetSeconds)
            if let last = normalized.last, abs(clamped - last.offsetSeconds) < 1.0 {
                continue
            }
            let fallback = "Abschnitt \(normalized.count + 1)"
            let title = sanitizeHeading(marker.title, fallback: fallback)
            normalized.append(MeetingMarker(id: marker.id, offsetSeconds: clamped, title: title))
        }

        if let first = normalized.first {
            if first.offsetSeconds >= 1.0 {
                normalized.insert(MeetingMarker(offsetSeconds: 0, title: "Abschnitt 1"), at: 0)
            } else {
                normalized[0].offsetSeconds = 0
            }
        } else {
            normalized = [MeetingMarker(offsetSeconds: 0, title: "Abschnitt 1")]
        }
        return normalized
    }

    /// Ordnet transkribierte Chunks (mit oder ohne Wort-Timestamps) den Abschnittsmarken zu und trennt Absätze.
    public static func buildSections(
        chunks: [TranscribedMeetingChunk],
        markers: [MeetingMarker],
        vocabulary: Vocabulary = Vocabulary(),
        pauseThresholdSeconds: TimeInterval = defaultPauseThresholdSeconds
    ) -> [MeetingSection] {
        let normalizedMarkers = normalizeMarkers(markers)
        let sortedChunks = chunks.sorted { $0.offsetSeconds < $1.offsetSeconds }

        struct Bucket {
            var timedSegments: [TimedSegment] = []
            var plainParagraphs: [String] = []
        }

        var buckets = Array(repeating: Bucket(), count: normalizedMarkers.count)

        func sectionIndex(for time: TimeInterval) -> Int {
            var match = 0
            for (idx, marker) in normalizedMarkers.enumerated() {
                if time + 0.05 >= marker.offsetSeconds {
                    match = idx
                } else {
                    break
                }
            }
            return match
        }

        for chunk in sortedChunks {
            if !chunk.segments.isEmpty {
                for seg in chunk.segments {
                    let globalStart = chunk.offsetSeconds + max(0, seg.startTime)
                    let idx = sectionIndex(for: globalStart)
                    buckets[idx].timedSegments.append(
                        TimedSegment(
                            startTime: globalStart,
                            duration: seg.duration,
                            text: seg.text
                        )
                    )
                }
            } else {
                let trimmed = chunk.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let idx = sectionIndex(for: chunk.offsetSeconds)
                buckets[idx].plainParagraphs.append(vocabulary.apply(to: trimmed))
            }
        }

        return normalizedMarkers.enumerated().map { idx, marker in
            let bucket = buckets[idx]
            var parts: [String] = []
            if !bucket.timedSegments.isEmpty {
                let formatted = formatParagraphs(
                    segments: bucket.timedSegments,
                    fallbackText: "",
                    vocabulary: vocabulary,
                    pauseThresholdSeconds: pauseThresholdSeconds
                )
                if !formatted.isEmpty {
                    parts.append(formatted)
                }
            }
            if !bucket.plainParagraphs.isEmpty {
                parts.append(bucket.plainParagraphs.joined(separator: "\n\n"))
            }
            return MeetingSection(
                id: marker.id,
                startOffsetSeconds: marker.offsetSeconds,
                title: marker.title,
                text: parts.joined(separator: "\n\n")
            )
        }
    }

    /// Parst SRT-Zeitblöcke (`HH:MM:SS,mmm --> HH:MM:SS,mmm`) zurück in `TimedSegment`s,
    /// damit auch macOS-Engines (`whisper_blood`) Sprechpausen innerhalb von Chunks als Absätze trennen können.
    public static func parseSRTSegments(from srt: String) -> [TimedSegment] {
        let normalized = srt
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")
        var segments: [TimedSegment] = []

        for block in blocks {
            let lines = block
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard let arrowIdx = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let timeParts = lines[arrowIdx].components(separatedBy: "-->")
            guard timeParts.count == 2,
                  let start = parseSRTTime(timeParts[0]),
                  let end = parseSRTTime(timeParts[1]) else {
                continue
            }
            let textLines = lines.dropFirst(arrowIdx + 1)
            let text = textLines.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            segments.append(
                TimedSegment(
                    startTime: start,
                    duration: max(0.05, end - start),
                    text: text
                )
            )
        }
        return segments
    }

    private static func parseSRTTime(_ raw: String) -> TimeInterval? {
        let cleaned = raw.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: ".", with: ",")
        let commaParts = cleaned.split(separator: ",", maxSplits: 1)
        let hms = commaParts[0].split(separator: ":")
        guard hms.count == 3,
              let hours = Double(hms[0]),
              let mins = Double(hms[1]),
              let secs = Double(hms[2]) else {
            return nil
        }
        let ms: Double = commaParts.count == 2 ? (Double(commaParts[1].prefix(3)) ?? 0) : 0
        return hours * 3600 + mins * 60 + secs + ms / 1000.0
    }

    private static func joinTokens(_ tokens: [String]) -> String {
        let noSpaceBefore: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "]", "}", "»", "“"]
        let noSpaceAfter: Set<Character> = ["(", "[", "{", "«", "„"]

        var result = ""
        for token in tokens {
            guard !token.isEmpty else { continue }
            if result.isEmpty {
                result = token
                continue
            }
            if let first = token.first, noSpaceBefore.contains(first) {
                result.append(token)
            } else if let last = result.last, noSpaceAfter.contains(last) {
                result.append(token)
            } else {
                result.append(" ")
                result.append(token)
            }
        }
        return result
    }
}
