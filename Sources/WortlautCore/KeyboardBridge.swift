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

/// Versioniertes Multi-Slot-Format (bis zu 3 freigegebene Diktate, neuestes zuerst).
private struct KeyboardBridgePayload: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 2
    var schemaVersion: Int
    var items: [KeyboardDictationResult]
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
            return "Gemeinsamer App-Speicher (\(id)) ist derzeit nicht verfügbar."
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
/// Unterstützt bis zu 3 explizit freigegebene Diktate. Die Tastatur-Erweiterung liest rein lesend (ohne Vollzugriff!).
public struct KeyboardBridge: Sendable {
    public static let maxPayloadBytes: Int = 256 * 1024
    public static let maxStoredResults: Int = 3

    public let directoryURL: URL

    public init(directoryURL: URL) {
        self.directoryURL = directoryURL.standardizedFileURL
    }

    /// Öffnet die App-Group-Brücke.
    /// `createIfMissing: false` für die Tastatur-Erweiterung (rein lesender Zugriff ohne „Vollen Zugriff“!).
    public static func appGroup(
        identifier: String = SharedInbox.defaultAppGroupID,
        createIfMissing: Bool = true
    ) throws -> KeyboardBridge {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) else {
            throw KeyboardBridgeError.appGroupUnavailable(identifier)
        }
        let dir = container.appendingPathComponent("KeyboardBridge", isDirectory: true)
        if createIfMissing {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return KeyboardBridge(directoryURL: dir)
    }

    private var resultFileURL: URL {
        directoryURL.appendingPathComponent("latest-dictation.json")
    }

    /// Speichert ein neues freigegebenes Diktat an erster Stelle und behält bis zu `maxStoredResults` (3) Einträge.
    /// Wird `replacingPreviousID` angegeben, wird ein bisheriger Eintrag desselben Transkripts atomar in derselben Transaktion ersetzt.
    public func saveResult(_ result: KeyboardDictationResult, replacingPreviousID previousID: UUID? = nil) throws {
        let normalized = try validateAndNormalize(result)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try coordinateWrite(at: resultFileURL) { url in
            var items = try readItemsLocked(at: url)
            items.removeAll { $0.id == normalized.id || (previousID != nil && $0.id == previousID) }
            items.insert(normalized, at: 0)
            if items.count > Self.maxStoredResults {
                items = Array(items.prefix(Self.maxStoredResults))
            }
            try writeItemsLocked(items, to: url, protectingID: normalized.id)
        }
    }

    /// Lädt bis zu 3 zuletzt freigegebene Diktate (neuestes zuerst). Rein lesend, legt keine Verzeichnisse an.
    public func loadRecentResults() throws -> [KeyboardDictationResult] {
        try coordinateRead(at: resultFileURL) { url in
            try readItemsLocked(at: url)
        }
    }

    public func loadLatestResult() throws -> KeyboardDictationResult? {
        try loadRecentResults().first
    }

    /// Markiert ein bestimmtes Diktat prozessübergreifend koordiniert als eingefügt (überschreibt nie andere Diktate).
    public func markInserted(id: UUID) throws {
        try coordinateWrite(at: resultFileURL) { url in
            var items = try readItemsLocked(at: url)
            guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
            guard items[idx].insertedAt == nil else { return }
            items[idx].insertedAt = Date()
            try writeItemsLocked(items, to: url)
        }
    }

    /// Ersetzt ein bestimmtes Diktat in einer einzigen koordinierten Schreibtransaktion,
    /// sofern ein Eintrag mit `expectedID` vorhanden ist (übrige Diktate bleiben erhalten; der ersetzte Eintrag wird niemals still verdrängt).
    @discardableResult
    public func replaceResult(_ result: KeyboardDictationResult, ifMatching expectedID: UUID) throws -> Bool {
        let normalized = try validateAndNormalize(result)
        return try coordinateWrite(at: resultFileURL) { url in
            var items = try readItemsLocked(at: url)
            guard let idx = items.firstIndex(where: { $0.id == expectedID }) else {
                return false
            }
            items[idx] = normalized
            try writeItemsLocked(items, to: url, protectingID: normalized.id)
            return true
        }
    }

