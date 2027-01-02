#if os(iOS) || os(macOS)
import Darwin
import Foundation
@preconcurrency import Speech

/// Serialisiert On-Device-Spracherkennungen auf genau einen aktiven Auftrag.
/// Verwendet zustandsgesicherte Waiter-Boxen ohne unbegrenztes Set-Wachstum bei verspäteten Abbrüchen.
actor SpeechJobGate {
    private final class WaiterBox: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Error>?
        private var cancelled = false
        private var settled = false

        func attach(_ continuation: CheckedContinuation<Void, Error>) -> Bool {
            lock.lock()
            if cancelled {
                settled = true
                lock.unlock()
                continuation.resume(throwing: CancellationError())
                return false
            }
            self.continuation = continuation
            lock.unlock()
            return true
        }

        func resumeIfActive() -> Bool {
            lock.lock()
            guard !settled, let cont = continuation else {
                lock.unlock()
                return false
            }
            settled = true
            continuation = nil
            lock.unlock()
            cont.resume()
            return true
        }

        func cancel() {
            lock.lock()
            cancelled = true
            guard !settled else {
                lock.unlock()
                return
            }
            if let cont = continuation {
                settled = true
                continuation = nil
                lock.unlock()
                cont.resume(throwing: CancellationError())
            } else {
                lock.unlock()
            }
        }
    }

    private var busy = false
    private var waiters: [WaiterBox] = []

    func withPermit<T: Sendable>(_ operation: () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        if busy {
            let box = WaiterBox()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    guard box.attach(cont) else { return }
                    if !busy {
                        busy = true
                        _ = box.resumeIfActive()
                        return
                    }
                    waiters.append(box)
                }
            } onCancel: {
                box.cancel()
            }
        } else {
            busy = true
        }
        defer { release() }
        try Task.checkCancellation()
        return try await operation()
    }

    private func release() {
        while !waiters.isEmpty {
            let next = waiters.removeFirst()
            if next.resumeIfActive() {
                return
            }
        }
        busy = false
    }
}

/// Strikte Offline-Transkription auf iOS und macOS über Apples Speech-Framework (`requiresOnDeviceRecognition = true`).
/// Sendet niemals Audiodaten an Apple-Server; bricht mit klarer Meldung ab, wenn das Offline-Sprachpaket fehlt.
public struct AppleSpeechEngine: TranscriptionEngine, Sendable {
    public let timeoutSeconds: Int
    private let gate: SpeechJobGate

    public init(timeoutSeconds: Int = 180) {
        self.timeoutSeconds = max(15, timeoutSeconds)
        self.gate = SpeechJobGate()
    }

    /// Prüft, ob im Haupt-Bundle ein gültiger `NSSpeechRecognitionUsageDescription`-Eintrag vorliegt.
    /// Auf macOS verhindert das einen TCC-Abbruch bei direktem CLI-Start außerhalb eines `.app`-Bundles.
    public static var hasUsageDescriptionInMainBundle: Bool {
        guard let usage = Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") as? String else {
            return false
        }
        return !usage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public static func authorizationStatus() -> SFSpeechRecognizerAuthorizationStatus {
        SFSpeechRecognizer.authorizationStatus()
    }

    public static func locale(for language: TranscriptionLanguage) -> Locale {
        switch language {
        case .german:
            return Locale(identifier: "de-DE")
        case .english:
            return Locale(identifier: "en-US")
        case .auto:
            return Locale.current
        case .code(let iso):
            return Locale(identifier: iso)
        }
    }

    public static func supportsOnDevice(for language: TranscriptionLanguage) -> Bool {
        guard let recognizer = SFSpeechRecognizer(locale: locale(for: language)) else {
            return false
        }
        return recognizer.isAvailable && recognizer.supportsOnDeviceRecognition
    }

