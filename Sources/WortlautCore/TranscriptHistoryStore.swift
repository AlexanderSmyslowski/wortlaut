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
    /// Authentifizierte Markierung innerhalb des AES-GCM-Umschlags: verhindert erneutes Einschleusen unauthentifizierter Alt-Klartextdaten.
    public var didCompleteLegacyMigration: Bool

    public init(
        schemaVersion: Int = TranscriptHistorySyncState.currentSchemaVersion,
        entries: [UUID: SyncedTranscriptEntry] = [:],
        tombstones: [UUID: Date] = [:],
        didCompleteLegacyMigration: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.entries = entries
        self.tombstones = tombstones
        self.didCompleteLegacyMigration = didCompleteLegacyMigration
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case entries
        case tombstones
        case didCompleteLegacyMigration
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        self.entries = try container.decode([UUID: SyncedTranscriptEntry].self, forKey: .entries)
        self.tombstones = try container.decode([UUID: Date].self, forKey: .tombstones)
        self.didCompleteLegacyMigration = try container.decodeIfPresent(Bool.self, forKey: .didCompleteLegacyMigration) ?? false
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
                var winner = isPreferred(a, over: b) ? a : b
                let loser = isPreferred(a, over: b) ? b : a
                // Lokale Abschnittsstruktur bei kompaktem Cloud-Sync bewahren (kommutativ: falls nur eine Seite sie trägt).
                if winner.result.isMeetingProtocol,
                   winner.result.meetingProtocol == nil,
                   let preservedProtocol = loser.result.meetingProtocol {
                    winner.result.meetingProtocol = preservedProtocol
                }
                mergedEntries[id] = winner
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
            tombstones: mergedTombstones,
            didCompleteLegacyMigration: local.didCompleteLegacyMigration || remote.didCompleteLegacyMigration
        )
    }

    /// Strikte totale Ordnung (antisymmetrisch & kommutativ) für konfliktfreie Merges bei Gleichstand.
    private static func isPreferred(_ a: SyncedTranscriptEntry, over b: SyncedTranscriptEntry) -> Bool {
        if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
        if a.result.text != b.result.text {
            if a.result.text.count != b.result.text.count { return a.result.text.count > b.result.text.count }
            return a.result.text < b.result.text
        }
        if a.result.isMeetingProtocol != b.result.isMeetingProtocol {
            return a.result.isMeetingProtocol
        }
        if (a.result.meetingProtocol != nil) != (b.result.meetingProtocol != nil) {
            return a.result.meetingProtocol != nil
        }
        if a.result.sourceName != b.result.sourceName {
            return a.result.sourceName < b.result.sourceName
        }
        if a.result.detectedLanguage != b.result.detectedLanguage {
            return a.result.detectedLanguage < b.result.detectedLanguage
        }
        if a.result.durationMs != b.result.durationMs {
            return a.result.durationMs > b.result.durationMs
        }
        if let pa = a.result.meetingProtocol, let pb = b.result.meetingProtocol, pa != pb {
            if pa.sections.count != pb.sections.count { return pa.sections.count > pb.sections.count }
            let mdA = pa.renderMarkdown()
            let mdB = pb.renderMarkdown()
            if mdA != mdB { return mdA < mdB }
            if pa.consentConfirmed != pb.consentConfirmed { return pa.consentConfirmed }
            let idsA = pa.sections.map(\.id.uuidString).joined(separator: ",")
            let idsB = pb.sections.map(\.id.uuidString).joined(separator: ",")
            if idsA != idsB { return idsA < idsB }
            let spA = pa.speakers.map { "\($0.id)=\($0.displayName)" }.joined(separator: ",")
            let spB = pb.speakers.map { "\($0.id)=\($0.displayName)" }.joined(separator: ",")
            if spA != spB { return spA < spB }
            return pa.recordedAt > pb.recordedAt
        }
        return false
    }
}

/// Ende-zu-Ende-verschlüsselter, konfliktfreier iCloud-KVS-Abgleich für den Transkriptions-Verlauf (iPhone ↔ Mac).
/// Hält den fertigen verschlüsselten Umschlag strikt unter 56 KB (sicher unter Apples 64-KB-Schlüssellimit).
/// Fail-Closed: Ohne Schlüssel im Apple-iCloud-Schlüsselbund werden niemals Klartextdaten hochgeladen.
public struct TranscriptHistoryKVSSync: Sendable {
    public static let storageKey = "wortlaut.history.e2e.v1"
    public static let legacyPlaintextKey = "wortlaut.history.sync.v1"
    public static let maxCloudPayloadBytes = 56 * 1024
    public static let maxSingleEntryTextBytes = 32 * 1024

    private let backend: any KeyValueSyncBackend
    private let keyProvider: any SyncKeyProvider

    public init(
        backend: any KeyValueSyncBackend = AppleUbiquitousKVBackend(),
        keyProvider: any SyncKeyProvider = AppleICloudKeychainKeyProvider()
    ) {
        self.backend = backend
        self.keyProvider = keyProvider
    }

    public func pullRemoteState() throws -> TranscriptHistorySyncState? {
        try pullRemoteEnvelope().state
    }

