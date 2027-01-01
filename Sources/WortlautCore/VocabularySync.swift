import Darwin
import Foundation
#if os(macOS)
import Security
#endif

public enum VocabularySyncError: LocalizedError, Sendable {
    case payloadTooLarge(limitKB: Int)
    case corruptRemoteData(String)
    case unsupportedSchemaVersion(Int)
    case kvsUnavailable

    public var errorDescription: String? {
        switch self {
        case .payloadTooLarge(let limitKB):
            return "Das Wörterbuch überschreitet das iCloud-Sync-Limit von \(limitKB) KB."
        case .corruptRemoteData(let detail):
            return "iCloud-Wörterbuchdaten konnten nicht gelesen werden: \(detail)"
        case .unsupportedSchemaVersion(let version):
            return "Die iCloud-Wörterbuchdaten nutzen eine neuere Version (\(version)). Bitte aktualisieren Sie Wortlaut."
        case .kvsUnavailable:
            return "iCloud-Synchronisation ist auf diesem Gerät oder Build nicht verfügbar."
        }
    }
}

/// Einzelner synchronisierter Wörterbuch-Eintrag mit Zeitstempel für konfliktfreies Zusammenführen.
public struct SyncedVocabEntry: Codable, Equatable, Sendable {
    public var rule: VocabRule
    public var updatedAt: Date

    public init(rule: VocabRule, updatedAt: Date = Date()) {
        self.rule = rule
        self.updatedAt = updatedAt
    }
}

