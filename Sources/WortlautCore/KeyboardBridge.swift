import Darwin
import Foundation

/// Ein abgeschlossenes Offline-Diktat, das zwischen Haupt-App und Tastatur-Erweiterung über die App Group geteilt wird.
public struct KeyboardDictationResult: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let text: String
    public let languageCode: String
    public let createdAt: Date
    public var insertedAt: Date?

    public init(
        id: UUID = UUID(),
        text: String,
        languageCode: String,
        createdAt: Date = Date(),
        insertedAt: Date? = nil
    ) {
        self.id = id
        self.text = text
        self.languageCode = languageCode
        self.createdAt = createdAt
        self.insertedAt = insertedAt
    }

    public var isUninserted: Bool {
        insertedAt == nil
    }
}

public enum KeyboardBridgeError: LocalizedError, Sendable {
    case appGroupUnavailable(String)
    case emptyText
    case payloadTooLarge(limitKB: Int)
    case invalidFile(String)
    case coordinationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .appGroupUnavailable(let id):
            return "Gemeinsamer App-Speicher (\(id)) ist nicht verfügbar. Bitte prüfen Sie „Vollen Zugriff“ in den Tastatur-Einstellungen."
        case .emptyText:
            return "Kein Diktattext zum Speichern vorhanden."
        case .payloadTooLarge(let limitKB):
            return "Der Diktattext überschreitet das Limit von \(limitKB) KB."
        case .invalidFile(let detail):
            return "Tastatur-Übergabedatei konnte nicht gelesen werden: \(detail)"
        case .coordinationFailed(let detail):
            return "Dateizugriff konnte nicht koordiniert werden: \(detail)"
        }
    }
}

/// Erzeugt und validiert Deep-Links (`wortlaut://dictate?lang=de`) strikt ohne stille Fallbacks.
public enum KeyboardDeepLink {
    public static let scheme = "wortlaut"
    public static let dictateHost = "dictate"
    public static let inboxHost = "inbox"

    public static func dictateURL(language: TranscriptionLanguage) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = dictateHost
        components.queryItems = [
            URLQueryItem(name: "lang", value: language.rawValue),
        ]
        return components.url ?? URL(string: "wortlaut://dictate")!
    }

    /// Validiert `wortlaut://dictate` streng: lehnt zusätzliche Pfade, unbekannte Parameter,
    /// doppelte `lang`-Angaben und ungültige Sprachcodes ab.
    public static func parseDictateRequest(from url: URL) -> TranscriptionLanguage? {
        guard url.scheme?.lowercased() == scheme,
              url.host?.lowercased() == dictateHost,
              url.port == nil,
              url.fragment == nil else {
            return nil
        }
        guard url.path.isEmpty || url.path == "/" else {
            return nil
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let items = components.queryItems ?? []
        if items.isEmpty {
            return .german
        }
        guard items.count == 1,
              let item = items.first,
              item.name == "lang",
              let rawLang = item.value,
              let parsed = TranscriptionLanguage(isoCode: rawLang) else {
            return nil
        }
        return parsed
    }
}

/// Prozessübergreifend koordinierte, atomare Datei-Brücke zwischen `WortlautIOS` und `WortlautKeyboardExtension`.
public struct KeyboardBridge: Sendable {
    public static let maxPayloadBytes: Int = 256 * 1024

    public let directoryURL: URL

    public init(directoryURL: URL) {
        self.directoryURL = directoryURL.standardizedFileURL
    }

    public static func appGroup(identifier: String = SharedInbox.defaultAppGroupID) throws -> KeyboardBridge {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) else {
            throw KeyboardBridgeError.appGroupUnavailable(identifier)
        }
        let dir = container.appendingPathComponent("KeyboardBridge", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return KeyboardBridge(directoryURL: dir)
    }

    private var resultFileURL: URL {
        directoryURL.appendingPathComponent("latest-dictation.json")
    }

    public func saveResult(_ result: KeyboardDictationResult) throws {
        let trimmed = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw KeyboardBridgeError.emptyText
        }
        let normalized = KeyboardDictationResult(
            id: result.id,
            text: trimmed,
            languageCode: result.languageCode,
            createdAt: result.createdAt,
            insertedAt: result.insertedAt
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(normalized)
        guard data.count <= Self.maxPayloadBytes else {
            throw KeyboardBridgeError.payloadTooLarge(limitKB: Self.maxPayloadBytes / 1024)
        }
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try coordinateWrite(at: resultFileURL) { url in
            try data.write(to: url, options: .atomic)
        }
    }

    public func loadLatestResult() throws -> KeyboardDictationResult? {
        try coordinateRead(at: resultFileURL) { url in
            try readResultLocked(at: url)
        }
    }

