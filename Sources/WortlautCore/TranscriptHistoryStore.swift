import Darwin
import Foundation

public enum TranscriptHistoryError: LocalizedError, Sendable {
    case symlinkNotAllowed
    case invalidFileType
    case fileTooLarge(limitKB: Int)
    case corruptData(String)
    case unsupportedSchemaVersion(Int)
    case kvsUnavailable

    public var errorDescription: String? {
        switch self {
        case .symlinkNotAllowed:
            return "Symbolische Links sind für den Verlauf nicht zulässig."
        case .invalidFileType:
            return "Ungültiger Dateityp für den Verlauf."
        case .fileTooLarge(let limitKB):
            return "Der Verlauf überschreitet das Größenlimit von \(limitKB) KB."
        case .corruptData(let detail):
            return "Der Verlauf konnte nicht gelesen werden: \(detail)"
        case .unsupportedSchemaVersion(let version):
            return "Der Verlauf nutzt eine neuere Version (\(version)). Bitte aktualisieren Sie Wortlaut."
        case .kvsUnavailable:
            return "iCloud-Verlaufsabgleich ist derzeit nicht verfügbar."
        }
    }
}

/// Einzelner synchronisierter Verlaufseintrag mit Zeitstempel der letzten Änderung (z. B. nach Inline-Bearbeitung).
public struct SyncedTranscriptEntry: Codable, Equatable, Sendable {
    public var result: TranscriptionResult
    public var updatedAt: Date

    public init(result: TranscriptionResult, updatedAt: Date? = nil) {
        self.result = result
        self.updatedAt = updatedAt ?? result.createdAt
    }
}

/// Konfliktfreier Sync-Zustand für Transkripte (Eintrag-ID + `updatedAt` + dauerhafte Löschmarken).
public struct TranscriptHistorySyncState: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var entries: [UUID: SyncedTranscriptEntry]
    public var tombstones: [UUID: Date]

    public init(
        schemaVersion: Int = TranscriptHistorySyncState.currentSchemaVersion,
        entries: [UUID: SyncedTranscriptEntry] = [:],
        tombstones: [UUID: Date] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.entries = entries
        self.tombstones = tombstones
    }

    public static func fromResults(_ results: [TranscriptionResult]) -> TranscriptHistorySyncState {
        var state = TranscriptHistorySyncState()
        for result in results {
            state.entries[result.id] = SyncedTranscriptEntry(result: result, updatedAt: result.createdAt)
        }
        return state
    }

    /// Sortiert alle aktiven Einträge deterministisch (neueste zuerst), begrenzt auf `maxEntries`.
    public func orderedResults(maxEntries: Int = TranscriptHistoryStore.defaultMaxEntries) -> [TranscriptionResult] {
        let sorted = entries.values
            .map(\.result)
            .sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        return Array(sorted.prefix(max(1, maxEntries)))
    }

    /// Fügt einen Eintrag hinzu oder aktualisiert dessen Text/Metadaten mit garantiertem Zeitabstand (> 10 ms) zu früheren Ständen.
    public mutating func upsert(_ result: TranscriptionResult, at now: Date = Date()) {
        var timestamp = max(now, result.createdAt)
        if let deletedAt = tombstones[result.id], timestamp < deletedAt.addingTimeInterval(0.01) {
            timestamp = deletedAt.addingTimeInterval(0.01)
        }
        if let existing = entries[result.id], timestamp < existing.updatedAt.addingTimeInterval(0.01) {
            timestamp = existing.updatedAt.addingTimeInterval(0.01)
        }
        entries[result.id] = SyncedTranscriptEntry(result: result, updatedAt: timestamp)
    }

    /// Markiert einen Eintrag per Tombstone als gelöscht, sodass andere Geräte ihn ebenfalls entfernen.
    public mutating func delete(id: UUID, at now: Date = Date()) {
        let existingUpdated = entries[id]?.updatedAt
        entries.removeValue(forKey: id)
        var effectiveDeleteAt = now
        if let existingUpdated, effectiveDeleteAt < existingUpdated.addingTimeInterval(0.01) {
            effectiveDeleteAt = existingUpdated.addingTimeInterval(0.01)
        }
        if let prev = tombstones[id] {
            tombstones[id] = max(prev, effectiveDeleteAt)
        } else {
            tombstones[id] = effectiveDeleteAt
        }
    }

    /// Markiert sämtliche aktuell bekannten Einträge als gelöscht.
    public mutating func clearAll(at now: Date = Date()) {
        for id in Array(entries.keys) {
            delete(id: id, at: now)
        }
    }

    /// Begrenzt die Anzahl lokal vorgehaltener Einträge (ohne Löschmarken anzutasten).
    public mutating func trimLocalEntries(maxEntries: Int) {
        let limit = max(1, maxEntries)
        guard entries.count > limit else { return }
        let keepIDs = Set(orderedResults(maxEntries: limit).map(\.id))
        entries = entries.filter { keepIDs.contains($0.key) }
    }

    /// Kommutatives, konfliktfreies Zusammenführen zweier Geräte-Verläufe.
    /// Da ältere Einträge aus dem kompakten iCloud-Budget verdrängt werden können, ist der Merge eine echte Union:
    /// Nur explizite Tombstones entfernen einen Eintrag.
    public static func merge(
        local: TranscriptHistorySyncState,
        remote: TranscriptHistorySyncState
    ) -> TranscriptHistorySyncState {
        var allIDs = Set(local.entries.keys)
        allIDs.formUnion(remote.entries.keys)
        allIDs.formUnion(local.tombstones.keys)
        allIDs.formUnion(remote.tombstones.keys)

        var mergedEntries: [UUID: SyncedTranscriptEntry] = [:]
        var mergedTombstones: [UUID: Date] = [:]

        for id in allIDs {
            let latestTombstone: Date? = {
                switch (local.tombstones[id], remote.tombstones[id]) {
                case (let a?, let b?): return max(a, b)
                case (let a?, nil): return a
                case (nil, let b?): return b
                case (nil, nil): return nil
                }
            }()

            if let deletedAt = latestTombstone {
                mergedTombstones[id] = deletedAt
            }

            let localEntry: SyncedTranscriptEntry? = {
                guard let e = local.entries[id] else { return nil }
                if let deletedAt = latestTombstone, e.updatedAt <= deletedAt { return nil }
                return e
            }()
            let remoteEntry: SyncedTranscriptEntry? = {
                guard let e = remote.entries[id] else { return nil }
                if let deletedAt = latestTombstone, e.updatedAt <= deletedAt { return nil }
                return e
            }()

            switch (localEntry, remoteEntry) {
            case (let a?, let b?):
                if isPreferred(a, over: b) {
                    mergedEntries[id] = a
                } else {
                    mergedEntries[id] = b
                }
            case (let a?, nil):
                mergedEntries[id] = a
            case (nil, let b?):
                mergedEntries[id] = b
            case (nil, nil):
                break
            }
        }

        return TranscriptHistorySyncState(
            schemaVersion: currentSchemaVersion,
            entries: mergedEntries,
            tombstones: mergedTombstones
        )
    }

    private static func isPreferred(_ a: SyncedTranscriptEntry, over b: SyncedTranscriptEntry) -> Bool {
        if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
        if a.result.text != b.result.text { return a.result.text.count > b.result.text.count || (a.result.text.count == b.result.text.count && a.result.text < b.result.text) }
        return a.result.sourceName <= b.result.sourceName
    }
}