    public func ensureAuthorization() async -> Bool {
        #if os(macOS)
        guard Self.hasUsageDescriptionInMainBundle else {
            return false
        }
        #endif
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    /// Erkennt Apples „Keine Sprache erkannt“-Fehler (`kAFAssistantErrorDomain` 1110 / 203),
    /// damit stille Abschnitte in Besprechungen sauber übersprungen werden statt abzubrechen.
    public static func isNoSpeechError(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == "kAFAssistantErrorDomain" && (ns.code == 1110 || ns.code == 203)
    }

    private static func validateInputBasics(_ url: URL) throws -> String {
        guard url.isFileURL else {
            throw TranscriptionError.unsupportedInput("Nur lokale Dateien sind erlaubt.")
        }
        let ext = url.pathExtension.lowercased()
        guard SharedInbox.supportedExtensions.contains(ext) else {
            throw TranscriptionError.unsupportedInput("Nicht unterstützte Dateiendung '.\(ext)'.")
        }
        return ext
    }

    /// Öffnet die Eingabedatei einmalig per `O_NOFOLLOW`, prüft `fstat` (reguläre Datei, Größenlimit)
    /// und legt eine private Kopie im geschützten Temp-Verzeichnis an, damit kein TOCTOU-Dateiaustausch möglich ist.
    private static func stageLocalAudioFile(_ url: URL, extension ext: String) throws -> (stagedURL: URL, cleanupDir: URL) {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ELOOP {
                throw TranscriptionError.unsupportedInput("Symbolische Links sind aus Sicherheitsgründen nicht erlaubt.")
            }
            throw TranscriptionError.unsupportedInput(url.lastPathComponent)
        }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw TranscriptionError.unsupportedInput(url.lastPathComponent)
        }
        guard st.st_size > 0 else {
            throw TranscriptionError.emptyOutput
        }
        guard st.st_size <= SharedInbox.defaultMaxFileBytes else {
            throw TranscriptionError.unsupportedInput("Audiodatei ist zu groß (maximal \(SharedInbox.defaultMaxFileBytes / (1024 * 1024)) MB).")
        }

        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wortlaut-speech-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: stagingDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let stagedURL = stagingDir.appendingPathComponent("input.\(ext)")
        let outFD = open(stagedURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard outFD >= 0 else {
            try? FileManager.default.removeItem(at: stagingDir)
            throw TranscriptionError.unsupportedInput("Temporäre Arbeitsdatei konnte nicht angelegt werden.")
        }

        var copySucceeded = false
        defer {
            close(outFD)
            if !copySucceeded {
                try? FileManager.default.removeItem(at: stagingDir)
            }
        }

        var buffer = [UInt8](repeating: 0, count: 65_536)
        var totalWritten: Int64 = 0
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n == 0 { break }
            if n < 0 {
                if errno == EINTR { continue }
                throw TranscriptionError.unsupportedInput(url.lastPathComponent)
            }
            totalWritten += Int64(n)
            if totalWritten > SharedInbox.defaultMaxFileBytes {
                throw TranscriptionError.unsupportedInput("Audiodatei überschreitet das Größenlimit.")
            }
            var offset = 0
            while offset < n {
                let written = buffer.withUnsafeBytes { raw in
                    write(outFD, raw.baseAddress!.advanced(by: offset), n - offset)
                }
                if written < 0 {
                    if errno == EINTR { continue }
                    throw TranscriptionError.unsupportedInput("Temporäre Arbeitsdatei konnte nicht geschrieben werden.")
                }
                offset += written
            }
        }

