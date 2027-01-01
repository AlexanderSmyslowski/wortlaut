import AVFoundation
import Darwin
import Foundation

public enum MeetingRecordingError: LocalizedError, Sendable {
    case consentRequired
    case permissionDenied
    case alreadyActive
    case notActive
    case maxDurationReached(minutes: Int)
    case recorderInitFailed(String)
    case emptyRecording

    public var errorDescription: String? {
        switch self {
        case .consentRequired:
            return "Bitte bestätigen Sie vor dem Start, dass alle Anwesenden mit der lokalen Aufnahme einverstanden sind."
        case .permissionDenied:
            return "Kein Mikrofonzugriff. Bitte erlauben Sie Wortlaut den Mikrofonzugriff in den Systemeinstellungen."
        case .alreadyActive:
            return "Es läuft bereits eine Besprechungsaufnahme."
        case .notActive:
            return "Es ist aktuell keine Besprechungsaufnahme aktiv."
        case .maxDurationReached(let minutes):
            return "Die maximale Aufnahmedauer von \(minutes) Minuten wurde erreicht. Alle bisherigen Abschnitte wurden gesichert."
        case .recorderInitFailed(let detail):
            return "Besprechungsaufnahme konnte nicht gestartet werden: \(detail)"
        case .emptyRecording:
            return "Die Besprechungsaufnahme ist leer oder zu kurz."
        }
    }
}

/// Einzelner sicher auf Platte geschriebener 16-kHz-WAV-Abschnitt einer Besprechungsaufnahme.
public struct RecordedAudioChunk: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public let fileURL: URL
    public let offsetSeconds: TimeInterval
    public let durationSeconds: TimeInterval

    public init(
        id: UUID = UUID(),
        fileURL: URL,
        offsetSeconds: TimeInterval,
        durationSeconds: TimeInterval
    ) {
        self.id = id
        self.fileURL = fileURL
        self.offsetSeconds = max(0, offsetSeconds)
        self.durationSeconds = max(0, durationSeconds)
    }
}

/// Abgeschlossene, vollständig auf Platte gesicherte Besprechungsaufnahme bereit zur Offline-Transkription.
public struct CompletedMeetingSession: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let directoryURL: URL
    public let startedAt: Date
    public let totalDurationSeconds: TimeInterval
    public let consentConfirmed: Bool
    public let enableSpeakerDiarization: Bool
    public let chunks: [RecordedAudioChunk]
    public let markers: [MeetingMarker]

    public init(
        id: UUID,
        directoryURL: URL,
        startedAt: Date,
        totalDurationSeconds: TimeInterval,
        consentConfirmed: Bool,
        enableSpeakerDiarization: Bool = false,
        chunks: [RecordedAudioChunk],
        markers: [MeetingMarker]
    ) {
        self.id = id
        self.directoryURL = directoryURL
        self.startedAt = startedAt
        self.totalDurationSeconds = max(0, totalDurationSeconds)
        self.consentConfirmed = consentConfirmed
        self.enableSpeakerDiarization = enableSpeakerDiarization
        self.chunks = chunks
        self.markers = markers
    }

    /// Entfernt den temporären Session-Audio-Ordner nach abgeschlossener Transkription (mit Symlink-Schutz).
    public func cleanupDirectory() {
        var st = stat()
        guard lstat(directoryURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
            return
        }
        try? FileManager.default.removeItem(at: directoryURL)
    }
}

/// Zustand der segmentierten Besprechungsaufnahme (eindeutiges Enum statt widersprüchlicher Booleans).
public enum MeetingRecorderPhase: Equatable, Sendable {
    case idle
    case starting
    case resuming(previousReason: String)
    case recording
    case paused(reason: String)

    public var isTransitioning: Bool {
        switch self {
        case .starting, .resuming:
            return true
        case .idle, .recording, .paused:
            return false
        }
    }
}

/// Segmentierter 16-kHz-Mono-PCM-WAV-Recorder für längere Besprechungen und Begehungen (15–60 Min.).
/// Schneidet automatisch in ~90-Sekunden-Chunks und bei jeder Abschnittsmarke, schützt gegen RAM-Spitzen
/// und sichert bei Audio-Unterbrechungen (Anruf/Wecker/Hintergrund) alle bisherigen Abschnitte verlustfrei auf Platte.
@MainActor
public final class SegmentedAudioRecorder {
    public static let defaultChunkDurationSeconds: TimeInterval = 90
    public static let maxRecordingDurationSeconds: TimeInterval = 90 * 60
    public static let maxChunkCount = 120

    public private(set) var phase: MeetingRecorderPhase = .idle
    public private(set) var markers: [MeetingMarker] = []