/// Konfliktfreier Sync-Zustand (Union der Aliase + Zeitstempel + Tombstones für gezielte Löschungen).
public struct VocabularySyncState: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var entries: [String: SyncedVocabEntry]
    public var tombstones: [String: Date]
    /// Authentifizierte Markierung innerhalb des AES-GCM-Umschlags: nach einmaliger Build-3-Migration bleiben unauthentifizierte Alt-Schlüssel dauerhaft gesperrt.
    public var didCompleteLegacyMigration: Bool

    public init(
        schemaVersion: Int = VocabularySyncState.currentSchemaVersion,
        entries: [String: SyncedVocabEntry] = [:],
        tombstones: [String: Date] = [:],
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
        self.entries = try container.decode([String: SyncedVocabEntry].self, forKey: .entries)
        self.tombstones = try container.decode([String: Date].self, forKey: .tombstones)
        self.didCompleteLegacyMigration = try container.decodeIfPresent(Bool.self, forKey: .didCompleteLegacyMigration) ?? false
    }

    public static func normalizedKey(for canonical: String) -> String {
        canonical.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Erzeugt einen Sync-Zustand aus einem bestehenden `Vocabulary`.
    public static func fromVocabulary(_ vocabulary: Vocabulary, at now: Date = Date()) -> VocabularySyncState {
        var state = VocabularySyncState()
        for rule in vocabulary.rules {
            state.upsertRule(rule, at: now)
        }
        return state
    }

    /// Liefert ein deterministisch sortiertes `Vocabulary` für UI und Textersetzung.
    public var vocabulary: Vocabulary {
        let sortedRules = entries.values
            .map(\.rule)
            .sorted { lhs, rhs in
                let cmp = lhs.canonical.localizedCaseInsensitiveCompare(rhs.canonical)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs.canonical < rhs.canonical
            }
        return Vocabulary(rules: sortedRules)
    }

    /// Fügt eine Regel hinzu oder ergänzt ihre Aliase verlustfrei.
    /// Ältere Tombstones bleiben als Lösch-Wasserzeichen erhalten, damit veraltete Aliase anderer Geräte nicht zurückkehren.
    public mutating func upsertRule(_ rule: VocabRule, at now: Date = Date()) {
        let canonical = rule.canonical.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !canonical.isEmpty else { return }
        let key = Self.normalizedKey(for: canonical)

        let minTimestamp: Date
        if let deletedAt = tombstones[key], now < deletedAt.addingTimeInterval(0.01) {
            minTimestamp = deletedAt.addingTimeInterval(0.01)
        } else {
            minTimestamp = now
        }

        let cleanedIncoming = Self.cleanAliases(rule.aliases, excludingKey: key)
        if var existing = entries[key] {
            let mergedAliases = Self.cleanAliases(existing.rule.aliases + cleanedIncoming, excludingKey: key)
            existing.rule = VocabRule(id: existing.rule.id, canonical: canonical, aliases: mergedAliases)
            existing.updatedAt = max(existing.updatedAt, minTimestamp)
            entries[key] = existing
        } else {
            let normalized = VocabRule(id: rule.id, canonical: canonical, aliases: cleanedIncoming)
            entries[key] = SyncedVocabEntry(rule: normalized, updatedAt: minTimestamp)
        }
    }

    /// Markiert einen Begriff über einen Tombstone als gelöscht, damit er beim Sync nicht ungewollt wiederkehrt.
    public mutating func removeRule(canonical: String, at now: Date = Date()) {
        let key = Self.normalizedKey(for: canonical)
        guard !key.isEmpty else { return }
        let existingUpdatedAt = entries[key]?.updatedAt
        entries.removeValue(forKey: key)
        var effectiveDeleteAt = now
        if let existingUpdatedAt, effectiveDeleteAt < existingUpdatedAt.addingTimeInterval(0.01) {
            effectiveDeleteAt = existingUpdatedAt.addingTimeInterval(0.01)
        }
        if let prev = tombstones[key] {
            tombstones[key] = max(prev, effectiveDeleteAt)
        } else {
            tombstones[key] = effectiveDeleteAt
        }
    }

    /// Führt alle Regeln aus einem bestehenden `Vocabulary` (z. B. nach Import oder Starterset) verlustfrei hinzu.
    public mutating func mergeIncomingVocabulary(_ incoming: Vocabulary, at now: Date = Date()) {
        for rule in incoming.rules {
            upsertRule(rule, at: now)
        }
    }

    /// Kommutatives, verlustfreies Zusammenführen zweier Geräte-Zustände (Union + dauerhafte Lösch-Wasserzeichen).
    public static func merge(
        local: VocabularySyncState,
        remote: VocabularySyncState,
        now: Date = Date()
    ) -> VocabularySyncState {
        let normLocal = normalized(local)
        let normRemote = normalized(remote)

        var allKeys = Set(normLocal.entries.keys)
        allKeys.formUnion(normRemote.entries.keys)
        allKeys.formUnion(normLocal.tombstones.keys)
        allKeys.formUnion(normRemote.tombstones.keys)

        var mergedEntries: [String: SyncedVocabEntry] = [:]
        var mergedTombstones: [String: Date] = [:]

        for key in allKeys where !key.isEmpty {
            let latestTombstone: Date? = {
                switch (normLocal.tombstones[key], normRemote.tombstones[key]) {
                case (let a?, let b?): return max(a, b)
                case (let a?, nil): return a
                case (nil, let b?): return b
                case (nil, nil): return nil
                }
            }()

            if let deletedAt = latestTombstone {
                mergedTombstones[key] = deletedAt
            }

            // Einträge, die vor oder genau zum letzten Löschzeitpunkt lagen, strikt verwerfen,
            // damit alte Aliase nach einer Löschung und späteren Wiederanlage nicht wieder auftauchen.
            let localEntry: SyncedVocabEntry? = {
                guard let e = normLocal.entries[key] else { return nil }
                if let deletedAt = latestTombstone, e.updatedAt <= deletedAt { return nil }
                return e
            }()
            let remoteEntry: SyncedVocabEntry? = {
                guard let e = normRemote.entries[key] else { return nil }
                if let deletedAt = latestTombstone, e.updatedAt <= deletedAt { return nil }
                return e
            }()

            let combinedEntry: SyncedVocabEntry? = {
                switch (localEntry, remoteEntry) {
                case (let a?, let b?):
                    let winner: SyncedVocabEntry
                    let other: SyncedVocabEntry
                    if isPreferred(a, over: b) {
                        winner = a
                        other = b
                    } else {
                        winner = b
                        other = a
                    }
                    let aliases = cleanAliases(winner.rule.aliases + other.rule.aliases, excludingKey: key)
                    let mergedRule = VocabRule(id: winner.rule.id, canonical: winner.rule.canonical, aliases: aliases)
                    return SyncedVocabEntry(rule: mergedRule, updatedAt: max(a.updatedAt, b.updatedAt))
                case (let a?, nil):
                    let aliases = cleanAliases(a.rule.aliases, excludingKey: key)
                    return SyncedVocabEntry(
                        rule: VocabRule(id: a.rule.id, canonical: a.rule.canonical, aliases: aliases),
                        updatedAt: a.updatedAt
                    )
                case (nil, let b?):
                    let aliases = cleanAliases(b.rule.aliases, excludingKey: key)
                    return SyncedVocabEntry(
                        rule: VocabRule(id: b.rule.id, canonical: b.rule.canonical, aliases: aliases),
                        updatedAt: b.updatedAt
                    )
                case (nil, nil):
                    return nil
                }
            }()

            if let entry = combinedEntry {
                mergedEntries[key] = entry
            }
        }

        return VocabularySyncState(
            schemaVersion: currentSchemaVersion,
            entries: mergedEntries,
            tombstones: mergedTombstones,
            didCompleteLegacyMigration: local.didCompleteLegacyMigration || remote.didCompleteLegacyMigration
        )
    }

    private static func isPreferred(_ a: SyncedVocabEntry, over b: SyncedVocabEntry) -> Bool {
        if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
        if a.rule.canonical != b.rule.canonical { return a.rule.canonical < b.rule.canonical }
        return a.rule.id.uuidString <= b.rule.id.uuidString
    }

    private static func normalized(_ state: VocabularySyncState) -> VocabularySyncState {
        var entries: [String: SyncedVocabEntry] = [:]
        for (_, rawEntry) in state.entries {
            let canonical = rawEntry.rule.canonical.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !canonical.isEmpty else { continue }
            let key = normalizedKey(for: canonical)
            let cleaned = SyncedVocabEntry(
                rule: VocabRule(
                    id: rawEntry.rule.id,
                    canonical: canonical,
                    aliases: cleanAliases(rawEntry.rule.aliases, excludingKey: key)
                ),
                updatedAt: rawEntry.updatedAt
            )
            if let existing = entries[key] {
                let winner = isPreferred(existing, over: cleaned) ? existing : cleaned
                let mergedAliases = cleanAliases(existing.rule.aliases + cleaned.rule.aliases, excludingKey: key)
                entries[key] = SyncedVocabEntry(
                    rule: VocabRule(id: winner.rule.id, canonical: winner.rule.canonical, aliases: mergedAliases),
                    updatedAt: max(existing.updatedAt, cleaned.updatedAt)
                )
            } else {
                entries[key] = cleaned
            }
        }
        var tombstones: [String: Date] = [:]
        for (rawKey, date) in state.tombstones {
            let key = normalizedKey(for: rawKey)
            guard !key.isEmpty else { continue }
            if let prev = tombstones[key] {
                tombstones[key] = max(prev, date)
            } else {
                tombstones[key] = date
            }
        }
        return VocabularySyncState(
            schemaVersion: state.schemaVersion,
            entries: entries,
            tombstones: tombstones,
            didCompleteLegacyMigration: state.didCompleteLegacyMigration
        )
    }

    private static func cleanAliases(_ aliases: [String], excludingKey key: String) -> [String] {
        var byLower: [String: String] = [:]
        for raw in aliases {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = trimmed.lowercased()
            guard !trimmed.isEmpty, lower != key else { continue }
            if let existing = byLower[lower] {
                if trimmed < existing {
                    byLower[lower] = trimmed
                }
            } else {
                byLower[lower] = trimmed
            }
        }
        return byLower.values.sorted { lhs, rhs in
            let cmp = lhs.localizedCaseInsensitiveCompare(rhs)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs < rhs
        }
    }
}