/// Stiller, konfliktfreier iCloud-KVS-Abgleich für den Transkriptions-Verlauf (iPhone ↔ Mac).
/// Hält das Cloud-Paket strikt unter 56 KB (sicher unter Apples 64-KB-Schlüssellimit und lässt > 940 KB für das Wörterbuch frei).
/// Riesige Einzel-Transkripte (> 40 KB UTF-8) bleiben lokal erhalten, ohne den Cloud-Sync zu blockieren.
public struct TranscriptHistoryKVSSync: Sendable {
    public static let storageKey = "wortlaut.history.sync.v1"
    public static let maxCloudPayloadBytes = 56 * 1024
    public static let maxSingleEntryTextBytes = 40 * 1024

    private let backend: any KeyValueSyncBackend

    public init(backend: any KeyValueSyncBackend = AppleUbiquitousKVBackend()) {
        self.backend = backend
    }

    public func pullRemoteState() throws -> TranscriptHistorySyncState? {
        guard backend.synchronize() else {
            throw TranscriptHistoryError.kvsUnavailable
        }
        let data: Data
        switch backend.readEntry(forKey: Self.storageKey) {
        case .missing:
            return nil
        case .unexpectedType:
            throw TranscriptHistoryError.corruptData("Unerwarteter Datentyp im iCloud-Verlaufsschlüssel.")
        case .data(let raw):
            data = raw
        }
        guard !data.isEmpty else {
            throw TranscriptHistoryError.corruptData("Leere iCloud-Verlaufsdaten.")
        }
        guard data.count <= Self.maxCloudPayloadBytes * 2 else {
            throw TranscriptHistoryError.fileTooLarge(limitKB: Self.maxCloudPayloadBytes / 1024)
        }
        let decoder = TranscriptHistoryStore.makeDecoder()
        let decoded: TranscriptHistorySyncState
        do {
            decoded = try decoder.decode(TranscriptHistorySyncState.self, from: data)
        } catch {
            throw TranscriptHistoryError.corruptData(error.localizedDescription)
        }
        guard decoded.schemaVersion >= 1, decoded.schemaVersion <= TranscriptHistorySyncState.currentSchemaVersion else {
            throw TranscriptHistoryError.unsupportedSchemaVersion(decoded.schemaVersion)
        }
        return decoded
    }