        copySucceeded = true
        return (stagedURL, stagingDir)
    }

    /// Transkribiert offline und liefert zusätzlich die zeitgestempelten Wortsegmente (für Pausen-Absatztrennung im Besprechungs-Modus).
    public func transcribeWithSegments(
        _ request: TranscriptionRequest,
        vocabulary: Vocabulary
    ) async throws -> (text: String, segments: [TimedSegment], detectedLanguage: String, durationMs: Int) {
        guard !request.translateToEnglish else {
            throw TranscriptionError.unsupportedTranslation
        }
        let ext = try Self.validateInputBasics(request.audioURL)
        let staged = try Self.stageLocalAudioFile(request.audioURL, extension: ext)
        defer { try? FileManager.default.removeItem(at: staged.cleanupDir) }

        #if os(macOS)
        guard Self.hasUsageDescriptionInMainBundle else {
            throw TranscriptionError.engineFailed(
                "Apple On-Device erfordert die gebündelte App (Wortlaut.app mit NSSpeechRecognitionUsageDescription)."
            )
        }
        #endif

        let granted = await ensureAuthorization()
        try Task.checkCancellation()
        guard granted else {
            throw TranscriptionError.speechPermissionDenied
        }

        let targetLocale = Self.locale(for: request.language)
        guard let initialRecognizer = SFSpeechRecognizer(locale: targetLocale),
              initialRecognizer.isAvailable,
              initialRecognizer.supportsOnDeviceRecognition else {
            throw TranscriptionError.onDeviceRecognitionUnavailable(targetLocale.identifier)
        }

        return try await gate.withPermit {
            guard let recognizer = SFSpeechRecognizer(locale: targetLocale),
                  recognizer.isAvailable,
                  recognizer.supportsOnDeviceRecognition else {
                throw TranscriptionError.onDeviceRecognitionUnavailable(targetLocale.identifier)
            }

            let start = Date()
            let (rawText, segments) = try await recognizeOffline(
                recognizer: recognizer,
                audioURL: staged.stagedURL,
                timeoutSeconds: timeoutSeconds
            )

            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw TranscriptionError.emptyOutput
            }

            let formatted: String
            switch request.format {
            case .text:
                formatted = vocabulary.apply(to: trimmed)
            case .srt:
                if segments.isEmpty {
                    formatted = SRTFormatter.format(
                        segments: [TimedSegment(startTime: 0, duration: 2.0, text: trimmed)],
                        vocabulary: vocabulary
                    )
                } else {
                    formatted = SRTFormatter.format(segments: segments, vocabulary: vocabulary)
                }
            }

            guard !formatted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw TranscriptionError.emptyOutput
            }

            let detected = targetLocale.language.languageCode?.identifier ?? request.language.rawValue
            let elapsedMs = max(1, Int(Date().timeIntervalSince(start) * 1000))
            return (formatted, segments, detected, elapsedMs)
        }
    }

    public func transcribe(_ request: TranscriptionRequest, vocabulary: Vocabulary) async throws -> TranscriptionResult {
        let output = try await transcribeWithSegments(request, vocabulary: vocabulary)
        return TranscriptionResult(
            sourceName: request.audioURL.lastPathComponent,
            text: output.text,
            format: request.format,
            detectedLanguage: output.detectedLanguage,
            durationMs: output.durationMs
        )
    }

    private func recognizeOffline(
        recognizer: SFSpeechRecognizer,
        audioURL: URL,
        timeoutSeconds: Int
    ) async throws -> (String, [TimedSegment]) {
        final class RecognitionBox: @unchecked Sendable {
            private let lock = NSLock()
            private var task: SFSpeechRecognitionTask?
            private var continuation: CheckedContinuation<(String, [TimedSegment]), Error>?
            private var finished = false
            private var cancelled = false

            @discardableResult
            func attach(continuation: CheckedContinuation<(String, [TimedSegment]), Error>) -> Bool {
                lock.lock()
                if cancelled {
                    finished = true
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return false
                }
                self.continuation = continuation
                lock.unlock()
                return true
            }

            func setTask(_ recognitionTask: SFSpeechRecognitionTask) {
                lock.lock()
                self.task = recognitionTask
                let shouldCancel = finished || cancelled
                lock.unlock()
                if shouldCancel {
                    recognitionTask.cancel()
                }
            }

            func finish(returning value: (String, [TimedSegment])) {
                lock.lock()
                guard !finished else { lock.unlock(); return }
                finished = true
                let cont = continuation
                continuation = nil
                task = nil
                lock.unlock()
                cont?.resume(returning: value)
            }

            func finish(throwing error: Error) {
                lock.lock()
                guard !finished else { lock.unlock(); return }
                finished = true
                let cont = continuation
                continuation = nil
                let activeTask = task
                task = nil
                lock.unlock()
                activeTask?.cancel()
                cont?.resume(throwing: error)
            }

            func cancel() {
                lock.lock()
                cancelled = true
                let alreadyFinished = finished
                finished = true
                let cont = continuation
                continuation = nil
                let activeTask = task
                task = nil
                lock.unlock()
                activeTask?.cancel()
                if !alreadyFinished {
                    cont?.resume(throwing: CancellationError())
                }
            }
        }

        let box = RecognitionBox()
        let timeoutTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds) * 1_000_000_000)
            if !Task.isCancelled {
                box.finish(throwing: TranscriptionError.timedOut(
                    tool: "Apple Spracherkennung",
                    seconds: timeoutSeconds
                ))
            }
        }
        defer { timeoutTask.cancel() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard box.attach(continuation: continuation) else { return }

                let urlRequest = SFSpeechURLRecognitionRequest(url: audioURL)
                urlRequest.requiresOnDeviceRecognition = true
                urlRequest.shouldReportPartialResults = false
                urlRequest.addsPunctuation = true

                let recognitionTask = recognizer.recognitionTask(with: urlRequest) { result, error in
                    if let result, result.isFinal {
                        let transcription = result.bestTranscription
                        let segments = transcription.segments.map { seg in
                            TimedSegment(
                                startTime: seg.timestamp,
                                duration: seg.duration,
                                text: seg.substring
                            )
                        }
                        box.finish(returning: (transcription.formattedString, segments))
                        return
                    }
                    if let error {
                        if Self.isNoSpeechError(error) {
                            box.finish(throwing: TranscriptionError.emptyOutput)
                        } else {
                            box.finish(throwing: TranscriptionError.engineFailed(error.localizedDescription))
                        }
                    }
                }
                box.setTask(recognitionTask)
            }
        } onCancel: {
            box.cancel()
        }
    }
}
#endif