/// Ergebnis beim Lesen eines Schlüssels aus dem Key-Value-Speicher (unterscheidet fehlend vs. falscher Datentyp).
public enum KeyValueReadResult: Equatable, Sendable {
    case missing
    case data(Data)
    case unexpectedType
}

/// Abstrahiert den iCloud Key-Value-Speicher, damit Sync-Logik auch deterministisch in Unit-Tests prüfbar ist.
public protocol KeyValueSyncBackend: Sendable {
    func readEntry(forKey key: String) -> KeyValueReadResult
    func writeData(_ data: Data, forKey key: String)
    func removeObject(forKey key: String)
    func synchronize() -> Bool
}

/// Produktiver Apple-iCloud-KVS-Adapter (`NSUbiquitousKeyValueStore.default`).
public final class AppleUbiquitousKVBackend: KeyValueSyncBackend, @unchecked Sendable {
    private let store: NSUbiquitousKeyValueStore

    public init(store: NSUbiquitousKeyValueStore = .default) {
        self.store = store
    }

    public func readEntry(forKey key: String) -> KeyValueReadResult {
        guard let obj = store.object(forKey: key) else {
            return .missing
        }
        if let data = obj as? Data {
            return .data(data)
        }
        return .unexpectedType
    }

    public func writeData(_ data: Data, forKey key: String) {
        store.set(data, forKey: key)
    }

