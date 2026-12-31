import Foundation

public enum SharedInboxError: LocalizedError, Sendable {
    case appGroupUnavailable(String)
    case invalidSource(String)
    case unsupportedExtension(String)
    case emptyFile
    case fileTooLarge(limitMB: Int)

    public var errorDescription: String? {
        switch self {
        case .appGroupUnavailable(let id):
            return "Gemeinsamer App-Speicher (\(id)) ist nicht verfügbar."
        case .invalidSource(let detail):
            return "Quelldatei konnte nicht gelesen werden: \(detail)"
        case .unsupportedExtension(let ext):
            return "Dateiendung '.\(ext)' wird nicht unterstützt."
        case .emptyFile:
            return "Die geteilte Audiodatei ist leer."
        case .fileTooLarge(let limitMB):
            return "Die Audiodatei überschreitet das Limit von \(limitMB) MB."
        }
    }
}

/// Atomarer Datei-Eingang zwischen Share Extension und Haupt-App (über App Group auf iOS oder beliebigen Ordner in Tests).
public struct SharedInbox: Sendable {
    public static let defaultAppGroupID = "group.de.commcats.wortlaut"
    public static let defaultMaxFileBytes: Int64 = 100 * 1024 * 1024

    public static let supportedExtensions: Set<String> = [
        "wav", "m4a", "mp3", "aiff", "aif", "ogg", "opus", "flac", "mp4", "mov", "caf", "webm",
    ]

    public let directoryURL: URL
    public let maxFileBytes: Int64

    public init(directoryURL: URL, maxFileBytes: Int64 = SharedInbox.defaultMaxFileBytes) {
        self.directoryURL = directoryURL.standardizedFileURL
        self.maxFileBytes = max(1024, maxFileBytes)
    }

    public static func appGroup(
        identifier: String = SharedInbox.defaultAppGroupID,
        maxFileBytes: Int64 = SharedInbox.defaultMaxFileBytes
    ) throws -> SharedInbox {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) else {
            throw SharedInboxError.appGroupUnavailable(identifier)
        }
        let dir = container.appendingPathComponent("SharedInbox", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return SharedInbox(directoryURL: dir, maxFileBytes: maxFileBytes)
    }

    /// Kopiert eine lokale reguläre Audiodatei (keine Symlinks) sicher und atomar in den gemeinsamen Eingang.
    @discardableResult
    public func stageFile(from sourceURL: URL, preferredName: String? = nil) throws -> URL {
        guard sourceURL.isFileURL else {
            throw SharedInboxError.invalidSource("Nur lokale Dateien sind erlaubt.")
        }

        let linkCheck = try sourceURL.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
        if linkCheck.isSymbolicLink == true {
            throw SharedInboxError.invalidSource("Symbolische Links sind nicht erlaubt.")
        }
        guard linkCheck.isRegularFile == true else {
            throw SharedInboxError.invalidSource(sourceURL.lastPathComponent)
        }

        let size = Int64(linkCheck.fileSize ?? 0)
        guard size > 0 else {
            throw SharedInboxError.emptyFile
        }
        guard size <= maxFileBytes else {
            throw SharedInboxError.fileTooLarge(limitMB: max(1, Int(maxFileBytes / (1024 * 1024))))
        }

        let ext = sourceURL.pathExtension.lowercased()
        guard Self.supportedExtensions.contains(ext) else {
            throw SharedInboxError.unsupportedExtension(ext)
        }

        let base = sanitizeBaseName(preferredName ?? sourceURL.deletingPathExtension().lastPathComponent)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        let stagingURL = directoryURL.appendingPathComponent(".staging-\(UUID().uuidString).\(ext)")
        let targetName = "\(timestampPrefix())-\(UUID().uuidString.prefix(8))-\(base).\(ext)"
        let finalURL = directoryURL.appendingPathComponent(targetName)

        do {
            try FileManager.default.copyItem(at: sourceURL, to: stagingURL)
            let copiedValues = try stagingURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            let copiedSize = Int64(copiedValues.fileSize ?? 0)
            guard copiedValues.isRegularFile == true, copiedSize > 0, copiedSize <= maxFileBytes else {
                throw SharedInboxError.invalidSource("Kopierte Datei ist ungültig oder überschreitet das Limit.")
            }
            try FileManager.default.moveItem(at: stagingURL, to: finalURL)
        } catch {
            try? FileManager.default.removeItem(at: stagingURL)
            throw error
        }
        return finalURL
    }

