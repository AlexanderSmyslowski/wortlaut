import AVFoundation
import Foundation
import Observation
import Speech
import UIKit
import UniformTypeIdentifiers
import WortlautCore
import WortlautDiarization

@MainActor
@Observable
final class IOSAppState {
    static let shared = IOSAppState()

    private static let languageKey = "wortlaut.ios.language"
    private static let formatKey = "wortlaut.ios.format"
    private static let autoCopyAfterDictationKey = "wortlaut.ios.autoCopyAfterDictation"
    private static let autoCopyAfterEditKey = "wortlaut.ios.autoCopyAfterEdit"
    private static let keepScreenAwakeMeetingKey = "wortlaut.ios.keepScreenAwakeMeeting"
    private static let meetingDiarizationEnabledKey = "wortlaut.ios.meetingDiarizationBeta"
    private static let iCloudSyncEnabledKey = "wortlaut.ios.icloudSyncEnabled"
    private static let historyICloudSyncEnabledKey = "wortlaut.ios.historyICloudSyncEnabled"
    private static let vocabAccountTokenKey = "wortlaut.ios.vocabAccountToken"
    private static let historyAccountTokenKey = "wortlaut.ios.historyAccountToken"
    private static let legacyKeyboardDefaultsKeys = [
        "wortlaut.ios.keyboardPublishedBridgeMap",
        "wortlaut.ios.keyboardPublishedResultID",
        "wortlaut.ios.keyboardPublishedBridgeID",
    ]
    private static let intentStartMaxAgeSeconds: TimeInterval = 5.0

    struct PendingJob: Identifiable, Sendable {
        let id: UUID
        let url: URL
        let cleanupDirectory: Bool
        let isUserRecording: Bool
        let inboxCleanup: SharedInbox?
        let inboxOriginalURL: URL?

