import AppKit
import Foundation
import Observation
import WortlautCore

@MainActor
@Observable
final class AppState {
    enum EngineBackend: String, CaseIterable, Identifiable {
        case whisperBlood = "whisper_blood"
        case transcribeBlood = "transcribe_blood"

        var id: String { rawValue }

        var label: String {
            switch self {
            case .whisperBlood: return "whisper.blood (Whisper Multilingual)"
            case .transcribeBlood: return "transcribe.blood (Cohere / Parakeet)"
            }
        }
    }

    private final class SwitchableMacEngine: TranscriptionEngine, @unchecked Sendable {
        private let lock = NSLock()
        private var current: any TranscriptionEngine

        init(_ initial: any TranscriptionEngine) {
            self.current = initial
        }

        func set(_ next: any TranscriptionEngine) {
            lock.withLock { current = next }
        }

        private func snapshot() -> any TranscriptionEngine {
            lock.withLock { current }
        }

        func transcribe(_ request: TranscriptionRequest, vocabulary: Vocabulary) async throws -> TranscriptionResult {
            let engine = snapshot()
            return try await engine.transcribe(request, vocabulary: vocabulary)
        }
    }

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

    // Live-Aufnahme
    var isRecording: Bool = false
    var isStartingRecording: Bool = false
    var recordingSeconds: Int = 0
    var autoCopyRecording: Bool = true
    var lastAutoCopiedID: UUID?

    // Transkription
    var isTranscribing: Bool = false
    var activeFileName: String?
    var errorMessage: String?

    var history: [TranscriptionResult] = []
    var selectedResultID: UUID? {
        didSet {
            if let id = selectedResult?.id {
                recomputeLearnedSuggestions(for: id)
            } else {
                pendingLearnedSuggestions = []
            }
        }
    }

    // 1-Tipp-Lernen beim Korrigieren
    var pendingLearnedSuggestions: [LearnedRuleSuggestion] = []
    var learnedRuleFeedback: String?
    private var originalTextByResultID: [UUID: String] = [:]
    private var dismissedSuggestionIDsByResult: [UUID: Set<String>] = [:]

    // Wörterbuch (lokal, iCloud Drive + optional stiller iCloud-KVS-Sync bei signierten Builds)
    var vocabularyLocation: VocabularyLocation = .local
    var vocabularyURL: URL
    var vocabulary: Vocabulary = Vocabulary()
    var vocabularyLoadError: String?
    var vocabularyErrorMessage: String?
    var vocabularyStatusMessage: String?
    var lastRemovedRule: VocabRule?
    private var vocabularySyncState = VocabularySyncState()
    private let kvsSync = VocabularyKVSSync()
    private static let macICloudAccountTokenKey = "wortlaut.mac.icloudAccountToken"
    private var kvsPausedDueToAccountChange: Bool = false
    @ObservationIgnored nonisolated(unsafe) private var kvsObserver: NSObjectProtocol?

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

    // Offline-Engine-Auswahl (whisper.blood oder transcribe.blood)
    var engineBackend: EngineBackend = .whisperBlood
    var transcribeModelPreset: TranscribeBloodModelPreset = .cohereNano

    private let whisperEngine: WhisperBloodEngine
    private let activeEngineProxy: SwitchableMacEngine
    private let recorder = AudioRecorder()
    private var recordingStartTask: Task<Void, Never>?
    private var recordingTimerTask: Task<Void, Never>?
    private var autoCopyResetTask: Task<Void, Never>?
    private var activeTranscriptionTasks: [UUID: Task<Void, Never>] = [:]
    private var pendingQueue: [(url: URL, removeParent: Bool, autoCopy: Bool)] = []
    private var apiServer: LocalAPIServer?
    private var folderWatcher: FolderWatcher?

    var selectedResult: TranscriptionResult? {
        guard let id = selectedResultID else { return history.first }
        return history.first(where: { $0.id == id }) ?? history.first
    }

    var apiEndpointURLString: String {
        "http://127.0.0.1:\(apiPort)/v1/audio/transcriptions"
    }

    var isICloudDriveAvailable: Bool {
        VocabularyStore.isICloudDriveAvailable()
    }

