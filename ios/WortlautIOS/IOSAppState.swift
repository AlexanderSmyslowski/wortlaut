import AVFoundation
import Foundation
import Observation
import Speech
import UIKit
import WortlautCore

@MainActor
@Observable
final class IOSAppState {
    static let shared = IOSAppState()

    private static let languageKey = "wortlaut.ios.language"
    private static let formatKey = "wortlaut.ios.format"
    private static let iCloudSyncEnabledKey = "wortlaut.ios.icloudSyncEnabled"
    private static let historyICloudSyncEnabledKey = "wortlaut.ios.historyICloudSyncEnabled"
    private static let vocabAccountTokenKey = "wortlaut.ios.vocabAccountToken"
    private static let historyAccountTokenKey = "wortlaut.ios.historyAccountToken"
    private static let publishedMappingKey = "wortlaut.ios.keyboardPublishedBridgeMap"
    private static let legacyPublishedResultIDKey = "wortlaut.ios.keyboardPublishedResultID"
    private static let legacyPublishedBridgeIDKey = "wortlaut.ios.keyboardPublishedBridgeID"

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

    var vocabulary: Vocabulary = Vocabulary()
    var vocabularyLoadError: String?
    var vocabularyErrorMessage: String?
    var vocabularyStatusMessage: String?
    var deletedRuleForUndo: VocabRule?
    var isICloudSyncEnabled: Bool = false
    var isHistoryICloudSyncEnabled: Bool = false
    var iCloudVocabAccountChangePending: Bool = false
    var iCloudHistoryAccountChangePending: Bool = false
    var iCloudSyncStatusLabel: String = "Deaktiviert (nur lokal)"
    var historyICloudSyncStatusLabel: String = "Deaktiviert (nur lokal)"
    var settingsStatusMessage: String?
    var settingsErrorMessage: String?

    var isRecording: Bool = false
    var isStartingRecording: Bool = false
    var recordingElapsedSeconds: Int = 0

    var isTranscribing: Bool = false
    var currentJobName: String?
    var queuedCount: Int = 0
    var failedRecordingJobs: [PendingJob] = []

    var results: [TranscriptionResult] = []
    var selectedResultID: UUID?
    var historyLoadError: String?
    var selectedTab: Int = 0
    /// Nur eine explizit bestätigte Tastatur-Anfrage übernimmt ihr eigenes Ergebnis in die Tastatur-Brücke.
    var preparedKeyboardRequest: KeyboardRequest?
    var activeRecordingKeyboardRequest: KeyboardRequest?
    /// Aktive Zuordnung (Verlaufs-ID -> Bridge-ID) für die bis zu 3 freigegebenen Diktate in der Wortlaut-Tastatur.
    var publishedBridgeIDsByResultID: [UUID: UUID] = [:]
    var errorMessage: String?
    var statusMessage: String?
    var copiedResultID: UUID?

    // 1-Tipp-Lernen beim Korrigieren eines Transkripts
    var pendingLearnedSuggestions: [LearnedRuleSuggestion] = []
    private var originalTextByResultID: [UUID: String] = [:]
    private var dismissedSuggestionIDsByResult: [UUID: Set<String>] = [:]

    private let engine = AppleSpeechEngine()
    private let recorder = AudioRecorder()
    private let kvsSync = VocabularyKVSSync()
    private let historyStore = TranscriptHistoryStore()
    private let historySync = TranscriptHistoryKVSSync()
    private var vocabularySyncState = VocabularySyncState()
    private var historySyncState = TranscriptHistorySyncState()
    @ObservationIgnored nonisolated(unsafe) private var kvsObserver: NSObjectProtocol?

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
    private var keyboardEditSyncTasks: [UUID: Task<Void, Never>] = [:]
    private var pendingKeyboardEditResultIDs: Set<UUID> = []
    private var historySaveTask: Task<Void, Never>?
    private var hasPendingHistorySave: Bool = false

