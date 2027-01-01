import CryptoKit
import Foundation
import Security

/// Fehlerzustände der Ende-zu-Ende-Verschlüsselung für den iCloud-Sync (Fail-Closed: niemals Rückfall auf Klartext).
public enum SyncCryptoError: LocalizedError, Equatable, Sendable {
    case keychainUnavailable(String)
    case waitingForKey(keyId: String)
    case invalidEnvelope(String)
    case decryptionFailed

    public var errorDescription: String? {
        switch self {
        case .keychainUnavailable(let detail):
            return "iCloud-Schlüsselbund ist nicht verfügbar (\(detail)). Bitte aktivieren Sie den iCloud-Schlüsselbund, um Ende-zu-Ende-verschlüsselt zu synchronisieren."
        case .waitingForKey:
            return "Warte auf den Verschlüsselungsschlüssel über den Apple-iCloud-Schlüsselbund. Lokal funktioniert alles weiter."
        case .invalidEnvelope(let detail):
            return "Verschlüsselte iCloud-Daten sind ungültig: \(detail)"
        case .decryptionFailed:
            return "Verschlüsselte iCloud-Daten konnten nicht entschlüsselt oder verifiziert werden."
        }
    }
}

/// 256-Bit-Symmetrieschlüssel samt nicht-geheimem Fingerprint (`keyId`, erste 16 Bytes von SHA-256).
public struct SyncKeyMaterial: Equatable, Sendable {
    public let keyId: String
    public let keyData: Data

    public init(keyData: Data) throws {
        guard keyData.count == 32 else {
            throw SyncCryptoError.invalidEnvelope("Schlüssellänge muss 32 Bytes (256 Bit) betragen.")
        }
        self.keyData = keyData
        self.keyId = Self.fingerprint(for: keyData)
    }

    public static func generate() throws -> SyncKeyMaterial {
        let key = SymmetricKey(size: .bits256)
        let data = key.withUnsafeBytes { Data($0) }
        return try SyncKeyMaterial(keyData: data)
    }

    public static func fingerprint(for keyData: Data) -> String {
        let digest = SHA256.hash(data: keyData)
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    public var symmetricKey: SymmetricKey {
        SymmetricKey(data: keyData)
    }
}

/// Authentifizierter AES-256-GCM-Umschlag für den iCloud Key-Value-Speicher.
/// Sowohl `v`, `alg`, der KVS-Schlüsselname als auch `keyId` sind über AAD kryptografisch gebunden.
public struct EncryptedSyncEnvelope: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let algorithmName = "AES-256-GCM"

    public var v: Int
    public var alg: String
    public var keyId: String
    public var nonce: Data
    public var ct: Data
    public var tag: Data

    public init(v: Int = EncryptedSyncEnvelope.currentVersion, alg: String = EncryptedSyncEnvelope.algorithmName, keyId: String, nonce: Data, ct: Data, tag: Data) {
        self.v = v
        self.alg = alg
        self.keyId = keyId
        self.nonce = nonce
        self.ct = ct
        self.tag = tag
    }
}

/// Verschlüsselt und verifiziert Nutzdaten per Apple `CryptoKit` (`AES.GCM`) mit AAD-Bindung an den KVS-Schlüssel.
public enum SyncEnvelopeCipher {
    public static func additionalAuthenticatedData(version: Int, algorithm: String, storageKey: String, keyId: String) -> Data {
        Data("wortlaut-sync-e2e|v=\(version)|alg=\(algorithm)|key=\(storageKey)|keyId=\(keyId)".utf8)
    }

