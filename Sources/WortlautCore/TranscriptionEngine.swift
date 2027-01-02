import Foundation

/// Unterstützte Sprachauswahl (99 Whisper-ISO-Codes + `auto`).
public enum TranscriptionLanguage: Hashable, Identifiable, Codable, Sendable {
    case german
    case auto
    case english
    case code(String)

    public static let pickerCases: [TranscriptionLanguage] = [.german, .auto, .english]

    /// Alle 99 offiziellen OpenAI-Whisper-Sprachcodes (v1/v2 Multilingual).
    public static let supportedISOCodes: Set<String> = [
        "en", "zh", "de", "es", "ru", "ko", "fr", "ja", "pt", "tr", "pl", "ca",
        "nl", "ar", "sv", "it", "id", "hi", "fi", "vi", "he", "uk", "el", "ms",
        "cs", "ro", "da", "hu", "ta", "no", "th", "ur", "hr", "bg", "lt", "la",
        "mi", "ml", "cy", "sk", "te", "fa", "lv", "bn", "sr", "az", "sl", "kn",
        "et", "mk", "br", "eu", "is", "hy", "ne", "mn", "bs", "kk", "sq", "sw",
        "gl", "mr", "pa", "si", "km", "sn", "yo", "so", "af", "oc", "ka", "be",
        "tg", "sd", "gu", "am", "yi", "lo", "uz", "fo", "ht", "ps", "tk", "nn",
        "mt", "sa", "lb", "my", "bo", "tl", "mg", "as", "tt", "haw", "ln", "ha",
        "ba", "jw", "su",
    ]

    public init?(isoCode raw: String) {
        let low = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch low {
        case "de": self = .german
        case "auto": self = .auto
        case "en": self = .english
        default:
            guard Self.supportedISOCodes.contains(low) else { return nil }
            self = .code(low)
        }
    }

    public var rawValue: String {
        switch self {
        case .german: return "de"
        case .auto: return "auto"
        case .english: return "en"
        case .code(let c): return c
        }
    }

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .german: return "Deutsch"
        case .auto: return "Automatisch"
        case .english: return "Englisch"
        case .code(let c): return c.uppercased()
        }
    }
}

public enum OutputFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case text = "text"
    case srt = "srt"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .text: return "Text"
        case .srt: return "Untertitel (SRT)"
        }
    }

    public var fileExtension: String {
        switch self {
        case .text: return "txt"
        case .srt: return "srt"
        }
    }
}

public struct TranscriptionRequest: Sendable {
    public var audioURL: URL
    public var language: TranscriptionLanguage
    public var format: OutputFormat
    public var translateToEnglish: Bool

    public init(
        audioURL: URL,
        language: TranscriptionLanguage = .german,
        format: OutputFormat = .text,
        translateToEnglish: Bool = false
    ) {
        self.audioURL = audioURL
        self.language = language
        self.format = format
        self.translateToEnglish = translateToEnglish
    }
}

