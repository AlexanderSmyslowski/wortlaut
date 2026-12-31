import Foundation

public struct MultipartPart: Equatable, Sendable {
    public var name: String
    public var filename: String?
    public var contentType: String?
    public var data: Data

    public init(name: String, filename: String? = nil, contentType: String? = nil, data: Data) {
        self.name = name
        self.filename = filename
        self.contentType = contentType
        self.data = data
    }
}

public enum MultipartError: LocalizedError, Sendable {
    case invalidContentType
    case missingBoundary
    case malformedBody

    public var errorDescription: String? {
        switch self {
        case .invalidContentType: return "Erwartet wird Content-Type multipart/form-data."
        case .missingBoundary: return "Content-Type enthält kein multipart-Boundary."
        case .malformedBody: return "Die Multipart-Anfrage ist unvollständig oder ungültig."
        }
    }
}

/// Strenger, abhängigkeitsfreier RFC-7578-Parser für `POST /v1/audio/transcriptions`.
public enum MultipartParser {
    public static func extractBoundary(from contentType: String) -> String? {
        let segments = contentType.split(separator: ";")
        guard let mediaType = segments.first?.trimmingCharacters(in: .whitespaces).lowercased(),
              mediaType == "multipart/form-data" else {
            return nil
        }
        for segment in segments.dropFirst() {
            let trimmed = segment.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("boundary=") {
                var value = String(trimmed.dropFirst("boundary=".count))
                if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                    value = String(value.dropFirst().dropLast())
                }
                guard !value.isEmpty, value.count <= 70, !value.contains("\r"), !value.contains("\n") else {
                    return nil
                }
                return value
            }
        }
        return nil
    }

    public static func parse(body: Data, boundary: String) throws -> [MultipartPart] {
        guard !boundary.isEmpty,
              let firstDelimiter = "--\(boundary)\r\n".data(using: .utf8),
              let nextDelimiter = "\r\n--\(boundary)".data(using: .utf8),
              let headerSep = "\r\n\r\n".data(using: .utf8),
              let crlf = "\r\n".data(using: .utf8),
              let doubleDash = "--".data(using: .utf8) else {
            throw MultipartError.malformedBody
        }

        // Der Body muss exakt mit `--<boundary>\r\n` beginnen.
        guard body.starts(with: firstDelimiter) else {
            throw MultipartError.malformedBody
        }

        var parts: [MultipartPart] = []
        var partStart = body.startIndex + firstDelimiter.count
        var sawClosingBoundary = false

        while partStart < body.endIndex {
            // Nächste echte Boundary-Zeile suchen (`\r\n--<boundary>` gefolgt von `\r\n` oder `--`).
            var searchFrom = partStart
            var foundBoundaryStart: Data.Index?
            var foundIsClosing = false
            var nextPartStart: Data.Index = body.endIndex

            while let cand = body.range(of: nextDelimiter, in: searchFrom..<body.endIndex) {
                let after = cand.upperBound
                if after + 2 <= body.endIndex, body[after..<(after + 2)] == crlf {
                    foundBoundaryStart = cand.lowerBound
                    foundIsClosing = false
                    nextPartStart = after + 2
                    break
                } else if after + 2 <= body.endIndex, body[after..<(after + 2)] == doubleDash {
                    // Abschluss-Boundary erlaubt optionales nachgestelltes CRLF.
                    let trail = after + 2
                    let validTrail = trail == body.endIndex
                        || (trail + 2 == body.endIndex && body[trail..<(trail + 2)] == crlf)
                    if validTrail {
                        foundBoundaryStart = cand.lowerBound
                        foundIsClosing = true
                        nextPartStart = body.endIndex
                        break
                    }
                }
                // Zufälliges Vorkommen in Binärdaten – weiter suchen.
                searchFrom = cand.lowerBound + 2
            }

            guard let partEnd = foundBoundaryStart else {
                throw MultipartError.malformedBody
            }

            guard let sepRange = body.range(of: headerSep, in: partStart..<partEnd) else {
                throw MultipartError.malformedBody
            }

            let headerData = body[partStart..<sepRange.lowerBound]
            let payload = Data(body[sepRange.upperBound..<partEnd])
            guard let headerText = String(data: headerData, encoding: .utf8) else {
                throw MultipartError.malformedBody
            }

            var fieldName: String?
            var filename: String?
            var contentType: String?

            for line in headerText.components(separatedBy: "\r\n") {
                let lower = line.lowercased()
                if lower.hasPrefix("content-disposition:") {
                    fieldName = parseDispositionParam("name", in: line)
                    filename = parseDispositionParam("filename", in: line)
                } else if lower.hasPrefix("content-type:") {
                    contentType = line.dropFirst("content-type:".count).trimmingCharacters(in: .whitespaces)
                }
            }

            guard let name = fieldName, !name.isEmpty else {
                throw MultipartError.malformedBody
            }
            parts.append(MultipartPart(name: name, filename: filename, contentType: contentType, data: payload))

            if foundIsClosing {
                sawClosingBoundary = true
                break
            }
            partStart = nextPartStart
        }

        guard sawClosingBoundary else {
            throw MultipartError.malformedBody
        }
        return parts
    }

    private static func parseDispositionParam(_ key: String, in headerLine: String) -> String? {
        for segment in headerLine.split(separator: ";") {
            let trimmed = segment.trimmingCharacters(in: .whitespaces)
            let prefix = "\(key)="
            if trimmed.lowercased().hasPrefix(prefix) {
                var val = String(trimmed.dropFirst(prefix.count))
                if val.hasPrefix("\""), val.hasSuffix("\""), val.count >= 2 {
                    val = String(val.dropFirst().dropLast())
                }
                return val
            }
        }
        return nil
    }
}
