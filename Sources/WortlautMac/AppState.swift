import AppKit
import Foundation
import Observation
import WortlautCore
import WortlautDiarization

@MainActor
@Observable
final class AppState {
    enum EngineBackend: String, CaseIterable, Identifiable {
        case appleOnDevice = "apple_on_device"
        case whisperBlood = "whisper_blood"
        case transcribeBlood = "transcribe_blood"

        var id: String { rawValue }

        var label: String {
            switch self {
            case .appleOnDevice: return "Apple On-Device (ohne Zusatzprogramme)"
            case .whisperBlood: return "whisper.blood (Whisper Multilingual)"
            case .transcribeBlood: return "transcribe.blood (Cohere / Parakeet)"
            }
        }

        var supportsTimestampsAndDiarization: Bool {
            switch self {
            case .appleOnDevice, .whisperBlood: return true
            case .transcribeBlood: return false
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

    // Live-Aufnahme & Besprechungs-Modus
    var recordingMode: RecordingMode = .quickDictation {
        didSet {
            if oldValue != recordingMode {
                pendingLearnedSuggestions = []
            }
        }
    }
    var meetingConsentConfirmed: Bool = false
    /// Optionale Offline-Sprechertrennung (Beta, Standard: AUS) ausschließlich im Besprechungs-Modus mit Apple On-Device oder whisper.blood.
    var isSpeakerDiarizationEnabled: Bool = false
    var isDiarizingMeeting: Bool = false
    var meetingStatusMessage: String?
    var meetingPhase: MeetingRecorderPhase = .idle
    var meetingElapsedSeconds: Int = 0
    var meetingMarkers: [MeetingMarker] = []
    var meetingProgressCurrent: Int = 0
    var meetingProgressTotal: Int = 0
    struct FailedQuickRecording: Identifiable {
        let id: UUID
        let wavURL: URL
        let createdAt: Date
        let autoCopy: Bool
    }

    var failedMeetingSessions: [CompletedMeetingSession] = []
    var failedQuickRecordings: [FailedQuickRecording] = []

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
    var historyLoadError: String?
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

    // Wörterbuch & iCloud-KVS-Sync (Mac ↔ iPhone bei signierten Builds)
    var vocabularyLocation: VocabularyLocation = .local
    var vocabularyURL: URL
    var vocabulary: Vocabulary = Vocabulary()
    var vocabularyLoadError: String?
    var vocabularyErrorMessage: String?
    var vocabularyStatusMessage: String?
    var lastRemovedRule: VocabRule?

    var isVocabularyICloudSyncEnabled: Bool = false
    var isHistoryICloudSyncEnabled: Bool = false
    var vocabAccountChangePending: Bool = false
    var historyAccountChangePending: Bool = false
    var vocabularyICloudStatusLabel: String = "Deaktiviert (nur lokal)"
    var historyICloudStatusLabel: String = "Deaktiviert (nur lokal)"

    private var vocabularySyncState = VocabularySyncState()
    private var historySyncState = TranscriptHistorySyncState()
    private let kvsSync = VocabularyKVSSync()
    private let historyStore = TranscriptHistoryStore()
    private let historySync = TranscriptHistoryKVSSync()
    private static let macVocabAccountTokenKey = "wortlaut.mac.vocabAccountToken"
    private static let macHistoryAccountTokenKey = "wortlaut.mac.historyAccountToken"
    private static let macVocabICloudSyncKey = "wortlaut.mac.vocabICloudSyncEnabled"
    private static let macHistoryICloudSyncKey = "wortlaut.mac.historyICloudSyncEnabled"
    private static let macMeetingDiarizationKey = "wortlaut.mac.meetingDiarizationBeta"
    private var historySaveTask: Task<Void, Never>?
    private var hasPendingHistorySave: Bool = false
    @ObservationIgnored nonisolated(unsafe) private var kvsObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var activeObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var identityObserver: NSObjectProtocol?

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

    // Offline-Engine-Auswahl (Apple On-Device, whisper.blood oder transcribe.blood)
    var engineBackend: EngineBackend = .appleOnDevice
    var transcribeModelPreset: TranscribeBloodModelPreset = .cohereNano

    private let appleSpeechEngine = AppleSpeechEngine()
    private let whisperEngine: WhisperBloodEngine
    private let activeEngineProxy: SwitchableMacEngine
    private let recorder = AudioRecorder()
    private let meetingRecorder = SegmentedAudioRecorder()
    private let speakerDiarizer = SpeakerDiarizer()
    private var recordingStartTask: Task<Void, Never>?
    private var recordingTimerTask: Task<Void, Never>?
    private var meetingActionTask: Task<Void, Never>?
    private var meetingTimerTask: Task<Void, Never>?
    private var meetingOperationID: UInt64 = 0
    private var autoCopyResetTask: Task<Void, Never>?
    private var activeTranscriptionTasks: [UUID: Task<Void, Never>] = [:]
    private var pendingQueue: [(url: URL, removeParent: Bool, autoCopy: Bool)] = []
    private var pendingMeetings: [CompletedMeetingSession] = []
    private var apiServer: LocalAPIServer?
    private var folderWatcher: FolderWatcher?

    var isAnyRecordingBusy: Bool {
        isRecording || isStartingRecording || meetingPhase != .idle
    }

    var visibleHistory: [TranscriptionResult] {
        switch recordingMode {
        case .quickDictation:
            return history.filter { !$0.isMeetingProtocol }
        case .meeting:
            return history.filter { $0.isMeetingProtocol }
        }
    }

    var selectedResult: TranscriptionResult? {
        let pool = visibleHistory
        guard let id = selectedResultID else { return pool.first }
        return pool.first(where: { $0.id == id }) ?? pool.first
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

    var activeBinaryURL: URL? {
        switch engineBackend {
        case .appleOnDevice: return nil
        case .whisperBlood: return whisperEngine.binaryURL
        case .transcribeBlood: return currentTranscribeEngine().binaryURL
        }
    }

    var activeModelURL: URL? {
        switch engineBackend {
        case .appleOnDevice: return nil
        case .whisperBlood: return whisperEngine.modelURL
        case .transcribeBlood: return currentTranscribeEngine().modelURL
        }
    }

    var isAppleOnDeviceAvailableForCurrentLanguage: Bool {
        AppleSpeechEngine.supportsOnDevice(for: language)
    }

    var appleSpeechStatusLabel: String {
        if !AppleSpeechEngine.hasUsageDescriptionInMainBundle {
            return "Erfordert gebündelte App (Wortlaut.app)"
        }
        switch AppleSpeechEngine.authorizationStatus() {
        case .denied, .restricted:
            return "Keine Freigabe (Systemeinstellungen → Datenschutz → Spracherkennung)"
        case .authorized, .notDetermined:
            return isAppleOnDeviceAvailableForCurrentLanguage
                ? "Verfügbar (Offline-Sprachpaket bereit)"
                : "Offline-Sprachpaket für \(language.label) fehlt (Systemeinstellungen → Tastatur → Diktat)"
        @unknown default:
            return "Unbekannter Status"
        }
    }

    var missingRequirements: [String] {
        var missing: [String] = []
        switch engineBackend {
        case .appleOnDevice:
            if !AppleSpeechEngine.hasUsageDescriptionInMainBundle {
                missing.append("Apple On-Device erfordert das gebündelte Wortlaut.app. Bitte starten Sie dist/Wortlaut.app oder wechseln Sie unter Integration auf whisper.blood.")
            } else {
                let auth = AppleSpeechEngine.authorizationStatus()
                if auth == .denied || auth == .restricted {
                    missing.append("Keine Freigabe für die Spracherkennung (Systemeinstellungen → Datenschutz & Sicherheit → Spracherkennung).")
                } else if !AppleSpeechEngine.supportsOnDevice(for: language) {
                    missing.append("Offline-Sprachpaket für \(language.label) fehlt. Bitte aktivieren Sie die Diktierfunktion in den Systemeinstellungen (Tastatur → Diktat).")
                }
            }
        case .whisperBlood, .transcribeBlood:
            if let bin = activeBinaryURL, !FileManager.default.isExecutableFile(atPath: bin.path) {
                missing.append("Transkriptions-Programm fehlt unter \(bin.path)")
            }
            if let model = activeModelURL, !FileManager.default.fileExists(atPath: model.path) {
                missing.append("Sprachmodell fehlt unter \(model.path)")
            }
            if !FileManager.default.isExecutableFile(atPath: whisperEngine.ffmpegURL.path) {
                missing.append("ffmpeg fehlt unter \(whisperEngine.ffmpegURL.path)")
            }
        }
        return missing
    }

    private static func isWhisperBloodReady(_ engine: WhisperBloodEngine) -> Bool {
        let fm = FileManager.default
        return fm.isExecutableFile(atPath: engine.binaryURL.path)
            && fm.fileExists(atPath: engine.modelURL.path)
            && fm.isExecutableFile(atPath: engine.ffmpegURL.path)
    }

    init(engine: WhisperBloodEngine = WhisperBloodEngine()) {
        self.whisperEngine = engine
        let defaults = UserDefaults.standard
        let defaultBackend: EngineBackend = Self.isWhisperBloodReady(engine) ? .whisperBlood : .appleOnDevice
        let savedBackend = defaults.string(forKey: "wortlaut.mac.engineBackend")
            .flatMap(EngineBackend.init(rawValue:)) ?? defaultBackend
        let savedPreset = defaults.string(forKey: "wortlaut.mac.transcribeModelPreset")
            .flatMap(TranscribeBloodModelPreset.init(rawValue:)) ?? .cohereNano
        self.engineBackend = savedBackend
        self.transcribeModelPreset = savedPreset

        let initialEngine: any TranscriptionEngine
        switch savedBackend {
        case .appleOnDevice:
            initialEngine = self.appleSpeechEngine
        case .whisperBlood:
            initialEngine = engine
        case .transcribeBlood:
            initialEngine = TranscribeBloodEngine(
                modelURL: TranscribeBloodEngine.defaultModelURL(for: savedPreset),
                ffmpegURL: engine.ffmpegURL
            )
        }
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

        if defaults.object(forKey: Self.macVocabICloudSyncKey) != nil {
            self.isVocabularyICloudSyncEnabled = defaults.bool(forKey: Self.macVocabICloudSyncKey)
        } else {
            self.isVocabularyICloudSyncEnabled = false
        }
        if defaults.object(forKey: Self.macHistoryICloudSyncKey) != nil {
            self.isHistoryICloudSyncEnabled = defaults.bool(forKey: Self.macHistoryICloudSyncKey)
        } else {
            self.isHistoryICloudSyncEnabled = false
        }
        if defaults.object(forKey: Self.macMeetingDiarizationKey) != nil {
            self.isSpeakerDiarizationEnabled = defaults.bool(forKey: Self.macMeetingDiarizationKey)
        } else {
            self.isSpeakerDiarizationEnabled = false
        }

        if defaults.data(forKey: Self.macVocabAccountTokenKey) == nil,
           let legacyToken = defaults.data(forKey: "wortlaut.mac.icloudAccountToken") {
            defaults.set(legacyToken, forKey: Self.macVocabAccountTokenKey)
            defaults.removeObject(forKey: "wortlaut.mac.icloudAccountToken")
        }

        loadHistory()

        // Beobachter immer registrieren, sobald das KVS-Entitlement vorhanden ist –
        // auch wenn iCloud beim Start noch abgemeldet ist und erst später angemeldet wird.
        if VocabularyKVSSync.hasKVSEntitlementInCurrentProcess() {
            observeICloudKVSSync()
            observeAppActivation()
            observeICloudIdentityChanges()
            syncVocabularyWithICloudIfAvailable()
            syncHistoryWithICloudIfAvailable()
        } else {
            vocabularyICloudStatusLabel = "Nur lokal (nicht signiert)"
            historyICloudStatusLabel = "Nur lokal (nicht signiert)"
        }
    }

    deinit {
        if let observer = kvsObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = activeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = identityObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func setAutoCopyRecording(_ value: Bool) {
        autoCopyRecording = value
        UserDefaults.standard.set(value, forKey: "wortlaut.autoCopyRecording")
    }

    func setSpeakerDiarizationEnabled(_ value: Bool) {
        let wasEnabled = isSpeakerDiarizationEnabled
        isSpeakerDiarizationEnabled = value
        UserDefaults.standard.set(value, forKey: Self.macMeetingDiarizationKey)
        if value && !wasEnabled {
            meetingConsentConfirmed = false
        }
    }

    var isSpeakerDiarizationSupportedForCurrentEngine: Bool {
        engineBackend.supportsTimestampsAndDiarization && SpeakerDiarizer.areBundledModelsAvailable()
    }

    func setEngineBackend(_ backend: EngineBackend) {
        let previous = engineBackend
        engineBackend = backend
        UserDefaults.standard.set(backend.rawValue, forKey: "wortlaut.mac.engineBackend")
        if backend.supportsTimestampsAndDiarization && !previous.supportsTimestampsAndDiarization && isSpeakerDiarizationEnabled {
            // Beim Wechsel zu einer Engine mit Zeitstempeln wird die Sprechertrennung wieder wirksam -> Einwilligung neu bestätigen lassen.
            meetingConsentConfirmed = false
        }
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
        case .appleOnDevice:
            activeEngineProxy.set(appleSpeechEngine)
        case .whisperBlood:
            activeEngineProxy.set(whisperEngine)
        case .transcribeBlood:
            activeEngineProxy.set(currentTranscribeEngine())
        }
    }

    // MARK: - Live-Mikrofon-Aufnahme

    func toggleRecording() {
        if recordingMode == .meeting || meetingPhase != .idle {
            switch meetingPhase {
            case .recording:
                finishMeetingRecordingAndTranscribe()
            case .idle:
                if meetingConsentConfirmed {
                    startMeetingRecording()
                } else {
                    selectedSection = .transcribe
                    errorMessage = MeetingRecordingError.consentRequired.localizedDescription
                    NSApp.activate(ignoringOtherApps: true)
                }
            case .paused:
                selectedSection = .transcribe
                NSApp.activate(ignoringOtherApps: true)
            case .starting, .resuming:
                break
            }
            return
        }
        if isRecording {
            stopAndTranscribeRecording()
        } else if !isStartingRecording {
            startRecording()
        }
    }

    private func ensureEngineReadyBeforeRecording() async throws {
        guard engineBackend == .appleOnDevice else { return }
        guard AppleSpeechEngine.hasUsageDescriptionInMainBundle else {
            throw TranscriptionError.engineFailed(
                "Apple On-Device erfordert die gebündelte App (Wortlaut.app). Bitte über dist/Wortlaut.app starten oder unter Integration auf whisper.blood wechseln."
            )
        }
        let granted = await appleSpeechEngine.ensureAuthorization()
        try Task.checkCancellation()
        guard granted else {
            throw TranscriptionError.speechPermissionDenied
        }
        let targetLocale = AppleSpeechEngine.locale(for: language)
        guard AppleSpeechEngine.supportsOnDevice(for: language) else {
            throw TranscriptionError.onDeviceRecognitionUnavailable(targetLocale.identifier)
        }
    }

    func startRecording() {
        guard !isAnyRecordingBusy, !isTranscribing else { return }
        errorMessage = nil
        isStartingRecording = true

        recordingStartTask?.cancel()
        recordingStartTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isStartingRecording = false }
            do {
                try await self.ensureEngineReadyBeforeRecording()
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

    // MARK: - Besprechungs- & Begehungs-Modus (Mac)

    private func syncMeetingStateFromRecorder() {
        meetingPhase = meetingRecorder.phase
        meetingMarkers = meetingRecorder.markers
        meetingElapsedSeconds = Int(meetingRecorder.elapsedSeconds)
    }

    func startMeetingRecording() {
        guard !isAnyRecordingBusy, !isTranscribing else { return }
        guard meetingConsentConfirmed else {
            errorMessage = MeetingRecordingError.consentRequired.localizedDescription
            return
        }
        errorMessage = nil
        meetingStatusMessage = nil
        meetingOperationID &+= 1
        let opID = meetingOperationID
        let diarizationFlag = isSpeakerDiarizationEnabled && isSpeakerDiarizationSupportedForCurrentEngine
        meetingPhase = .starting

        meetingActionTask?.cancel()
        meetingActionTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.ensureEngineReadyBeforeRecording()
                try await self.meetingRecorder.startSession(
                    consentConfirmed: true,
                    enableSpeakerDiarization: diarizationFlag
                )
                guard self.meetingOperationID == opID, !Task.isCancelled else {
                    self.meetingRecorder.cancelSession()
                    return
                }
                self.meetingConsentConfirmed = false
                self.syncMeetingStateFromRecorder()
                self.startMeetingTimer()
            } catch is CancellationError {
                if self.meetingOperationID == opID {
                    self.syncMeetingStateFromRecorder()
                }
            } catch {
                if self.meetingOperationID == opID {
                    self.syncMeetingStateFromRecorder()
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func addMeetingMarker() {
        guard !meetingPhase.isTransitioning, meetingPhase != .idle else { return }
        errorMessage = nil
        do {
            _ = try meetingRecorder.addMarker()
            syncMeetingStateFromRecorder()
        } catch {
            syncMeetingStateFromRecorder()
            errorMessage = error.localizedDescription
        }
    }

    func resumeMeetingRecording() {
        guard case .paused(let previousReason) = meetingPhase else { return }
        errorMessage = nil
        meetingOperationID &+= 1
        let opID = meetingOperationID
        meetingPhase = .resuming(previousReason: previousReason)

        meetingActionTask?.cancel()
        meetingActionTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.meetingRecorder.resumeSession()
                guard self.meetingOperationID == opID, !Task.isCancelled else { return }
                self.syncMeetingStateFromRecorder()
                self.startMeetingTimer()
            } catch is CancellationError {
                if self.meetingOperationID == opID {
                    self.syncMeetingStateFromRecorder()
                }
            } catch {
                if self.meetingOperationID == opID {
                    self.syncMeetingStateFromRecorder()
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
            enqueueMeetingSession(session)
        } catch {
            syncMeetingStateFromRecorder()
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
    }

    private func startMeetingTimer() {
        stopMeetingTimer()
        meetingTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled, let self, self.meetingPhase == .recording else { break }
                do {
                    _ = try self.meetingRecorder.tickAndRotateIfNeeded()
                    self.syncMeetingStateFromRecorder()
                    if self.meetingPhase != .recording { break }
                } catch {
                    self.syncMeetingStateFromRecorder()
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
        guard let idx = history.firstIndex(where: { $0.id == resultID }),
              var proto = history[idx].meetingProtocol else {
            return
        }
        let updatedMarkdown = proto.renameSection(
            id: sectionID,
            to: newTitle,
            updatingMarkdown: history[idx].text
        )
        history[idx].meetingProtocol = proto
        history[idx].text = updatedMarkdown
        historySyncState.upsert(history[idx])
        scheduleHistorySave()
    }

    func renameMeetingSpeaker(resultID: UUID, speakerID: String, newName: String) {
        guard let idx = history.firstIndex(where: { $0.id == resultID }),
              var proto = history[idx].meetingProtocol else {
            return
        }
        let updatedMarkdown = proto.renameSpeaker(
            id: speakerID,
            to: newName,
            updatingMarkdown: history[idx].text
        )
        history[idx].meetingProtocol = proto
        history[idx].text = updatedMarkdown
        historySyncState.upsert(history[idx])
        scheduleHistorySave()
    }

    private func enqueueMeetingSession(_ session: CompletedMeetingSession) {
        pendingMeetings.append(session)
        if !isTranscribing {
            processNextQueuedFile()
        }
    }

    private func storeFailedMeetingSession(_ session: CompletedMeetingSession) {
        guard !failedMeetingSessions.contains(where: { $0.id == session.id }) else { return }
        failedMeetingSessions.insert(session, at: 0)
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

    func retryFailedQuickRecording(id: UUID) {
        guard let idx = failedQuickRecordings.firstIndex(where: { $0.id == id }) else { return }
        let rec = failedQuickRecordings.remove(at: idx)
        errorMessage = nil
        enqueueFile(rec.wavURL, removeParentAfterward: true, autoCopyResult: rec.autoCopy)
    }

    func discardFailedQuickRecording(id: UUID) {
        guard let idx = failedQuickRecordings.firstIndex(where: { $0.id == id }) else { return }
        let rec = failedQuickRecordings.remove(at: idx)
        try? FileManager.default.removeItem(at: rec.wavURL.deletingLastPathComponent())
    }

    private func storeFailedQuickRecording(wavURL: URL, autoCopy: Bool) {
        // Aufnahmen niemals ungefragt verwerfen – Nutzer entscheidet selbst über Wiederholen oder Verwerfen.
        failedQuickRecordings.append(
            FailedQuickRecording(id: UUID(), wavURL: wavURL, createdAt: Date(), autoCopy: autoCopy)
        )
    }

    private func processNextQueuedFile() {
        guard !isTranscribing else { return }
        if pendingQueue.isEmpty && !pendingMeetings.isEmpty {
            let session = pendingMeetings.removeFirst()
            processMeetingSession(session)
            return
        }
        guard !pendingQueue.isEmpty else { return }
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
            do {
                var result = try await engine.transcribe(req, vocabulary: currentVocab)
                guard !Task.isCancelled, let self else {
                    if next.removeParent {
                        try? FileManager.default.removeItem(at: next.url.deletingLastPathComponent())
                    }
                    return
                }
                if next.removeParent {
                    result.sourceName = TranscriptionResult.recordingDisplayTitle(for: result.createdAt)
                }
                self.activeTranscriptionTasks.removeValue(forKey: taskID)
                if !self.isAnyRecordingBusy {
                    self.recordingMode = .quickDictation
                }
                let savedIDs = self.recordCompletedResult(result, selectIfNew: true)
                if next.removeParent {
                    if savedIDs.contains(result.id) {
                        try? FileManager.default.removeItem(at: next.url.deletingLastPathComponent())
                    } else {
                        self.storeFailedQuickRecording(wavURL: next.url, autoCopy: next.autoCopy)
                    }
                }
                self.isTranscribing = false
                self.activeFileName = nil
                if next.autoCopy {
                    self.copyToPasteboard(result.text)
                    self.markAutoCopied(result.id)
                }
                self.processNextQueuedFile()
            } catch is CancellationError {
                if next.removeParent {
                    try? FileManager.default.removeItem(at: next.url.deletingLastPathComponent())
                }
                guard let self else { return }
                self.activeTranscriptionTasks.removeValue(forKey: taskID)
                self.isTranscribing = false
                self.activeFileName = nil
            } catch {
                guard let self else { return }
                self.activeTranscriptionTasks.removeValue(forKey: taskID)
                if next.removeParent {
                    // Aufnahme-WAV bei Fehler behalten, damit kein Diktat verloren geht.
                    self.storeFailedQuickRecording(wavURL: next.url, autoCopy: next.autoCopy)
                }
                self.errorMessage = error.localizedDescription
                self.isTranscribing = false
                self.activeFileName = nil
                self.processNextQueuedFile()
            }
        }
        activeTranscriptionTasks[taskID] = task
    }

    private func processMeetingSession(_ session: CompletedMeetingSession) {
        errorMessage = nil
        isTranscribing = true
        meetingProgressCurrent = 1
        meetingProgressTotal = max(1, session.chunks.count)
        activeFileName = MeetingProtocol.defaultDisplayTitle(for: session.startedAt)

        let chosenLanguage = language
        let currentVocab = vocabulary
        let chosenBackend = engineBackend
        let appleEngine = self.appleSpeechEngine
        let engine = self.activeEngineProxy
        let taskID = UUID()

        let task = Task { [weak self] in
            let overallStart = Date()
            var transcribedChunks: [TranscribedMeetingChunk] = []
            var detectedLang = chosenLanguage.rawValue
            var hadNonEmptySpeech = false

            do {
                for (index, chunk) in session.chunks.enumerated() {
                    guard !Task.isCancelled, let self else { return }
                    self.meetingProgressCurrent = index + 1
                    self.meetingProgressTotal = session.chunks.count

                    do {
                        switch chosenBackend {
                        case .appleOnDevice:
                            // Apple On-Device liefert direkte Wort-Zeitstempel für Pausen-Absätze & Sprechertrennung.
                            let req = TranscriptionRequest(
                                audioURL: chunk.fileURL,
                                language: chosenLanguage,
                                format: .text,
                                translateToEnglish: false
                            )
                            let output = try await appleEngine.transcribeWithSegments(req, vocabulary: currentVocab)
                            detectedLang = output.detectedLanguage
                            hadNonEmptySpeech = true
                            transcribedChunks.append(
                                TranscribedMeetingChunk(
                                    offsetSeconds: chunk.offsetSeconds,
                                    durationSeconds: chunk.durationSeconds,
                                    text: output.segments.isEmpty ? output.text : "",
                                    segments: output.segments
                                )
                            )
                        case .whisperBlood:
                            // whisper_blood liefert mit `.srt` exakte Zeitsegmente für Pausen-Absatztrennung innerhalb jedes Chunks.
                            let req = TranscriptionRequest(
                                audioURL: chunk.fileURL,
                                language: chosenLanguage,
                                format: .srt,
                                translateToEnglish: false
                            )
                            let chunkResult = try await engine.transcribe(req, vocabulary: currentVocab)
                            detectedLang = chunkResult.detectedLanguage
                            hadNonEmptySpeech = true
                            let parsedSegments = MeetingTranscriptFormatter.parseSRTSegments(from: chunkResult.text)
                            transcribedChunks.append(
                                TranscribedMeetingChunk(
                                    offsetSeconds: chunk.offsetSeconds,
                                    durationSeconds: chunk.durationSeconds,
                                    text: parsedSegments.isEmpty ? chunkResult.text : "",
                                    segments: parsedSegments
                                )
                            )
                        case .transcribeBlood:
                            let req = TranscriptionRequest(
                                audioURL: chunk.fileURL,
                                language: chosenLanguage,
                                format: .text,
                                translateToEnglish: false
                            )
                            let chunkResult = try await engine.transcribe(req, vocabulary: currentVocab)
                            detectedLang = chunkResult.detectedLanguage
                            hadNonEmptySpeech = true
                            transcribedChunks.append(
                                TranscribedMeetingChunk(
                                    offsetSeconds: chunk.offsetSeconds,
                                    durationSeconds: chunk.durationSeconds,
                                    text: chunkResult.text,
                                    segments: []
                                )
                            )
                        }
                    } catch TranscriptionError.emptyOutput {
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

                guard !Task.isCancelled, let self else { return }
                guard hadNonEmptySpeech else {
                    throw TranscriptionError.emptyOutput
                }

                var diarizationResult = DiarizationResult(speakers: [], turns: [])
                var fallbackNotice: String?
                if session.enableSpeakerDiarization && chosenBackend.supportsTimestampsAndDiarization {
                    self.isDiarizingMeeting = true
                    do {
                        diarizationResult = try await self.speakerDiarizer.diarize(chunks: session.chunks)
                    } catch is CancellationError {
                        self.isDiarizingMeeting = false
                        throw CancellationError()
                    } catch {
                        fallbackNotice = "Sprechertrennung konnte nicht angewendet werden – Protokoll ohne Sprecher-Zuordnung erstellt."
                    }
                    self.isDiarizingMeeting = false
                }

                guard !Task.isCancelled else { return }

                let sections = MeetingTranscriptFormatter.buildSections(
                    chunks: transcribedChunks,
                    markers: session.markers,
                    vocabulary: currentVocab,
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

                self.activeTranscriptionTasks.removeValue(forKey: taskID)
                if !self.isAnyRecordingBusy {
                    self.recordingMode = .meeting
                }
                // WAV-Chunks erst löschen, wenn exakt dieses Protokoll (`result.id`) nachweislich lokal gespeichert wurde.
                let savedIDs = self.recordCompletedResult(result, selectIfNew: true)
                if savedIDs.contains(result.id) {
                    session.cleanupDirectory()
                } else {
                    self.storeFailedMeetingSession(session)
                }
                self.meetingStatusMessage = fallbackNotice
                self.isTranscribing = false
                self.isDiarizingMeeting = false
                self.activeFileName = nil
                self.meetingProgressCurrent = 0
                self.meetingProgressTotal = 0
                self.processNextQueuedFile()
            } catch is CancellationError {
                guard let self else { return }
                self.activeTranscriptionTasks.removeValue(forKey: taskID)
                self.storeFailedMeetingSession(session)
                self.isTranscribing = false
                self.isDiarizingMeeting = false
                self.activeFileName = nil
                self.meetingProgressCurrent = 0
                self.meetingProgressTotal = 0
            } catch {
                guard let self else { return }
                self.activeTranscriptionTasks.removeValue(forKey: taskID)
                self.storeFailedMeetingSession(session)
                self.errorMessage = error.localizedDescription
                self.isTranscribing = false
                self.isDiarizingMeeting = false
                self.activeFileName = nil
                self.meetingProgressCurrent = 0
                self.meetingProgressTotal = 0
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

    // MARK: - Inline-Korrektur, Verlauf & 1-Tipp-Lernen

    @discardableResult
    private func recordCompletedResult(_ result: TranscriptionResult, selectIfNew: Bool) -> Set<UUID> {
        historySyncState.upsert(result)
        historySyncState.trimLocalEntries(maxEntries: TranscriptHistoryStore.defaultMaxEntries)
        originalTextByResultID[result.id] = result.text
        applyHistoryStateToUI(selectNewestIfAdded: selectIfNew)
        if selectIfNew {
            selectedResultID = result.id
            recomputeLearnedSuggestions(for: result.id)
        }
        return persistHistoryNow()
    }

    func loadHistory() {
        historyLoadError = nil
        do {
            historySyncState = try historyStore.loadState()
            applyHistoryStateToUI(selectNewestIfAdded: false)
        } catch {
            historyLoadError = "Gespeicherter Verlauf konnte nicht geladen werden (\(error.localizedDescription)). Speichern ist pausiert, bis der Verlauf erneut geladen oder gesichert und neu angelegt wird."
        }
    }

    func backupAndResetCorruptHistory() {
        errorMessage = nil
        do {
            let suffix = "sicherung-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6))"
            try historyStore.backupAndPrepareReset(suffix: suffix)
            historyLoadError = nil
            try historyStore.saveState(historySyncState)
            hasPendingHistorySave = false
            syncHistoryWithICloudIfAvailable()
        } catch {
            errorMessage = "Verlaufsdatei konnte nicht gesichert werden: \(error.localizedDescription)"
        }
    }

    private func applyHistoryStateToUI(selectNewestIfAdded: Bool) {
        let previousIDs = Set(history.map(\.id))
        let ordered = historySyncState.orderedResults(maxEntries: TranscriptHistoryStore.defaultMaxEntries)
        history = ordered

        let validIDs = Set(ordered.map(\.id))
        originalTextByResultID = originalTextByResultID.filter { validIDs.contains($0.key) }
        dismissedSuggestionIDsByResult = dismissedSuggestionIDsByResult.filter { validIDs.contains($0.key) }
        for item in ordered where originalTextByResultID[item.id] == nil {
            originalTextByResultID[item.id] = item.text
        }

        let visible = visibleHistory
        let visibleIDs = Set(visible.map(\.id))
        if selectNewestIfAdded, let newest = visible.first, !previousIDs.contains(newest.id) {
            selectedResultID = newest.id
            recomputeLearnedSuggestions(for: newest.id)
        } else if let current = selectedResultID, visibleIDs.contains(current) {
            recomputeLearnedSuggestions(for: current)
        } else if let first = visible.first {
            selectedResultID = first.id
            recomputeLearnedSuggestions(for: first.id)
        } else {
            selectedResultID = nil
            pendingLearnedSuggestions = []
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
        syncHistoryWithICloudIfAvailable()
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
        guard history.contains(where: { $0.id == id }) else { return }
        historySyncState.delete(id: id)
        applyHistoryStateToUI(selectNewestIfAdded: false)
        persistHistoryNow()
    }

    func clearHistory(for mode: RecordingMode? = nil) {
        let targets: [TranscriptionResult]
        if let mode {
            targets = history.filter { mode == .meeting ? $0.isMeetingProtocol : !$0.isMeetingProtocol }
        } else {
            targets = history
        }
        guard !targets.isEmpty else { return }
        if mode == nil {
            historySyncState.clearAll()
        } else {
            for item in targets {
                historySyncState.delete(id: item.id)
            }
        }
        pendingLearnedSuggestions = []
        applyHistoryStateToUI(selectNewestIfAdded: false)
        persistHistoryNow()
    }

    func updateTranscriptText(for resultID: UUID, newText: String) {
        guard let idx = history.firstIndex(where: { $0.id == resultID }) else { return }
        guard history[idx].text != newText else { return }
        if originalTextByResultID[resultID] == nil {
            originalTextByResultID[resultID] = history[idx].text
        }
        history[idx].text = newText
        historySyncState.upsert(history[idx])
        scheduleHistorySave()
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
              let current = visibleHistory.first(where: { $0.id == resultID }),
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

    // MARK: - Wörterbuch & iCloud-KVS-Sync (Mac ↔ iPhone)

    var hasICloudKVSEntitlement: Bool {
        VocabularyKVSSync.hasKVSEntitlementInCurrentProcess()
    }

    func setVocabularyICloudSyncEnabled(_ enabled: Bool) {
        if enabled && vocabularyLocation == .iCloudDrive {
            // Niemals entschlüsselte E2E-Daten zurück in einen unverschlüsselten iCloud-Drive-Ordner schreiben:
            // Für E2E-Abgleich automatisch auf lokalen Speicherort wechseln.
            setVocabularyLocation(.local)
            guard vocabularyLocation == .local else {
                isVocabularyICloudSyncEnabled = false
                UserDefaults.standard.set(false, forKey: Self.macVocabICloudSyncKey)
                return
            }
        }
        isVocabularyICloudSyncEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.macVocabICloudSyncKey)
        if !enabled {
            vocabAccountChangePending = false
            vocabularyICloudStatusLabel = "Deaktiviert (nur lokal)"
        } else {
            syncVocabularyWithICloudIfAvailable()
        }
    }

    func setHistoryICloudSyncEnabled(_ enabled: Bool) {
        isHistoryICloudSyncEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.macHistoryICloudSyncKey)
        if !enabled {
            historyAccountChangePending = false
            historyICloudStatusLabel = "Deaktiviert (nur lokal)"
        } else {
            syncHistoryWithICloudIfAvailable()
        }
    }

    func adoptCurrentICloudAccountForVocabulary() {
        if let token = VocabularyKVSSync.currentAccountTokenData() {
            UserDefaults.standard.set(token, forKey: Self.macVocabAccountTokenKey)
        }
        vocabAccountChangePending = false
        isVocabularyICloudSyncEnabled = true
        UserDefaults.standard.set(true, forKey: Self.macVocabICloudSyncKey)
        syncVocabularyWithICloudIfAvailable()
    }

    func keepVocabularyLocalOnly() {
        setVocabularyICloudSyncEnabled(false)
    }

    func adoptCurrentICloudAccountForHistory() {
        if let token = VocabularyKVSSync.currentAccountTokenData() {
            UserDefaults.standard.set(token, forKey: Self.macHistoryAccountTokenKey)
        }
        historyAccountChangePending = false
        isHistoryICloudSyncEnabled = true
        UserDefaults.standard.set(true, forKey: Self.macHistoryICloudSyncKey)
        syncHistoryWithICloudIfAvailable()
    }

    func keepHistoryLocalOnly() {
        setHistoryICloudSyncEnabled(false)
    }

    private func observeAppActivation() {
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncVocabularyWithICloudIfAvailable()
                self.syncHistoryWithICloudIfAvailable()
            }
        }
    }

    private func observeICloudIdentityChanges() {
        identityObserver = NotificationCenter.default.addObserver(
            forName: .NSUbiquityIdentityDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleMacICloudAccountChanged()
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
                    self.vocabularyICloudStatusLabel = "Lokal (iCloud-Limit erreicht)"
                    self.historyICloudStatusLabel = "Lokal (iCloud-Limit erreicht)"
                    return
                }
                if reason == NSUbiquitousKeyValueStoreAccountChange {
                    self.handleMacICloudAccountChanged()
                    return
                }
                self.syncVocabularyWithICloudIfAvailable()
                self.syncHistoryWithICloudIfAvailable()
            }
        }
    }

    private func handleMacICloudAccountChanged() {
        let current = VocabularyKVSSync.currentAccountTokenData()
        if current == nil {
            vocabAccountChangePending = false
            historyAccountChangePending = false
            vocabularyICloudStatusLabel = isVocabularyICloudSyncEnabled ? "Lokal (iCloud abgemeldet)" : "Deaktiviert (nur lokal)"
            historyICloudStatusLabel = isHistoryICloudSyncEnabled ? "Lokal (iCloud abgemeldet)" : "Deaktiviert (nur lokal)"
            return
        }
        if let savedVocab = UserDefaults.standard.data(forKey: Self.macVocabAccountTokenKey),
           savedVocab != current {
            vocabAccountChangePending = true
            vocabularyICloudStatusLabel = "iCloud-Konto gewechselt (pausiert)"
        } else {
            vocabAccountChangePending = false
            syncVocabularyWithICloudIfAvailable()
        }
        if let savedHistory = UserDefaults.standard.data(forKey: Self.macHistoryAccountTokenKey),
           savedHistory != current {
            historyAccountChangePending = true
            historyICloudStatusLabel = "iCloud-Konto gewechselt (pausiert)"
        } else {
            historyAccountChangePending = false
            syncHistoryWithICloudIfAvailable()
        }
    }

    private func checkMacVocabAccountMismatch() -> Bool {
        guard let current = VocabularyKVSSync.currentAccountTokenData() else { return false }
        if let saved = UserDefaults.standard.data(forKey: Self.macVocabAccountTokenKey) {
            if saved != current {
                vocabAccountChangePending = true
                vocabularyICloudStatusLabel = "iCloud-Konto gewechselt (pausiert)"
                return true
            }
        } else {
            UserDefaults.standard.set(current, forKey: Self.macVocabAccountTokenKey)
        }
        return false
    }

    private func checkMacHistoryAccountMismatch() -> Bool {
        guard let current = VocabularyKVSSync.currentAccountTokenData() else { return false }
        if let saved = UserDefaults.standard.data(forKey: Self.macHistoryAccountTokenKey) {
            if saved != current {
                historyAccountChangePending = true
                historyICloudStatusLabel = "iCloud-Konto gewechselt (pausiert)"
                return true
            }
        } else {
            UserDefaults.standard.set(current, forKey: Self.macHistoryAccountTokenKey)
        }
        return false
    }

    func syncVocabularyWithICloudIfAvailable() {
        guard vocabularyLoadError == nil else { return }
        guard isVocabularyICloudSyncEnabled else {
            vocabularyICloudStatusLabel = "Deaktiviert (nur lokal)"
            return
        }
        // Fail-Closed: E2E-Abgleich niemals mit unverschlüsseltem iCloud-Drive-Ordner mischen.
        guard vocabularyLocation == .local else {
            vocabularyICloudStatusLabel = "Deaktiviert (iCloud-Drive-Ordner aktiv)"
            return
        }
        guard VocabularyKVSSync.hasKVSEntitlementInCurrentProcess() else {
            vocabularyICloudStatusLabel = "Nur lokal (nicht signiert)"
            return
        }
        guard VocabularyKVSSync.isAvailableInCurrentProcess() else {
            vocabularyICloudStatusLabel = "Lokal (iCloud nicht angemeldet)"
            return
        }
        guard !checkMacVocabAccountMismatch() else { return }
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
            if outcome.shouldScrubLegacyKey {
                kvsSync.scrubLegacyPlaintextKey()
            }
            if let token = VocabularyKVSSync.currentAccountTokenData() {
                UserDefaults.standard.set(token, forKey: Self.macVocabAccountTokenKey)
            }
            vocabularyICloudStatusLabel = "Aktiv (Ende-zu-Ende)"
        } catch SyncCryptoError.waitingForKey {
            vocabularyICloudStatusLabel = "Warte auf Schlüssel (iCloud-Schlüsselbund)"
        } catch SyncCryptoError.keychainUnavailable {
            vocabularyICloudStatusLabel = "iCloud-Schlüsselbund aktivieren"
        } catch SyncCryptoError.decryptionFailed, SyncCryptoError.invalidEnvelope {
            vocabularyICloudStatusLabel = "Lokal (iCloud-Daten nicht verifizierbar)"
        } catch VocabularySyncError.payloadTooLarge(let limitKB) {
            vocabularyICloudStatusLabel = "Lokal (iCloud-Limit \(limitKB) KB erreicht)"
        } catch VocabularySyncError.unsupportedSchemaVersion {
            vocabularyICloudStatusLabel = "Lokal (App-Update nötig)"
        } catch VocabularySyncError.corruptRemoteData {
            vocabularyICloudStatusLabel = "Lokal (iCloud-Daten unlesbar)"
        } catch {
            vocabularyICloudStatusLabel = "Lokal (Abgleich ausstehend)"
        }
    }

    func syncHistoryWithICloudIfAvailable() {
        guard historyLoadError == nil else { return }
        guard isHistoryICloudSyncEnabled else {
            historyICloudStatusLabel = "Deaktiviert (nur lokal)"
            return
        }
        guard VocabularyKVSSync.hasKVSEntitlementInCurrentProcess() else {
            historyICloudStatusLabel = "Nur lokal (nicht signiert)"
            return
        }
        guard VocabularyKVSSync.isAvailableInCurrentProcess() else {
            historyICloudStatusLabel = "Lokal (iCloud nicht angemeldet)"
            return
        }
        guard !checkMacHistoryAccountMismatch() else { return }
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
            if let token = VocabularyKVSSync.currentAccountTokenData() {
                UserDefaults.standard.set(token, forKey: Self.macHistoryAccountTokenKey)
            }
            historyICloudStatusLabel = "Aktiv (Ende-zu-Ende)"
        } catch SyncCryptoError.waitingForKey {
            historyICloudStatusLabel = "Warte auf Schlüssel (iCloud-Schlüsselbund)"
        } catch SyncCryptoError.keychainUnavailable {
            historyICloudStatusLabel = "iCloud-Schlüsselbund aktivieren"
        } catch SyncCryptoError.decryptionFailed, SyncCryptoError.invalidEnvelope {
            historyICloudStatusLabel = "Lokal (iCloud-Daten nicht verifizierbar)"
        } catch TranscriptHistoryError.fileTooLarge(let limitKB) {
            historyICloudStatusLabel = "Lokal (iCloud-Limit \(limitKB) KB erreicht)"
        } catch TranscriptHistoryError.unsupportedSchemaVersion {
            historyICloudStatusLabel = "Lokal (App-Update nötig)"
        } catch TranscriptHistoryError.corruptData {
            historyICloudStatusLabel = "Lokal (iCloud-Daten unlesbar)"
        } catch {
            historyICloudStatusLabel = "Lokal (Abgleich ausstehend)"
        }
    }

    private func mutateAndPersistVocabulary(_ mutation: (inout VocabularySyncState) -> Void) throws {
        var nextState = try VocabularyKVSSync.loadLocalState(vocabularyURL: vocabularyURL)
        mutation(&nextState)
        try VocabularyKVSSync.saveLocalState(nextState, vocabularyURL: vocabularyURL)
        vocabularySyncState = nextState
        vocabulary = nextState.vocabulary
        syncVocabularyWithICloudIfAvailable()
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

        if newLocation == .iCloudDrive && isVocabularyICloudSyncEnabled {
            vocabularyErrorMessage = "Bitte deaktivieren Sie zuerst den Ende-zu-Ende-iCloud-Abgleich, bevor Sie auf einen unverschlüsselten iCloud-Drive-Ordner wechseln."
            return
        }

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
            syncVocabularyWithICloudIfAvailable()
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
                    _ = self?.recordCompletedResult(result, selectIfNew: self?.selectedResultID == nil)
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
        flushPendingHistorySave()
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