    public static func seal(
        plaintext: Data,
        storageKey: String,
        using material: SyncKeyMaterial
    ) throws -> Data {
        let nonce = AES.GCM.Nonce()
        let aad = additionalAuthenticatedData(
            version: EncryptedSyncEnvelope.currentVersion,
            algorithm: EncryptedSyncEnvelope.algorithmName,
            storageKey: storageKey,
            keyId: material.keyId
        )
        let sealed = try AES.GCM.seal(plaintext, using: material.symmetricKey, nonce: nonce, authenticating: aad)
        let envelope = EncryptedSyncEnvelope(
            v: EncryptedSyncEnvelope.currentVersion,
            alg: EncryptedSyncEnvelope.algorithmName,
            keyId: material.keyId,
            nonce: Data(nonce),
            ct: sealed.ciphertext,
            tag: sealed.tag
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(envelope)
    }

    public static func decodeEnvelope(from data: Data) throws -> EncryptedSyncEnvelope {
        guard !data.isEmpty else {
            throw SyncCryptoError.invalidEnvelope("Leere Nutzdaten.")
        }
        let envelope: EncryptedSyncEnvelope
        do {
            envelope = try JSONDecoder().decode(EncryptedSyncEnvelope.self, from: data)
        } catch {
            throw SyncCryptoError.invalidEnvelope(error.localizedDescription)
        }
        guard envelope.v == EncryptedSyncEnvelope.currentVersion else {
            throw SyncCryptoError.invalidEnvelope("Nicht unterstützte Umschlag-Version \(envelope.v).")
        }
        guard envelope.alg == EncryptedSyncEnvelope.algorithmName else {
            throw SyncCryptoError.invalidEnvelope("Unbekannter Algorithmus \(envelope.alg).")
        }
        guard envelope.nonce.count == 12, envelope.tag.count == 16, !envelope.ct.isEmpty, !envelope.keyId.isEmpty else {
            throw SyncCryptoError.invalidEnvelope("Ungültige Nonce-, Tag- oder Key-ID-Länge.")
        }
        return envelope
    }

    public static func open(
        envelope: EncryptedSyncEnvelope,
        storageKey: String,
        using material: SyncKeyMaterial
    ) throws -> Data {
        guard envelope.keyId == material.keyId else {
            throw SyncCryptoError.waitingForKey(keyId: envelope.keyId)
        }
        guard let gcmNonce = try? AES.GCM.Nonce(data: envelope.nonce),
              let sealedBox = try? AES.GCM.SealedBox(nonce: gcmNonce, ciphertext: envelope.ct, tag: envelope.tag) else {
            throw SyncCryptoError.invalidEnvelope("AES-GCM-Box konnte nicht konstruiert werden.")
        }
        let aad = additionalAuthenticatedData(
            version: envelope.v,
            algorithm: envelope.alg,
            storageKey: storageKey,
            keyId: envelope.keyId
        )
        do {
            return try AES.GCM.open(sealedBox, using: material.symmetricKey, authenticating: aad)
        } catch {
            throw SyncCryptoError.decryptionFailed
        }
    }
}

/// Abstrahiert den Schlüsselbund-Zugriff, damit E2E-Sync inkl. Key-Race & Fail-Closed deterministisch in Unit-Tests prüfbar ist.
public protocol SyncKeyProvider: Sendable {
    func loadAllKeys() throws -> [SyncKeyMaterial]
    func storeNewKey(_ material: SyncKeyMaterial) throws
}

public extension SyncKeyProvider {
    func findKey(keyId: String) throws -> SyncKeyMaterial? {
        try loadAllKeys().first { $0.keyId == keyId }
    }

    /// Wählt deterministisch den kanonischen vorhandenen Schlüssel (kleinste `keyId`) oder erzeugt bei Bedarf einen neuen.
    /// Darf NUR aufgerufen werden, wenn im KVS noch kein fremder verschlüsselter Umschlag existiert.
    func loadOrCreatePrimaryKey() throws -> SyncKeyMaterial {
        let existing = try loadAllKeys().sorted { $0.keyId < $1.keyId }
        if let first = existing.first {
            return first
        }
        let created = try SyncKeyMaterial.generate()
        try storeNewKey(created)
        return created
    }
}

/// Produktiver Apple-iCloud-Schlüsselbund-Anbieter (`kSecAttrSynchronizable = true` + `kSecUseDataProtectionKeychain = true`).
/// Teilt denselben Schlüssel über `keychain-access-groups` (`<TeamID>.de.commcats.wortlaut.sync`) zwischen iPhone und Mac.
public struct AppleICloudKeychainKeyProvider: SyncKeyProvider, Sendable {
    public static let serviceName = "de.commcats.wortlaut.e2e-sync"
    public static let accessGroupSuffix = ".de.commcats.wortlaut.sync"

    private let explicitAccessGroup: String?

    public init(accessGroup: String? = nil) {
        self.explicitAccessGroup = accessGroup
    }