    private let baseDirectoryURL: URL?
    private let chunkDurationSeconds: TimeInterval

    private var sessionID: UUID?
    private var sessionDirectoryURL: URL?
    private var sessionStartedAt: Date?
    private var consentConfirmed: Bool = false
    private var diarizationEnabledForSession: Bool = false
    private var completedChunks: [RecordedAudioChunk] = []
    private var accumulatedDurationSeconds: TimeInterval = 0

    private var recorder: AVAudioRecorder?
    private var activeChunkURL: URL?
    private var activeChunkOffsetSeconds: TimeInterval = 0
    private var activeChunkStartedAt: Date?
    private var chunkCounter: Int = 0
    private var operationGeneration: UInt64 = 0

    public var isRecording: Bool {
        phase == .recording && recorder?.isRecording == true
    }

    public var isSessionActive: Bool {
        phase != .idle
    }

    public var elapsedSeconds: TimeInterval {
        guard isSessionActive else { return 0 }
        if phase == .recording, let activeChunkStartedAt, recorder?.isRecording == true {
            return max(0, accumulatedDurationSeconds + Date().timeIntervalSince(activeChunkStartedAt))
        }
        return max(0, accumulatedDurationSeconds)
    }

    public var completedChunkCount: Int {
        completedChunks.count
    }

    public init(
        baseDirectoryURL: URL? = nil,
        chunkDurationSeconds: TimeInterval = SegmentedAudioRecorder.defaultChunkDurationSeconds
    ) {
        self.baseDirectoryURL = baseDirectoryURL
        self.chunkDurationSeconds = max(15, chunkDurationSeconds)
    }

