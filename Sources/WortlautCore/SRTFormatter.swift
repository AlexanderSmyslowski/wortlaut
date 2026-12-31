import Foundation

/// Ein einzelnes zeitgestempeltes Textsegment (z. B. aus Apple Speech oder TinyASR).
public struct TimedSegment: Equatable, Sendable {
    public let startTime: TimeInterval
    public let duration: TimeInterval
    public let text: String

    public init(startTime: TimeInterval, duration: TimeInterval, text: String) {
        self.startTime = max(0, startTime)
        self.duration = max(0, duration)
        self.text = text
    }

    public var endTime: TimeInterval {
        startTime + duration
    }
}

/// Formatiert zeitgestempelte Segmente in saubere SRT-Untertitel und wendet das Wörterbuch cue-weise an.
public enum SRTFormatter {
    public static func format(
        segments: [TimedSegment],
        vocabulary: Vocabulary = Vocabulary(),
        maxCueDuration: TimeInterval = 5.0,
        maxCharactersPerCue: Int = 84,
        pauseSplitThreshold: TimeInterval = 0.8
    ) -> String {
        let nonEmpty = segments.filter {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !nonEmpty.isEmpty else { return "" }

        struct Cue {
            var start: TimeInterval
            var end: TimeInterval
            var parts: [String]
        }

        var cues: [Cue] = []
        var current: Cue?

        func flushCurrent() {
            guard let cue = current else { return }
            cues.append(cue)
            current = nil
        }

        for seg in nonEmpty {
            let word = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let segStart = max(0, seg.startTime)
            let segEnd = max(segStart + 0.1, seg.endTime)

            if var cue = current {
                let gap = segStart - cue.end
                let projectedDuration = segEnd - cue.start
                let projectedLength = cue.parts.joined(separator: " ").count + 1 + word.count
                let previousEndsSentence = cue.parts.last.map { last in
                    last.hasSuffix(".") || last.hasSuffix("!") || last.hasSuffix("?")
                } ?? false

                if previousEndsSentence || gap >= pauseSplitThreshold || projectedDuration > maxCueDuration || projectedLength > maxCharactersPerCue {
                    flushCurrent()
                    current = Cue(start: segStart, end: segEnd, parts: [word])
                } else {
                    cue.end = max(cue.end, segEnd)
                    cue.parts.append(word)
                    current = cue
                }
            } else {
                current = Cue(start: segStart, end: segEnd, parts: [word])
            }
        }
        flushCurrent()

        var blocks: [String] = []
        for cue in cues {
            let joined = cue.parts.joined(separator: " ")
            let text = vocabulary.apply(to: joined).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let startStr = formatTimestamp(cue.start)
            let endStr = formatTimestamp(max(cue.start + 0.1, cue.end))
            blocks.append("\(blocks.count + 1)\n\(startStr) --> \(endStr)\n\(text)")
        }
        return blocks.joined(separator: "\n\n")
    }

    public static func formatTimestamp(_ seconds: TimeInterval) -> String {
        let clamped = max(0, seconds)
        let totalMillis = Int((clamped * 1000.0).rounded())
        let ms = totalMillis % 1000
        let totalSeconds = totalMillis / 1000
        let s = totalSeconds % 60
        let m = (totalSeconds / 60) % 60
        let h = totalSeconds / 3600
        return String(format: "%02d:%02d:%02d,%03d", h, m, s, ms)
    }
}