    /// Erstellt eine kompakte Cloud-Projektion innerhalb des 56-KB-Budgets (neueste Einträge zuerst, ohne > 40 KB Monster-Texte).
    /// Löschmarken (Tombstones) werden niemals still verworfen – überschreiten sie allein das Limit, bricht der Sync sauber ab,
    /// damit gelöschte Einträge von älteren Offline-Geräten niemals wiederhergestellt werden können.
    public static func makeCloudProjection(from state: TranscriptHistorySyncState) throws -> (state: TranscriptHistorySyncState, data: Data) {
        let encoder = TranscriptHistoryStore.makeEncoder()
        let cloudTombstones = state.tombstones

        var bestState = TranscriptHistorySyncState(entries: [:], tombstones: cloudTombstones)
        var bestData = try encoder.encode(bestState)
        guard bestData.count <= maxCloudPayloadBytes else {
            throw TranscriptHistoryError.fileTooLarge(limitKB: maxCloudPayloadBytes / 1024)
        }

        // Aktive Einträge neueste zuerst, riesige Einzel-Transkripte (> 40 KB UTF-8) lokal belassen.
        let eligibleEntries = state.entries.values
            .filter { $0.result.text.utf8.count <= maxSingleEntryTextBytes }
            .sorted { lhs, rhs in
                if lhs.result.createdAt != rhs.result.createdAt { return lhs.result.createdAt > rhs.result.createdAt }
                return lhs.result.id.uuidString < rhs.result.id.uuidString
            }

        var selected: [UUID: SyncedTranscriptEntry] = [:]
        for entry in eligibleEntries {
            var candidateEntries = selected
            candidateEntries[entry.result.id] = entry
            let candidateState = TranscriptHistorySyncState(entries: candidateEntries, tombstones: cloudTombstones)
            let candidateData = try encoder.encode(candidateState)
            if candidateData.count <= maxCloudPayloadBytes {
                selected = candidateEntries
                bestState = candidateState
                bestData = candidateData
            } else if bestData.count > maxCloudPayloadBytes - 512 {
                break
            }
        }

        return (bestState, bestData)
    }

    /// Liest, validiert und führt lokalen und iCloud-Verlauf konfliktfrei zusammen. Schreibt nur bei echter Änderung zurück.
    public func sync(
        localState: TranscriptHistorySyncState,
        maxLocalEntries: Int = TranscriptHistoryStore.defaultMaxEntries
    ) throws -> (merged: TranscriptHistorySyncState, didChangeLocal: Bool, didPushRemote: Bool) {
        let remoteState = try pullRemoteState()
        var merged: TranscriptHistorySyncState
        if let remoteState {
            merged = TranscriptHistorySyncState.merge(local: localState, remote: remoteState)
        } else {
            merged = localState
        }
        merged.trimLocalEntries(maxEntries: maxLocalEntries)

        let didChangeLocal = merged != localState
        let projection = try Self.makeCloudProjection(from: merged)
        let shouldPush = remoteState != projection.state && (!projection.state.entries.isEmpty || !projection.state.tombstones.isEmpty)
        if shouldPush {
            backend.writeData(projection.data, forKey: Self.storageKey)
            guard backend.synchronize() else {
                throw TranscriptHistoryError.kvsUnavailable
            }
        }
        return (merged, didChangeLocal, shouldPush)
    }
}

/// Lokaler, geschützter Speicher für den Transkriptions-Verlauf (`Application Support/Wortlaut/history.json`).
/// Speichert bis zu 50 lokale Einträge inkl. Sync-Metadaten (Zeitstempel & Löschmarken) atomar mit `O_NOFOLLOW`.
public struct TranscriptHistoryStore: Sendable {
    public static let currentSchemaVersion = 1
    public static let defaultMaxEntries = 50
    public static let maxFileBytes = 4 * 1024 * 1024

    public let fileURL: URL
    public let maxEntries: Int

    public init(fileURL: URL = TranscriptHistoryStore.defaultURL(), maxEntries: Int = TranscriptHistoryStore.defaultMaxEntries) {
        self.fileURL = fileURL
        self.maxEntries = max(1, maxEntries)
    }

