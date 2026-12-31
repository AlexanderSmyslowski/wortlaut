import AppKit
import Foundation
import Observation
import WortlautCore

@MainActor
@Observable
final class AppState {
    enum Section: String, CaseIterable, Identifiable {
        case transcribe = "Transkribieren"
        case vocabulary = "Wörterbuch"
        case integration = "Integration"

        var id: String { rawValue }

        var symbol: String {
            switch self {
            case .transcribe: return "waveform"
            case .vocabulary: return "text.book.closed"
            case .integration: return "arrow.left.arrow.right"
            }
        }
    }

    var selectedSection: Section = .transcribe
    var language: TranscriptionLanguage = .german
    var outputFormat: OutputFormat = .text
    var translateToEnglish: Bool = false

    var isTranscribing: Bool = false
    var activeFileName: String?
    var errorMessage: String?

    var history: [TranscriptionResult] = []
    var selectedResultID: UUID?

    var vocabulary: Vocabulary = Vocabulary()
    var vocabularyLoadError: String?
    var lastRemovedRule: VocabRule?

    // Lokale API (127.0.0.1)
    var apiEnabled: Bool = false
    var apiPort: UInt16 = LocalAPIServer.defaultPort
    var apiStatusError: String?
    private var apiToggleGeneration: UInt64 = 0
    private var apiTransitionTask: Task<Void, Never>?

    // Eingangsordner (iCloud Drive / lokal)
    var watchFolderPath: String = ""
    var watchEnabled: Bool = false
    var watchStatusError: String?
    private var watchToggleGeneration: UInt64 = 0
    private var watchTransitionTask: Task<Void, Never>?

    let engine: WhisperBloodEngine
    let vocabularyURL: URL
    private var apiServer: LocalAPIServer?
    private var folderWatcher: FolderWatcher?

    var selectedResult: TranscriptionResult? {
        guard let id = selectedResultID else { return history.first }
        return history.first(where: { $0.id == id }) ?? history.first
    }

    var apiEndpointURLString: String {
        "http://127.0.0.1:\(apiPort)/v1/audio/transcriptions"
    }

    var missingRequirements: [String] {
        var missing: [String] = []
        if !FileManager.default.isExecutableFile(atPath: engine.binaryURL.path) {
            missing.append("Transkriptions-Programm fehlt unter \(engine.binaryURL.path)")
        }
        if !FileManager.default.fileExists(atPath: engine.modelURL.path) {
            missing.append("Sprachmodell fehlt unter \(engine.modelURL.path)")
        }
        if !FileManager.default.isExecutableFile(atPath: engine.ffmpegURL.path) {
            missing.append("ffmpeg fehlt unter \(engine.ffmpegURL.path)")
        }
        return missing
    }

    init(engine: WhisperBloodEngine = WhisperBloodEngine()) {
        self.engine = engine
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        self.vocabularyURL = appSupport
            .appendingPathComponent("Wortlaut", isDirectory: true)
            .appendingPathComponent("vocabulary.json")

        reloadVocabulary()

        let defaults = UserDefaults.standard
        if let savedFolder = defaults.string(forKey: "wortlaut.watchFolderPath") {
            self.watchFolderPath = savedFolder
        }
    }

    func reloadVocabulary() {
        do {
            self.vocabulary = try Vocabulary.load(from: vocabularyURL)
            self.vocabularyLoadError = nil
        } catch {
            // Speichern bleibt gesperrt, damit eine beschädigte Datei niemals still überschrieben wird.
            self.vocabularyLoadError = "Bestehendes Wörterbuch konnte nicht geladen werden (\(error.localizedDescription)). Speichern ist gesperrt, bis die Datei geprüft oder neu angelegt wird."
        }
    }

    func resetCorruptVocabulary() {
        do {
            if FileManager.default.fileExists(atPath: vocabularyURL.path) {
                let backupURL = vocabularyURL.deletingPathExtension()
                    .appendingPathExtension("sicherung-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6)).json")
                try FileManager.default.copyItem(at: vocabularyURL, to: backupURL)
            }
            vocabulary = Vocabulary()
            vocabularyLoadError = nil
            persistVocabulary()
        } catch {
            vocabularyLoadError = "Sicherung der bestehenden Datei fehlgeschlagen (\(error.localizedDescription)). Das Wörterbuch wurde nicht überschrieben."
        }
    }

    func transcribeFile(at url: URL) {
        errorMessage = nil
        isTranscribing = true
        activeFileName = url.lastPathComponent

        let req = TranscriptionRequest(
            audioURL: url,
            language: language,
            format: outputFormat,
            translateToEnglish: translateToEnglish
        )
        let currentVocab = vocabulary
        let engine = self.engine

        Task {
            do {
                let result = try await engine.transcribe(req, vocabulary: currentVocab)
                self.history.insert(result, at: 0)
                self.selectedResultID = result.id
                self.isTranscribing = false
                self.activeFileName = nil
            } catch {
                self.errorMessage = error.localizedDescription
                self.isTranscribing = false
                self.activeFileName = nil
            }
        }
    }