    /// Erstellt zunächst eine versteckte Staging-Kopie im Eingang, die erst mit `commitStagedFile` sichtbar wird.
    public func stageHiddenCopy(from sourceURL: URL, preferredName: String? = nil) throws -> (stagingURL: URL, finalName: String) {
        guard sourceURL.isFileURL else {
            throw SharedInboxError.invalidSource("Nur lokale Dateien sind erlaubt.")
        }

        let linkCheck = try sourceURL.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
        if linkCheck.isSymbolicLink == true {
            throw SharedInboxError.invalidSource("Symbolische Links sind nicht erlaubt.")
        }
        guard linkCheck.isRegularFile == true else {
            throw SharedInboxError.invalidSource(sourceURL.lastPathComponent)
        }

        let size = Int64(linkCheck.fileSize ?? 0)
        guard size > 0 else {
            throw SharedInboxError.emptyFile
        }
        guard size <= maxFileBytes else {
            throw SharedInboxError.fileTooLarge(limitMB: max(1, Int(maxFileBytes / (1024 * 1024))))
        }

        let ext = sourceURL.pathExtension.lowercased()
        guard Self.supportedExtensions.contains(ext) else {
            throw SharedInboxError.unsupportedExtension(ext)
        }

        let base = sanitizeBaseName(preferredName ?? sourceURL.deletingPathExtension().lastPathComponent)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        let stagingURL = directoryURL.appendingPathComponent(".staging-\(UUID().uuidString).\(ext)")
        let finalName = "\(timestampPrefix())-\(UUID().uuidString.prefix(8))-\(base).\(ext)"

        do {
            try FileManager.default.copyItem(at: sourceURL, to: stagingURL)
            let copiedValues = try stagingURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            let copiedSize = Int64(copiedValues.fileSize ?? 0)
            guard copiedValues.isRegularFile == true, copiedSize > 0, copiedSize <= maxFileBytes else {
                throw SharedInboxError.invalidSource("Kopierte Datei ist ungültig oder überschreitet das Limit.")
            }
            return (stagingURL, finalName)
        } catch {
            try? FileManager.default.removeItem(at: stagingURL)
            throw error
        }
    }

    /// Gibt eine zuvor mit `stageHiddenCopy` erstellte Datei atomar im Eingang frei.
    @discardableResult
    public func commitStagedFile(stagingURL: URL, finalName: String) throws -> URL {
        let std = stagingURL.standardizedFileURL
        guard std.deletingLastPathComponent() == directoryURL else {
            throw SharedInboxError.invalidSource("Ungültiger Staging-Pfad.")
        }
        let finalURL = directoryURL.appendingPathComponent(finalName)
        try FileManager.default.moveItem(at: std, to: finalURL)
        return finalURL
    }

    /// Schreibt rohe Audio-Bytes sicher und atomar in den gemeinsamen Eingang.
    @discardableResult
    public func stageData(_ data: Data, fileExtension: String, preferredName: String? = nil) throws -> URL {
        guard !data.isEmpty else {
            throw SharedInboxError.emptyFile
        }
        guard Int64(data.count) <= maxFileBytes else {
            throw SharedInboxError.fileTooLarge(limitMB: max(1, Int(maxFileBytes / (1024 * 1024))))
        }

        let ext = fileExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.supportedExtensions.contains(ext) else {
            throw SharedInboxError.unsupportedExtension(ext)
        }

        let base = sanitizeBaseName(preferredName ?? "Sprachmemo")
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        let stagingURL = directoryURL.appendingPathComponent(".staging-\(UUID().uuidString).\(ext)")
        let targetName = "\(timestampPrefix())-\(UUID().uuidString.prefix(8))-\(base).\(ext)"
        let finalURL = directoryURL.appendingPathComponent(targetName)

        do {
            try data.write(to: stagingURL, options: .atomic)
            try FileManager.default.moveItem(at: stagingURL, to: finalURL)
        } catch {
            try? FileManager.default.removeItem(at: stagingURL)
            throw error
        }
        return finalURL
    }

    /// Liefert alle vollständig geschriebenen Audiodateien in deterministischer Eingangsreihenfolge.
    public func pendingFiles() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directoryURL.path) else {
            return []
        }
        let items = try FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        return items.filter { url in
            let name = url.lastPathComponent
            guard !name.hasPrefix(".") else { return false }
            guard Self.supportedExtensions.contains(url.pathExtension.lowercased()) else { return false }
            return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Entfernt eine verarbeitete Datei – strikt begrenzt auf direkte Kinder dieses Eingangsordners.
    public func removeItem(at url: URL) {
        let std = url.standardizedFileURL
        guard std.deletingLastPathComponent() == directoryURL else { return }
        try? FileManager.default.removeItem(at: std)
    }

    private func sanitizeBaseName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let filtered = trimmed.unicodeScalars.map { scalar -> String in
            allowed.contains(scalar) ? String(scalar) : "-"
        }.joined()
        let collapsed = filtered
            .replacingOccurrences(of: " ", with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-_."))
        let prefix = String(collapsed.prefix(48))
        return prefix.isEmpty ? "Sprachmemo" : prefix
    }

    private func timestampPrefix() -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return df.string(from: Date())
    }
}