    public func removeObject(forKey key: String) {
        store.removeObject(forKey: key)
    }

    @discardableResult
    public func synchronize() -> Bool {
        store.synchronize()
    }
}

/// Ende-zu-Ende-verschlüsselter, konfliktfreier iCloud-Sync für kompakte Wörterbücher über `NSUbiquitousKeyValueStore` + Apple-iCloud-Schlüsselbund.
/// Fail-Closed: Ohne verfügbaren Schlüsselbund-Schlüssel werden niemals Klartextdaten in iCloud geschrieben.
public struct VocabularyKVSSync: Sendable {
    public static let storageKey = "wortlaut.vocabulary.e2e.v1"
    public static let legacyPlaintextKey = "wortlaut.vocabulary.sync.v1"
    public static let maxPayloadBytes = 512 * 1024

    private let backend: any KeyValueSyncBackend
    private let keyProvider: any SyncKeyProvider

    public init(
        backend: any KeyValueSyncBackend = AppleUbiquitousKVBackend(),
        keyProvider: any SyncKeyProvider = AppleICloudKeychainKeyProvider()
    ) {
        self.backend = backend
        self.keyProvider = keyProvider
    }

    /// Liefert ein stabiles, rein lokal gespeichertes Konto-Token für das aktive Apple-iCloud-Konto (oder `nil`, falls abgemeldet).
    public static func currentAccountTokenData() -> Data? {
        guard let token = FileManager.default.ubiquityIdentityToken else {
            return nil
        }
        return try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
    }

    /// Prüft unabhängig vom aktuellen iCloud-Anmeldestatus, ob der Prozess sowohl KVS- als auch Keychain-Sharing-Entitlements besitzt.
    public static func hasKVSEntitlementInCurrentProcess() -> Bool {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else {
            return false
        }
        let value = SecTaskCopyValueForEntitlement(
            task,
            "com.apple.developer.ubiquity-kvstore-identifier" as CFString,
            nil
        )
        guard let identifier = value as? String, !identifier.isEmpty else {
            return false
        }
        return AppleICloudKeychainKeyProvider.hasKeychainSharingEntitlement()
        #else
        return true
        #endif
    }