        init(
            id: UUID = UUID(),
            url: URL,
            cleanupDirectory: Bool,
            isUserRecording: Bool,
            inboxCleanup: SharedInbox?,
            inboxOriginalURL: URL?
        ) {
            self.id = id
            self.url = url
            self.cleanupDirectory = cleanupDirectory
            self.isUserRecording = isUserRecording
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
    var isAutoCopyAfterDictationEnabled: Bool {
        didSet { UserDefaults.standard.set(isAutoCopyAfterDictationEnabled, forKey: Self.autoCopyAfterDictationKey) }
    }
    var isAutoCopyAfterEditEnabled: Bool {
        didSet { UserDefaults.standard.set(isAutoCopyAfterEditEnabled, forKey: Self.autoCopyAfterEditKey) }
    }
    var keepScreenAwakeDuringMeeting: Bool {
        didSet {
            UserDefaults.standard.set(keepScreenAwakeDuringMeeting, forKey: Self.keepScreenAwakeMeetingKey)
            syncIdleTimerState()
        }
    }
    /// Optionale Offline-Sprechertrennung (Beta, Standard: AUS) ausschließlich im Besprechungs-Modus.
    var isSpeakerDiarizationEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isSpeakerDiarizationEnabled, forKey: Self.meetingDiarizationEnabledKey)
            if isSpeakerDiarizationEnabled && !oldValue {
                // Bei Aktivierung erweiterte Einwilligung bewusst neu bestätigen lassen.
                meetingConsentConfirmed = false
            }
        }
    }

    var recordingMode: RecordingMode = .quickDictation {
        didSet {
            if oldValue != recordingMode {
                pendingLearnedSuggestions = []
            }
        }
    }
    /// Wird vor jeder neuen Besprechung bewusst bestätigt und danach wieder zurückgesetzt (DSGVO / § 201 StGB).
    var meetingConsentConfirmed: Bool = false
    var meetingPhase: MeetingRecorderPhase = .idle
    var meetingElapsedSeconds: Int = 0
    var meetingMarkers: [MeetingMarker] = []
    var meetingChunkCount: Int = 0
    var meetingProgressCurrent: Int = 0
    var meetingProgressTotal: Int = 0
    var isDiarizingMeeting: Bool = false
    var failedMeetingSessions: [CompletedMeetingSession] = []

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
    var errorMessage: String?
    var statusMessage: String?
    var copiedResultID: UUID?
    var autoCopiedToastMessage: String?

    // 1-Tipp-Lernen beim Korrigieren eines Transkripts
    var pendingLearnedSuggestions: [LearnedRuleSuggestion] = []
    private var originalTextByResultID: [UUID: String] = [:]
    private var dismissedSuggestionIDsByResult: [UUID: Set<String>] = [:]
    private var editedTextPendingAutoCopyByResultID: [UUID: String] = [:]

    private let engine = AppleSpeechEngine()
    private let recorder = AudioRecorder()
    private let meetingRecorder = SegmentedAudioRecorder()
    private let speakerDiarizer = SpeakerDiarizer()
    private let kvsSync = VocabularyKVSSync()
    private let historyStore = TranscriptHistoryStore()
    private let historySync = TranscriptHistoryKVSSync()
    private var vocabularySyncState = VocabularySyncState()
    private var historySyncState = TranscriptHistorySyncState()
    @ObservationIgnored nonisolated(unsafe) private var kvsObserver: NSObjectProtocol?

    private var recordingTimerTask: Task<Void, Never>?
    private var recordingStartTask: Task<Void, Never>?
    private var meetingTimerTask: Task<Void, Never>?
    private var meetingActionTask: Task<Void, Never>?
    private var meetingOperationID: UInt64 = 0
    private var interruptionObserverTask: Task<Void, Never>?
    private var recordingOperationID: UInt64 = 0
    private var pendingIntentDictationRequestedAt: Date?

    private var jobQueue: [PendingJob] = []
    private var meetingQueue: [CompletedMeetingSession] = []
    private var activeTranscriptionTask: Task<Void, Never>?
    private var drainingTask: Task<Void, Never>?
    private var activeJobGeneration: UInt64 = 0
    private var activeInboxPaths: Set<String> = []
    private var copyResetTask: Task<Void, Never>?
    private var copyFeedbackGeneration: UInt64 = 0
    private var historySaveTask: Task<Void, Never>?
    private var hasPendingHistorySave: Bool = false

    /// Einträge passend zum aktuell gewählten Modus (Kurzdiktate und Besprechungsprotokolle sauber getrennt).
    var visibleResults: [TranscriptionResult] {
        switch recordingMode {
        case .quickDictation:
            return results.filter { !$0.isMeetingProtocol }
        case .meeting:
            return results.filter { $0.isMeetingProtocol }
        }
    }

    var selectedResult: TranscriptionResult? {
        let pool = visibleResults
        if let id = selectedResultID, let found = pool.first(where: { $0.id == id }) {
            return found
        }
        return pool.first
    }

    var isRecordingBusy: Bool {
        isStartingRecording || isRecording || meetingPhase != .idle
    }

    private func syncIdleTimerState() {
        UIApplication.shared.isIdleTimerDisabled = (keepScreenAwakeDuringMeeting && meetingPhase == .recording)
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

        if UserDefaults.standard.object(forKey: Self.autoCopyAfterDictationKey) != nil {
            self.isAutoCopyAfterDictationEnabled = UserDefaults.standard.bool(forKey: Self.autoCopyAfterDictationKey)
        } else {
            self.isAutoCopyAfterDictationEnabled = true
        }

        if UserDefaults.standard.object(forKey: Self.autoCopyAfterEditKey) != nil {
            self.isAutoCopyAfterEditEnabled = UserDefaults.standard.bool(forKey: Self.autoCopyAfterEditKey)
        } else {
            self.isAutoCopyAfterEditEnabled = true
        }

        if UserDefaults.standard.object(forKey: Self.keepScreenAwakeMeetingKey) != nil {
            self.keepScreenAwakeDuringMeeting = UserDefaults.standard.bool(forKey: Self.keepScreenAwakeMeetingKey)
        } else {
            self.keepScreenAwakeDuringMeeting = true
        }

        if UserDefaults.standard.object(forKey: Self.meetingDiarizationEnabledKey) != nil {
            self.isSpeakerDiarizationEnabled = UserDefaults.standard.bool(forKey: Self.meetingDiarizationEnabledKey)
        } else {
            self.isSpeakerDiarizationEnabled = false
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

        cleanupLegacyKeyboardArtifacts()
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

    /// Entfernt nach einem Update von Build 1–5 einmalig alte Tastatur-Brückendaten aus der App Group.
    private func cleanupLegacyKeyboardArtifacts() {
        for key in Self.legacyKeyboardDefaultsKeys {
            UserDefaults.standard.removeObject(forKey: key)
        }
        guard let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: SharedInbox.defaultAppGroupID
        ) else {
            return
        }
        let legacyDir = container.appendingPathComponent("KeyboardBridge", isDirectory: true)
        var dirStat = stat()
        guard lstat(legacyDir.path, &dirStat) == 0, (dirStat.st_mode & S_IFMT) == S_IFDIR else {
            return
        }
        let legacyFile = legacyDir.appendingPathComponent("latest-dictation.json")
        var fileStat = stat()
        if lstat(legacyFile.path, &fileStat) == 0, (fileStat.st_mode & S_IFMT) == S_IFREG {
            try? FileManager.default.removeItem(at: legacyFile)
        }
        if let remaining = try? FileManager.default.contentsOfDirectory(atPath: legacyDir.path),
           remaining.isEmpty {
            try? FileManager.default.removeItem(at: legacyDir)
        }
    }

    /// Startet ein lokales Kurzdiktat nach expliziter Nutzeraktion über die iPhone-Aktionstaste, Kontrollzentrum, Kurzbefehle oder Siri.
    func startDictationFromIntent() {
        selectedTab = 0
        guard !isRecordingBusy else { return }
        recordingMode = .quickDictation
        if UIApplication.shared.applicationState == .active {
            pendingIntentDictationRequestedAt = nil
            startRecording(preserveStatus: false)
        } else {
            // Bei Kaltstart über AppIntent kurz warten, bis die Szene aktiv ist (verhindert AVAudioSession-Fehler).
            pendingIntentDictationRequestedAt = Date()
        }
    }

    func handleAppBecameActive() {
        if let requestedAt = pendingIntentDictationRequestedAt {
            pendingIntentDictationRequestedAt = nil
            if Date().timeIntervalSince(requestedAt) <= Self.intentStartMaxAgeSeconds, !isRecordingBusy {
                selectedTab = 0
                recordingMode = .quickDictation
                startRecording(preserveStatus: false)
            }
        }
        processSharedInbox()
        syncVocabularyWithICloud()
        syncHistoryWithICloud()
    }

    func handleAppMovedToBackground() {
        pendingIntentDictationRequestedAt = nil
        editedTextPendingAutoCopyByResultID.removeAll()
        flushPendingHistorySave()
        handleRecordingInterrupted(reason: "Die Aufnahme wurde beim App-Wechsel gesichert und pausiert.")
        syncIdleTimerState()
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
        let textByID = Dictionary(uniqueKeysWithValues: ordered.map { ($0.id, $0.text) })
        originalTextByResultID = originalTextByResultID.filter { validIDs.contains($0.key) }
        dismissedSuggestionIDsByResult = dismissedSuggestionIDsByResult.filter { validIDs.contains($0.key) }
        editedTextPendingAutoCopyByResultID = editedTextPendingAutoCopyByResultID.filter { id, expectedText in
            textByID[id] == expectedText
        }
        for item in ordered where originalTextByResultID[item.id] == nil {
            originalTextByResultID[item.id] = item.text
        }

        let visible = visibleResults
        let visibleIDs = Set(visible.map(\.id))
        if selectNewestIfAdded, let newest = visible.first, !previousIDs.contains(newest.id) {
            selectResult(id: newest.id)
        } else if let current = selectedResultID, visibleIDs.contains(current) {
            selectResult(id: current)
        } else if let first = visible.first {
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

    @discardableResult
    private func persistHistoryNow() -> Set<UUID> {
        historySaveTask?.cancel()
        historySaveTask = nil
        hasPendingHistorySave = false
        guard historyLoadError == nil else { return [] }
        let savedIDs: Set<UUID>
        do {
            savedIDs = try historyStore.saveState(historySyncState)
        } catch {
            errorMessage = "Verlauf konnte nicht lokal gespeichert werden: \(error.localizedDescription)"
            return []
        }
        syncHistoryWithICloud()
        return savedIDs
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
            autoCopiedToastMessage = nil
        }
        editedTextPendingAutoCopyByResultID.removeValue(forKey: id)
        historySyncState.delete(id: id)
        applyHistoryStateToUI(selectNewestIfAdded: false)
        persistHistoryNow()
    }

    func clearHistory(for mode: RecordingMode? = nil) {
        let targets: [TranscriptionResult]
        if let mode {
            targets = results.filter { mode == .meeting ? $0.isMeetingProtocol : !$0.isMeetingProtocol }
        } else {
            targets = results
        }
        guard !targets.isEmpty else { return }
        if mode == nil {
            editedTextPendingAutoCopyByResultID.removeAll()
            copiedResultID = nil
            autoCopiedToastMessage = nil
            historySyncState.clearAll()
        } else {
            for item in targets {
                editedTextPendingAutoCopyByResultID.removeValue(forKey: item.id)
                if copiedResultID == item.id {
                    copiedResultID = nil
                    autoCopiedToastMessage = nil
                }
                historySyncState.delete(id: item.id)
            }
        }
        pendingLearnedSuggestions = []
        applyHistoryStateToUI(selectNewestIfAdded: false)
        persistHistoryNow()
    }

    private func handleRecordingInterrupted(reason: String = "Die Aufnahme wurde bei einer Audio-Unterbrechung (z. B. Anruf oder Wecker) gesichert und pausiert.") {
        switch meetingPhase {
        case .recording, .resuming:
            meetingOperationID &+= 1
            meetingActionTask?.cancel()
            meetingActionTask = nil
            stopMeetingTimer()
            _ = meetingRecorder.pauseForInterruption(reason: reason)
            syncMeetingStateFromRecorder()
            syncIdleTimerState()
            statusMessage = reason
            return
        case .starting:
            meetingOperationID &+= 1
            meetingActionTask?.cancel()
            meetingActionTask = nil
            stopMeetingTimer()
            _ = meetingRecorder.pauseForInterruption(reason: reason)
            syncMeetingStateFromRecorder()
            syncIdleTimerState()
            return
        case .paused:
            syncIdleTimerState()
            return
        case .idle:
            break
        }
        if isRecording {
            if stopRecordingAndTranscribe() {
                statusMessage = "Aufnahme wurde bei Unterbrechung gesichert."
            }
        } else if isStartingRecording {
            cancelRecording()
        }
    }

    // MARK: - Besprechungs- & Begehungs-Modus (segmentiert, sichtbar, unterbrechungssicher)

    private func syncMeetingStateFromRecorder() {
        meetingPhase = meetingRecorder.phase
        meetingMarkers = meetingRecorder.markers
        meetingElapsedSeconds = Int(meetingRecorder.elapsedSeconds)
        meetingChunkCount = meetingRecorder.completedChunkCount
    }

    func startMeetingRecording() {
        guard !isRecordingBusy else { return }
        guard meetingConsentConfirmed else {
            errorMessage = MeetingRecordingError.consentRequired.localizedDescription
            return
        }
        errorMessage = nil
        statusMessage = nil

        meetingOperationID &+= 1
        let opID = meetingOperationID
        let diarizationFlag = isSpeakerDiarizationEnabled && SpeakerDiarizer.areBundledModelsAvailable()
        meetingPhase = .starting
        syncIdleTimerState()

        meetingActionTask?.cancel()
        meetingActionTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.meetingRecorder.startSession(
                    consentConfirmed: true,
                    enableSpeakerDiarization: diarizationFlag
                )
                guard self.meetingOperationID == opID, !Task.isCancelled else {
                    self.meetingRecorder.cancelSession()
                    return
                }
                // Einwilligung für zukünftige Besprechungen nach erfolgreichem Start bewusst zurücksetzen.
                self.meetingConsentConfirmed = false
                self.syncMeetingStateFromRecorder()
                self.syncIdleTimerState()
                self.startMeetingTimer()
            } catch is CancellationError {
                if self.meetingOperationID == opID {
                    self.syncMeetingStateFromRecorder()
                    self.syncIdleTimerState()
                }
            } catch {
                if self.meetingOperationID == opID {
                    self.syncMeetingStateFromRecorder()
                    self.syncIdleTimerState()
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func addMeetingMarker() {
        guard !meetingPhase.isTransitioning, meetingPhase != .idle else { return }
        errorMessage = nil
        do {
            if let marker = try meetingRecorder.addMarker() {
                syncMeetingStateFromRecorder()
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                statusMessage = "\(marker.title) bei \(MeetingProtocol.formatTimestamp(marker.offsetSeconds)) markiert."
            }
        } catch {
            syncMeetingStateFromRecorder()
            syncIdleTimerState()
            errorMessage = error.localizedDescription
        }
    }

    func resumeMeetingRecording() {
        guard case .paused(let previousReason) = meetingPhase else { return }
        errorMessage = nil
        statusMessage = nil
        meetingOperationID &+= 1
        let opID = meetingOperationID
        meetingPhase = .resuming(previousReason: previousReason)
        syncIdleTimerState()

        meetingActionTask?.cancel()
        meetingActionTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.meetingRecorder.resumeSession()
                guard self.meetingOperationID == opID, !Task.isCancelled else { return }
                self.syncMeetingStateFromRecorder()
                self.syncIdleTimerState()
                self.startMeetingTimer()
            } catch is CancellationError {
                if self.meetingOperationID == opID {
                    self.syncMeetingStateFromRecorder()
                    self.syncIdleTimerState()
                }
            } catch {
                if self.meetingOperationID == opID {
                    self.syncMeetingStateFromRecorder()
                    self.syncIdleTimerState()
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func finishMeetingRecordingAndTranscribe() {
        meetingOperationID &+= 1
        meetingActionTask?.cancel()
        meetingActionTask = nil
        stopMeetingTimer()

        do {
            let session = try meetingRecorder.finishSession()
            syncMeetingStateFromRecorder()
            syncIdleTimerState()
            enqueueMeetingSession(session)
        } catch {
            syncMeetingStateFromRecorder()
            syncIdleTimerState()
            errorMessage = error.localizedDescription
        }
    }

    func cancelMeetingRecording() {
        meetingOperationID &+= 1
        meetingActionTask?.cancel()
        meetingActionTask = nil
        stopMeetingTimer()
        meetingRecorder.cancelSession()
        syncMeetingStateFromRecorder()
        syncIdleTimerState()
    }

    private func startMeetingTimer() {
        stopMeetingTimer()
        meetingTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, !Task.isCancelled else { break }
                guard self.meetingPhase == .recording else { break }
                do {
                    _ = try self.meetingRecorder.tickAndRotateIfNeeded()
                    self.syncMeetingStateFromRecorder()
                    if self.meetingPhase != .recording {
                        self.syncIdleTimerState()
                        break
                    }
                } catch {
                    self.syncMeetingStateFromRecorder()
                    self.syncIdleTimerState()
                    self.errorMessage = error.localizedDescription
                    break
                }
            }
        }
    }

    private func stopMeetingTimer() {
        meetingTimerTask?.cancel()
        meetingTimerTask = nil
    }

    func retryFailedMeetingSession(id: UUID) {
        guard let idx = failedMeetingSessions.firstIndex(where: { $0.id == id }) else { return }
        let session = failedMeetingSessions.remove(at: idx)
        errorMessage = nil
        enqueueMeetingSession(session)
    }

    func discardFailedMeetingSession(id: UUID) {
        guard let idx = failedMeetingSessions.firstIndex(where: { $0.id == id }) else { return }
        let session = failedMeetingSessions.remove(at: idx)
        session.cleanupDirectory()
    }

    func renameMeetingSection(resultID: UUID, sectionID: UUID, newTitle: String) {
        guard let idx = results.firstIndex(where: { $0.id == resultID }),
              var proto = results[idx].meetingProtocol else {
            return
        }
        let updatedMarkdown = proto.renameSection(
            id: sectionID,
            to: newTitle,
            updatingMarkdown: results[idx].text
        )
        results[idx].meetingProtocol = proto
        results[idx].text = updatedMarkdown
        historySyncState.upsert(results[idx])
        scheduleHistorySave()
    }

    func renameMeetingSpeaker(resultID: UUID, speakerID: String, newName: String) {
        guard let idx = results.firstIndex(where: { $0.id == resultID }),
              var proto = results[idx].meetingProtocol else {
            return
        }
        let updatedMarkdown = proto.renameSpeaker(
            id: speakerID,
            to: newName,
            updatingMarkdown: results[idx].text
        )
        results[idx].meetingProtocol = proto
        results[idx].text = updatedMarkdown
        historySyncState.upsert(results[idx])
        scheduleHistorySave()
    }

    private func enqueueMeetingSession(_ session: CompletedMeetingSession) {
        meetingQueue.append(session)
        queuedCount = jobQueue.count + meetingQueue.count
        if activeTranscriptionTask == nil {
            startNextJob()
        }
    }

    private func storeFailedMeetingSession(_ session: CompletedMeetingSession) {
        guard !failedMeetingSessions.contains(where: { $0.id == session.id }) else { return }
        failedMeetingSessions.insert(session, at: 0)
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
                self.recorder.cancelRecording()
            } catch {
                if self.recordingOperationID == opID {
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

        do {
            let wavURL = try recorder.stopRecording()
            enqueueJob(PendingJob(
                url: wavURL,
                cleanupDirectory: true,
                isUserRecording: true,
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
        if url.scheme?.lowercased() == "wortlaut",
           url.host?.lowercased() == "inbox" {
            selectedTab = 0
            processSharedInbox()
        } else if url.isFileURL {
            selectedTab = 0
            importAudioFiles(urls: [url])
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
        queuedCount = jobQueue.count + meetingQueue.count
        if activeTranscriptionTask == nil {
            startNextJob()
        }
    }

    func cancelActiveTranscriptions() {
        activeJobGeneration &+= 1
        let pending = jobQueue
        jobQueue.removeAll()
        let pendingMeetings = meetingQueue
        meetingQueue.removeAll()
        queuedCount = 0
        for job in pending {
            cleanupCancelledJob(job)
        }
        for session in pendingMeetings {
            storeFailedMeetingSession(session)
        }
        if let running = activeTranscriptionTask {
            running.cancel()
            drainingTask = running
            activeTranscriptionTask = nil
        }
        isTranscribing = false
        isDiarizingMeeting = false
        currentJobName = nil
        meetingProgressCurrent = 0
        meetingProgressTotal = 0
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
        if jobQueue.isEmpty && !meetingQueue.isEmpty {
            let session = meetingQueue.removeFirst()
            startMeetingTranscription(session)
            return
        }
        guard !jobQueue.isEmpty else {
            activeTranscriptionTask = nil
            isTranscribing = false
            currentJobName = nil
            meetingProgressCurrent = 0
            meetingProgressTotal = 0
            queuedCount = 0
            return
        }

        activeJobGeneration &+= 1
        let gen = activeJobGeneration
        let job = jobQueue.removeFirst()
        queuedCount = jobQueue.count + meetingQueue.count
        isTranscribing = true
        meetingProgressCurrent = 0
        meetingProgressTotal = 0
        currentJobName = job.isUserRecording ? "Aufnahme" : job.url.lastPathComponent
        errorMessage = nil
        statusMessage = nil

        let request = TranscriptionRequest(
            audioURL: job.url,
            language: selectedLanguage,
            format: selectedFormat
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
                if !self.isRecordingBusy {
                    self.recordingMode = .quickDictation
                }
                self.historySyncState.upsert(result)
                self.historySyncState.trimLocalEntries(maxEntries: TranscriptHistoryStore.defaultMaxEntries)
                self.originalTextByResultID[result.id] = result.text
                self.applyHistoryStateToUI(selectNewestIfAdded: true)
                self.selectResult(id: result.id)
                self.persistHistoryNow()

                if job.isUserRecording,
                   self.isAutoCopyAfterDictationEnabled,
                   UIApplication.shared.applicationState == .active,
                   !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.copyResult(result, showToast: true)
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

    private func startMeetingTranscription(_ session: CompletedMeetingSession) {
        activeJobGeneration &+= 1
        let gen = activeJobGeneration
        queuedCount = jobQueue.count + meetingQueue.count
        isTranscribing = true
        meetingProgressCurrent = 1
        meetingProgressTotal = max(1, session.chunks.count)
        currentJobName = MeetingProtocol.defaultDisplayTitle(for: session.startedAt)
        errorMessage = nil
        statusMessage = nil

        let chosenLanguage = selectedLanguage
        let vocabSnapshot = vocabulary
        let previousTask = drainingTask
        drainingTask = nil

        activeTranscriptionTask = Task { [weak self] in
            if let previousTask {
                await previousTask.value
            }

            guard let self else { return }
            guard !Task.isCancelled, self.activeJobGeneration == gen else {
                self.storeFailedMeetingSession(session)
                return
            }

            let overallStart = Date()
            var transcribedChunks: [TranscribedMeetingChunk] = []
            var detectedLang = chosenLanguage.rawValue
            var hadNonEmptySpeech = false

            do {
                for (index, chunk) in session.chunks.enumerated() {
                    guard !Task.isCancelled, self.activeJobGeneration == gen else {
                        self.storeFailedMeetingSession(session)
                        return
                    }
                    self.meetingProgressCurrent = index + 1
                    self.meetingProgressTotal = session.chunks.count

                    let req = TranscriptionRequest(
                        audioURL: chunk.fileURL,
                        language: chosenLanguage,
                        format: .text
                    )
                    do {
                        let output = try await self.engine.transcribeWithSegments(req, vocabulary: vocabSnapshot)
                        detectedLang = output.detectedLanguage
                        hadNonEmptySpeech = true
                        transcribedChunks.append(
                            TranscribedMeetingChunk(
                                offsetSeconds: chunk.offsetSeconds,
                                durationSeconds: chunk.durationSeconds,
                                text: output.text,
                                segments: output.segments
                            )
                        )
                    } catch TranscriptionError.emptyOutput {
                        // Einzelne stille Abschnitte (z. B. Rundgang/Pause) überspringen, ohne die ganze Besprechung abzubrechen.
                        transcribedChunks.append(
                            TranscribedMeetingChunk(
                                offsetSeconds: chunk.offsetSeconds,
                                durationSeconds: chunk.durationSeconds,
                                text: "",
                                segments: []
                            )
                        )
                    }
                }

                guard !Task.isCancelled, self.activeJobGeneration == gen else {
                    self.storeFailedMeetingSession(session)
                    return
                }
                guard hadNonEmptySpeech else {
                    throw TranscriptionError.emptyOutput
                }

                var diarizationResult = DiarizationResult(speakers: [], turns: [])
                var diarizationFallbackNotice: String?
                if session.enableSpeakerDiarization {
                    self.isDiarizingMeeting = true
                    do {
                        diarizationResult = try await self.speakerDiarizer.diarize(chunks: session.chunks)
                    } catch is CancellationError {
                        self.isDiarizingMeeting = false
                        throw CancellationError()
                    } catch {
                        // Bei Diarization-Fehler niemals das Besprechungs-Protokoll verwerfen.
                        diarizationFallbackNotice = "Sprechertrennung konnte nicht angewendet werden – Protokoll ohne Sprecher-Zuordnung erstellt."
                    }
                    self.isDiarizingMeeting = false
                }

                guard !Task.isCancelled, self.activeJobGeneration == gen else {
                    self.storeFailedMeetingSession(session)
                    return
                }

                let sections = MeetingTranscriptFormatter.buildSections(
                    chunks: transcribedChunks,
                    markers: session.markers,
                    vocabulary: vocabSnapshot,
                    speakerTurns: diarizationResult.turns,
                    speakers: diarizationResult.speakers
                )
                let title = MeetingProtocol.defaultDisplayTitle(for: session.startedAt)
                let proto = MeetingProtocol(
                    title: title,
                    recordedAt: session.startedAt,
                    durationSeconds: session.totalDurationSeconds,
                    languageCode: detectedLang,
                    consentConfirmed: session.consentConfirmed,
                    sections: sections,
                    speakers: diarizationResult.speakers
                )
                let markdown = proto.renderMarkdown()
                let elapsedMs = max(1, Int(Date().timeIntervalSince(overallStart) * 1000))
                let result = TranscriptionResult(
                    sourceName: title,
                    text: markdown,
                    format: .text,
                    detectedLanguage: detectedLang,
                    durationMs: elapsedMs,
                    createdAt: session.startedAt,
                    meetingProtocol: proto
                )

                if !self.isRecordingBusy {
                    self.recordingMode = .meeting
                }
                self.historySyncState.upsert(result)
                self.historySyncState.trimLocalEntries(maxEntries: TranscriptHistoryStore.defaultMaxEntries)
                self.originalTextByResultID[result.id] = result.text
                self.applyHistoryStateToUI(selectNewestIfAdded: true)
                self.selectResult(id: result.id)
                // Erst löschen, wenn exakt dieses Protokoll (`result.id`) nachweislich lokal gespeichert wurde.
                let savedIDs = self.persistHistoryNow()
                if savedIDs.contains(result.id) {
                    session.cleanupDirectory()
                } else {
                    self.storeFailedMeetingSession(session)
                }
                if let diarizationFallbackNotice {
                    self.statusMessage = diarizationFallbackNotice
                }
                // Im Besprechungs-Modus bewusst KEIN stilles Auto-Kopieren der Zwischenablage.
            } catch is CancellationError {
                self.storeFailedMeetingSession(session)
                if self.activeJobGeneration == gen {
                    self.isTranscribing = false
                    self.isDiarizingMeeting = false
                    self.currentJobName = nil
                    self.meetingProgressCurrent = 0
                    self.meetingProgressTotal = 0
                    self.activeTranscriptionTask = nil
                }
                return
            } catch {
                guard self.activeJobGeneration == gen else {
                    self.storeFailedMeetingSession(session)
                    return
                }
                self.storeFailedMeetingSession(session)
                self.isDiarizingMeeting = false
                self.errorMessage = error.localizedDescription
            }

            guard self.activeJobGeneration == gen else { return }
            self.activeTranscriptionTask = nil
            self.isDiarizingMeeting = false
            self.meetingProgressCurrent = 0
            self.meetingProgressTotal = 0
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
        editedTextPendingAutoCopyByResultID[resultID] = newText
        if selectedResult?.id == resultID, !pendingLearnedSuggestions.isEmpty {
            pendingLearnedSuggestions = []
        }
        historySyncState.upsert(results[idx])
        scheduleHistorySave()
    }

    func finishEditingTranscript(for resultID: UUID, allowAutoCopy: Bool = true) {
        flushPendingHistorySave()
        let expectedEditedText = editedTextPendingAutoCopyByResultID.removeValue(forKey: resultID)
        if allowAutoCopy,
           let expectedEditedText,
           isAutoCopyAfterEditEnabled,
           UIApplication.shared.applicationState == .active,
           let current = results.first(where: { $0.id == resultID }),
           !current.isMeetingProtocol,
           current.text == expectedEditedText,
           !current.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            copyResult(current, showToast: true)
        }
        if selectedResult?.id == resultID {
            recomputeLearnedSuggestions(for: resultID)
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
              let current = visibleResults.first(where: { $0.id == resultID }),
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

    func copyResult(_ result: TranscriptionResult, showToast: Bool = false) {
        // Strikt lokale Zwischenablage ohne geräteübergreifendes Universal-Clipboard/Handoff.
        UIPasteboard.general.setItems(
            [[UTType.plainText.identifier: result.text]],
            options: [.localOnly: true]
        )
        copiedResultID = result.id
        autoCopiedToastMessage = showToast ? "Kopiert" : nil
        copyFeedbackGeneration &+= 1
        let gen = copyFeedbackGeneration
        copyResetTask?.cancel()
        copyResetTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, !Task.isCancelled, self.copyFeedbackGeneration == gen else { return }
            if self.copiedResultID == result.id {
                self.copiedResultID = nil
            }
            self.autoCopiedToastMessage = nil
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
