import AVFoundation
import Foundation

public enum RecordingError: LocalizedError, Sendable {
    case permissionDenied
    case alreadyRecording
    case notRecording
    case recorderInitFailed(String)
    case emptyRecording

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Kein Mikrofonzugriff. Bitte erlauben Sie Wortlaut den Mikrofonzugriff in den Systemeinstellungen."
        case .alreadyRecording:
            return "Es läuft bereits eine Aufnahme."
        case .notRecording:
            return "Es läuft aktuell keine Aufnahme."
        case .recorderInitFailed(let detail):
            return "Aufnahme konnte nicht gestartet werden: \(detail)"
        case .emptyRecording:
            return "Die Aufnahme ist leer oder zu kurz."
        }
    }
}

/// Plattformübergreifender 16-kHz-Mono-PCM-WAV-Recorder (macOS & iOS) ohne externe Abhängigkeiten.
@MainActor
public final class AudioRecorder {
    private var recorder: AVAudioRecorder?
    private var activeFileURL: URL?
    private var startedAt: Date?
    private var isStarting: Bool = false
    private var startGeneration: UInt64 = 0

    public var isRecording: Bool {
        recorder?.isRecording == true
    }

    public var isBusy: Bool {
        isStarting || isRecording
    }

    public var elapsedSeconds: TimeInterval {
        guard let startedAt, isRecording else { return 0 }
        return max(0, Date().timeIntervalSince(startedAt))
    }

    public init() {}

    /// Prüft bzw. erbittet den Mikrofonzugriff auf macOS und iOS.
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

    /// Startet eine lokale 16-kHz-Mono-16-Bit-PCM-WAV-Aufnahme in einem geschützten Temp-Ordner.
    public func startRecording() async throws -> URL {
        guard !isRecording, !isStarting else {
            throw RecordingError.alreadyRecording
        }
        isStarting = true
        startGeneration &+= 1
        let gen = startGeneration
        defer { isStarting = false }

        let granted = await ensurePermission()
        try Task.checkCancellation()
        guard gen == startGeneration else {
            throw CancellationError()
        }
        guard granted else {
            throw RecordingError.permissionDenied
        }

        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker])
        try session.setActive(true)
        #endif

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wortlaut-rec-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        } catch {
            #if os(iOS)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            #endif
            throw error
        }

        let timestamp = Self.filenameFormatter.string(from: Date())
        let fileURL = tempDir.appendingPathComponent("Aufnahme-\(timestamp).wav")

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
            try? FileManager.default.removeItem(at: tempDir)
            #if os(iOS)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            #endif
            throw RecordingError.recorderInitFailed(error.localizedDescription)
        }

        guard rec.prepareToRecord(), rec.record() else {
            try? FileManager.default.removeItem(at: tempDir)
            #if os(iOS)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            #endif
            throw RecordingError.recorderInitFailed("Audiogerät konnte nicht geöffnet werden.")
        }

        self.recorder = rec
        self.activeFileURL = fileURL
        self.startedAt = Date()
        return fileURL
    }

    /// Beendet die Aufnahme und gibt die erzeugte WAV-Datei zurück.
    public func stopRecording() throws -> URL {
        startGeneration &+= 1
        guard let rec = recorder, let url = activeFileURL else {
            throw RecordingError.notRecording
        }
        rec.stop()
        self.recorder = nil
        self.activeFileURL = nil
        self.startedAt = nil

        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif

        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        // Ein leerer WAV-Header hat 44 Bytes; ohne echte Audio-Samples sauber ablehnen.
        guard size > 1024 else {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            throw RecordingError.emptyRecording
        }
        return url
    }

    /// Bricht eine laufende oder gerade startende Aufnahme ab und entfernt die temporäre Datei sofort.
    public func cancelRecording() {
        startGeneration &+= 1
        recorder?.stop()
        recorder = nil
        startedAt = nil
        if let url = activeFileURL {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            activeFileURL = nil
        }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    private static let filenameFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return df
    }()
}