    var selectedResult: TranscriptionResult? {
        if let id = selectedResultID, let found = results.first(where: { $0.id == id }) {
            return found
        }
        return results.first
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

        if UserDefaults.standard.object(forKey: Self.iCloudSyncEnabledKey) != nil {
            self.isICloudSyncEnabled = UserDefaults.standard.bool(forKey: Self.iCloudSyncEnabledKey)
        } else {
            self.isICloudSyncEnabled = false
        }

        if UserDefaults.standard.object(forKey: Self.historyICloudSyncEnabledKey) != nil {
            self.isHistoryICloudSyncEnabled = UserDefaults.standard.bool(forKey: Self.historyICloudSyncEnabledKey)
        } else {
            self.isHistoryICloudSyncEnabled = false
        }

        if UserDefaults.standard.data(forKey: Self.vocabAccountTokenKey) == nil,
           let legacyToken = UserDefaults.standard.data(forKey: "wortlaut.ios.icloudAccountToken") {
            UserDefaults.standard.set(legacyToken, forKey: Self.vocabAccountTokenKey)
            UserDefaults.standard.removeObject(forKey: "wortlaut.ios.icloudAccountToken")
        }

        if let rawMap = UserDefaults.standard.dictionary(forKey: Self.publishedMappingKey) as? [String: String] {
            var restored: [UUID: UUID] = [:]
            for (k, v) in rawMap {
                if let resID = UUID(uuidString: k), let brID = UUID(uuidString: v) {
                    restored[resID] = brID
                }
            }
            self.publishedBridgeIDsByResultID = restored
        } else if let pubResultRaw = UserDefaults.standard.string(forKey: Self.legacyPublishedResultIDKey),
                  let pubBridgeRaw = UserDefaults.standard.string(forKey: Self.legacyPublishedBridgeIDKey),
                  let pubResult = UUID(uuidString: pubResultRaw),
                  let pubBridge = UUID(uuidString: pubBridgeRaw) {
            self.publishedBridgeIDsByResultID = [pubResult: pubBridge]
            savePublishedBridgeMapping()
            UserDefaults.standard.removeObject(forKey: Self.legacyPublishedResultIDKey)
            UserDefaults.standard.removeObject(forKey: Self.legacyPublishedBridgeIDKey)
        }

        loadVocabulary()
        loadHistory()
        observeAudioInterruptions()
        observeICloudKVSSync()
        syncVocabularyWithICloud()
        syncHistoryWithICloud()
    }

    deinit {
        if let observer = kvsObserver {
            NotificationCenter.default.removeObserver(observer)
        }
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

    private func observeICloudKVSSync() {
        kvsObserver = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: NSUbiquitousKeyValueStore.default,
            queue: .main
        ) { [weak self] notification in
            let reason = notification.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
            Task { @MainActor [weak self] in
                guard let self else { return }
                if reason == NSUbiquitousKeyValueStoreQuotaViolationChange {
                    self.iCloudSyncStatusLabel = "Lokal (iCloud-Limit erreicht)"
                    self.historyICloudSyncStatusLabel = "Lokal (iCloud-Limit erreicht)"
                    return
                }
                if reason == NSUbiquitousKeyValueStoreAccountChange {
                    self.handleICloudAccountChanged()
                    return
                }
                self.syncVocabularyWithICloud()
                self.syncHistoryWithICloud()
            }
        }
    }

    private func handleICloudAccountChanged() {
        let currentToken = VocabularyKVSSync.currentAccountTokenData()
        if currentToken == nil {
            iCloudVocabAccountChangePending = false
            iCloudHistoryAccountChangePending = false
            iCloudSyncStatusLabel = isICloudSyncEnabled ? "Lokal (iCloud abgemeldet)" : "Deaktiviert (nur lokal)"
            historyICloudSyncStatusLabel = isHistoryICloudSyncEnabled ? "Lokal (iCloud abgemeldet)" : "Deaktiviert (nur lokal)"
            return
        }
        if let savedVocabToken = UserDefaults.standard.data(forKey: Self.vocabAccountTokenKey),
           savedVocabToken != currentToken {
            iCloudVocabAccountChangePending = true
            iCloudSyncStatusLabel = "iCloud-Konto gewechselt (pausiert)"
        } else {
            iCloudVocabAccountChangePending = false
            syncVocabularyWithICloud()
        }
        if let savedHistoryToken = UserDefaults.standard.data(forKey: Self.historyAccountTokenKey),
           savedHistoryToken != currentToken {
            iCloudHistoryAccountChangePending = true
            historyICloudSyncStatusLabel = "iCloud-Konto gewechselt (pausiert)"
        } else {
            iCloudHistoryAccountChangePending = false
            syncHistoryWithICloud()
        }
    }

