import AVFoundation
import Foundation
import Observation
import Speech
import UIKit
import WortlautCore

@MainActor
@Observable
final class IOSAppState {
    private static let languageKey = "wortlaut.ios.language"
    private static let formatKey = "wortlaut.ios.format"
    private static let vocabLocationKey = "wortlaut.ios.vocabularyLocation"

    struct KeyboardRequest: Equatable, Sendable {
        let id: UUID
        let language: TranscriptionLanguage

        init(id: UUID = UUID(), language: TranscriptionLanguage) {
            self.id = id
            self.language = language
        }
    }

    struct PendingJob: Identifiable, Sendable {
        let id: UUID
        let url: URL
        let cleanupDirectory: Bool
        let isUserRecording: Bool
        let languageOverride: TranscriptionLanguage?
        let formatOverride: OutputFormat?
        let publishToKeyboard: Bool
        let inboxCleanup: SharedInbox?
        let inboxOriginalURL: URL?

        init(
            id: UUID = UUID(),
            url: URL,
            cleanupDirectory: Bool,
            isUserRecording: Bool,
            languageOverride: TranscriptionLanguage? = nil,
            formatOverride: OutputFormat? = nil,
            publishToKeyboard: Bool = false,
            inboxCleanup: SharedInbox?,
            inboxOriginalURL: URL?
        ) {
            self.id = id
            self.url = url
            self.cleanupDirectory = cleanupDirectory
            self.isUserRecording = isUserRecording
            self.languageOverride = languageOverride
            self.formatOverride = formatOverride
            self.publishToKeyboard = publishToKeyboard
            self.inboxCleanup = inboxCleanup
            self.inboxOriginalURL = inboxOriginalURL
        }
    }

    var selectedLanguage: TranscriptionLanguage {
        didSet { UserDefaults.standard.set(selectedLanguage.rawValue, forKey: Self.languageKey) }
    }
    var selectedFormat: OutputFormat {
        didSet { UserDefaults.standard.set(selectedFormat.rawValue, forKey: Self.formatKey) }
    }
    var vocabularyLocation: VocabularyLocation

    var vocabulary: Vocabulary = Vocabulary()
    var vocabularyLoadError: String?
    var vocabularyErrorMessage: String?
    var deletedRuleForUndo: VocabRule?

    var isRecording: Bool = false
    var isStartingRecording: Bool = false
    var recordingElapsedSeconds: Int = 0

    var isTranscribing: Bool = false
    var currentJobName: String?
    var queuedCount: Int = 0
    var failedRecordingJobs: [PendingJob] = []

    var results: [TranscriptionResult] = []
    var selectedResultID: UUID?
    var selectedTab: Int = 0
    /// Nur eine explizit bestätigte Tastatur-Anfrage übernimmt ihr eigenes Ergebnis in die Tastatur-Brücke.
    var preparedKeyboardRequest: KeyboardRequest?
    var activeRecordingKeyboardRequest: KeyboardRequest?
    var keyboardPublishedResultID: UUID?
    var errorMessage: String?
    var statusMessage: String?
    var copiedResultID: UUID?

    private let engine = AppleSpeechEngine()
    private let recorder = AudioRecorder()

    private var recordingTimerTask: Task<Void, Never>?
    private var recordingStartTask: Task<Void, Never>?
    private var interruptionObserverTask: Task<Void, Never>?
    private var recordingOperationID: UInt64 = 0

    private var jobQueue: [PendingJob] = []
    private var activeTranscriptionTask: Task<Void, Never>?
    private var drainingTask: Task<Void, Never>?
    private var activeJobGeneration: UInt64 = 0
    private var activeInboxPaths: Set<String> = []
    private var copyResetTask: Task<Void, Never>?

    var selectedResult: TranscriptionResult? {
        if let id = selectedResultID, let found = results.first(where: { $0.id == id }) {
            return found
        }
        return results.first
    }