    func addRule(canonical: String, aliasesRaw: String) {
        guard vocabularyLoadError == nil else { return }
        let trimmed = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let aliases = aliasesRaw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        vocabulary.rules.append(VocabRule(canonical: trimmed, aliases: aliases))
        lastRemovedRule = nil
        persistVocabulary()
    }

    func removeRule(id: UUID) {
        guard vocabularyLoadError == nil else { return }
        if let removed = vocabulary.rules.first(where: { $0.id == id }) {
            lastRemovedRule = removed
        }
        vocabulary.rules.removeAll { $0.id == id }
        persistVocabulary()
    }

    func undoLastRemove() {
        guard vocabularyLoadError == nil, let rule = lastRemovedRule else { return }
        vocabulary.rules.append(rule)
        lastRemovedRule = nil
        persistVocabulary()
    }

    private func persistVocabulary() {
        guard vocabularyLoadError == nil else { return }
        do {
            try vocabulary.save(to: vocabularyURL)
        } catch {
            errorMessage = "Wörterbuch konnte nicht gespeichert werden: \(error.localizedDescription)"
        }
    }

    func setAPIEnabled(_ enabled: Bool) {
        apiStatusError = nil
        apiToggleGeneration &+= 1
        let gen = apiToggleGeneration
        let previous = apiTransitionTask
        previous?.cancel()

        if enabled {
            apiEnabled = true
            let server = apiServer ?? LocalAPIServer(
                engine: engine,
                vocabularyProvider: { [weak self] in
                    await MainActor.run { self?.vocabulary ?? Vocabulary() }
                },
                defaultLanguageProvider: { [weak self] in
                    await MainActor.run { self?.language ?? .german }
                }
            )
            self.apiServer = server
            let targetPort = apiPort
            apiTransitionTask = Task {
                await previous?.value
                guard self.apiToggleGeneration == gen else { return }
                do {
                    let bound = try await server.start(port: targetPort)
                    guard self.apiToggleGeneration == gen else {
                        await server.stop()
                        return
                    }
                    self.apiPort = bound
                    self.apiEnabled = true
                } catch is CancellationError {
                    if self.apiToggleGeneration == gen {
                        self.apiEnabled = false
                    }
                } catch {
                    guard self.apiToggleGeneration == gen else { return }
                    self.apiEnabled = false
                    self.apiStatusError = "Lokale API konnte auf Port \(targetPort) nicht gestartet werden: \(error.localizedDescription)"
                }
            }
        } else {
            apiEnabled = false
            let server = apiServer
            apiTransitionTask = Task {
                await server?.stop()
                await previous?.value
                if self.apiToggleGeneration == gen {
                    await server?.stop()
                }
            }
        }
    }

    func setWatchFolder(_ url: URL) {
        watchFolderPath = url.path
        UserDefaults.standard.set(url.path, forKey: "wortlaut.watchFolderPath")
        if watchEnabled {
            setWatchEnabled(true)
        }
    }

    func setWatchEnabled(_ enabled: Bool) {
        watchStatusError = nil
        watchToggleGeneration &+= 1
        let gen = watchToggleGeneration
        let previous = watchTransitionTask
        previous?.cancel()

        let stopExistingWatcher: () -> Void = { [weak self] in
            guard let self else { return }
            self.watchEnabled = false
            let watcher = self.folderWatcher
            self.watchTransitionTask = Task {
                await watcher?.stop()
                await previous?.value
                if self.watchToggleGeneration == gen {
                    await watcher?.stop()
                }
            }
        }

        guard enabled else {
            stopExistingWatcher()
            return
        }

        guard !watchFolderPath.isEmpty else {
            stopExistingWatcher()
            watchStatusError = "Bitte wählen Sie zuerst einen Eingangsordner."
            return
        }

        let folderURL = URL(fileURLWithPath: watchFolderPath, isDirectory: true)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folderURL.path, isDirectory: &isDir), isDir.boolValue else {
            stopExistingWatcher()
            watchStatusError = "Der gewählte Ordner ist nicht erreichbar."
            return
        }

        let watcher = folderWatcher ?? FolderWatcher(
            engine: engine,
            vocabularyProvider: { [weak self] in
                await MainActor.run { self?.vocabulary ?? Vocabulary() }
            },
            languageProvider: { [weak self] in
                await MainActor.run { self?.language ?? .german }
            },
            onResult: { [weak self] result in
                await MainActor.run {
                    self?.history.insert(result, at: 0)
                    if self?.selectedResultID == nil {
                        self?.selectedResultID = result.id
                    }
                }
            },
            onError: { [weak self] message in
                await MainActor.run {
                    self?.watchStatusError = message
                }
            }
        )
        self.folderWatcher = watcher
        watchEnabled = true
        watchTransitionTask = Task {
            await previous?.value
            guard self.watchToggleGeneration == gen else { return }
            await watcher.start(folderURL: folderURL)
        }
    }

    func copyToPasteboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    func shutdownAndWait() async {
        apiToggleGeneration &+= 1
        watchToggleGeneration &+= 1
        apiEnabled = false
        watchEnabled = false
        apiTransitionTask?.cancel()
        watchTransitionTask?.cancel()
        await apiServer?.stop()
        await folderWatcher?.stop()
        await apiTransitionTask?.value
        await watchTransitionTask?.value
    }
}