    func setICloudSyncEnabled(_ enabled: Bool) {
        isICloudSyncEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.iCloudSyncEnabledKey)
        if !enabled {
            iCloudVocabAccountChangePending = false
            iCloudSyncStatusLabel = "Deaktiviert (nur lokal)"
        } else {
            syncVocabularyWithICloud()
        }
    }

    func setHistoryICloudSyncEnabled(_ enabled: Bool) {
        isHistoryICloudSyncEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.historyICloudSyncEnabledKey)
        if !enabled {
            iCloudHistoryAccountChangePending = false
            historyICloudSyncStatusLabel = "Deaktiviert (nur lokal)"
        } else {
            syncHistoryWithICloud()
        }
    }

    func adoptCurrentICloudAccountForVocabulary() {
        if let token = VocabularyKVSSync.currentAccountTokenData() {
            UserDefaults.standard.set(token, forKey: Self.vocabAccountTokenKey)
        }
        iCloudVocabAccountChangePending = false
        isICloudSyncEnabled = true
        UserDefaults.standard.set(true, forKey: Self.iCloudSyncEnabledKey)
        syncVocabularyWithICloud()
    }

    func keepVocabularyLocalOnly() {
        setICloudSyncEnabled(false)
    }

    func adoptCurrentICloudAccountForHistory() {
        if let token = VocabularyKVSSync.currentAccountTokenData() {
            UserDefaults.standard.set(token, forKey: Self.historyAccountTokenKey)
        }
        iCloudHistoryAccountChangePending = false
        isHistoryICloudSyncEnabled = true
        UserDefaults.standard.set(true, forKey: Self.historyICloudSyncEnabledKey)
        syncHistoryWithICloud()
    }

    func keepHistoryLocalOnly() {
        setHistoryICloudSyncEnabled(false)
    }

    func isResultPublishedToKeyboard(_ resultID: UUID) -> Bool {
        publishedBridgeIDsByResultID[resultID] != nil
    }

    private func savePublishedBridgeMapping() {
        let encoded = Dictionary(uniqueKeysWithValues: publishedBridgeIDsByResultID.map { ($0.key.uuidString, $0.value.uuidString) })
        if encoded.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.publishedMappingKey)
        } else {
            UserDefaults.standard.set(encoded, forKey: Self.publishedMappingKey)
        }
    }

    private func registerPublishedBridgeMapping(resultID: UUID, bridgeID: UUID) {
        publishedBridgeIDsByResultID[resultID] = bridgeID
        // Auf tatsächlich noch in der 3-Slot-Brücke vorhandene Einträge eingrenzen.
        if let bridge = try? KeyboardBridge.appGroup(createIfMissing: false),
           let currentIDs = try? Set(bridge.loadRecentResults().map(\.id)) {
            publishedBridgeIDsByResultID = publishedBridgeIDsByResultID.filter { currentIDs.contains($0.value) }
        }
        savePublishedBridgeMapping()
    }

    private func removePublishedBridgeEntry(for resultID: UUID) {
        keyboardEditSyncTasks[resultID]?.cancel()
        keyboardEditSyncTasks.removeValue(forKey: resultID)
        pendingKeyboardEditResultIDs.remove(resultID)
        guard let bridgeID = publishedBridgeIDsByResultID[resultID] else { return }
        do {
            _ = try KeyboardBridge.appGroup().removeResult(id: bridgeID)
            publishedBridgeIDsByResultID.removeValue(forKey: resultID)
            savePublishedBridgeMapping()
        } catch {
            // Bei vorübergehendem Dateikoordinator-Fehler Zuordnung behalten, damit beim nächsten Abgleich erneut aufgeräumt wird.
        }
    }

    /// Startet ein Tastatur-Diktat direkt nach expliziter Nutzeraktion über die iPhone-Aktionstaste oder Kurzbefehle.
    func startKeyboardDictationFromIntent() {
        selectedTab = 0
        guard !isRecordingBusy else { return }
        preparedKeyboardRequest = KeyboardRequest(language: selectedLanguage)
        startRecording(preserveStatus: false)
    }

    func handleAppBecameActive() {
        processSharedInbox()
        syncVocabularyWithICloud()
        syncHistoryWithICloud()
    }

    func handleAppMovedToBackground() {
        flushPendingHistorySave()
        flushKeyboardEditSyncIfNeeded()
        preparedKeyboardRequest = nil
        handleRecordingInterrupted()
    }

    // MARK: - Lokaler Verlauf & optionaler iCloud-KVS-Abgleich

    func loadHistory() {
        historyLoadError = nil
        do {
            historySyncState = try historyStore.loadState()
            applyHistoryStateToUI(selectNewestIfAdded: false)
        } catch {
            historyLoadError = "Gespeicherter Verlauf konnte nicht geladen werden (\(error.localizedDescription)). Automatische Speicherung ist pausiert, bis Sie den Verlauf erneut laden oder sichern und neu starten."
        }
    }

    private func applyHistoryStateToUI(selectNewestIfAdded: Bool) {
        let previousIDs = Set(results.map(\.id))
        let ordered = historySyncState.orderedResults(maxEntries: TranscriptHistoryStore.defaultMaxEntries)
        results = ordered

        let validIDs = Set(ordered.map(\.id))
        originalTextByResultID = originalTextByResultID.filter { validIDs.contains($0.key) }
        dismissedSuggestionIDsByResult = dismissedSuggestionIDsByResult.filter { validIDs.contains($0.key) }
        for item in ordered where originalTextByResultID[item.id] == nil {
            originalTextByResultID[item.id] = item.text
        }

        // Falls eines der für die Tastatur freigegebenen Transkripte (lokal oder remote vom Mac) gelöscht
        // oder remote bearbeitet wurde, die Tastatur-Brücke direkt aktuell halten (auch nach App-Neustart).
        for (pubID, bridgeID) in Array(publishedBridgeIDsByResultID) {
            if historySyncState.tombstones[pubID] != nil || !validIDs.contains(pubID) {
                removePublishedBridgeEntry(for: pubID)
            } else if let updatedResult = ordered.first(where: { $0.id == pubID }) {
                if let currentBridgeItem = (try? KeyboardBridge.appGroup(createIfMissing: false).loadRecentResults())?.first(where: { $0.id == bridgeID }),
                   currentBridgeItem.text != updatedResult.text.trimmingCharacters(in: .whitespacesAndNewlines) {
                    writePublishedResultToKeyboardBridge(resultID: pubID, expectedBridgeID: bridgeID)
                }
            }
        }

        if selectNewestIfAdded, let newest = ordered.first, !previousIDs.contains(newest.id) {
            selectResult(id: newest.id)
        } else if let current = selectedResultID, validIDs.contains(current) {
            selectResult(id: current)
        } else if let first = ordered.first {
            selectResult(id: first.id)
        } else {
            selectedResultID = nil
            pendingLearnedSuggestions = []
        }
    }

    func syncHistoryWithICloud() {
        guard historyLoadError == nil else { return }
        guard isHistoryICloudSyncEnabled else {
            historyICloudSyncStatusLabel = "Deaktiviert (nur lokal)"
            return
        }
        guard VocabularyKVSSync.isAvailableInCurrentProcess() else {
            historyICloudSyncStatusLabel = "Lokal (iCloud nicht angemeldet)"
            return
        }
        if checkHistoryAccountMismatchBeforeSync() {
            return
        }

        do {
            let outcome = try historySync.sync(localState: historySyncState) { merged in
                try self.historyStore.saveState(merged)
            }
            if outcome.didChangeLocal {
                historySyncState = outcome.merged
                applyHistoryStateToUI(selectNewestIfAdded: true)
            }
            if outcome.shouldScrubLegacyKey {
                historySync.scrubLegacyPlaintextKey()
            }
            recordHistoryAccountTokenIfAvailable()
            historyICloudSyncStatusLabel = "Aktiv (Ende-zu-Ende)"
        } catch SyncCryptoError.waitingForKey {
            historyICloudSyncStatusLabel = "Warte auf Schlüssel (iCloud-Schlüsselbund)"
        } catch SyncCryptoError.keychainUnavailable {
            historyICloudSyncStatusLabel = "iCloud-Schlüsselbund aktivieren"
        } catch SyncCryptoError.decryptionFailed, SyncCryptoError.invalidEnvelope {
            historyICloudSyncStatusLabel = "Lokal (iCloud-Daten nicht verifizierbar)"
        } catch TranscriptHistoryError.fileTooLarge(let limitKB) {
            historyICloudSyncStatusLabel = "Lokal (iCloud-Limit \(limitKB) KB erreicht)"
        } catch TranscriptHistoryError.unsupportedSchemaVersion {
            historyICloudSyncStatusLabel = "Lokal (App-Update für iCloud nötig)"
        } catch TranscriptHistoryError.corruptData {
            historyICloudSyncStatusLabel = "Lokal (iCloud-Daten unlesbar)"
        } catch {
            historyICloudSyncStatusLabel = "Lokal (Abgleich ausstehend)"
        }
    }

    func backupAndResetCorruptHistory() {
        errorMessage = nil
        do {
            let suffix = "backup-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6))"
            try historyStore.backupAndPrepareReset(suffix: suffix)
            historyLoadError = nil
            try historyStore.saveState(historySyncState)
            hasPendingHistorySave = false
            statusMessage = "Verlaufsdatei wurde gesichert und neu angelegt."
            syncHistoryWithICloud()
        } catch {
            errorMessage = "Verlaufsdatei konnte nicht gesichert werden: \(error.localizedDescription)"
        }
    }

    private func persistHistoryNow() {
        historySaveTask?.cancel()
        historySaveTask = nil
        hasPendingHistorySave = false
        guard historyLoadError == nil else { return }
        do {
            try historyStore.saveState(historySyncState)
        } catch {
            errorMessage = "Verlauf konnte nicht lokal gespeichert werden: \(error.localizedDescription)"
            return
        }
        syncHistoryWithICloud()
    }

    private func scheduleHistorySave() {
        guard historyLoadError == nil else { return }
        hasPendingHistorySave = true
        historySaveTask?.cancel()
        historySaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let self, !Task.isCancelled else { return }
            self.persistHistoryNow()
        }
    }

    func flushPendingHistorySave() {
        guard hasPendingHistorySave else { return }
        persistHistoryNow()
    }

    func deleteResult(id: UUID) {
        guard results.contains(where: { $0.id == id }) else { return }
        if copiedResultID == id {
            copiedResultID = nil
        }
        if publishedBridgeIDsByResultID[id] != nil {
            removePublishedBridgeEntry(for: id)
        }
        historySyncState.delete(id: id)
        applyHistoryStateToUI(selectNewestIfAdded: false)
        persistHistoryNow()
    }

    func clearHistory() {
        guard !results.isEmpty else { return }
        for pubID in Array(publishedBridgeIDsByResultID.keys) {
            removePublishedBridgeEntry(for: pubID)
        }
        copiedResultID = nil
        historySyncState.clearAll()
        applyHistoryStateToUI(selectNewestIfAdded: false)
        persistHistoryNow()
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
        keyboardEditSyncTasks[result.id]?.cancel()
        keyboardEditSyncTasks.removeValue(forKey: result.id)
        pendingKeyboardEditResultIDs.remove(result.id)
        do {
            let bridge = try KeyboardBridge.appGroup()
            let previousBridgeID = publishedBridgeIDsByResultID[result.id]
            let bridgeID = UUID()
            let payload = KeyboardDictationResult(
                id: bridgeID,
                text: result.text,
                languageCode: result.detectedLanguage,
                createdAt: Date()
            )
            // Atomar ersetzen (löscht vorherigen Eintrag desselben Transkripts erst bei erfolgreichem Schreiben).
            try bridge.saveResult(payload, replacingPreviousID: previousBridgeID)
            registerPublishedBridgeMapping(resultID: result.id, bridgeID: bridgeID)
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
        currentJobName = job.isUserRecording ? "Aufnahme" : job.url.lastPathComponent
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
            if let previousTask {
                await previousTask.value
            }

            guard let self else { return }
            guard !Task.isCancelled, self.activeJobGeneration == gen else {
                self.cleanupCancelledJob(job)
                return
            }

            do {
                var result = try await self.engine.transcribe(request, vocabulary: vocabSnapshot)
                guard !Task.isCancelled, self.activeJobGeneration == gen else {
                    self.cleanupCancelledJob(job)
                    return
                }
                if job.isUserRecording {
                    result.sourceName = TranscriptionResult.recordingDisplayTitle(for: result.createdAt)
                }
                if job.cleanupDirectory {
                    try? FileManager.default.removeItem(at: job.url.deletingLastPathComponent())
                }
                if let inbox = job.inboxCleanup, let orig = job.inboxOriginalURL {
                    inbox.removeItem(at: orig)
                    self.activeInboxPaths.remove(orig.standardizedFileURL.path)
                }
                self.historySyncState.upsert(result)
                self.historySyncState.trimLocalEntries(maxEntries: TranscriptHistoryStore.defaultMaxEntries)
                self.originalTextByResultID[result.id] = result.text
                self.applyHistoryStateToUI(selectNewestIfAdded: true)
                self.selectResult(id: result.id)
                self.persistHistoryNow()

                if job.publishToKeyboard {
                    do {
                        let bridge = try KeyboardBridge.appGroup()
                        let bridgeID = UUID()
                        let payload = KeyboardDictationResult(
                            id: bridgeID,
                            text: result.text,
                            languageCode: result.detectedLanguage,
                            createdAt: result.createdAt
                        )
                        try bridge.saveResult(payload)
                        self.registerPublishedBridgeMapping(resultID: result.id, bridgeID: bridgeID)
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

    // MARK: - Inline-Korrektur & 1-Tipp-Lernen

    func selectResult(id: UUID) {
        selectedResultID = id
        recomputeLearnedSuggestions(for: id)
    }

    func updateTranscriptText(for resultID: UUID, newText: String) {
        guard let idx = results.firstIndex(where: { $0.id == resultID }) else { return }
        guard results[idx].text != newText else { return }
        if originalTextByResultID[resultID] == nil {
            originalTextByResultID[resultID] = results[idx].text
        }
        results[idx].text = newText
        historySyncState.upsert(results[idx])
        scheduleHistorySave()
        if selectedResult?.id == resultID {
            recomputeLearnedSuggestions(for: resultID)
        }
        if let expectedBridgeID = publishedBridgeIDsByResultID[resultID] {
            pendingKeyboardEditResultIDs.insert(resultID)
            scheduleKeyboardBridgeRefresh(for: resultID, expectedBridgeID: expectedBridgeID)
        }
    }

    func finishEditingTranscript(for resultID: UUID) {
        flushPendingHistorySave()
        if pendingKeyboardEditResultIDs.contains(resultID),
           let expectedBridgeID = publishedBridgeIDsByResultID[resultID] {
            keyboardEditSyncTasks[resultID]?.cancel()
            keyboardEditSyncTasks.removeValue(forKey: resultID)
            writePublishedResultToKeyboardBridge(resultID: resultID, expectedBridgeID: expectedBridgeID)
        }
        if selectedResult?.id == resultID {
            recomputeLearnedSuggestions(for: resultID)
        }
    }

    private func scheduleKeyboardBridgeRefresh(for resultID: UUID, expectedBridgeID: UUID) {
        keyboardEditSyncTasks[resultID]?.cancel()
        keyboardEditSyncTasks[resultID] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self, !Task.isCancelled else { return }
            self.keyboardEditSyncTasks.removeValue(forKey: resultID)
            self.writePublishedResultToKeyboardBridge(resultID: resultID, expectedBridgeID: expectedBridgeID)
        }
    }

    private func flushKeyboardEditSyncIfNeeded() {
        for task in keyboardEditSyncTasks.values {
            task.cancel()
        }
        keyboardEditSyncTasks.removeAll()
        let pending = Array(pendingKeyboardEditResultIDs)
        for resultID in pending {
            if let expectedBridgeID = publishedBridgeIDsByResultID[resultID] {
                writePublishedResultToKeyboardBridge(resultID: resultID, expectedBridgeID: expectedBridgeID)
            } else {
                pendingKeyboardEditResultIDs.remove(resultID)
            }
        }
    }

    private func writePublishedResultToKeyboardBridge(resultID: UUID, expectedBridgeID: UUID) {
        // Schutz gegen verzögerte Tasks: nur ausführen, wenn derselbe Eintrag mit derselben Bridge-ID noch aktiv ist.
        guard publishedBridgeIDsByResultID[resultID] == expectedBridgeID else {
            pendingKeyboardEditResultIDs.remove(resultID)
            return
        }
        guard let result = results.first(where: { $0.id == resultID }) else {
            pendingKeyboardEditResultIDs.remove(resultID)
            return
        }
        do {
            let bridge = try KeyboardBridge.appGroup()
            let trimmed = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                removePublishedBridgeEntry(for: resultID)
                return
            }

            let updatedBridgeID = UUID()
            let payload = KeyboardDictationResult(
                id: updatedBridgeID,
                text: result.text,
                languageCode: result.detectedLanguage,
                createdAt: Date()
            )
            // Atomarer ID-Check + Schreibvorgang in einer einzigen koordinierten Transaktion:
            // Wurde der Text aus der 3-Slot-Brücke verdrängt oder gelöscht, niemals wiederbeleben!
            let didReplace = try bridge.replaceResult(payload, ifMatching: expectedBridgeID)
            if didReplace {
                publishedBridgeIDsByResultID[resultID] = updatedBridgeID
            } else {
                publishedBridgeIDsByResultID.removeValue(forKey: resultID)
            }
            savePublishedBridgeMapping()
            pendingKeyboardEditResultIDs.remove(resultID)
        } catch {
            // Still bleiben während der Eingabe; explizites Antippen von „In Tastatur“ meldet ggf. Fehler.
        }
    }

    func acceptLearnedSuggestion(_ suggestion: LearnedRuleSuggestion, for resultID: UUID) {
        guard addVocabularyRule(canonical: suggestion.canonical, aliasesRaw: suggestion.alias) else {
            return
        }
        dismissedSuggestionIDsByResult[resultID, default: []].insert(suggestion.id)
        recomputeLearnedSuggestions(for: resultID)
        statusMessage = "Regel „\(suggestion.alias)“ → „\(suggestion.canonical)“ gemerkt."
    }

    func dismissLearnedSuggestion(_ suggestion: LearnedRuleSuggestion, for resultID: UUID) {
        dismissedSuggestionIDsByResult[resultID, default: []].insert(suggestion.id)
        recomputeLearnedSuggestions(for: resultID)
    }

    private func recomputeLearnedSuggestions(for resultID: UUID) {
        guard vocabularyLoadError == nil,
              let current = results.first(where: { $0.id == resultID }),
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

    // MARK: - Vocabulary & Stiller iCloud-KVS-Sync

    private var localVocabularyURL: URL {
        VocabularyStore.localURL()
    }

    func loadVocabulary() {
        vocabularyLoadError = nil
        vocabularyErrorMessage = nil

        do {
            vocabularySyncState = try VocabularyKVSSync.loadLocalState(vocabularyURL: localVocabularyURL)
            vocabulary = vocabularySyncState.vocabulary
        } catch {
            vocabularyLoadError = "Wörterbuch konnte nicht geladen werden (\(error.localizedDescription)). Speichern ist gesperrt, bis das Wörterbuch wiederhergestellt oder neu gestartet wird."
            vocabularySyncState = VocabularySyncState()
            vocabulary = Vocabulary()
        }
    }

    func syncVocabularyWithICloud() {
        guard vocabularyLoadError == nil else { return }
        guard isICloudSyncEnabled else {
            iCloudSyncStatusLabel = "Deaktiviert (nur lokal)"
            return
        }
        guard VocabularyKVSSync.isAvailableInCurrentProcess() else {
            iCloudSyncStatusLabel = "Lokal (iCloud nicht angemeldet)"
            return
        }
        if checkAccountMismatchBeforeSync() {
            return
        }

        do {
            let currentLocal = try VocabularyKVSSync.loadLocalState(vocabularyURL: localVocabularyURL)
            let outcome = try kvsSync.sync(localState: currentLocal)
            if outcome.didChangeLocal || outcome.merged != vocabularySyncState {
                try VocabularyKVSSync.saveLocalState(outcome.merged, vocabularyURL: localVocabularyURL)
                vocabularySyncState = outcome.merged
                vocabulary = outcome.merged.vocabulary
                if let currentID = selectedResult?.id {
                    recomputeLearnedSuggestions(for: currentID)
                }
            }
            if outcome.shouldScrubLegacyKey {
                kvsSync.scrubLegacyPlaintextKey()
            }
            recordCurrentAccountTokenIfAvailable()
            iCloudSyncStatusLabel = "Aktiv (Ende-zu-Ende)"
        } catch SyncCryptoError.waitingForKey {
            iCloudSyncStatusLabel = "Warte auf Schlüssel (iCloud-Schlüsselbund)"
        } catch SyncCryptoError.keychainUnavailable {
            iCloudSyncStatusLabel = "iCloud-Schlüsselbund aktivieren"
        } catch SyncCryptoError.decryptionFailed, SyncCryptoError.invalidEnvelope {
            iCloudSyncStatusLabel = "Lokal (iCloud-Daten nicht verifizierbar)"
        } catch VocabularySyncError.payloadTooLarge(let limitKB) {
            iCloudSyncStatusLabel = "Lokal (iCloud-Limit \(limitKB) KB erreicht)"
        } catch VocabularySyncError.unsupportedSchemaVersion {
            iCloudSyncStatusLabel = "Lokal (App-Update für iCloud nötig)"
        } catch VocabularySyncError.corruptRemoteData {
            iCloudSyncStatusLabel = "Lokal (iCloud-Daten unlesbar)"
        } catch {
            iCloudSyncStatusLabel = "Lokal (Abgleich ausstehend)"
        }
    }

    private func checkAccountMismatchBeforeSync() -> Bool {
        guard let currentToken = VocabularyKVSSync.currentAccountTokenData() else {
            return false
        }
        if let savedToken = UserDefaults.standard.data(forKey: Self.vocabAccountTokenKey) {
            if savedToken != currentToken {
                iCloudVocabAccountChangePending = true
                iCloudSyncStatusLabel = "iCloud-Konto gewechselt (pausiert)"
                return true
            }
        } else {
            // Konto-Token sofort beim ersten Kontakt sichern (auch falls der erste Sync offline fehlschlägt).
            UserDefaults.standard.set(currentToken, forKey: Self.vocabAccountTokenKey)
        }
        return false
    }

    private func recordCurrentAccountTokenIfAvailable() {
        if let token = VocabularyKVSSync.currentAccountTokenData() {
            UserDefaults.standard.set(token, forKey: Self.vocabAccountTokenKey)
        }
    }

    private func checkHistoryAccountMismatchBeforeSync() -> Bool {
        guard let currentToken = VocabularyKVSSync.currentAccountTokenData() else {
            return false
        }
        if let savedToken = UserDefaults.standard.data(forKey: Self.historyAccountTokenKey) {
            if savedToken != currentToken {
                iCloudHistoryAccountChangePending = true
                historyICloudSyncStatusLabel = "iCloud-Konto gewechselt (pausiert)"
                return true
            }
        } else {
            UserDefaults.standard.set(currentToken, forKey: Self.historyAccountTokenKey)
        }
        return false
    }

    private func recordHistoryAccountTokenIfAvailable() {
        if let token = VocabularyKVSSync.currentAccountTokenData() {
            UserDefaults.standard.set(token, forKey: Self.historyAccountTokenKey)
        }
    }

    /// Lädt vor jeder lokalen Änderung den aktuellen Plattenstand neu, wendet die Mutation an,
    /// speichert lokal und führt danach erst nach Pull+Validierung+Merge mit iCloud zusammen (niemals blindes Überschreiben).
    private func mutateAndSyncVocabulary(_ mutation: (inout VocabularySyncState) -> Void) throws {
        var nextState = try VocabularyKVSSync.loadLocalState(vocabularyURL: localVocabularyURL)
        mutation(&nextState)
        try VocabularyKVSSync.saveLocalState(nextState, vocabularyURL: localVocabularyURL)
        vocabularySyncState = nextState
        vocabulary = nextState.vocabulary

        guard isICloudSyncEnabled else {
            iCloudSyncStatusLabel = "Deaktiviert (nur lokal)"
            return
        }
        guard VocabularyKVSSync.isAvailableInCurrentProcess() else {
            iCloudSyncStatusLabel = "Lokal (iCloud nicht angemeldet)"
            return
        }
        if checkAccountMismatchBeforeSync() {
            return
        }
        do {
            let outcome = try kvsSync.sync(localState: nextState)
            if outcome.didChangeLocal {
                try VocabularyKVSSync.saveLocalState(outcome.merged, vocabularyURL: localVocabularyURL)
                vocabularySyncState = outcome.merged
                vocabulary = outcome.merged.vocabulary
            }
            if outcome.shouldScrubLegacyKey {
                kvsSync.scrubLegacyPlaintextKey()
            }
            recordCurrentAccountTokenIfAvailable()
            iCloudSyncStatusLabel = "Aktiv (Ende-zu-Ende)"
        } catch SyncCryptoError.waitingForKey {
            iCloudSyncStatusLabel = "Warte auf Schlüssel (iCloud-Schlüsselbund)"
        } catch SyncCryptoError.keychainUnavailable {
            iCloudSyncStatusLabel = "iCloud-Schlüsselbund aktivieren"
        } catch SyncCryptoError.decryptionFailed, SyncCryptoError.invalidEnvelope {
            iCloudSyncStatusLabel = "Lokal (iCloud-Daten nicht verifizierbar)"
        } catch VocabularySyncError.payloadTooLarge(let limitKB) {
            iCloudSyncStatusLabel = "Lokal (iCloud-Limit \(limitKB) KB erreicht)"
        } catch VocabularySyncError.unsupportedSchemaVersion {
            iCloudSyncStatusLabel = "Lokal (App-Update für iCloud nötig)"
        } catch VocabularySyncError.corruptRemoteData {
            iCloudSyncStatusLabel = "Lokal (iCloud-Daten unlesbar)"
        } catch {
            iCloudSyncStatusLabel = "Lokal (Abgleich ausstehend)"
        }
    }

    func backupAndResetCorruptVocabulary() {
        vocabularyErrorMessage = nil
        do {
            let suffix = "backup-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6))"
            try VocabularyKVSSync.backupCorruptFiles(vocabularyURL: localVocabularyURL, suffix: suffix)
            let fresh = VocabularySyncState()
            try VocabularyKVSSync.saveLocalState(fresh, vocabularyURL: localVocabularyURL)
            vocabularySyncState = fresh
            vocabulary = Vocabulary()
            vocabularyLoadError = nil
            syncVocabularyWithICloud()
        } catch {
            vocabularyErrorMessage = "Sicherung fehlgeschlagen – Wörterbuch bleibt unverändert: \(error.localizedDescription)"
        }
    }

    @discardableResult
    func addVocabularyRule(canonical: String, aliasesRaw: String) -> Bool {
        guard vocabularyLoadError == nil else {
            vocabularyErrorMessage = "Speichern ist wegen eines Ladefehlers gesperrt."
            return false
        }
        vocabularyErrorMessage = nil
        vocabularyStatusMessage = nil

        let cleanCanonical = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanCanonical.isEmpty else {
            vocabularyErrorMessage = "Bitte geben Sie eine Schreibweise ein."
            return false
        }

        let aliases = aliasesRaw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        do {
            try mutateAndSyncVocabulary { state in
                state.upsertRule(VocabRule(canonical: cleanCanonical, aliases: aliases))
            }
            deletedRuleForUndo = nil
            return true
        } catch {
            vocabularyErrorMessage = "Wörterbuch konnte nicht gespeichert werden: \(error.localizedDescription)"
            return false
        }
    }

    func installStarterPack(_ pack: VocabularyStarterPack) {
        guard vocabularyLoadError == nil else {
            vocabularyErrorMessage = "Speichern ist wegen eines Ladefehlers gesperrt."
            return
        }
        vocabularyErrorMessage = nil
        let beforeCount = vocabulary.rules.count

        do {
            try mutateAndSyncVocabulary { state in
                state.mergeIncomingVocabulary(Vocabulary(rules: pack.rules))
            }
            deletedRuleForUndo = nil
            let added = max(0, vocabulary.rules.count - beforeCount)
            vocabularyStatusMessage = added > 0
                ? "Starterset „\(pack.title)“ geladen (\(added) neue Begriffe)."
                : "Starterset „\(pack.title)“ ist bereits vollständig enthalten."
        } catch {
            vocabularyErrorMessage = "Starterset konnte nicht gespeichert werden: \(error.localizedDescription)"
        }
    }

    func removeVocabularyRule(id: UUID) {
        guard vocabularyLoadError == nil else {
            vocabularyErrorMessage = "Speichern ist wegen eines Ladefehlers gesperrt."
            return
        }
        vocabularyErrorMessage = nil
        vocabularyStatusMessage = nil
        guard let removed = vocabulary.rules.first(where: { $0.id == id }) else { return }

        do {
            try mutateAndSyncVocabulary { state in
                state.removeRule(canonical: removed.canonical)
            }
            deletedRuleForUndo = removed
        } catch {
            vocabularyErrorMessage = "Eintrag konnte nicht entfernt werden: \(error.localizedDescription)"
        }
    }

    func undoLastRuleDeletion() {
        guard let rule = deletedRuleForUndo, vocabularyLoadError == nil else { return }
        vocabularyErrorMessage = nil

        do {
            try mutateAndSyncVocabulary { state in
                state.upsertRule(rule)
            }
            deletedRuleForUndo = nil
        } catch {
            vocabularyErrorMessage = "Wiederherstellen fehlgeschlagen: \(error.localizedDescription)"
        }
    }

    func importVocabularyFile(from url: URL) {
        guard vocabularyLoadError == nil else {
            settingsErrorMessage = "Import ist wegen eines Ladefehlers gesperrt."
            return
        }
        settingsErrorMessage = nil
        settingsStatusMessage = nil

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
                self.settingsErrorMessage = "Wörterbuch konnte nicht importiert werden: \(error.localizedDescription)"
            case .success(let imported):
                let beforeCount = self.vocabulary.rules.count
                do {
                    try self.mutateAndSyncVocabulary { state in
                        state.mergeIncomingVocabulary(imported)
                    }
                    self.deletedRuleForUndo = nil
                    let added = max(0, self.vocabulary.rules.count - beforeCount)
                    self.settingsStatusMessage = "Wörterbuch importiert (\(imported.rules.count) Einträge geprüft, \(added) neu)."
                } catch {
                    self.settingsErrorMessage = "Importiertes Wörterbuch konnte nicht gespeichert werden: \(error.localizedDescription)"
                }
            }
        }
    }

    func exportedVocabularyJSONData() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(vocabulary)
    }
}