    /// Prüft ehrlich, ob iCloud-KVS in diesem Prozess tatsächlich nutzbar ist
    /// (iCloud-Konto angemeldet und auf macOS zusätzlich das KVS-Entitlement vorhanden).
    public static func isAvailableInCurrentProcess() -> Bool {
        guard hasKVSEntitlementInCurrentProcess() else {
            return false
        }
        return FileManager.default.ubiquityIdentityToken != nil
    }

    private static func makeEncoder() -> JSONEncoder {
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

    private static func makeDecoder() -> JSONDecoder {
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

    public func pullRemoteState() throws -> VocabularySyncState? {
        try pullRemoteEnvelope().state
    }

    private func pullRemoteEnvelope() throws -> (state: VocabularySyncState?, keyId: String?) {
        guard backend.synchronize() else {
            throw VocabularySyncError.kvsUnavailable
        }
        let data: Data
        switch backend.readEntry(forKey: Self.storageKey) {
        case .missing:
            return (nil, nil)
        case .unexpectedType:
            throw VocabularySyncError.corruptRemoteData("Unerwarteter Datentyp im verschlüsselten iCloud-Schlüssel.")
        case .data(let raw):
            data = raw
        }
        guard !data.isEmpty else {
            throw VocabularySyncError.corruptRemoteData("Leere iCloud-Wörterbuchdaten.")
        }
        guard data.count <= Self.maxPayloadBytes else {
            throw VocabularySyncError.payloadTooLarge(limitKB: Self.maxPayloadBytes / 1024)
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

        let decoder = Self.makeDecoder()
        let decoded: VocabularySyncState
        do {
            decoded = try decoder.decode(VocabularySyncState.self, from: plaintext)
        } catch {
            throw VocabularySyncError.corruptRemoteData(error.localizedDescription)
        }
        guard decoded.schemaVersion >= 1, decoded.schemaVersion <= VocabularySyncState.currentSchemaVersion else {
            throw VocabularySyncError.unsupportedSchemaVersion(decoded.schemaVersion)
        }
        return (decoded, envelope.keyId)
    }

    /// Liest einmalig einen vorhandenen Build-3-Klartext-Stand zur verlustfreien E2E-Migration (niemals beschreibend!).
    private func readLegacyPlaintextForMigration() -> VocabularySyncState? {
        guard case .data(let raw) = backend.readEntry(forKey: Self.legacyPlaintextKey),
              !raw.isEmpty,
              raw.count <= Self.maxPayloadBytes else {
            return nil
        }
        let decoder = Self.makeDecoder()
        guard let decoded = try? decoder.decode(VocabularySyncState.self, from: raw),
              decoded.schemaVersion >= 1,
              decoded.schemaVersion <= VocabularySyncState.currentSchemaVersion else {
            return nil
        }
        return decoded
    }

    /// Prüft, ob im Geschwister-E2E-Schlüssel bereits verschlüsselte Daten mit einer lokal noch fehlenden `keyId` liegen,
    /// damit ein zweites Gerät niemals vorschnell einen zweiten Schlüssel erzeugt.
    static func checkSiblingKeyWaiting(
        siblingKey: String,
        backend: any KeyValueSyncBackend,
        keyProvider: any SyncKeyProvider
    ) throws -> SyncKeyMaterial? {
        guard case .data(let raw) = backend.readEntry(forKey: siblingKey), !raw.isEmpty else {
            return nil
        }
        guard let envelope = try? SyncEnvelopeCipher.decodeEnvelope(from: raw) else {
            return nil
        }
        guard let found = try keyProvider.findKey(keyId: envelope.keyId) else {
            throw SyncCryptoError.waitingForKey(keyId: envelope.keyId)
        }
        return found
    }

    public func pushState(_ state: VocabularySyncState, using keyMaterial: SyncKeyMaterial) throws {
        let encoder = Self.makeEncoder()
        let plaintext = try encoder.encode(state)
        let sealedData = try SyncEnvelopeCipher.seal(
            plaintext: plaintext,
            storageKey: Self.storageKey,
            using: keyMaterial
        )
        guard sealedData.count <= Self.maxPayloadBytes else {
            throw VocabularySyncError.payloadTooLarge(limitKB: Self.maxPayloadBytes / 1024)
        }
        backend.writeData(sealedData, forKey: Self.storageKey)
        guard backend.synchronize() else {
            throw VocabularySyncError.kvsUnavailable
        }
    }

    /// Führt lokalen Zustand, verschlüsselten iCloud-Stand und (nur falls noch nicht authentifiziert migriert)
    /// einen einmaligen Build-3-Klartext-Altzustand konfliktfrei zusammen.
    /// Gibt `shouldScrubLegacyKey` zurück: der Aufrufer bereinigt den Alt-Klartext erst NACH erfolgreicher lokaler Sicherung.
    public func sync(
        localState: VocabularySyncState,
        now: Date = Date()
    ) throws -> (merged: VocabularySyncState, didChangeLocal: Bool, didPushRemote: Bool, shouldScrubLegacyKey: Bool) {
        let remote = try pullRemoteEnvelope()
        // Fail-Closed: Schlüsselbund-Zugriff immer prüfen (auch wenn lokal noch leer).
        let availableKeys = try keyProvider.loadAllKeys()
        let alreadyMigrated = localState.didCompleteLegacyMigration || (remote.state?.didCompleteLegacyMigration == true)
        let legacyState: VocabularySyncState? = alreadyMigrated ? nil : readLegacyPlaintextForMigration()

        var merged = localState
        if let remoteState = remote.state {
            merged = VocabularySyncState.merge(local: merged, remote: remoteState, now: now)
        }
        if let legacyState {
            merged = VocabularySyncState.merge(local: merged, remote: legacyState, now: now)
            merged.didCompleteLegacyMigration = true
        }
        if remote.state == nil && legacyState == nil {
            merged = VocabularySyncState.merge(local: merged, remote: VocabularySyncState(), now: now)
        }
        // Sobald ein authentifizierter E2E-Stand geschrieben wird, Alt-Migration dauerhaft schließen.
        let hasContent = !merged.entries.isEmpty || !merged.tombstones.isEmpty
        if hasContent {
            merged.didCompleteLegacyMigration = true
        }

        let didChangeLocal = merged != localState
        // Kanonischen Schlüssel (kleinste keyId) wählen, damit offline getrennt erzeugte Schlüssel (K1/K2) sauber konvergieren.
        let canonicalExistingKey = availableKeys.first
        let needsKeyConvergence = (remote.keyId != nil && canonicalExistingKey != nil && remote.keyId != canonicalExistingKey?.keyId)
        let shouldPush = (remote.state != merged || legacyState != nil || needsKeyConvergence) && hasContent
        var didPush = false

        if shouldPush {
            let activeKey: SyncKeyMaterial
            if let canonical = canonicalExistingKey {
                // Geschwister-Key auf fehlenden Schlüssel prüfen, bevor wir mit unserem lokalen Schlüssel schreiben.
                if remote.keyId == nil {
                    _ = try Self.checkSiblingKeyWaiting(
                        siblingKey: TranscriptHistoryKVSSync.storageKey,
                        backend: backend,
                        keyProvider: keyProvider
                    )
                }
                activeKey = canonical
            } else if let siblingKey = try Self.checkSiblingKeyWaiting(
                siblingKey: TranscriptHistoryKVSSync.storageKey,
                backend: backend,
                keyProvider: keyProvider
            ) {
                activeKey = siblingKey
            } else {
                activeKey = try keyProvider.loadOrCreatePrimaryKey()
            }
            try pushState(merged, using: activeKey)
            didPush = true
        }

        return (merged, didChangeLocal, didPush, legacyState != nil)
    }

    /// Entfernt den früheren Build-3-Klartext-Schlüssel erst NACH bestätigter lokaler + verschlüsselter Sicherung.
    public func scrubLegacyPlaintextKey() {
        backend.removeObject(forKey: Self.legacyPlaintextKey)
        _ = backend.synchronize()
    }

    // MARK: - Lokale Persistenz (abwärtskompatibel mit vocabulary.json)

    public static func syncSidecarURL(for vocabularyURL: URL) -> URL {
        vocabularyURL.deletingLastPathComponent()
            .appendingPathComponent("vocabulary-sync-state.json")
    }

    /// Lädt `vocabulary.json` und optionalen Sync-Sidecar über `O_NOFOLLOW`.
    /// Korrupte, fremde oder per Symlink manipulierte Sidecars werfen bewusst einen Fehler statt Tombstones still zu verlieren.
    public static func loadLocalState(vocabularyURL: URL, now: Date = Date()) throws -> VocabularySyncState {
        let vocabData = try readRegularFileNoFollow(at: vocabularyURL, maxBytes: 4 * 1024 * 1024)
        let vocab: Vocabulary
        if let vocabData {
            vocab = try JSONDecoder().decode(Vocabulary.self, from: vocabData)
        } else {
            vocab = Vocabulary()
        }

        let sidecarURL = syncSidecarURL(for: vocabularyURL)
        var state: VocabularySyncState

        if let sidecarData = try readRegularFileNoFollow(at: sidecarURL, maxBytes: maxPayloadBytes * 2) {
            guard !sidecarData.isEmpty else {
                throw VocabularySyncError.corruptRemoteData("Sync-Statusdatei ist leer.")
            }
            let decoder = Self.makeDecoder()
            let decoded: VocabularySyncState
            do {
                decoded = try decoder.decode(VocabularySyncState.self, from: sidecarData)
            } catch {
                throw VocabularySyncError.corruptRemoteData("Sync-Statusdatei ist beschädigt (\(error.localizedDescription)).")
            }
            guard decoded.schemaVersion >= 1, decoded.schemaVersion <= VocabularySyncState.currentSchemaVersion else {
                throw VocabularySyncError.unsupportedSchemaVersion(decoded.schemaVersion)
            }
            state = decoded
        } else {
            return VocabularySyncState.fromVocabulary(vocab, at: now)
        }

        // Fehlt `vocabulary.json` vorübergehend trotz vorhandenem Sidecar (z. B. iCloud-Drive-Auslagerung),
        // niemals alle Begriffe als gelöscht markieren – stattdessen den Sidecar-Stand unverändert behalten.
        guard vocabData != nil else {
            return state
        }

        // Exakte inhaltsbasierte Differenz gegen `vocabulary.json` (unabhängig von Dateisystem-Zeitstempel-Auflösung):
        // Wenn `vocabulary.json` außerhalb der App bearbeitet wurde (auch innerhalb derselben Sekunde),
        // übernehmen wir Ergänzungen, Löschungen und entfernte Aliase inkl. Lösch-Wasserzeichen.
        let diskState = VocabularySyncState.fromVocabulary(vocab, at: now)
        let currentKeys = Set(state.entries.keys)
        let diskKeys = Set(diskState.entries.keys)

        // 1. Extern gelöschte Begriffe als Tombstone vermerken.
        for removedKey in currentKeys.subtracting(diskKeys) {
            state.removeRule(canonical: removedKey, at: now)
        }

        // 2. Extern hinzugefügte oder geänderte Begriffe übernehmen.
        for (key, diskEntry) in diskState.entries {
            if let existing = state.entries[key] {
                let existingLowerAliases = Set(existing.rule.aliases.map { $0.lowercased() })
                let diskLowerAliases = Set(diskEntry.rule.aliases.map { $0.lowercased() })
                let aliasesRemoved = !existingLowerAliases.subtracting(diskLowerAliases).isEmpty
                let aliasesAdded = !diskLowerAliases.subtracting(existingLowerAliases).isEmpty
                let canonicalChanged = existing.rule.canonical != diskEntry.rule.canonical

                if aliasesRemoved {
                    // Entfernte Aliase über Lösch-Wasserzeichen + unmittelbar folgende Wiederanlage absichern,
                    // damit sie beim nächsten Remote-Merge nicht zurückkehren.
                    let tombstoneTime = max(now, existing.updatedAt.addingTimeInterval(0.01))
                    state.removeRule(canonical: key, at: tombstoneTime)
                    let revivedRule = VocabRule(
                        id: existing.rule.id,
                        canonical: diskEntry.rule.canonical,
                        aliases: diskEntry.rule.aliases
                    )
                    state.upsertRule(revivedRule, at: tombstoneTime.addingTimeInterval(0.01))
                } else if aliasesAdded || canonicalChanged {
                    state.upsertRule(
                        VocabRule(
                            id: existing.rule.id,
                            canonical: diskEntry.rule.canonical,
                            aliases: diskEntry.rule.aliases
                        ),
                        at: max(now, existing.updatedAt.addingTimeInterval(0.01))
                    )
                }
            } else {
                // Neu in vocabulary.json aufgetauchter Begriff (auch nach früherem Tombstone -> Wiederanlage).
                state.upsertRule(diskEntry.rule, at: now)
            }
        }

        return state
    }

    /// Öffnet und liest eine Datei über denselben `O_NOFOLLOW`-Dateideskriptor (kein TOCTOU-Symlink-Rennen).
    /// Gibt `nil` zurück, wenn die Datei noch nicht existiert (`ENOENT`); wirft bei Symlinks, Verzeichnissen oder Übergröße.
    private static func readRegularFileNoFollow(at url: URL, maxBytes: Int) throws -> Data? {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
        if fd < 0 {
            let err = errno
            if err == ENOENT {
                return nil
            }
            if err == ELOOP {
                throw VocabularySyncError.corruptRemoteData("Symbolische Links sind für Wörterbuchdateien nicht zulässig.")
            }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }
        defer { Darwin.close(fd) }

        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw VocabularySyncError.corruptRemoteData("Ungültiger Dateityp für \(url.lastPathComponent).")
        }
        guard st.st_size <= Int64(maxBytes) else {
            throw VocabularySyncError.payloadTooLarge(limitKB: maxBytes / 1024)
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
                    throw VocabularySyncError.payloadTooLarge(limitKB: maxBytes / 1024)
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

    /// Speichert sowohl das klassische `vocabulary.json` als auch den Sync-Sidecar atomar.
    public static func saveLocalState(_ state: VocabularySyncState, vocabularyURL: URL) throws {
        try state.vocabulary.save(to: vocabularyURL)
        let sidecarURL = syncSidecarURL(for: vocabularyURL)
        let encoder = Self.makeEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(state)
        try data.write(to: sidecarURL, options: .atomic)
    }

    /// Sichert sowohl `vocabulary.json` als auch `vocabulary-sync-state.json` vor einem Reset.
    public static func backupCorruptFiles(vocabularyURL: URL, suffix: String) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: vocabularyURL.path) {
            let backupVocab = vocabularyURL.deletingPathExtension()
                .appendingPathExtension("\(suffix).json")
            try fm.copyItem(at: vocabularyURL, to: backupVocab)
        }
        let sidecarURL = syncSidecarURL(for: vocabularyURL)
        if fm.fileExists(atPath: sidecarURL.path) {
            let backupSidecar = sidecarURL.deletingPathExtension()
                .appendingPathExtension("\(suffix).json")
            try fm.copyItem(at: sidecarURL, to: backupSidecar)
        }
    }
}