public struct TranscriptionResult: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var sourceName: String
    public var text: String
    public var format: OutputFormat
    public var detectedLanguage: String
    public var durationMs: Int
    public var createdAt: Date
    /// Kennzeichnet Besprechungs- & Begehungsprotokolle auch nach kompaktem E2E-iCloud-Sync (ohne volles Struktur-Objekt).
    public var isMeetingProtocol: Bool
    /// Strukturiertes Protokoll bei Aufnahmen im Besprechungs- & Begehungs-Modus (optional, voll rückwärtskompatibel).
    public var meetingProtocol: MeetingProtocol?

    public init(
        id: UUID = UUID(),
        sourceName: String,
        text: String,
        format: OutputFormat,
        detectedLanguage: String,
        durationMs: Int,
        createdAt: Date = Date(),
        isMeetingProtocol: Bool? = nil,
        meetingProtocol: MeetingProtocol? = nil
    ) {
        self.id = id
        self.sourceName = sourceName
        self.text = text
        self.format = format
        self.detectedLanguage = detectedLanguage
        self.durationMs = durationMs
        self.createdAt = createdAt
        self.isMeetingProtocol = isMeetingProtocol ?? (meetingProtocol != nil)
        self.meetingProtocol = meetingProtocol
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case sourceName
        case text
        case format
        case detectedLanguage
        case durationMs
        case createdAt
        case isMeetingProtocol
        case meetingProtocol
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.sourceName = try container.decode(String.self, forKey: .sourceName)
        self.text = try container.decode(String.self, forKey: .text)
        self.format = try container.decode(OutputFormat.self, forKey: .format)
        self.detectedLanguage = try container.decode(String.self, forKey: .detectedLanguage)
        self.durationMs = try container.decode(Int.self, forKey: .durationMs)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.meetingProtocol = try container.decodeIfPresent(MeetingProtocol.self, forKey: .meetingProtocol)
        self.isMeetingProtocol = try container.decodeIfPresent(Bool.self, forKey: .isMeetingProtocol) ?? (self.meetingProtocol != nil)
    }

    /// Bevorzugte Dateiendung beim Export (`md` für Besprechungsprotokolle, sonst `txt`/`srt`).
    public var preferredFileExtension: String {
        isMeetingProtocol ? "md" : format.fileExtension
    }

    /// Formatiert für eigene Mikrofon-Aufnahmen eine ruhige, lesbare Zeitangabe statt eines technischen Dateinamens.
    public static func recordingDisplayTitle(
        for date: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let timeFormatter = DateFormatter()
        timeFormatter.calendar = calendar
        timeFormatter.locale = Locale(identifier: "de_DE")
        timeFormatter.dateFormat = "HH:mm"
        let time = timeFormatter.string(from: date)

        if calendar.isDate(date, inSameDayAs: now) {
            return "Heute, \(time)"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "Gestern, \(time)"
        }
        let dateFormatter = DateFormatter()
        dateFormatter.calendar = calendar
        dateFormatter.locale = Locale(identifier: "de_DE")
        dateFormatter.dateFormat = "dd.MM.yyyy"
        return "\(dateFormatter.string(from: date)), \(time)"
    }
}

public enum TranscriptionError: LocalizedError, Sendable {
    case missingBinary(String)
    case missingModel(String)
    case missingFfmpeg(String)
    case unsupportedInput(String)
    case unsupportedLanguage(String)
    case speechPermissionDenied
    case onDeviceRecognitionUnavailable(String)
    case unsupportedTranslation
    case unsupportedFormat(String)
    case engineFailed(String)
    case timedOut(tool: String, seconds: Int)
    case processFailed(tool: String, code: Int32, stderr: String)
    case emptyOutput

    public var errorDescription: String? {
        switch self {
        case .missingBinary(let path):
            return "Das Transkriptions-Programm wurde nicht gefunden (\(path))."
        case .missingModel(let path):
            return "Das Sprachmodell wurde nicht gefunden (\(path))."
        case .missingFfmpeg(let path):
            return "ffmpeg wurde nicht gefunden (\(path)). Für M4A/MP3-Dateien installieren Sie bitte ffmpeg."
        case .unsupportedInput(let detail):
            return "Audiodatei wird nicht unterstützt oder konnte nicht gelesen werden: \(detail)"
        case .unsupportedLanguage(let code):
            return "Unbekannter Sprachcode: '\(code)' (erlaubt sind ISO-639-1-Codes wie de, en, fr oder auto)."
        case .speechPermissionDenied:
            return "Keine Freigabe für die Spracherkennung. Bitte erlauben Sie Wortlaut den Zugriff in den Einstellungen."
        case .onDeviceRecognitionUnavailable(let locale):
            #if os(macOS)
            return "Offline-Spracherkennung ist für \(locale) auf diesem Mac nicht verfügbar. Bitte aktivieren Sie die Diktierfunktion in den Systemeinstellungen (Tastatur → Diktat)."
            #else
            return "Offline-Spracherkennung ist für \(locale) auf diesem Gerät nicht verfügbar. Bitte laden Sie die Offline-Sprache in den iOS-Einstellungen herunter."
            #endif
        case .unsupportedTranslation:
            return "Übersetzung ins Englische wird von der gewählten Offline-Engine nicht unterstützt."
        case .unsupportedFormat(let detail):
            return detail
        case .engineFailed(let detail):
            return "Transkription fehlgeschlagen: \(detail)"
        case .timedOut(let tool, let seconds):
            return "\(tool) hat das Zeitlimit von \(seconds) Sekunden überschritten."
        case .processFailed(let tool, let code, let stderr):
            let clean = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty
                ? "\(tool) wurde mit Fehlercode \(code) beendet."
                : "\(tool) fehlgeschlagen (\(code)): \(clean)"
        case .emptyOutput:
            return "In der Aufnahme wurde keine Sprache erkannt."
        }
    }
}