    /// Entfernt ein einzelnes Diktat aus der Brücke (wenn danach leer, wird die Datei sauber entfernt).
    @discardableResult
    public func removeResult(id: UUID) throws -> Bool {
        try coordinateWrite(at: resultFileURL) { url in
            var items = try readItemsLocked(at: url)
            let beforeCount = items.count
            items.removeAll { $0.id == id }
            guard items.count != beforeCount else {
                return false
            }
            if items.isEmpty {
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
            } else {
                try writeItemsLocked(items, to: url)
            }
            return true
        }
    }

    /// Kompatibilitäts-Helfer: entfernt das Diktat mit passender ID.
    @discardableResult
    public func clearLatestResult(ifMatching id: UUID) throws -> Bool {
        try removeResult(id: id)
    }

    /// Entfernt sämtliche bereitgestellten Diktate aus der Tastatur-Brücke.
    public func clearAll() throws {
        try coordinateWrite(at: resultFileURL) { url in
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    // MARK: - Interne Helfer

    private func validateAndNormalize(_ result: KeyboardDictationResult) throws -> KeyboardDictationResult {
        let trimmed = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw KeyboardBridgeError.emptyText
        }
        return KeyboardDictationResult(
            id: result.id,
            text: trimmed,
            languageCode: result.languageCode,
            createdAt: result.createdAt,
            insertedAt: result.insertedAt
        )
    }

    private func writeItemsLocked(_ items: [KeyboardDictationResult], to url: URL, protectingID: UUID? = nil) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]

        var candidate = Array(items.prefix(Self.maxStoredResults))
        var data = try encoder.encode(KeyboardBridgePayload(schemaVersion: KeyboardBridgePayload.currentSchemaVersion, items: candidate))
        // Falls mehrere große Einträge zusammen > 256 KB wären, älteste ANDERE Einträge verdrängen – niemals `protectingID`.
        while data.count > Self.maxPayloadBytes, candidate.count > 1 {
            if let dropIndex = candidate.indices.reversed().first(where: { candidate[$0].id != protectingID }) {
                candidate.remove(at: dropIndex)
                data = try encoder.encode(KeyboardBridgePayload(schemaVersion: KeyboardBridgePayload.currentSchemaVersion, items: candidate))
            } else {
                break
            }
        }
        guard data.count <= Self.maxPayloadBytes else {
            throw KeyboardBridgeError.payloadTooLarge(limitKB: Self.maxPayloadBytes / 1024)
        }
        try data.write(to: url, options: .atomic)
    }

    /// Liest die Datei über einen einzigen geöffneten Dateideskriptor (`O_NOFOLLOW` + `fstat`),
    /// damit zwischen Symlink-/Größenprüfung und Lesen kein Zeitfenster entsteht.
    /// Unterstützt sowohl das neue 3-Slot-Format (v2) als auch das bisherige Einzelobjekt-Format (v1).
    private func readItemsLocked(at url: URL) throws -> [KeyboardDictationResult] {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
        if fd < 0 {
            let err = errno
            if err == ENOENT || err == ENOTDIR {
                return []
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
        if let payload = try? decoder.decode(KeyboardBridgePayload.self, from: buffer) {
            guard payload.schemaVersion >= 1, payload.schemaVersion <= KeyboardBridgePayload.currentSchemaVersion else {
                throw KeyboardBridgeError.invalidFile("Nicht unterstützte Brücken-Version \(payload.schemaVersion).")
            }
            return Array(payload.items.prefix(Self.maxStoredResults))
        }
        // Abwärtskompatibilität für bestehende Einzel-Diktat-Dateien aus Build 1–4.
        let legacySingle = try decoder.decode(KeyboardDictationResult.self, from: buffer)
        return [legacySingle]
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
