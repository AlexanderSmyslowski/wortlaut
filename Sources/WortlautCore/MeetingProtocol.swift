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

/// Anonymer, umbenennbarer Sprecher innerhalb einer einzelnen Besprechung (ohne biometrische Daten).
public struct MeetingSpeaker: Identifiable, Equatable, Codable, Sendable {
    public var id: String
    public var displayName: String

    public init(id: String, displayName: String) {
        self.id = id
        self.displayName = displayName
    }
}

/// Zeitspanne eines anonymen Sprechers innerhalb einer Besprechung (ohne jegliche biometrischen Rohdaten).
public struct DiarizedTurn: Equatable, Sendable {
    public var speakerID: String
    public var startTime: TimeInterval
    public var endTime: TimeInterval

    public init(speakerID: String, startTime: TimeInterval, endTime: TimeInterval) {
        self.speakerID = speakerID
        self.startTime = max(0, startTime)
        self.endTime = max(self.startTime, endTime)
    }
}

/// Ergebnis einer lokalen Sprechertrennung für eine einzelne Besprechung.
public struct DiarizationResult: Equatable, Sendable {
    public var speakers: [MeetingSpeaker]
    public var turns: [DiarizedTurn]

    public init(speakers: [MeetingSpeaker], turns: [DiarizedTurn]) {
        self.speakers = speakers
        self.turns = turns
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
    /// Optionale Sprecherliste aus der lokalen Beta-Sprechertrennung (rückwärtskompatibel: Standard leer).
    public var speakers: [MeetingSpeaker]

    public init(
        title: String,
        recordedAt: Date = Date(),
        durationSeconds: TimeInterval,
        languageCode: String,
        consentConfirmed: Bool,
        sections: [MeetingSection],
        speakers: [MeetingSpeaker] = []
    ) {
        self.title = title
        self.recordedAt = recordedAt
        self.durationSeconds = max(0, durationSeconds)
        self.languageCode = languageCode
        self.consentConfirmed = consentConfirmed
        self.sections = sections
        self.speakers = speakers
    }

    private enum CodingKeys: String, CodingKey {
        case title
        case recordedAt
        case durationSeconds
        case languageCode
        case consentConfirmed
        case sections
        case speakers
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try container.decode(String.self, forKey: .title)
        self.recordedAt = try container.decode(Date.self, forKey: .recordedAt)
        self.durationSeconds = try container.decode(TimeInterval.self, forKey: .durationSeconds)
        self.languageCode = try container.decode(String.self, forKey: .languageCode)
        self.consentConfirmed = try container.decode(Bool.self, forKey: .consentConfirmed)
        self.sections = try container.decode([MeetingSection].self, forKey: .sections)
        self.speakers = try container.decodeIfPresent([MeetingSpeaker].self, forKey: .speakers) ?? []
    }

    /// Benennt einen Sprecher sicher um (z. B. `Sprecher 1` → `Alexander`) und aktualisiert gezielt
    /// alle `**AlterName:**`-Zeilenanfänge sowie die Sprecher-Metazeile im Markdown, ohne Body-Korrekturen zu zerstören.
    @discardableResult
    public mutating func renameSpeaker(
        id: String,
        to newName: String,
        updatingMarkdown currentMarkdown: String? = nil
    ) -> String {
        guard let idx = speakers.firstIndex(where: { $0.id == id }) else {
            return currentMarkdown ?? renderMarkdown()
        }
        let fallback = "Sprecher \(idx + 1)"
        let oldLabel = MeetingTranscriptFormatter.sanitizeSpeakerName(speakers[idx].displayName, fallback: fallback)
        var newLabel = MeetingTranscriptFormatter.sanitizeSpeakerName(newName, fallback: fallback)
        // Verhindert unbeabsichtigtes Verschmelzen zweier unterschiedlicher Sprecher bei identischem Namen.
        let otherLabels = Set(
            speakers.enumerated()
                .filter { $0.offset != idx }
                .map { MeetingTranscriptFormatter.sanitizeSpeakerName($0.element.displayName, fallback: "Sprecher \($0.offset + 1)").lowercased() }
        )
        if otherLabels.contains(newLabel.lowercased()) {
            let base = newLabel
            var suffix = 2
            while true {
                let suffixText = " \(suffix)"
                let maxBaseLen = max(1, 60 - suffixText.count)
                let trimmedBase = String(base.prefix(maxBaseLen)).trimmingCharacters(in: .whitespaces)
                let candidate = "\(trimmedBase)\(suffixText)"
                if !otherLabels.contains(candidate.lowercased()) {
                    newLabel = candidate
                    break
                }
                suffix += 1
            }
        }
        guard oldLabel != newLabel else {
            return currentMarkdown ?? renderMarkdown()
        }

        let oldSpeakerListLine = Self.speakerSummaryLine(for: speakers)
        speakers[idx].displayName = newLabel
        let newSpeakerListLine = Self.speakerSummaryLine(for: speakers)

        let oldPrefix = "**\(oldLabel):**"
        let newPrefix = "**\(newLabel):**"

        for sIdx in sections.indices {
            sections[sIdx].text = Self.replaceSpeakerPrefix(
                in: sections[sIdx].text,
                oldPrefix: oldPrefix,
                newPrefix: newPrefix
            )
        }

        if let currentMarkdown {
            var updated = Self.replaceSpeakerPrefix(
                in: currentMarkdown,
                oldPrefix: oldPrefix,
                newPrefix: newPrefix
            )
            if let oldLine = oldSpeakerListLine, let newLine = newSpeakerListLine {
                var lines = updated.components(separatedBy: "\n")
                if let metaIdx = lines.firstIndex(of: oldLine) {
                    lines[metaIdx] = newLine
                    updated = lines.joined(separator: "\n")
                }
            }
            return updated
        }
        return renderMarkdown()
    }

    private static func speakerSummaryLine(for speakers: [MeetingSpeaker]) -> String? {
        guard !speakers.isEmpty else { return nil }
        let names = speakers.enumerated().map { idx, sp in
            MeetingTranscriptFormatter.sanitizeSpeakerName(sp.displayName, fallback: "Sprecher \(idx + 1)")
        }
        return "- **Sprecher (lokal, Beta):** \(names.joined(separator: ", "))"
    }

    private static func replaceSpeakerPrefix(in text: String, oldPrefix: String, newPrefix: String) -> String {
        let lines = text.components(separatedBy: "\n")
        return lines.map { line in
            if line.hasPrefix(oldPrefix) {
                return newPrefix + line.dropFirst(oldPrefix.count)
            }
            return line
        }.joined(separator: "\n")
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
            if speakers.isEmpty {
                lines.append("- **Hinweis:** Alle Anwesenden wurden vor Beginn über die lokale Aufnahme informiert.")
            } else {
                lines.append("- **Hinweis:** Alle Anwesenden wurden vor Beginn über die lokale Aufnahme und die rein lokale Sprecherzuordnung (ohne Stimmprofile) informiert.")
            }
        }
        if let speakerLine = Self.speakerSummaryLine(for: speakers) {
            lines.append(speakerLine)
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

    /// Bereinigt Sprechernamen für sicheres Markdown (`**Name:**` ohne Formatbruch).
    public static func sanitizeSpeakerName(_ raw: String, fallback: String) -> String {
        var cleaned = sanitizeHeading(raw, fallback: "")
            .replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: ":", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.count > 60 {
            cleaned = String(cleaned.prefix(60)).trimmingCharacters(in: .whitespaces)
        }
        return cleaned.isEmpty ? fallback : cleaned
    }

    /// Gruppiert zeitgestempelte Segmente bei längeren Sprechpausen (`>= pauseThresholdSeconds`) zu Absätzen.
    public static func formatParagraphs(
        segments: [TimedSegment],
        fallbackText: String,
        vocabulary: Vocabulary = Vocabulary(),
        pauseThresholdSeconds: TimeInterval = defaultPauseThresholdSeconds,
        speakerTurns: [DiarizedTurn] = [],
        speakers: [MeetingSpeaker] = []
    ) -> String {
        let cleanedSegments = segments
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.startTime < $1.startTime }

        guard !cleanedSegments.isEmpty else {
            let trimmed = fallbackText.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "" : vocabulary.apply(to: trimmed)
        }

        let threshold = max(0.5, pauseThresholdSeconds)
        let speakerNameByID: [String: String] = Dictionary(
            uniqueKeysWithValues: speakers.enumerated().map { idx, sp in
                (sp.id, sanitizeSpeakerName(sp.displayName, fallback: "Sprecher \(idx + 1)"))
            }
        )
        let useSpeakers = !speakerTurns.isEmpty && !speakerNameByID.isEmpty

        struct ParagraphBucket {
            var speakerID: String?
            var tokens: [String]
        }

        var paragraphs: [ParagraphBucket] = []
        var previousEnd: TimeInterval?

        for seg in cleanedSegments {
            let token = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { continue }
            let matchedSpeaker: String? = useSpeakers
                ? bestSpeakerID(for: seg, turns: speakerTurns)
                : nil

            let isPauseBreak = previousEnd.map { (seg.startTime - $0) >= threshold } ?? false
            let isSpeakerChange: Bool = {
                guard let last = paragraphs.last else { return true }
                if useSpeakers, let matchedSpeaker, let prevSpeaker = last.speakerID {
                    return matchedSpeaker != prevSpeaker
                }
                return false
            }()

            if paragraphs.isEmpty || isPauseBreak || isSpeakerChange {
                let effectiveSpeaker = matchedSpeaker ?? paragraphs.last?.speakerID
                paragraphs.append(ParagraphBucket(speakerID: effectiveSpeaker, tokens: [token]))
            } else {
                if paragraphs[paragraphs.count - 1].speakerID == nil, let matchedSpeaker {
                    paragraphs[paragraphs.count - 1].speakerID = matchedSpeaker
                }
                paragraphs[paragraphs.count - 1].tokens.append(token)
            }
            let segEnd = seg.startTime + max(0, seg.duration)
            previousEnd = max(previousEnd ?? segEnd, segEnd)
        }

        let rendered = paragraphs.compactMap { bucket -> String? in
            let joined = joinTokens(bucket.tokens)
            guard !joined.isEmpty else { return nil }
            let corrected = vocabulary.apply(to: joined)
            if useSpeakers, let spID = bucket.speakerID, let label = speakerNameByID[spID] {
                return "**\(label):** \(corrected)"
            }
            return corrected
        }
        return rendered.joined(separator: "\n\n")
    }

    private static func bestSpeakerID(for segment: TimedSegment, turns: [DiarizedTurn]) -> String? {
        let segStart = segment.startTime
        let segEnd = segment.startTime + max(0.05, segment.duration)

        var bestOverlapID: String?
        var bestOverlap: TimeInterval = 0

        for turn in turns {
            let overlap = min(segEnd, turn.endTime) - max(segStart, turn.startTime)
            if overlap > bestOverlap {
                bestOverlap = overlap
                bestOverlapID = turn.speakerID
            }
        }
        if let bestOverlapID {
            return bestOverlapID
        }

        // Fallback: zeitlich nächster Turn innerhalb <= 1,5 s (bei kleiner ASR-Timestamp-Verschiebung)
        let segMid = (segStart + segEnd) * 0.5
        var nearestID: String?
        var nearestDistance: TimeInterval = 1.5
        for turn in turns {
            let dist: TimeInterval
            if segMid < turn.startTime {
                dist = turn.startTime - segMid
            } else if segMid > turn.endTime {
                dist = segMid - turn.endTime
            } else {
                dist = 0
            }
            if dist <= nearestDistance {
                nearestDistance = dist
                nearestID = turn.speakerID
            }
        }
        return nearestID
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

    /// Ordnet transkribierte Chunks (mit oder ohne Wort-Timestamps) den Abschnittsmarken zu und trennt Absätze (optional mit Sprecher-Labels).
    public static func buildSections(
        chunks: [TranscribedMeetingChunk],
        markers: [MeetingMarker],
        vocabulary: Vocabulary = Vocabulary(),
        pauseThresholdSeconds: TimeInterval = defaultPauseThresholdSeconds,
        speakerTurns: [DiarizedTurn] = [],
        speakers: [MeetingSpeaker] = []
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
                    pauseThresholdSeconds: pauseThresholdSeconds,
                    speakerTurns: speakerTurns,
                    speakers: speakers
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