/// Plattformübergreifende Schnittstelle für Offline-Transkription (macOS: whisper.blood, iOS: TinyASR / CoreML).
public protocol TranscriptionEngine: Sendable {
    func transcribe(_ request: TranscriptionRequest, vocabulary: Vocabulary) async throws -> TranscriptionResult
}

#if os(macOS)
import Darwin
/// Serialisiert GPU-Transkriptionen auf genau einen aktiven Auftrag, damit Oberfläche, API und Ordner-Wächter
/// niemals gleichzeitig um GPU-Speicher konkurrieren.
actor GPUJobGate {
    static let shared = GPUJobGate()
    private var busy = false
    private var waiters: [(id: UUID, cont: CheckedContinuation<Void, Error>)] = []
    private var cancelledBeforeEnqueue: Set<UUID> = []

    func withPermit<T: Sendable>(_ operation: () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        if busy {
            let waiterID = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    if cancelledBeforeEnqueue.remove(waiterID) != nil || Task.isCancelled {
                        cont.resume(throwing: CancellationError())
                        return
                    }
                    if !busy {
                        busy = true
                        cont.resume()
                        return
                    }
                    waiters.append((waiterID, cont))
                }
            } onCancel: {
                Task { await self.cancelWaiter(id: waiterID) }
            }
        } else {
            busy = true
        }
        defer { release() }
        try Task.checkCancellation()
        return try await operation()
    }

    private func cancelWaiter(id: UUID) {
        if let idx = waiters.firstIndex(where: { $0.id == id }) {
            let waiter = waiters.remove(at: idx)
            waiter.cont.resume(throwing: CancellationError())
        } else {
            cancelledBeforeEnqueue.insert(id)
        }
    }

    private func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.cont.resume()
        } else {
            busy = false
        }
    }
}

/// Offline-Engine auf macOS mit `whisper_blood` (0 Netzwerkzugriff) und strikt lokalem `ffmpeg` (`-protocol_whitelist file`).
public struct WhisperBloodEngine: TranscriptionEngine, Sendable {
    public let binaryURL: URL
    public let modelURL: URL
    public let ffmpegURL: URL
    public let timeoutSeconds: Int
    private let gpuGate: GPUJobGate

    public static let supportedExtensions: Set<String> = [
        "wav", "m4a", "mp3", "aiff", "aif", "ogg", "opus", "flac", "mp4", "mov", "caf", "webm"
    ]

    public init(
        binaryURL: URL = WhisperBloodEngine.defaultBinaryURL(),
        modelURL: URL = WhisperBloodEngine.defaultModelURL(),
        ffmpegURL: URL = WhisperBloodEngine.defaultFfmpegURL(),
        timeoutSeconds: Int = 180
    ) {
        self.binaryURL = binaryURL
        self.modelURL = modelURL
        self.ffmpegURL = ffmpegURL
        self.timeoutSeconds = max(10, timeoutSeconds)
        self.gpuGate = GPUJobGate.shared
    }