    private func pullRemoteEnvelope() throws -> (state: TranscriptHistorySyncState?, keyId: String?) {
        guard backend.synchronize() else {
            throw TranscriptHistoryError.kvsUnavailable
        }
        let data: Data
        switch backend.readEntry(forKey: Self.storageKey) {
        case .missing:
            return (nil, nil)
        case .unexpectedType:
            throw TranscriptHistoryError.corruptData("Unerwarteter Datentyp im verschlüsselten iCloud-Verlaufsschlüssel.")
        case .data(let raw):
            data = raw
        }
        guard !data.isEmpty else {
            throw TranscriptHistoryError.corruptData("Leere iCloud-Verlaufsdaten.")
        }
        guard data.count <= Self.maxCloudPayloadBytes * 2 else {
            throw TranscriptHistoryError.fileTooLarge(limitKB: Self.maxCloudPayloadBytes / 1024)
        }

        let envelope = try SyncEnvelopeCipher.decodeEnvelope(from: data)
        guard let keyMaterial = try keyProvider.findKey(keyId: envelope.keyId) else {
            throw SyncCryptoError.waitingForKey(keyId: envelope.keyId)
        }
        let plaintext = try SyncEnvelopeCipher.open(
            envelope: envelope,
            storageKey: Self.storageKey,
            using: keyMaterial
        )

        let decoder = TranscriptHistoryStore.makeDecoder()
        let decoded: TranscriptHistorySyncState
        do {
            decoded = try decoder.decode(TranscriptHistorySyncState.self, from: plaintext)
        } catch {
            throw TranscriptHistoryError.corruptData(error.localizedDescription)
        }
        guard decoded.schemaVersion >= 1, decoded.schemaVersion <= TranscriptHistorySyncState.currentSchemaVersion else {
            throw TranscriptHistoryError.unsupportedSchemaVersion(decoded.schemaVersion)
        }
        return (decoded, envelope.keyId)
    }

    /// Liest einmalig einen vorhandenen Build-3-Klartext-Verlauf zur verlustfreien E2E-Migration (niemals beschreibend!).
    private func readLegacyPlaintextForMigration() -> TranscriptHistorySyncState? {
        guard case .data(let raw) = backend.readEntry(forKey: Self.legacyPlaintextKey),
              !raw.isEmpty,
              raw.count <= Self.maxCloudPayloadBytes * 2 else {
            return nil
        }
        let decoder = TranscriptHistoryStore.makeDecoder()
        guard let decoded = try? decoder.decode(TranscriptHistorySyncState.self, from: raw),
              decoded.schemaVersion >= 1,
              decoded.schemaVersion <= TranscriptHistorySyncState.currentSchemaVersion else {
            return nil
        }
        return decoded
    }

    /// Erstellt eine kompakte, bereits verschlüsselte Cloud-Projektion innerhalb des strikten 56-KB-Budgets.
    /// Löschmarken (Tombstones) werden niemals still verworfen – überschreiten sie allein verschlüsselt 56 KB, bricht der Sync sauber ab.
    public static func makeEncryptedCloudProjection(
        from state: TranscriptHistorySyncState,
        using keyMaterial: SyncKeyMaterial
    ) throws -> (state: TranscriptHistorySyncState, sealedData: Data) {
        let encoder = TranscriptHistoryStore.makeEncoder()
        let cloudTombstones = state.tombstones

        var bestState = TranscriptHistorySyncState(
            entries: [:],
            tombstones: cloudTombstones,
            didCompleteLegacyMigration: state.didCompleteLegacyMigration
        )
        var bestSealed = try SyncEnvelopeCipher.seal(
            plaintext: try encoder.encode(bestState),
            storageKey: Self.storageKey,
            using: keyMaterial
        )
        guard bestSealed.count <= maxCloudPayloadBytes else {
            throw TranscriptHistoryError.fileTooLarge(limitKB: maxCloudPayloadBytes / 1024)
        }

        // Aktive Einträge neueste zuerst, riesige Einzel-Transkripte (> 32 KB UTF-8) lokal belassen.
        let eligibleEntries = state.entries.values
            .filter { $0.result.text.utf8.count <= maxSingleEntryTextBytes }
            .sorted { lhs, rhs in
                if lhs.result.createdAt != rhs.result.createdAt { return lhs.result.createdAt > rhs.result.createdAt }
                return lhs.result.id.uuidString < rhs.result.id.uuidString
            }

        var selected: [UUID: SyncedTranscriptEntry] = [:]
        for entry in eligibleEntries {
            // Für das kompakte 56-KB-KVS-Budget nur das gerenderte Markdown im Textfeld übertragen,
            // nicht das doppelte Struktur-Objekt (bleibt lokal vollständig erhalten).
            var compactEntry = entry
            compactEntry.result.meetingProtocol = nil

            var candidateEntries = selected
            candidateEntries[compactEntry.result.id] = compactEntry
            let candidateState = TranscriptHistorySyncState(
                entries: candidateEntries,
                tombstones: cloudTombstones,
                didCompleteLegacyMigration: state.didCompleteLegacyMigration
            )
            let candidateSealed = try SyncEnvelopeCipher.seal(
                plaintext: try encoder.encode(candidateState),
                storageKey: Self.storageKey,
                using: keyMaterial
            )
            if candidateSealed.count <= maxCloudPayloadBytes {
                selected = candidateEntries
                bestState = candidateState
                bestSealed = candidateSealed
            } else if bestSealed.count > maxCloudPayloadBytes - 768 {
                break
            }
        }

        return (bestState, bestSealed)
    }

