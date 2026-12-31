#if os(macOS)
import Foundation

/// Überwacht einen lokalen Ordner (oder iCloud-Drive-Ordner) auf neue Audiodateien
/// und legt das fertige Transkript als `.txt`-Datei direkt daneben ab (ohne vorhandene `.txt` zu überschreiben).
public actor FolderWatcher {
    private let engine: any TranscriptionEngine
    private let vocabularyProvider: @Sendable () async -> Vocabulary
    private let languageProvider: @Sendable () async -> TranscriptionLanguage
    private let onResult: @Sendable (TranscriptionResult) async -> Void
    private let onError: @Sendable (String) async -> Void
    private let retryCooldownSeconds: TimeInterval

    private var watchTask: Task<Void, Never>?
    private var inFlightPaths: Set<String> = []
    private var completedKeys: Set<String> = []
    private var failedAt: [String: Date] = [:]
    public private(set) var watchedURL: URL?

    public init(
        engine: any TranscriptionEngine,
        vocabularyProvider: @escaping @Sendable () async -> Vocabulary,
        languageProvider: @escaping @Sendable () async -> TranscriptionLanguage,
        onResult: @escaping @Sendable (TranscriptionResult) async -> Void,
        onError: @escaping @Sendable (String) async -> Void,
        retryCooldownSeconds: TimeInterval = 30
    ) {
        self.engine = engine
        self.vocabularyProvider = vocabularyProvider
        self.languageProvider = languageProvider
        self.onResult = onResult
        self.onError = onError
        self.retryCooldownSeconds = retryCooldownSeconds
    }

    public func start(folderURL: URL) {
        stop()
        watchedURL = folderURL
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.scanOnce(folderURL: folderURL)
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    public func stop() {
        watchTask?.cancel()
        watchTask = nil
        watchedURL = nil
    }

    /// Einmaliger Durchlauf (auch direkt für deterministische Tests aufrufbar).
    public func scanOnce(folderURL: URL) async {
        let fm = FileManager.default
        guard !Task.isCancelled,
              let items = try? fm.contentsOfDirectory(
                at: folderURL,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
              ) else {
            return
        }

        for url in items {
            if Task.isCancelled { return }
            let ext = url.pathExtension.lowercased()
            guard WhisperBloodEngine.supportedExtensions.contains(ext) else { continue }

            let fullPath = url.standardizedFileURL.path
            if inFlightPaths.contains(fullPath) { continue }

            let txtURL = url.deletingPathExtension().appendingPathExtension("txt")
            if fm.fileExists(atPath: txtURL.path) { continue }

            guard let attrs = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  attrs.isRegularFile == true,
                  let size = attrs.fileSize, size > 0 else {
                continue
            }

            let key = "\(fullPath)|\(size)|\(Int(attrs.contentModificationDate?.timeIntervalSince1970 ?? 0))"
            if completedKeys.contains(key) { continue }
            if let lastFail = failedAt[key], Date().timeIntervalSince(lastFail) < retryCooldownSeconds {
                continue
            }

            // Kurz warten, damit iCloud/AirDrop den Schreibvorgang sicher abgeschlossen hat.
            try? await Task.sleep(nanoseconds: 500_000_000)
            if Task.isCancelled { return }
            let sizeAfter = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if sizeAfter != size { continue }

            inFlightPaths.insert(fullPath)
            defer { inFlightPaths.remove(fullPath) }

            do {
                let vocab = await vocabularyProvider()
                let lang = await languageProvider()
                if Task.isCancelled { return }

                let result = try await engine.transcribe(
                    TranscriptionRequest(audioURL: url, language: lang, format: .text),
                    vocabulary: vocab
                )
                if Task.isCancelled { return }

                // Vorhandene .txt-Dateien niemals überschreiben (auch bei Race).
                let data = Data(result.text.utf8)
                try data.write(to: txtURL, options: [.withoutOverwriting])

                completedKeys.insert(key)
                failedAt.removeValue(forKey: key)
                await onResult(result)
            } catch is CancellationError {
                return
            } catch let nsErr as NSError where nsErr.domain == NSCocoaErrorDomain && nsErr.code == NSFileWriteFileExistsError {
                // Eine parallele Datei wurde inzwischen angelegt – respektieren und als erledigt werten.
                completedKeys.insert(key)
            } catch {
                failedAt[key] = Date()
                await onError("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }
}
#endif