    public static func defaultBinaryURL() -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent(".local/bin/whisper_blood")
    }

    public static func defaultModelURL() -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent(".local/share/whisper-blood/models/ggml-small.bin")
    }

    public static func defaultFfmpegURL() -> URL {
        for candidate in ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"] {
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return URL(fileURLWithPath: candidate)
            }
        }
        return URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
    }

    public func transcribe(_ request: TranscriptionRequest, vocabulary: Vocabulary) async throws -> TranscriptionResult {
        guard FileManager.default.isExecutableFile(atPath: binaryURL.path) else {
            throw TranscriptionError.missingBinary(binaryURL.path)
        }
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw TranscriptionError.missingModel(modelURL.path)
        }
        guard request.audioURL.isFileURL else {
            throw TranscriptionError.unsupportedInput("Nur lokale Dateien sind erlaubt.")
        }
        let ext = request.audioURL.pathExtension.lowercased()
        guard Self.supportedExtensions.contains(ext) else {
            throw TranscriptionError.unsupportedInput("Nicht unterstützte Dateiendung '.\(ext)'.")
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: request.audioURL.path, isDirectory: &isDir), !isDir.boolValue else {
            throw TranscriptionError.unsupportedInput(request.audioURL.lastPathComponent)
        }

        return try await gpuGate.withPermit {
            let start = Date()
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("wortlaut-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let wavURL = tempDir.appendingPathComponent("input_16k.wav")
            guard FileManager.default.isExecutableFile(atPath: ffmpegURL.path) else {
                throw TranscriptionError.missingFfmpeg(ffmpegURL.path)
            }

            // Strikte Offline-Absicherung für ffmpeg: nur lokales file:-Protokoll, keine Netzwerk- oder Playlist-URLs.
            let localInput = "file:\(request.audioURL.standardizedFileURL.path)"
            _ = try await runLocalSubprocess(
                executable: ffmpegURL,
                arguments: [
                    "-hide_banner", "-loglevel", "error", "-y",
                    "-protocol_whitelist", "file",
                    "-i", localInput,
                    "-vn", "-sn", "-dn",
                    "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le",
                    wavURL.path,
                ],
                toolName: "ffmpeg",
                timeoutSeconds: timeoutSeconds
            )

            try Task.checkCancellation()

            var args = ["transcribe", modelURL.path, wavURL.path]
            if request.format == .srt {
                args.append("--srt")
            } else {
                args.append("--chunks")
            }
            args.append(contentsOf: ["--lang", request.language.rawValue])
            if request.translateToEnglish {
                args.append("--translate")
            }
            args.append("--stats")

            let output = try await runLocalSubprocess(
                executable: binaryURL,
                arguments: args,
                toolName: "whisper_blood",
                timeoutSeconds: timeoutSeconds
            )

            let rawText = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawText.isEmpty else {
                throw TranscriptionError.emptyOutput
            }
            let cleaned = request.format == .text
                ? vocabulary.apply(to: rawText)
                : applyVocabularyToSRT(rawText, vocabulary: vocabulary)
            let detected = parseDetectedLanguage(from: output.stderr) ?? request.language.rawValue
            let elapsedMs = max(1, Int(Date().timeIntervalSince(start) * 1000))

            return TranscriptionResult(
                sourceName: request.audioURL.lastPathComponent,
                text: cleaned,
                format: request.format,
                detectedLanguage: detected,
                durationMs: elapsedMs
            )
        }
    }

    private func applyVocabularyToSRT(_ srt: String, vocabulary: Vocabulary) -> String {
        srt.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            let s = String(line)
            if s.contains(" --> ") || Int(s.trimmingCharacters(in: .whitespaces)) != nil {
                return s
            }
            return vocabulary.apply(to: s)
        }.joined(separator: "\n")
    }

    private func parseDetectedLanguage(from stderr: String) -> String? {
        guard let range = stderr.range(of: "lang ") else { return nil }
        let tail = stderr[range.upperBound...]
        let code = tail.prefix { $0.isLetter }
        return code.isEmpty ? nil : String(code)
    }
}