    public static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("Wortlaut", isDirectory: true)
            .appendingPathComponent("history.json")
    }

    public func loadState() throws -> TranscriptHistorySyncState {
        guard let data = try readRegularFileNoFollow(at: fileURL, maxBytes: Self.maxFileBytes) else {
            return TranscriptHistorySyncState()
        }
        guard !data.isEmpty else {
            throw TranscriptHistoryError.corruptData("Verlaufsdatei ist leer.")
        }
        let decoder = Self.makeDecoder()
        let decoded: TranscriptHistorySyncState
        do {
            decoded = try decoder.decode(TranscriptHistorySyncState.self, from: data)
        } catch {
            throw TranscriptHistoryError.corruptData(error.localizedDescription)
        }
        guard decoded.schemaVersion >= 1, decoded.schemaVersion <= Self.currentSchemaVersion else {
            throw TranscriptHistoryError.unsupportedSchemaVersion(decoded.schemaVersion)
        }
        var trimmed = decoded
        trimmed.trimLocalEntries(maxEntries: maxEntries)
        return trimmed
    }

    public func saveState(_ state: TranscriptHistorySyncState) throws {
        let dir = fileURL.deletingLastPathComponent()
        try rejectSymlink(at: dir)
        try rejectSymlink(at: fileURL)

        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }

        var trimmed = state
        trimmed.trimLocalEntries(maxEntries: maxEntries)
        let encoder = Self.makeEncoder()
        var data = try encoder.encode(trimmed)

        // Bei extrem langen Transkripten älteste Einträge abschneiden, bis das 4-MB-Limit eingehalten wird.
        while data.count > Self.maxFileBytes, trimmed.entries.count > 1 {
            let ordered = trimmed.orderedResults(maxEntries: trimmed.entries.count)
            if let oldest = ordered.last {
                trimmed.entries.removeValue(forKey: oldest.id)
            } else {
                break
            }
            data = try encoder.encode(trimmed)
        }
        guard data.count <= Self.maxFileBytes else {
            throw TranscriptHistoryError.fileTooLarge(limitKB: Self.maxFileBytes / 1024)
        }

        #if os(iOS)
        let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtection]
        #else
        let writeOptions: Data.WritingOptions = [.atomic]
        #endif
        try data.write(to: fileURL, options: writeOptions)
        _ = Darwin.chmod(fileURL.path, 0o600)

        var targetURL = fileURL
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? targetURL.setResourceValues(resourceValues)
    }

    /// Sichert eine beschädigte reguläre Verlaufsdatei vor einem Reset; entfernt einen unerlaubten Symlink ohne Zielkopie.
    public func backupAndPrepareReset(suffix: String) throws {
        var st = Darwin.stat()
        guard Darwin.lstat(fileURL.path, &st) == 0 else { return }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            guard Darwin.unlink(fileURL.path) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            return
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw TranscriptHistoryError.invalidFileType
        }
        let backupURL = fileURL.deletingPathExtension()
            .appendingPathExtension("\(suffix).json")
        try FileManager.default.copyItem(at: fileURL, to: backupURL)
        _ = Darwin.chmod(backupURL.path, 0o600)
        var mutableBackup = backupURL
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? mutableBackup.setResourceValues(rv)
    }

    // MARK: - Helpers

    private func rejectSymlink(at url: URL) throws {
        var st = Darwin.stat()
        if Darwin.lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
            throw TranscriptHistoryError.symlinkNotAllowed
        }
    }

    private func readRegularFileNoFollow(at url: URL, maxBytes: Int) throws -> Data? {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
        if fd < 0 {
            let err = errno
            if err == ENOENT { return nil }
            if err == ELOOP { throw TranscriptHistoryError.symlinkNotAllowed }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }
        defer { Darwin.close(fd) }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw TranscriptHistoryError.invalidFileType
        }
        guard st.st_size <= Int64(maxBytes) else {
            throw TranscriptHistoryError.fileTooLarge(limitKB: maxBytes / 1024)
        }
        if st.st_size == 0 {
            return Data()
        }

        var data = Data()
        data.reserveCapacity(Int(st.st_size))
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n > 0 {
                data.append(contentsOf: buffer[0..<n])
                if data.count > maxBytes {
                    throw TranscriptHistoryError.fileTooLarge(limitKB: maxBytes / 1024)
                }
            } else if n == 0 {
                break
            } else {
                if errno == EINTR { continue }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
        return data
    }

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            try container.encode(formatter.string(from: date))
        }
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: raw) {
                return date
            }
            let standard = ISO8601DateFormatter()
            standard.formatOptions = [.withInternetDateTime]
            if let date = standard.date(from: raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Ungültiger Zeitstempel: \(raw)")
        }
        return decoder
    }
}
