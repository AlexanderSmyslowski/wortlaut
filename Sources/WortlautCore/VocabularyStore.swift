import Foundation

/// Speicherort für das gemeinsame Wörterbuch (lokal oder im iCloud-Drive-Ordner für Mac & iPhone).
public enum VocabularyLocation: String, CaseIterable, Identifiable, Codable, Sendable {
    case local = "local"
    case iCloudDrive = "icloud_drive"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .local: return "Nur auf diesem Gerät"
        case .iCloudDrive: return "iCloud Drive (für Mac & iPhone)"
        }
    }
}

public enum VocabularyStoreError: LocalizedError, Sendable {
    case iCloudDriveUnavailable

    public var errorDescription: String? {
        switch self {
        case .iCloudDriveUnavailable:
            return "iCloud Drive ist auf diesem Gerät nicht verfügbar oder nicht angemeldet."
        }
    }
}

/// Verwaltet Pfade und sichere Übernahme zwischen lokalem Wörterbuch und iCloud Drive (macOS & iOS).
public enum VocabularyStore {
    public static func localURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport
            .appendingPathComponent("Wortlaut", isDirectory: true)
            .appendingPathComponent("vocabulary.json")
    }

    public static func appGroupVocabularyURL(identifier: String = SharedInbox.defaultAppGroupID) -> URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: identifier)?
            .appendingPathComponent("Wortlaut", isDirectory: true)
            .appendingPathComponent("vocabulary.json")
    }

    public static func iCloudDriveRootURL() -> URL? {
        #if os(macOS)
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        return root
        #else
        return FileManager.default.url(forUbiquityContainerIdentifier: nil)?
            .appendingPathComponent("Documents", isDirectory: true)
        #endif
    }

    public static func isICloudDriveAvailable() -> Bool {
        iCloudDriveRootURL() != nil
    }

    public static func iCloudVocabularyURL() throws -> URL {
        guard let root = iCloudDriveRootURL() else {
            throw VocabularyStoreError.iCloudDriveUnavailable
        }
        return root
            .appendingPathComponent("Wortlaut", isDirectory: true)
            .appendingPathComponent("vocabulary.json")
    }

    public static func iCloudInboxURL() throws -> URL {
        guard let root = iCloudDriveRootURL() else {
            throw VocabularyStoreError.iCloudDriveUnavailable
        }
        return root
            .appendingPathComponent("Wortlaut", isDirectory: true)
            .appendingPathComponent("Eingang", isDirectory: true)
    }

    public static func url(for location: VocabularyLocation) throws -> URL {
        switch location {
        case .local:
            return localURL()
        case .iCloudDrive:
            return try iCloudVocabularyURL()
        }
    }

    /// Führt zwei Wörterbücher verlustfrei zusammen, filtert leere Begriffe und bereinigt Duplikate in beiden Eingaben.
    public static func merge(primary: Vocabulary, secondary: Vocabulary) -> Vocabulary {
        var result: [VocabRule] = []

        func ingest(_ rules: [VocabRule]) {
            for rule in rules {
                let canonical = rule.canonical.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !canonical.isEmpty else { continue }
                let key = canonical.lowercased()

                var cleanedAliases: [String] = []
                var seenAliases: Set<String> = [key]
                for rawAlias in rule.aliases {
                    let alias = rawAlias.trimmingCharacters(in: .whitespacesAndNewlines)
                    let aliasKey = alias.lowercased()
                    if !alias.isEmpty && !seenAliases.contains(aliasKey) {
                        seenAliases.insert(aliasKey)
                        cleanedAliases.append(alias)
                    }
                }

                if let idx = result.firstIndex(where: { $0.canonical.lowercased() == key }) {
                    var existing = result[idx]
                    var known = Set(existing.aliases.map { $0.lowercased() })
                    known.insert(existing.canonical.lowercased())
                    for alias in cleanedAliases where !known.contains(alias.lowercased()) {
                        known.insert(alias.lowercased())
                        existing.aliases.append(alias)
                    }
                    result[idx] = existing
                } else {
                    result.append(VocabRule(id: rule.id, canonical: canonical, aliases: cleanedAliases))
                }
            }
        }

        ingest(primary.rules)
        ingest(secondary.rules)
        return Vocabulary(rules: result)
    }
}