/// Führt ein lokales CLI-Programm mit Zeitlimit, Abbruchbehandlung und gezielter SIGTERM→SIGKILL-Eskalation aus.
func runLocalSubprocess(
    executable: URL,
    arguments: [String],
    toolName: String,
    timeoutSeconds: Int
) async throws -> (stdout: String, stderr: String) {
        final class ProcessBox: @unchecked Sendable {
            private let lock = NSLock()
            private var proc: Process?
            private var timedOut = false
            private var cancelled = false

            private func terminateWithEscalation(_ p: Process) {
                guard p.isRunning else { return }
                let pid = p.processIdentifier
                p.terminate()
                // Nach 2 Sekunden Schonfrist den eigenen Kindprozess gezielt über seine PID hart beenden.
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0) {
                    if p.isRunning && pid > 0 {
                        _ = Darwin.kill(pid, SIGKILL)
                    }
                }
            }

            func setProcess(_ p: Process) {
                lock.lock()
                proc = p
                let shouldKill = timedOut || cancelled
                lock.unlock()
                if shouldKill { terminateWithEscalation(p) }
            }

            func markTimedOut() {
                lock.lock()
                timedOut = true
                let p = proc
                lock.unlock()
                if let p { terminateWithEscalation(p) }
            }

            func markCancelled() {
                lock.lock()
                cancelled = true
                let p = proc
                lock.unlock()
                if let p { terminateWithEscalation(p) }
            }

            var wasTimedOut: Bool { lock.lock(); defer { lock.unlock() }; return timedOut }
            var wasCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
        }

        final class DataBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = Data()
            func set(_ d: Data) { lock.lock(); value = d; lock.unlock() }
            func get() -> Data { lock.lock(); defer { lock.unlock() }; return value }
        }

        let box = ProcessBox()
        let timeoutTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds) * 1_000_000_000)
            if !Task.isCancelled { box.markTimedOut() }
        }
        defer { timeoutTask.cancel() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let proc = Process()
                    proc.executableURL = executable
                    proc.arguments = arguments
                    let outPipe = Pipe()
                    let errPipe = Pipe()
                    proc.standardOutput = outPipe
                    proc.standardError = errPipe

                    do {
                        try proc.run()
                        box.setProcess(proc)
                    } catch {
                        continuation.resume(throwing: TranscriptionError.processFailed(
                            tool: toolName, code: -1, stderr: error.localizedDescription
                        ))
                        return
                    }

                    let group = DispatchGroup()
                    let outBox = DataBox()
                    let errBox = DataBox()

                    group.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        outBox.set(outPipe.fileHandleForReading.readDataToEndOfFile())
                        group.leave()
                    }
                    group.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        errBox.set(errPipe.fileHandleForReading.readDataToEndOfFile())
                        group.leave()
                    }

                    proc.waitUntilExit()
                    group.wait()

                    if box.wasCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    if box.wasTimedOut {
                        continuation.resume(throwing: TranscriptionError.timedOut(tool: toolName, seconds: timeoutSeconds))
                        return
                    }

                    let stdout = String(data: outBox.get(), encoding: .utf8) ?? ""
                    let stderr = String(data: errBox.get(), encoding: .utf8) ?? ""

                    if proc.terminationStatus != 0 {
                        continuation.resume(throwing: TranscriptionError.processFailed(
                            tool: toolName, code: proc.terminationStatus, stderr: stderr
                        ))
                        return
                    }
                    continuation.resume(returning: (stdout, stderr))
                }
            }
        } onCancel: {
            box.markCancelled()
        }
}
#endif