    /// Markiert ein bestimmtes Diktat prozessübergreifend koordiniert als eingefügt (überschreibt nie neuere Diktate).
    public func markInserted(id: UUID) throws {
        try coordinateWrite(at: resultFileURL) { url in
            guard var latest = try readResultLocked(at: url), latest.id == id else { return }
            guard latest.insertedAt == nil else { return }
            latest.insertedAt = Date()
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(latest)
            guard data.count <= Self.maxPayloadBytes else {
                throw KeyboardBridgeError.payloadTooLarge(limitKB: Self.maxPayloadBytes / 1024)
            }
            try data.write(to: url, options: .atomic)
        }
    }

    /// Ersetzt das hinterlegte Diktat in einer einzigen koordinierten Schreibtransaktion,
    /// sofern die aktuelle Bridge-ID noch mit `expectedID` übereinstimmt.
    @discardableResult
    public func replaceResult(_ result: KeyboardDictationResult, ifMatching expectedID: UUID) throws -> Bool {
        let trimmed = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw KeyboardBridgeError.emptyText
        }
        let normalized = KeyboardDictationResult(
            id: result.id,
            text: trimmed,
            languageCode: result.languageCode,
            createdAt: result.createdAt,
            insertedAt: result.insertedAt
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(normalized)
        guard data.count <= Self.maxPayloadBytes else {
            throw KeyboardBridgeError.payloadTooLarge(limitKB: Self.maxPayloadBytes / 1024)
        }
        return try coordinateWrite(at: resultFileURL) { url in
            guard let latest = try readResultLocked(at: url), latest.id == expectedID else {
                return false
            }
            try data.write(to: url, options: .atomic)
            return true
        }
    }

    /// Entfernt das hinterlegte Diktat nur dann, wenn die ID noch mit dem angezeigten Stand übereinstimmt.
    @discardableResult
    public func clearLatestResult(ifMatching id: UUID) throws -> Bool {
        try coordinateWrite(at: resultFileURL) { url in
            guard let latest = try readResultLocked(at: url), latest.id == id else {
                return false
            }
            try FileManager.default.removeItem(at: url)
            return true
        }
    }

    /// Liest die Datei über einen einzigen geöffneten Dateideskriptor (`O_NOFOLLOW` + `fstat`),
    /// damit zwischen Symlink-/Größenprüfung und Lesen kein Zeitfenster entsteht.
    private func readResultLocked(at url: URL) throws -> KeyboardDictationResult? {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
        if fd < 0 {
            let err = errno
            if err == ENOENT {
                return nil
            }
            if err == ELOOP {
                throw KeyboardBridgeError.invalidFile("Symbolische Links sind nicht erlaubt.")
            }
            throw KeyboardBridgeError.invalidFile(String(cString: strerror(err)))
        }
        defer { Darwin.close(fd) }

        var st = stat()
        guard Darwin.fstat(fd, &st) == 0 else {
            throw KeyboardBridgeError.invalidFile(String(cString: strerror(errno)))
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw KeyboardBridgeError.invalidFile("Keine reguläre Datei.")
        }
        let fileSize = Int(st.st_size)
        guard fileSize > 0 else {
            throw KeyboardBridgeError.invalidFile("Datei ist leer.")
        }
        guard fileSize <= Self.maxPayloadBytes else {
            throw KeyboardBridgeError.payloadTooLarge(limitKB: Self.maxPayloadBytes / 1024)
        }

        var buffer = Data(count: fileSize)
        var totalRead = 0
        let readOK = buffer.withUnsafeMutableBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress else { return false }
            while totalRead < fileSize {
                let n = Darwin.read(fd, base.advanced(by: totalRead), fileSize - totalRead)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { break }
                totalRead += n
            }
            return true
        }
        guard readOK else {
            throw KeyboardBridgeError.invalidFile(String(cString: strerror(errno)))
        }
        buffer.count = totalRead

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(KeyboardDictationResult.self, from: buffer)
    }

    private func coordinateRead<T>(at url: URL, _ body: (URL) throws -> T) throws -> T {
        let coordinator = NSFileCoordinator()
        var coordError: NSError?
        var innerResult: Result<T, Error>?
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordError) { coordURL in
            innerResult = Result { try body(coordURL) }
        }
        if let coordError {
            throw KeyboardBridgeError.coordinationFailed(coordError.localizedDescription)
        }
        guard let innerResult else {
            throw KeyboardBridgeError.coordinationFailed("Koordinierter Lesevorgang wurde nicht ausgeführt.")
        }
        return try innerResult.get()
    }

    private func coordinateWrite<T>(at url: URL, _ body: (URL) throws -> T) throws -> T {
        let coordinator = NSFileCoordinator()
        var coordError: NSError?
        var innerResult: Result<T, Error>?
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { coordURL in
            innerResult = Result { try body(coordURL) }
        }
        if let coordError {
            throw KeyboardBridgeError.coordinationFailed(coordError.localizedDescription)
        }
        guard let innerResult else {
            throw KeyboardBridgeError.coordinationFailed("Koordinierter Schreibvorgang wurde nicht ausgeführt.")
        }
        return try innerResult.get()
    }
}