    public func ensurePermission() async -> Bool {
        #if os(macOS)
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
        #elseif os(iOS)
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return true
        case .undetermined:
            return await withCheckedContinuation { continuation in
                AVAudioApplication.requestRecordPermission { granted in
                    continuation.resume(returning: granted)
                }
            }
        case .denied:
            return false
        @unknown default:
            return false
        }
        #else
        return false
        #endif
    }

    /// Startet eine neue, geschützte Besprechungsaufnahme (erfordert explizite Einwilligungsbestätigung).
    public func startSession(consentConfirmed: Bool, enableSpeakerDiarization: Bool = false) async throws {
        guard consentConfirmed else {
            throw MeetingRecordingError.consentRequired
        }
        guard phase == .idle else {
            throw MeetingRecordingError.alreadyActive
        }

        phase = .starting
        operationGeneration &+= 1
        let gen = operationGeneration

        let granted = await ensurePermission()
        if Task.isCancelled || gen != operationGeneration {
            if gen == operationGeneration { phase = .idle }
            throw CancellationError()
        }
        guard granted else {
            phase = .idle
            throw MeetingRecordingError.permissionDenied
        }

        let newID = UUID()
        let rootDir = try prepareSessionDirectory(sessionID: newID)

        self.sessionID = newID
        self.sessionDirectoryURL = rootDir
        self.sessionStartedAt = Date()
        self.consentConfirmed = true
        self.diarizationEnabledForSession = enableSpeakerDiarization
        self.completedChunks = []
        self.accumulatedDurationSeconds = 0
        self.chunkCounter = 0
        self.markers = [MeetingMarker(offsetSeconds: 0, title: "Abschnitt 1")]

        do {
            try activateAudioSessionAndBeginChunk()
            self.phase = .recording
        } catch {
            cleanupActiveState(removeDirectory: true)
            throw error
        }
    }

    /// Setzt an der aktuellen Zeitposition eine Abschnittsmarke und schneidet bei laufender Aufnahme
    /// einen neuen Audio-Chunk an, damit alle Engines (auch ohne Wort-Timestamps) exakte Abschnittsgrenzen erhalten.
    @discardableResult
    public func addMarker(title: String? = nil) throws -> MeetingMarker? {
        guard isSessionActive else { return nil }
        let currentOffset = elapsedSeconds
        // Doppel-Tipps innerhalb < 1 Sekunde zusammenfassen
        if let last = markers.last, abs(currentOffset - last.offsetSeconds) < 1.0 {
            return last
        }
        let nextIndex = markers.count + 1
        let cleanedTitle = MeetingTranscriptFormatter.sanitizeHeading(
            title ?? "",
            fallback: "Abschnitt \(nextIndex)"
        )
        let marker = MeetingMarker(offsetSeconds: currentOffset, title: cleanedTitle)
        markers.append(marker)

        if phase == .recording, chunkCounter < Self.maxChunkCount {
            // Chunk nur rotieren, wenn bereits mindestens 2 Sekunden im aktuellen Chunk liegen.
            if let started = activeChunkStartedAt, Date().timeIntervalSince(started) >= 2.0 {
                try rotateChunkLocked()
            }
        }
        return marker
    }

    /// Prüft im Timer-Takt, ob der laufende Chunk das 90-Sekunden-Limit oder das Gesamtdauer-Limit erreicht hat.
    public func tickAndRotateIfNeeded() throws -> Bool {
        guard phase == .recording else { return false }
        if recorder?.isRecording != true {
            pauseForInterruption(reason: "Die Audioaufnahme wurde vom System unterbrochen und gesichert.")
            return false
        }
        if elapsedSeconds >= Self.maxRecordingDurationSeconds {
            pauseForInterruption(reason: "Maximale Aufnahmedauer (90 Min.) erreicht. Alle Abschnitte wurden gesichert.")
            throw MeetingRecordingError.maxDurationReached(minutes: Int(Self.maxRecordingDurationSeconds / 60))
        }
        if let started = activeChunkStartedAt,
           Date().timeIntervalSince(started) >= chunkDurationSeconds,
           chunkCounter < Self.maxChunkCount {
            try rotateChunkLocked()
            return true
        }
        return false
    }

    /// Sichert bei Unterbrechung (Anruf, Wecker, App-Wechsel) den laufenden Chunk verlustfrei auf Platte
    /// und pausiert die Sitzung, sodass der Nutzer fortsetzen oder direkt transkribieren kann.
    /// Während `.resuming` bleiben sämtliche bisherigen Chunks vollständig geschützt.
    @discardableResult
    public func pauseForInterruption(reason: String) -> Bool {
        switch phase {
        case .idle:
            return false
        case .starting:
            if completedChunks.isEmpty {
                cancelSession()
                return false
            }
            operationGeneration &+= 1
            finalizeActiveChunkIfPresent()
            deactivateAudioSession()
            phase = .paused(reason: reason)
            return true
        case .resuming:
            operationGeneration &+= 1
            finalizeActiveChunkIfPresent()
            deactivateAudioSession()
            phase = .paused(reason: reason)
            return true
        case .paused:
            return true
        case .recording:
            finalizeActiveChunkIfPresent()
            deactivateAudioSession()
            phase = .paused(reason: reason)
            return true
        }
    }

    /// Setzt eine nach Unterbrechung pausierte Besprechung nahtlos mit einem neuen Chunk fort.
    public func resumeSession() async throws {
        guard case .paused(let previousReason) = phase else {
            throw MeetingRecordingError.notActive
        }
        guard elapsedSeconds < Self.maxRecordingDurationSeconds, chunkCounter < Self.maxChunkCount else {
            throw MeetingRecordingError.maxDurationReached(minutes: Int(Self.maxRecordingDurationSeconds / 60))
        }
        operationGeneration &+= 1
        let gen = operationGeneration
        phase = .resuming(previousReason: previousReason)

        let granted = await ensurePermission()
        if Task.isCancelled || gen != operationGeneration {
            if gen == operationGeneration {
                phase = .paused(reason: previousReason)
            }
            throw CancellationError()
        }
        guard granted else {
            phase = .paused(reason: "Mikrofonzugriff wurde entzogen. Bisherige Abschnitte bleiben gesichert.")
            throw MeetingRecordingError.permissionDenied
        }

        do {
            try activateAudioSessionAndBeginChunk()
            phase = .recording
        } catch {
            phase = .paused(reason: "Fortsetzen fehlgeschlagen – bisherige Abschnitte bleiben gesichert.")
            throw error
        }
    }

    /// Beendet die Besprechungsaufnahme (aus laufendem oder pausiertem Zustand) und liefert alle gesicherten Chunks.
    public func finishSession() throws -> CompletedMeetingSession {
        operationGeneration &+= 1
        guard isSessionActive,
              let id = sessionID,
              let dir = sessionDirectoryURL,
              let startedAt = sessionStartedAt else {
            throw MeetingRecordingError.notActive
        }

        if phase == .recording {
            finalizeActiveChunkIfPresent()
        }
        deactivateAudioSession()

        let chunks = completedChunks
        let savedMarkers = markers
        let totalDuration = accumulatedDurationSeconds
        let confirmed = consentConfirmed
        let diarizationFlag = diarizationEnabledForSession

        cleanupActiveState(removeDirectory: false)

        guard !chunks.isEmpty else {
            var st = stat()
            if lstat(dir.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR {
                try? FileManager.default.removeItem(at: dir)
            }
            throw MeetingRecordingError.emptyRecording
        }

        return CompletedMeetingSession(
            id: id,
            directoryURL: dir,
            startedAt: startedAt,
            totalDurationSeconds: totalDuration,
            consentConfirmed: confirmed,
            enableSpeakerDiarization: diarizationFlag,
            chunks: chunks,
            markers: savedMarkers
        )
    }

    /// Bricht eine aktive oder pausierte Besprechung ab und löscht alle temporären Audiodateien sofort.
    public func cancelSession() {
        operationGeneration &+= 1
        recorder?.stop()
        recorder = nil
        deactivateAudioSession()
        cleanupActiveState(removeDirectory: true)
    }

    // MARK: - Internals

    private func prepareSessionDirectory(sessionID: UUID) throws -> URL {
        let root: URL
        if let baseDirectoryURL {
            root = baseDirectoryURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            root = appSupport
                .appendingPathComponent("Wortlaut", isDirectory: true)
                .appendingPathComponent("MeetingSessions", isDirectory: true)
        }
        let dir = root.appendingPathComponent(sessionID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        var mutableDir = dir
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? mutableDir.setResourceValues(resourceValues)
        return dir
    }

    private func activateAudioSessionAndBeginChunk() throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker])
        try session.setActive(true)
        #endif
        do {
            try startNextChunkRecorder()
        } catch {
            deactivateAudioSession()
            throw error
        }
    }

    private func rotateChunkLocked() throws {
        finalizeActiveChunkIfPresent()
        do {
            try startNextChunkRecorder()
        } catch {
            deactivateAudioSession()
            phase = .paused(reason: "Abschnittswechsel unterbrochen – bisherige Aufnahme wurde gesichert.")
            throw error
        }
    }

    private func startNextChunkRecorder() throws {
        guard let dir = sessionDirectoryURL else {
            throw MeetingRecordingError.notActive
        }
        chunkCounter += 1
        let filename = String(format: "chunk-%04d.wav", chunkCounter)
        let fileURL = dir.appendingPathComponent(filename)

        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]

        let rec: AVAudioRecorder
        do {
            rec = try AVAudioRecorder(url: fileURL, settings: settings)
        } catch {
            throw MeetingRecordingError.recorderInitFailed(error.localizedDescription)
        }

        guard rec.prepareToRecord(), rec.record() else {
            try? FileManager.default.removeItem(at: fileURL)
            throw MeetingRecordingError.recorderInitFailed("Audiogerät konnte nicht geöffnet werden.")
        }

        #if os(iOS)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUnlessOpen],
            ofItemAtPath: fileURL.path
        )
        #endif
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)

        self.recorder = rec
        self.activeChunkURL = fileURL
        self.activeChunkOffsetSeconds = accumulatedDurationSeconds
        self.activeChunkStartedAt = Date()
    }

    private func finalizeActiveChunkIfPresent() {
        guard let rec = recorder, let url = activeChunkURL else {
            recorder = nil
            activeChunkURL = nil
            activeChunkStartedAt = nil
            return
        }
        let measured = max(rec.currentTime, activeChunkStartedAt.map { Date().timeIntervalSince($0) } ?? 0)
        rec.stop()
        self.recorder = nil
        self.activeChunkURL = nil
        self.activeChunkStartedAt = nil

        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        // 16 kHz * 2 Bytes/Sample = 32.000 Bytes/s; WAV-Header = 44 Bytes.
        if size > 1024 {
            let pcmDuration = max(0.05, Double(size - 44) / 32_000.0)
            let effectiveDuration = measured > 0.05 ? min(measured, pcmDuration + 0.5) : pcmDuration
            let chunk = RecordedAudioChunk(
                fileURL: url,
                offsetSeconds: activeChunkOffsetSeconds,
                durationSeconds: effectiveDuration
            )
            completedChunks.append(chunk)
            accumulatedDurationSeconds += effectiveDuration
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func deactivateAudioSession() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    private func cleanupActiveState(removeDirectory: Bool) {
        let dir = sessionDirectoryURL
        recorder = nil
        activeChunkURL = nil
        activeChunkStartedAt = nil
        activeChunkOffsetSeconds = 0
        sessionID = nil
        sessionDirectoryURL = nil
        sessionStartedAt = nil
        consentConfirmed = false
        diarizationEnabledForSession = false
        completedChunks = []
        accumulatedDurationSeconds = 0
        chunkCounter = 0
        markers = []
        phase = .idle

        if removeDirectory, let dir {
            var st = stat()
            if lstat(dir.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR {
                try? FileManager.default.removeItem(at: dir)
            }
        }
    }
}