    var isICloudDriveAvailable: Bool {
        VocabularyStore.isICloudDriveAvailable()
    }

    var isRecordingBusy: Bool {
        isStartingRecording || isRecording
    }

    var microphonePermissionLabel: String {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return "Erlaubt"
        case .denied: return "Verweigert"
        case .undetermined: return "Noch nicht angefragt"
        @unknown default: return "Unbekannt"
        }
    }

    var speechPermissionLabel: String {
        switch AppleSpeechEngine.authorizationStatus() {
        case .authorized: return "Erlaubt"
        case .denied: return "Verweigert"
        case .restricted: return "Eingeschränkt"
        case .notDetermined: return "Noch nicht angefragt"
        @unknown default: return "Unbekannt"
        }
    }

    init() {
        if let rawLang = UserDefaults.standard.string(forKey: Self.languageKey),
           let parsed = TranscriptionLanguage(isoCode: rawLang) {
            self.selectedLanguage = parsed
        } else {
            self.selectedLanguage = .german
        }

        if let rawFmt = UserDefaults.standard.string(forKey: Self.formatKey),
           let parsed = OutputFormat(rawValue: rawFmt) {
            self.selectedFormat = parsed
        } else {
            self.selectedFormat = .text
        }

        if let rawLoc = UserDefaults.standard.string(forKey: Self.vocabLocationKey),
           let parsed = VocabularyLocation(rawValue: rawLoc),
           (parsed == .local || VocabularyStore.isICloudDriveAvailable()) {
            self.vocabularyLocation = parsed
        } else {
            self.vocabularyLocation = .local
        }

        loadVocabulary()
        observeAudioInterruptions()
    }

    // MARK: - Audio Interruptions & Lifecycle

    private func observeAudioInterruptions() {
        interruptionObserverTask?.cancel()
        interruptionObserverTask = Task { [weak self] in
            for await notification in NotificationCenter.default.notifications(
                named: AVAudioSession.interruptionNotification
            ) {
                guard let self, !Task.isCancelled else { break }
                guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: rawType) else {
                    continue
                }
                if type == .began {
                    self.handleRecordingInterrupted()
                }
            }
        }
    }

    func handleAppMovedToBackground() {
        preparedKeyboardRequest = nil
        handleRecordingInterrupted()
    }

    private func handleRecordingInterrupted() {
        if isRecording {
            if stopRecordingAndTranscribe() {
                statusMessage = "Aufnahme wurde bei Unterbrechung gesichert."
            }
        } else if isStartingRecording {
            cancelRecording()
        }
    }

    // MARK: - Recording

    func toggleRecording() {
        if isRecording {
            stopRecordingAndTranscribe()
        } else if isStartingRecording {
            cancelRecording()
        } else {
            startRecording()
        }
    }

    func startRecording(preserveStatus: Bool = false) {
        guard !isRecordingBusy else { return }
        errorMessage = nil
        if !preserveStatus {
            statusMessage = nil
        }
        // Übernimmt eine vorbereitete Tastatur-Anfrage erst nach explizitem Tipp des Nutzers auf „Aufnahme starten“.
        let claimedKeyboardRequest = preparedKeyboardRequest
        preparedKeyboardRequest = nil
        activeRecordingKeyboardRequest = claimedKeyboardRequest

        isStartingRecording = true
        recordingOperationID &+= 1
        let opID = recordingOperationID

        recordingStartTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.recordingOperationID == opID {
                    self.isStartingRecording = false
                    self.recordingStartTask = nil
                }
            }
            do {
                _ = try await self.recorder.startRecording()
                guard self.recordingOperationID == opID, !Task.isCancelled else {
                    self.recorder.cancelRecording()
                    return
                }
                self.isRecording = true
                self.recordingElapsedSeconds = 0
                self.startRecordingTimer()
            } catch is CancellationError {
                self.activeRecordingKeyboardRequest = nil
                self.recorder.cancelRecording()
            } catch {
                if self.recordingOperationID == opID {
                    self.activeRecordingKeyboardRequest = nil
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    @discardableResult
    func stopRecordingAndTranscribe() -> Bool {
        recordingOperationID &+= 1
        recordingStartTask?.cancel()
        recordingStartTask = nil
        isStartingRecording = false
        stopRecordingTimer()
        isRecording = false
        recordingElapsedSeconds = 0

        let kbRequest = activeRecordingKeyboardRequest
        activeRecordingKeyboardRequest = nil

        do {
            let wavURL = try recorder.stopRecording()
            enqueueJob(PendingJob(
                url: wavURL,
                cleanupDirectory: true,
                isUserRecording: true,
                languageOverride: kbRequest?.language,
                formatOverride: kbRequest != nil ? .text : nil,
                publishToKeyboard: kbRequest != nil,
                inboxCleanup: nil,
                inboxOriginalURL: nil
            ))
            return true
        } catch {
            recorder.cancelRecording()
            errorMessage = error.localizedDescription
            return false
        }
    }

    func cancelRecording() {
        recordingOperationID &+= 1
        recordingStartTask?.cancel()
        recordingStartTask = nil
        isStartingRecording = false
        activeRecordingKeyboardRequest = nil
        stopRecordingTimer()
        recorder.cancelRecording()
        isRecording = false
        recordingElapsedSeconds = 0
    }

    private func startRecordingTimer() {
        stopRecordingTimer()
        recordingTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, !Task.isCancelled else { break }
                if !self.recorder.isRecording {
                    // Recorder wurde extern gestoppt (z. B. Anruf/System): WAV sichern & Recorder sauber freigeben.
                    self.handleRecordingInterrupted()
                    break
                }
                self.recordingElapsedSeconds = Int(self.recorder.elapsedSeconds)
            }
        }
    }

    private func stopRecordingTimer() {
        recordingTimerTask?.cancel()
        recordingTimerTask = nil
    }

    func retryFailedRecording(id: UUID) {
        guard let idx = failedRecordingJobs.firstIndex(where: { $0.id == id }) else { return }
        let job = failedRecordingJobs.remove(at: idx)
        errorMessage = nil
        enqueueJob(job)
    }

    func discardFailedRecording(id: UUID) {
        guard let idx = failedRecordingJobs.firstIndex(where: { $0.id == id }) else { return }
        let job = failedRecordingJobs.remove(at: idx)
        if job.cleanupDirectory {
            try? FileManager.default.removeItem(at: job.url.deletingLastPathComponent())
        }
    }

    // MARK: - File Import & Shared Inbox

    func importAudioFiles(urls: [URL]) {
        errorMessage = nil
        statusMessage = nil
        preparedKeyboardRequest = nil

        Task { [weak self] in
            let imported = await Task.detached(priority: .userInitiated) {
                var stagedURLs: [URL] = []
                var firstError: String?

                for url in urls {
                    let didAccess = url.startAccessingSecurityScopedResource()
                    defer {
                        if didAccess { url.stopAccessingSecurityScopedResource() }
                    }

                    let tempDir = FileManager.default.temporaryDirectory
                        .appendingPathComponent("wortlaut-import-\(UUID().uuidString)", isDirectory: true)
                    let inbox = SharedInbox(directoryURL: tempDir)
                    do {
                        let copiedURL = try inbox.stageFile(from: url)
                        stagedURLs.append(copiedURL)
                    } catch {
                        try? FileManager.default.removeItem(at: tempDir)
                        if firstError == nil {
                            firstError = error.localizedDescription
                        }
                    }
                }
                return (stagedURLs, firstError)
            }.value

            guard let self else {
                for staged in imported.0 {
                    try? FileManager.default.removeItem(at: staged.deletingLastPathComponent())
                }
                return
            }

            if let err = imported.1 {
                self.errorMessage = err
            }
            for staged in imported.0 {
                self.enqueueJob(PendingJob(
                    url: staged,
                    cleanupDirectory: true,
                    isUserRecording: false,
                    inboxCleanup: nil,
                    inboxOriginalURL: nil
                ))
            }
        }
    }

    func handleIncomingURL(_ url: URL) {
        if let requestedLanguage = KeyboardDeepLink.parseDictateRequest(from: url) {
            selectedTab = 0
            // Kein automatischer Mikrofonstart aus einem fremden URL-Aufruf:
            // Nutzer bestätigt den Start explizit in der App; laufende Aufnahmen bleiben unberührt.
            if isRecordingBusy {
                statusMessage = "Es läuft bereits eine Aufnahme. Ein neues Tastatur-Diktat kann danach gestartet werden."
                return
            }
            preparedKeyboardRequest = KeyboardRequest(language: requestedLanguage)
            errorMessage = nil
            statusMessage = "Tastatur-Diktat vorbereitet (\(requestedLanguage.label)). Tippen Sie unten auf „Aufnahme starten“."
            return
        }
        if url.scheme?.lowercased() == KeyboardDeepLink.scheme,
           url.host?.lowercased() == KeyboardDeepLink.inboxHost {
            selectedTab = 0
            processSharedInbox()
        } else if url.isFileURL {
            selectedTab = 0
            importAudioFiles(urls: [url])
        }
    }

    func publishResultToKeyboard(_ result: TranscriptionResult) {
        errorMessage = nil
        do {
            let bridge = try KeyboardBridge.appGroup()
            let payload = KeyboardDictationResult(
                id: result.id,
                text: result.text,
                languageCode: result.detectedLanguage,
                createdAt: result.createdAt
            )
            try bridge.saveResult(payload)
            keyboardPublishedResultID = result.id
            statusMessage = "Text für die Wortlaut-Tastatur bereitgestellt."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func processSharedInbox(reportEmpty: Bool = false) {
        let inbox: SharedInbox
        do {
            inbox = try SharedInbox.appGroup()
        } catch {
            if reportEmpty {
                errorMessage = error.localizedDescription
            }
            return
        }

        let files: [URL]
        do {
            files = try inbox.pendingFiles()
        } catch {
            errorMessage = "Geteilte Aufnahmen konnten nicht gelesen werden: \(error.localizedDescription)"
            return
        }

        var added = 0
        for fileURL in files {
            let key = fileURL.standardizedFileURL.path
            guard !activeInboxPaths.contains(key) else { continue }
            activeInboxPaths.insert(key)
            enqueueJob(PendingJob(
                url: fileURL,
                cleanupDirectory: false,
                isUserRecording: false,
                inboxCleanup: inbox,
                inboxOriginalURL: fileURL
            ))
            added += 1
        }

        if reportEmpty && added == 0 && !isTranscribing {
            statusMessage = "Keine neuen geteilten Aufnahmen vorhanden."
        }
    }

    // MARK: - Transcription Queue

    private func enqueueJob(_ job: PendingJob) {
        jobQueue.append(job)
        queuedCount = jobQueue.count
        if activeTranscriptionTask == nil {
            startNextJob()
        }
    }

    func cancelActiveTranscriptions() {
        activeJobGeneration &+= 1
        let pending = jobQueue
        jobQueue.removeAll()
        queuedCount = 0
        for job in pending {
            cleanupCancelledJob(job)
        }
        if let running = activeTranscriptionTask {
            running.cancel()
            drainingTask = running
            activeTranscriptionTask = nil
        }
        isTranscribing = false
        currentJobName = nil
    }

    private func cleanupCancelledJob(_ job: PendingJob) {
        if job.cleanupDirectory {
            if job.isUserRecording {
                storeFailedRecording(job)
            } else {
                try? FileManager.default.removeItem(at: job.url.deletingLastPathComponent())
            }
        }
        if let orig = job.inboxOriginalURL {
            activeInboxPaths.remove(orig.standardizedFileURL.path)
        }
    }

    private func storeFailedRecording(_ job: PendingJob) {
        guard !failedRecordingJobs.contains(where: { $0.url == job.url }) else { return }
        failedRecordingJobs.insert(job, at: 0)
    }

    private func startNextJob() {
        guard !jobQueue.isEmpty else {
            activeTranscriptionTask = nil
            isTranscribing = false
            currentJobName = nil
            queuedCount = 0
            return
        }

        activeJobGeneration &+= 1
        let gen = activeJobGeneration
        let job = jobQueue.removeFirst()
        queuedCount = jobQueue.count
        isTranscribing = true
        currentJobName = job.url.lastPathComponent
        errorMessage = nil
        statusMessage = nil
        preparedKeyboardRequest = nil

        let request = TranscriptionRequest(
            audioURL: job.url,
            language: job.languageOverride ?? selectedLanguage,
            format: job.formatOverride ?? selectedFormat
        )
        let vocabSnapshot = vocabulary
        let previousTask = drainingTask
        drainingTask = nil

        activeTranscriptionTask = Task { [weak self] in
            // Auf vollständigen Abschluss eines zuvor abgebrochenen Auftrags warten.
            if let previousTask {
                await previousTask.value
            }

            guard let self else { return }
            guard !Task.isCancelled, self.activeJobGeneration == gen else {
                self.cleanupCancelledJob(job)
                return
            }

            do {
                let result = try await self.engine.transcribe(request, vocabulary: vocabSnapshot)
                guard !Task.isCancelled, self.activeJobGeneration == gen else {
                    self.cleanupCancelledJob(job)
                    return
                }
                if job.cleanupDirectory {
                    try? FileManager.default.removeItem(at: job.url.deletingLastPathComponent())
                }
                if let inbox = job.inboxCleanup, let orig = job.inboxOriginalURL {
                    inbox.removeItem(at: orig)
                    self.activeInboxPaths.remove(orig.standardizedFileURL.path)
                }
                self.results.insert(result, at: 0)
                if self.results.count > 50 {
                    self.results.removeLast(self.results.count - 50)
                }
                self.selectedResultID = result.id

                // Nur explizit für die Tastatur bestimmte Aufträge veröffentlichen – private Importe bleiben privat.
                if job.publishToKeyboard {
                    do {
                        let bridge = try KeyboardBridge.appGroup()
                        let payload = KeyboardDictationResult(
                            id: result.id,
                            text: result.text,
                            languageCode: result.detectedLanguage,
                            createdAt: result.createdAt
                        )
                        try bridge.saveResult(payload)
                        self.keyboardPublishedResultID = result.id
                        self.statusMessage = "Text für die Wortlaut-Tastatur bereitgestellt."
                    } catch {
                        self.errorMessage = "Tastatur-Übergabe fehlgeschlagen: \(error.localizedDescription)"
                    }
                }
            } catch is CancellationError {
                self.cleanupCancelledJob(job)
                if self.activeJobGeneration == gen {
                    self.isTranscribing = false
                    self.currentJobName = nil
                    self.activeTranscriptionTask = nil
                }
                return
            } catch {
                guard self.activeJobGeneration == gen else {
                    self.cleanupCancelledJob(job)
                    return
                }
                if job.isUserRecording {
                    // Eigene Sprachaufnahme bei Transkriptionsfehler nicht löschen – erneuter Versuch bleibt möglich.
                    self.storeFailedRecording(job)
                } else if job.cleanupDirectory {
                    try? FileManager.default.removeItem(at: job.url.deletingLastPathComponent())
                }
                if let orig = job.inboxOriginalURL {
                    if case TranscriptionError.unsupportedInput = error, let inbox = job.inboxCleanup {
                        inbox.removeItem(at: orig)
                    }
                    self.activeInboxPaths.remove(orig.standardizedFileURL.path)
                }
                self.errorMessage = error.localizedDescription
            }

            guard self.activeJobGeneration == gen else { return }
            self.activeTranscriptionTask = nil
            self.startNextJob()
        }
    }

    // MARK: - Clipboard

    func copyResult(_ result: TranscriptionResult) {
        UIPasteboard.general.string = result.text
        copiedResultID = result.id
        copyResetTask?.cancel()
        copyResetTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard let self, !Task.isCancelled else { return }
            if self.copiedResultID == result.id {
                self.copiedResultID = nil
            }
        }
    }

    // MARK: - Vocabulary

    func loadVocabulary() {
        vocabularyLoadError = nil
        vocabularyErrorMessage = nil

        let targetURL: URL
        do {
            targetURL = try VocabularyStore.url(for: vocabularyLocation)
        } catch {
            vocabularyLoadError = error.localizedDescription
            vocabulary = Vocabulary()
            return
        }

        do {
            vocabulary = try Vocabulary.load(from: targetURL)
        } catch {
            vocabularyLoadError = "Wörterbuch konnte nicht geladen werden (\(error.localizedDescription)). Speichern ist gesperrt, bis das Wörterbuch wiederhergestellt oder neu gestartet wird."
            vocabulary = Vocabulary()
        }
    }

    func switchVocabularyLocation(to newLocation: VocabularyLocation) {
        guard newLocation != vocabularyLocation else { return }
        vocabularyErrorMessage = nil

        if newLocation == .iCloudDrive && !VocabularyStore.isICloudDriveAvailable() {
            vocabularyErrorMessage = VocabularyStoreError.iCloudDriveUnavailable.localizedDescription
            return
        }

        let targetURL: URL
        do {
            targetURL = try VocabularyStore.url(for: newLocation)
        } catch {
            vocabularyErrorMessage = error.localizedDescription
            return
        }

        do {
            let remoteVocab = try Vocabulary.load(from: targetURL)
            let merged = VocabularyStore.merge(primary: vocabulary, secondary: remoteVocab)
            try merged.save(to: targetURL)
            vocabulary = merged
            vocabularyLocation = newLocation
            vocabularyLoadError = nil
            UserDefaults.standard.set(newLocation.rawValue, forKey: Self.vocabLocationKey)
        } catch {
            vocabularyErrorMessage = "Speicherort konnte nicht gewechselt werden: \(error.localizedDescription)"
        }
    }

    func backupAndResetCorruptVocabulary() {
        vocabularyErrorMessage = nil
        do {
            let targetURL = try VocabularyStore.url(for: vocabularyLocation)
            if FileManager.default.fileExists(atPath: targetURL.path) {
                let backupURL = targetURL.deletingPathExtension()
                    .appendingPathExtension("backup-\(Int(Date().timeIntervalSince1970)).json")
                try FileManager.default.copyItem(at: targetURL, to: backupURL)
            }
            let fresh = Vocabulary()
            try fresh.save(to: targetURL)
            vocabulary = fresh
            vocabularyLoadError = nil
        } catch {
            vocabularyErrorMessage = "Sicherung fehlgeschlagen – Wörterbuch bleibt unverändert: \(error.localizedDescription)"
        }
    }

    func addVocabularyRule(canonical: String, aliasesRaw: String) -> Bool {
        guard vocabularyLoadError == nil else {
            vocabularyErrorMessage = "Speichern ist wegen eines Ladefehlers gesperrt."
            return false
        }
        vocabularyErrorMessage = nil

        let cleanCanonical = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanCanonical.isEmpty else {
            vocabularyErrorMessage = "Bitte geben Sie eine Schreibweise ein."
            return false
        }

        let aliases = aliasesRaw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let candidate = VocabularyStore.merge(
            primary: vocabulary,
            secondary: Vocabulary(rules: [VocabRule(canonical: cleanCanonical, aliases: aliases)])
        )

        do {
            let targetURL = try VocabularyStore.url(for: vocabularyLocation)
            try candidate.save(to: targetURL)
            vocabulary = candidate
            deletedRuleForUndo = nil
            return true
        } catch {
            vocabularyErrorMessage = "Wörterbuch konnte nicht gespeichert werden: \(error.localizedDescription)"
            return false
        }
    }

    func removeVocabularyRule(id: UUID) {
        guard vocabularyLoadError == nil else {
            vocabularyErrorMessage = "Speichern ist wegen eines Ladefehlers gesperrt."
            return
        }
        vocabularyErrorMessage = nil
        guard let removed = vocabulary.rules.first(where: { $0.id == id }) else { return }

        var next = vocabulary
        next.rules.removeAll { $0.id == id }

        do {
            let targetURL = try VocabularyStore.url(for: vocabularyLocation)
            try next.save(to: targetURL)
            vocabulary = next
            deletedRuleForUndo = removed
        } catch {
            vocabularyErrorMessage = "Eintrag konnte nicht entfernt werden: \(error.localizedDescription)"
        }
    }

    func undoLastRuleDeletion() {
        guard let rule = deletedRuleForUndo, vocabularyLoadError == nil else { return }
        vocabularyErrorMessage = nil

        let candidate = VocabularyStore.merge(
            primary: vocabulary,
            secondary: Vocabulary(rules: [rule])
        )
        do {
            let targetURL = try VocabularyStore.url(for: vocabularyLocation)
            try candidate.save(to: targetURL)
            vocabulary = candidate
            deletedRuleForUndo = nil
        } catch {
            vocabularyErrorMessage = "Wiederherstellen fehlgeschlagen: \(error.localizedDescription)"
        }
    }

    func importVocabularyFile(from url: URL) {
        guard vocabularyLoadError == nil else {
            vocabularyErrorMessage = "Import ist wegen eines Ladefehlers gesperrt."
            return
        }
        vocabularyErrorMessage = nil
        statusMessage = nil

        Task { [weak self] in
            let loadResult: Result<Vocabulary, Error> = await Task.detached(priority: .userInitiated) {
                let didAccess = url.startAccessingSecurityScopedResource()
                defer {
                    if didAccess { url.stopAccessingSecurityScopedResource() }
                }
                do {
                    guard url.isFileURL else {
                        throw SharedInboxError.invalidSource("Nur lokale Dateien sind erlaubt.")
                    }
                    let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
                    if values.isSymbolicLink == true {
                        throw SharedInboxError.invalidSource("Symbolische Links sind nicht erlaubt.")
                    }
                    guard values.isRegularFile == true else {
                        throw SharedInboxError.invalidSource(url.lastPathComponent)
                    }
                    let size = Int64(values.fileSize ?? 0)
                    guard size > 0 else {
                        throw SharedInboxError.emptyFile
                    }
                    guard size <= 2 * 1024 * 1024 else {
                        throw SharedInboxError.fileTooLarge(limitMB: 2)
                    }
                    let data = try Data(contentsOf: url)
                    let decoded = try JSONDecoder().decode(Vocabulary.self, from: data)
                    return .success(decoded)
                } catch {
                    return .failure(error)
                }
            }.value

            guard let self else { return }
            switch loadResult {
            case .failure(let error):
                self.vocabularyErrorMessage = "Wörterbuch konnte nicht importiert werden: \(error.localizedDescription)"
            case .success(let imported):
                let merged = VocabularyStore.merge(primary: self.vocabulary, secondary: imported)
                do {
                    let targetURL = try VocabularyStore.url(for: self.vocabularyLocation)
                    try merged.save(to: targetURL)
                    self.vocabulary = merged
                    self.deletedRuleForUndo = nil
                } catch {
                    self.vocabularyErrorMessage = "Importiertes Wörterbuch konnte nicht gespeichert werden: \(error.localizedDescription)"
                }
            }
        }
    }

    func exportedVocabularyJSONString() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(vocabulary) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