    /// Ermittelt die gemeinsame Keychain-Access-Group ehrlich aus den Signatur-Entitlements (macOS) bzw. Info.plist (iOS).
    public static func resolvedAccessGroup() -> String? {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return nil }
        guard let groups = SecTaskCopyValueForEntitlement(
            task,
            "keychain-access-groups" as CFString,
            nil
        ) as? [String] else {
            return nil
        }
        return groups.first { $0.hasSuffix(accessGroupSuffix) }
        #else
        if let raw = Bundle.main.object(forInfoDictionaryKey: "WortlautKeychainAccessGroup") as? String,
           raw.hasSuffix(accessGroupSuffix),
           !raw.hasPrefix("."),
           !raw.contains("$(") {
            return raw
        }
        return nil
        #endif
    }

    /// Prüft auf macOS vorab, ob das gemeinsame Keychain-Access-Group-Entitlement vorhanden ist.
    public static func hasKeychainSharingEntitlement() -> Bool {
        #if os(macOS)
        return resolvedAccessGroup() != nil
        #else
        return true
        #endif
    }

    /// Ermittelt alle vorhandenen Schlüssel im gemeinsamen iCloud-Schlüsselbund.
    /// Zweistufig nach Apple-Vorgabe (zuerst nur Attribute mit `kSecMatchLimitAll`, dann je Account einzeln `kSecReturnData` mit `kSecMatchLimitOne`).
    public func loadAllKeys() throws -> [SyncKeyMaterial] {
        var listQuery = try baseQuery()
        listQuery[kSecMatchLimit as String] = kSecMatchLimitAll
        listQuery[kSecReturnAttributes as String] = kCFBooleanTrue

        var attrResult: CFTypeRef?
        let listStatus = SecItemCopyMatching(listQuery as CFDictionary, &attrResult)
        if listStatus == errSecItemNotFound {
            return []
        }
        guard listStatus == errSecSuccess else {
            throw SyncCryptoError.keychainUnavailable("OSStatus \(listStatus)")
        }

        let attributeDicts: [[String: Any]]
        if let list = attrResult as? [[String: Any]] {
            attributeDicts = list
        } else if let single = attrResult as? [String: Any] {
            attributeDicts = [single]
        } else {
            return []
        }

        var keysByID: [String: SyncKeyMaterial] = [:]
        for attrs in attributeDicts {
            guard let account = attrs[kSecAttrAccount as String] as? String, !account.isEmpty else {
                continue
            }
            if let material = try loadSingleKey(account: account) {
                keysByID[material.keyId] = material
            }
        }
        return keysByID.values.sorted { $0.keyId < $1.keyId }
    }

    public func findKey(keyId: String) throws -> SyncKeyMaterial? {
        if let direct = try loadSingleKey(account: "e2e-key-\(keyId)"), direct.keyId == keyId {
            return direct
        }
        return try loadAllKeys().first { $0.keyId == keyId }
    }

    private func loadSingleKey(account: String) throws -> SyncKeyMaterial? {
        var query = try baseQuery()
        query[kSecAttrAccount as String] = account
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = kCFBooleanTrue

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw SyncCryptoError.keychainUnavailable("OSStatus \(status)")
        }
        guard let data = result as? Data else {
            return nil
        }
        return try? SyncKeyMaterial(keyData: data)
    }

    public func storeNewKey(_ material: SyncKeyMaterial) throws {
        var attrs = try baseQuery()
        attrs[kSecAttrAccount as String] = "e2e-key-\(material.keyId)"
        attrs[kSecAttrLabel as String] = "Wortlaut E2E Sync Key"
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        attrs[kSecValueData as String] = material.keyData

        let status = SecItemAdd(attrs as CFDictionary, nil)
        if status == errSecDuplicateItem {
            return
        }
        guard status == errSecSuccess else {
            throw SyncCryptoError.keychainUnavailable("OSStatus \(status)")
        }
    }

    private func baseQuery() throws -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.serviceName,
            kSecAttrSynchronizable as String: kCFBooleanTrue as Any,
            kSecUseDataProtectionKeychain as String: kCFBooleanTrue as Any,
        ]
        if let group = explicitAccessGroup ?? Self.resolvedAccessGroup() {
            query[kSecAttrAccessGroup as String] = group
        } else {
            #if os(macOS)
            throw SyncCryptoError.keychainUnavailable("Keychain-Sharing-Entitlement fehlt (nicht signiert).")
            #endif
        }
        return query
    }
}