    var formattedRecordingDuration: String {
        let mins = recordingSeconds / 60
        let secs = recordingSeconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    var activeBinaryURL: URL {
        switch engineBackend {
        case .whisperBlood: return whisperEngine.binaryURL
        case .transcribeBlood: return currentTranscribeEngine().binaryURL
        }
    }

    var activeModelURL: URL {
        switch engineBackend {
        case .whisperBlood: return whisperEngine.modelURL
        case .transcribeBlood: return currentTranscribeEngine().modelURL
        }
    }

    var missingRequirements: [String] {
        var missing: [String] = []
        if !FileManager.default.isExecutableFile(atPath: activeBinaryURL.path) {
            missing.append("Transkriptions-Programm fehlt unter \(activeBinaryURL.path)")
        }
        if !FileManager.default.fileExists(atPath: activeModelURL.path) {
            missing.append("Sprachmodell fehlt unter \(activeModelURL.path)")
        }
        if !FileManager.default.isExecutableFile(atPath: whisperEngine.ffmpegURL.path) {
            missing.append("ffmpeg fehlt unter \(whisperEngine.ffmpegURL.path)")
        }
        return missing
    }

    init(engine: WhisperBloodEngine = WhisperBloodEngine()) {
        self.whisperEngine = engine
        let defaults = UserDefaults.standard
        let savedBackend = defaults.string(forKey: "wortlaut.mac.engineBackend")
            .flatMap(EngineBackend.init(rawValue:)) ?? .whisperBlood
        let savedPreset = defaults.string(forKey: "wortlaut.mac.transcribeModelPreset")
            .flatMap(TranscribeBloodModelPreset.init(rawValue:)) ?? .cohereNano
        self.engineBackend = savedBackend
        self.transcribeModelPreset = savedPreset

        let initialEngine: any TranscriptionEngine = savedBackend == .transcribeBlood
            ? TranscribeBloodEngine(
                modelURL: TranscribeBloodEngine.defaultModelURL(for: savedPreset),
                ffmpegURL: engine.ffmpegURL
            )
            : engine
        self.activeEngineProxy = SwitchableMacEngine(initialEngine)

        if defaults.object(forKey: "wortlaut.autoCopyRecording") != nil {
            self.autoCopyRecording = defaults.bool(forKey: "wortlaut.autoCopyRecording")
        }

        let savedLoc = defaults.string(forKey: "wortlaut.vocabularyLocation")
            .flatMap(VocabularyLocation.init(rawValue:)) ?? .local

        self.vocabularyLocation = savedLoc
        if let resolvedURL = try? VocabularyStore.url(for: savedLoc) {
            self.vocabularyURL = resolvedURL
            reloadVocabulary()
        } else {
            // Kein stilles Zurückfallen auf lokal – Speichern bleibt gesperrt, bis iCloud Drive verfügbar ist oder bewusst gewechselt wird.
            self.vocabularyURL = VocabularyStore.localURL()
            self.vocabularyLoadError = "Ihr gespeichertes iCloud-Drive-Wörterbuch ist derzeit nicht erreichbar. Speichern ist gesperrt, bis iCloud Drive wieder verfügbar ist oder Sie bewusst auf „Nur auf diesem Gerät“ wechseln."
        }

        if let savedFolder = defaults.string(forKey: "wortlaut.watchFolderPath") {
            self.watchFolderPath = savedFolder
        }

        if VocabularyKVSSync.isAvailableInCurrentProcess() {
            observeICloudKVSSync()
            syncVocabularyWithICloudIfAvailable()
        }
    }

    deinit {
        if let observer = kvsObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func setAutoCopyRecording(_ value: Bool) {
        autoCopyRecording = value
        UserDefaults.standard.set(value, forKey: "wortlaut.autoCopyRecording")
    }

    func setEngineBackend(_ backend: EngineBackend) {
        engineBackend = backend
        UserDefaults.standard.set(backend.rawValue, forKey: "wortlaut.mac.engineBackend")
        syncActiveEngine()
    }

    func setTranscribeModelPreset(_ preset: TranscribeBloodModelPreset) {
        transcribeModelPreset = preset
        UserDefaults.standard.set(preset.rawValue, forKey: "wortlaut.mac.transcribeModelPreset")
        syncActiveEngine()
    }

    private func currentTranscribeEngine() -> TranscribeBloodEngine {
        TranscribeBloodEngine(
            modelURL: TranscribeBloodEngine.defaultModelURL(for: transcribeModelPreset),
            ffmpegURL: whisperEngine.ffmpegURL
        )
    }

    private func syncActiveEngine() {
        switch engineBackend {
        case .whisperBlood:
            activeEngineProxy.set(whisperEngine)
        case .transcribeBlood:
            activeEngineProxy.set(currentTranscribeEngine())
        }
    }

    // MARK: - Live-Mikrofon-Aufnahme

    func toggleRecording() {
        if isRecording {
            stopAndTranscribeRecording()
        } else if !isStartingRecording {
            startRecording()
        }
    }

    func startRecording() {
        guard !isRecording, !isStartingRecording, !isTranscribing else { return }
        errorMessage = nil
        isStartingRecording = true

        recordingStartTask?.cancel()
        recordingStartTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isStartingRecording = false }
            do {
                _ = try await self.recorder.startRecording()
                guard !Task.isCancelled else {
                    self.recorder.cancelRecording()
                    return
                }
                self.isRecording = true
                self.recordingSeconds = 0
                self.startRecordingTimer()
            } catch is CancellationError {
                self.isRecording = false
            } catch {
                self.isRecording = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func stopAndTranscribeRecording() {
        guard isRecording else { return }
        stopRecordingTimer()
        isRecording = false
        recordingSeconds = 0

        do {
            let wavURL = try recorder.stopRecording()
            enqueueFile(wavURL, removeParentAfterward: true, autoCopyResult: autoCopyRecording)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func cancelRecording() {
        recordingStartTask?.cancel()
        recordingStartTask = nil
        isStartingRecording = false
        stopRecordingTimer()
        recorder.cancelRecording()
        isRecording = false
        recordingSeconds = 0
    }

    private func startRecordingTimer() {
        recordingTimerTask?.cancel()
        recordingTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled, let self, self.isRecording else { break }
                self.recordingSeconds = Int(self.recorder.elapsedSeconds)
            }
        }
    }

    private func stopRecordingTimer() {
        recordingTimerTask?.cancel()
        recordingTimerTask = nil
    }

    // MARK: - Transkription (geordnete Warteschlange)

    func enqueueFiles(_ urls: [URL]) {
        let valid = urls.filter { $0.isFileURL }
        for url in valid {
            enqueueFile(url, removeParentAfterward: false, autoCopyResult: false)
        }
    }

    func transcribeFile(at url: URL) {
        enqueueFile(url, removeParentAfterward: false, autoCopyResult: false)
    }

    private func enqueueFile(_ url: URL, removeParentAfterward: Bool, autoCopyResult: Bool) {
        pendingQueue.append((url, removeParentAfterward, autoCopyResult))
        if !isTranscribing {
            processNextQueuedFile()
        }
    }

    private func processNextQueuedFile() {
        guard !isTranscribing, !pendingQueue.isEmpty else { return }
        let next = pendingQueue.removeFirst()

        errorMessage = nil
        isTranscribing = true
        activeFileName = next.url.lastPathComponent

        let req = TranscriptionRequest(
            audioURL: next.url,
            language: language,
            format: outputFormat,
            translateToEnglish: translateToEnglish
        )
        let currentVocab = vocabulary
        let engine = self.activeEngineProxy
        let taskID = UUID()

        let task = Task { [weak self] in
            defer {
                if next.removeParent {
                    try? FileManager.default.removeItem(at: next.url.deletingLastPathComponent())
                }
            }
            do {
                var result = try await engine.transcribe(req, vocabulary: currentVocab)
                guard !Task.isCancelled, let self else { return }
                if next.removeParent {
                    result.sourceName = TranscriptionResult.recordingDisplayTitle(for: result.createdAt)
                }
                self.activeTranscriptionTasks.removeValue(forKey: taskID)
                self.history.insert(result, at: 0)
                self.originalTextByResultID[result.id] = result.text
                self.selectedResultID = result.id
                self.recomputeLearnedSuggestions(for: result.id)
                self.isTranscribing = false
                self.activeFileName = nil
                if next.autoCopy {
                    self.copyToPasteboard(result.text)
                    self.markAutoCopied(result.id)
                }
                self.processNextQueuedFile()
            } catch is CancellationError {
                guard let self else { return }
                self.activeTranscriptionTasks.removeValue(forKey: taskID)
                self.isTranscribing = false
                self.activeFileName = nil
            } catch {
                guard let self else { return }
                self.activeTranscriptionTasks.removeValue(forKey: taskID)
                self.errorMessage = error.localizedDescription
                self.isTranscribing = false
                self.activeFileName = nil
                self.processNextQueuedFile()
            }
        }
        activeTranscriptionTasks[taskID] = task
    }

    private func markAutoCopied(_ id: UUID) {
        lastAutoCopiedID = id
        autoCopyResetTask?.cancel()
        autoCopyResetTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled, let self else { return }
            if self.lastAutoCopiedID == id {
                self.lastAutoCopiedID = nil
            }
        }
    }

    // MARK: - Inline-Korrektur & 1-Tipp-Lernen

    func updateTranscriptText(for resultID: UUID, newText: String) {
        guard let idx = history.firstIndex(where: { $0.id == resultID }) else { return }
        if originalTextByResultID[resultID] == nil {
            originalTextByResultID[resultID] = history[idx].text
        }
        history[idx].text = newText
        learnedRuleFeedback = nil
        if selectedResult?.id == resultID {
            recomputeLearnedSuggestions(for: resultID)
        }
    }

    func acceptLearnedSuggestion(_ suggestion: LearnedRuleSuggestion, for resultID: UUID) {
        guard vocabularyLoadError == nil else {
            vocabularyErrorMessage = "Speichern ist wegen eines Ladefehlers gesperrt."
            return
        }
        addRule(canonical: suggestion.canonical, aliasesRaw: suggestion.alias)
        guard vocabularyErrorMessage == nil else { return }
        dismissedSuggestionIDsByResult[resultID, default: []].insert(suggestion.id)
        recomputeLearnedSuggestions(for: resultID)
        learnedRuleFeedback = "Regel „\(suggestion.alias)“ → „\(suggestion.canonical)“ gemerkt."
    }

    func dismissLearnedSuggestion(_ suggestion: LearnedRuleSuggestion, for resultID: UUID) {
        dismissedSuggestionIDsByResult[resultID, default: []].insert(suggestion.id)
        recomputeLearnedSuggestions(for: resultID)
    }

    private func recomputeLearnedSuggestions(for resultID: UUID) {
        guard vocabularyLoadError == nil,
              let current = history.first(where: { $0.id == resultID }),
              let original = originalTextByResultID[resultID] else {
            pendingLearnedSuggestions = []
            return
        }
        let dismissed = dismissedSuggestionIDsByResult[resultID] ?? []
        let candidates = CorrectionLearner.suggestRules(
            original: original,
            edited: current.text,
            existing: vocabulary
        )
        pendingLearnedSuggestions = candidates.filter { !dismissed.contains($0.id) }
    }

    // MARK: - Wörterbuch (lokal / iCloud Drive / optional KVS)

    private var shouldSyncKVS: Bool {
        vocabularyLocation == .iCloudDrive
            && !kvsPausedDueToAccountChange
            && VocabularyKVSSync.isAvailableInCurrentProcess()
    }

    private func observeICloudKVSSync() {
        kvsObserver = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: NSUbiquitousKeyValueStore.default,
            queue: .main
        ) { [weak self] notification in
            let reason = notification.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
            Task { @MainActor [weak self] in
                guard let self else { return }
                if reason == NSUbiquitousKeyValueStoreAccountChange {
                    if let saved = UserDefaults.standard.data(forKey: Self.macICloudAccountTokenKey),
                       let current = VocabularyKVSSync.currentAccountTokenData(),
                       saved != current {
                        self.kvsPausedDueToAccountChange = true
                        return
                    }
                }
                self.syncVocabularyWithICloudIfAvailable()
            }
        }
    }

    private func checkMacAccountMismatch() -> Bool {
        guard let current = VocabularyKVSSync.currentAccountTokenData() else { return false }
        if let saved = UserDefaults.standard.data(forKey: Self.macICloudAccountTokenKey) {
            if saved != current {
                kvsPausedDueToAccountChange = true
                return true
            }
        } else {
            UserDefaults.standard.set(current, forKey: Self.macICloudAccountTokenKey)
        }
        return false
    }

    private func syncVocabularyWithICloudIfAvailable() {
        guard vocabularyLoadError == nil, shouldSyncKVS else { return }
        guard !checkMacAccountMismatch() else { return }
        do {
            let currentLocal = try VocabularyKVSSync.loadLocalState(vocabularyURL: vocabularyURL)
            let outcome = try kvsSync.sync(localState: currentLocal)
            if outcome.didChangeLocal || outcome.merged != vocabularySyncState {
                try VocabularyKVSSync.saveLocalState(outcome.merged, vocabularyURL: vocabularyURL)
                vocabularySyncState = outcome.merged
                vocabulary = outcome.merged.vocabulary
                if let currentID = selectedResult?.id {
                    recomputeLearnedSuggestions(for: currentID)
                }
            }
            if let token = VocabularyKVSSync.currentAccountTokenData() {
                UserDefaults.standard.set(token, forKey: Self.macICloudAccountTokenKey)
            }
        } catch {
            // Direkt lokaler Fallback ohne Datenverlust.
        }
    }

    private func mutateAndPersistVocabulary(_ mutation: (inout VocabularySyncState) -> Void) throws {
        var nextState = try VocabularyKVSSync.loadLocalState(vocabularyURL: vocabularyURL)
        mutation(&nextState)
        try VocabularyKVSSync.saveLocalState(nextState, vocabularyURL: vocabularyURL)
        vocabularySyncState = nextState
        vocabulary = nextState.vocabulary
        if shouldSyncKVS && !checkMacAccountMismatch() {
            if let outcome = try? kvsSync.sync(localState: nextState) {
                if outcome.didChangeLocal {
                    try? VocabularyKVSSync.saveLocalState(outcome.merged, vocabularyURL: vocabularyURL)
                    vocabularySyncState = outcome.merged
                    vocabulary = outcome.merged.vocabulary
                }
                if let token = VocabularyKVSSync.currentAccountTokenData() {
                    UserDefaults.standard.set(token, forKey: Self.macICloudAccountTokenKey)
                }
            }
        }
    }

    func reloadVocabulary() {
        vocabularyErrorMessage = nil
        vocabularyStatusMessage = nil
        do {
            let resolvedURL = try VocabularyStore.url(for: vocabularyLocation)
            self.vocabularyURL = resolvedURL
            self.vocabularySyncState = try VocabularyKVSSync.loadLocalState(vocabularyURL: resolvedURL)
            self.vocabulary = self.vocabularySyncState.vocabulary
            self.vocabularyLoadError = nil
        } catch {
            self.vocabularyLoadError = "Bestehendes Wörterbuch konnte nicht geladen werden (\(error.localizedDescription)). Speichern ist gesperrt, bis die Datei geprüft oder neu angelegt wird."
        }
    }

    func setVocabularyLocation(_ newLocation: VocabularyLocation) {
        guard newLocation != vocabularyLocation else { return }
        vocabularyErrorMessage = nil
        vocabularyStatusMessage = nil

        do {
            let targetURL = try VocabularyStore.url(for: newLocation)
            let existingTargetState = try VocabularyKVSSync.loadLocalState(vocabularyURL: targetURL)
            // Nur zusammenführen, wenn aktuelles Wörterbuch fehlerfrei geladen war; sonst Ziel-Wörterbuch sauber laden.
            let nextState: VocabularySyncState
            if vocabularyLoadError == nil {
                let currentLocal = try VocabularyKVSSync.loadLocalState(vocabularyURL: vocabularyURL)
                nextState = VocabularySyncState.merge(local: existingTargetState, remote: currentLocal)
                try VocabularyKVSSync.saveLocalState(nextState, vocabularyURL: targetURL)
            } else {
                nextState = existingTargetState
            }

            vocabularyLocation = newLocation
            vocabularyURL = targetURL
            vocabularySyncState = nextState
            vocabulary = nextState.vocabulary
            vocabularyLoadError = nil
            lastRemovedRule = nil
            UserDefaults.standard.set(newLocation.rawValue, forKey: "wortlaut.vocabularyLocation")
            if newLocation == .iCloudDrive {
                kvsPausedDueToAccountChange = false
                syncVocabularyWithICloudIfAvailable()
            }
        } catch {
            vocabularyErrorMessage = "Speicherort konnte nicht gewechselt werden: \(error.localizedDescription)"
        }
    }

    func resetCorruptVocabulary() {
        vocabularyErrorMessage = nil
        vocabularyStatusMessage = nil
        do {
            let resolvedURL = try VocabularyStore.url(for: vocabularyLocation)
            let suffix = "sicherung-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6))"
            try VocabularyKVSSync.backupCorruptFiles(vocabularyURL: resolvedURL, suffix: suffix)
            let emptyState = VocabularySyncState()
            try VocabularyKVSSync.saveLocalState(emptyState, vocabularyURL: resolvedURL)
            vocabularyURL = resolvedURL
            vocabularySyncState = emptyState
            vocabulary = Vocabulary()
            vocabularyLoadError = nil
            lastRemovedRule = nil
            syncVocabularyWithICloudIfAvailable()
        } catch {
            vocabularyLoadError = "Sicherung der bestehenden Datei fehlgeschlagen (\(error.localizedDescription)). Das Wörterbuch wurde nicht überschrieben."
        }
    }

    func addRule(canonical: String, aliasesRaw: String) {
        guard vocabularyLoadError == nil else { return }
        vocabularyErrorMessage = nil
        vocabularyStatusMessage = nil
        let trimmed = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let aliases = aliasesRaw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        do {
            try mutateAndPersistVocabulary { state in
                state.upsertRule(VocabRule(canonical: trimmed, aliases: aliases))
            }
            lastRemovedRule = nil
        } catch {
            vocabularyErrorMessage = "Begriff konnte nicht gespeichert werden: \(error.localizedDescription)"
        }
    }

    func installStarterPack(_ pack: VocabularyStarterPack) {
        guard vocabularyLoadError == nil else { return }
        vocabularyErrorMessage = nil
        let beforeCount = vocabulary.rules.count
        do {
            try mutateAndPersistVocabulary { state in
                state.mergeIncomingVocabulary(Vocabulary(rules: pack.rules))
            }
            lastRemovedRule = nil
            let added = max(0, vocabulary.rules.count - beforeCount)
            vocabularyStatusMessage = added > 0
                ? "Starterset „\(pack.title)“ geladen (\(added) neue Begriffe)."
                : "Starterset „\(pack.title)“ ist bereits vollständig enthalten."
        } catch {
            vocabularyErrorMessage = "Starterset konnte nicht gespeichert werden: \(error.localizedDescription)"
        }
    }

    func removeRule(id: UUID) {
        guard vocabularyLoadError == nil else { return }
        vocabularyErrorMessage = nil
        vocabularyStatusMessage = nil
        guard let removed = vocabulary.rules.first(where: { $0.id == id }) else { return }

        do {
            try mutateAndPersistVocabulary { state in
                state.removeRule(canonical: removed.canonical)
            }
            lastRemovedRule = removed
        } catch {
            vocabularyErrorMessage = "Begriff konnte nicht entfernt werden: \(error.localizedDescription)"
        }
    }

    func undoLastRemove() {
        guard vocabularyLoadError == nil, let rule = lastRemovedRule else { return }
        vocabularyErrorMessage = nil
        vocabularyStatusMessage = nil

        do {
            try mutateAndPersistVocabulary { state in
                state.upsertRule(rule)
            }
            lastRemovedRule = nil
        } catch {
            vocabularyErrorMessage = "Rückgängig konnte nicht gespeichert werden: \(error.localizedDescription)"
        }
    }

    // MARK: - Lokale API & Eingangsordner

    func setAPIEnabled(_ enabled: Bool) {
        apiStatusError = nil
        apiToggleGeneration &+= 1
        let gen = apiToggleGeneration
        let previous = apiTransitionTask
        previous?.cancel()

        if enabled {
            apiEnabled = true
            let server = apiServer ?? LocalAPIServer(
                engine: activeEngineProxy,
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

    func useICloudInboxFolder() {
        watchStatusError = nil
        do {
            let inbox = try VocabularyStore.iCloudInboxURL()
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
            setWatchFolder(inbox)
        } catch {
            watchStatusError = "iCloud-Eingangsordner konnte nicht angelegt werden: \(error.localizedDescription)"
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
            engine: activeEngineProxy,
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
        cancelRecording()
        autoCopyResetTask?.cancel()
        autoCopyResetTask = nil

        // Wartende temporäre Aufnahmen sauber bereinigen, bevor abgebrochen wird.
        for item in pendingQueue where item.removeParent {
            try? FileManager.default.removeItem(at: item.url.deletingLastPathComponent())
        }
        pendingQueue.removeAll()

        let runningTranscriptions = Array(activeTranscriptionTasks.values)
        for task in runningTranscriptions {
            task.cancel()
        }
        for task in runningTranscriptions {
            await task.value
        }
        activeTranscriptionTasks.removeAll()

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