    /// Liest, entschlüsselt, validiert und führt lokalen und iCloud-Verlauf konfliktfrei zusammen.
    /// Führt `persistLocal` (lokale Speicherung) zwingend VOR dem verschlüsselten Cloud-Upload aus,
    /// damit `didCompleteLegacyMigration = true` erst nach nachgewiesener lokaler Sicherung aller Einträge in die Cloud geht.
    public func sync(
        localState: TranscriptHistorySyncState,
        maxLocalEntries: Int = TranscriptHistoryStore.defaultMaxEntries,
        persistLocal: ((TranscriptHistorySyncState) throws -> Set<UUID>)? = nil
    ) throws -> (merged: TranscriptHistorySyncState, didChangeLocal: Bool, didPushRemote: Bool, shouldScrubLegacyKey: Bool) {
        let remote = try pullRemoteEnvelope()
        // Fail-Closed: Schlüsselbund-Zugriff immer prüfen (auch wenn lokal noch leer).
        let availableKeys = try keyProvider.loadAllKeys()
        let alreadyMigrated = localState.didCompleteLegacyMigration || (remote.state?.didCompleteLegacyMigration == true)
        let legacyState: TranscriptHistorySyncState? = alreadyMigrated ? nil : readLegacyPlaintextForMigration()

        var merged = localState
        if let remoteState = remote.state {
            merged = TranscriptHistorySyncState.merge(local: merged, remote: remoteState)
        }
        if let legacyState {
            merged = TranscriptHistorySyncState.merge(local: merged, remote: legacyState)
            merged.didCompleteLegacyMigration = true
        }
        merged.trimLocalEntries(maxEntries: maxLocalEntries)

        let hasContent = !merged.entries.isEmpty || !merged.tombstones.isEmpty
        if hasContent {
            merged.didCompleteLegacyMigration = true
        }

        let didChangeLocal = merged != localState

        // 1. Lokale Sicherung zwingend VOR dem Cloud-Upload (falls sie scheitert, bleibt Cloud unberührt).
        var persistedEntryIDs = Set(merged.entries.keys)
        if didChangeLocal, let persistLocal {
            persistedEntryIDs = try persistLocal(merged)
        }

        let canonicalExistingKey = availableKeys.first
        let needsKeyConvergence = (remote.keyId != nil && canonicalExistingKey != nil && remote.keyId != canonicalExistingKey?.keyId)
        var didPush = false
        var allLegacyPreserved = true

        if let legacyState {
            allLegacyPreserved = legacyState.entries.keys.allSatisfy { id in
                persistedEntryIDs.contains(id) || merged.tombstones[id] != nil
            }
            // Falls ein Alt-Transkript beim lokalen 4-MB-Limit verworfen werden musste, Migration nicht als abgeschlossen markieren!
            if !allLegacyPreserved {
                merged.didCompleteLegacyMigration = false
            }
        }

        if hasContent {
            let activeKey: SyncKeyMaterial
            if let canonical = canonicalExistingKey {
                if remote.keyId == nil {
                    _ = try VocabularyKVSSync.checkSiblingKeyWaiting(
                        siblingKey: VocabularyKVSSync.storageKey,
                        backend: backend,
                        keyProvider: keyProvider
                    )
                }
                activeKey = canonical
            } else if let siblingKey = try VocabularyKVSSync.checkSiblingKeyWaiting(
                siblingKey: VocabularyKVSSync.storageKey,
                backend: backend,
                keyProvider: keyProvider
            ) {
                activeKey = siblingKey
            } else {
                activeKey = try keyProvider.loadOrCreatePrimaryKey()
            }

            let projection = try Self.makeEncryptedCloudProjection(from: merged, using: activeKey)
            let shouldPush = remote.state != projection.state || legacyState != nil || needsKeyConvergence
            if shouldPush {
                backend.writeData(projection.sealedData, forKey: Self.storageKey)
                guard backend.synchronize() else {
                    throw TranscriptHistoryError.kvsUnavailable
                }
                didPush = true
            }
        }

        return (merged, didChangeLocal, didPush, legacyState != nil && allLegacyPreserved)
    }

    /// Entfernt den früheren Build-3-Klartext-Schlüssel erst NACH bestätigter lokaler + verschlüsselter Sicherung.
    public func scrubLegacyPlaintextKey() {
        backend.removeObject(forKey: Self.legacyPlaintextKey)
        _ = backend.synchronize()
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

    @discardableResult
    public func saveState(_ state: TranscriptHistorySyncState) throws -> Set<UUID> {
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
        return Set(trimmed.entries.keys)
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
