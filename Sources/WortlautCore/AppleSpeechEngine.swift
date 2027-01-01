#if os(iOS)
import Foundation
@preconcurrency import Speech

/// Serialisiert iOS-On-Device-Erkennungen auf genau einen aktiven Auftrag.
actor SpeechJobGate {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Error>] = []

    func withPermit<T: Sendable>(_ operation: () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        if busy {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                waiters.append(cont)
            }
        }
        busy = true
        defer { release() }
        try Task.checkCancellation()
        return try await operation()
    }

    private func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            busy = false
        }
    }
}

/// Strikte Offline-Transkription auf iOS über Apples Speech-Framework (`requiresOnDeviceRecognition = true`).
/// Sendet niemals Audiodaten an Apple-Server; bricht mit klarer Meldung ab, wenn das Offline-Sprachpaket fehlt.
public struct AppleSpeechEngine: TranscriptionEngine, Sendable {
    public let timeoutSeconds: Int
    private let gate: SpeechJobGate

    public init(timeoutSeconds: Int = 180) {
        self.timeoutSeconds = max(15, timeoutSeconds)
        self.gate = SpeechJobGate()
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
        return recognizer.supportsOnDeviceRecognition
    }

    public func ensureAuthorization() async -> Bool {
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

    /// Transkribiert offline und liefert zusätzlich die zeitgestempelten Wortsegmente (für Pausen-Absatztrennung im Besprechungs-Modus).
    public func transcribeWithSegments(
        _ request: TranscriptionRequest,
        vocabulary: Vocabulary
    ) async throws -> (text: String, segments: [TimedSegment], detectedLanguage: String, durationMs: Int) {
        guard !request.translateToEnglish else {
            throw TranscriptionError.unsupportedTranslation
        }
        guard request.audioURL.isFileURL else {
            throw TranscriptionError.unsupportedInput("Nur lokale Dateien sind erlaubt.")
        }
        let ext = request.audioURL.pathExtension.lowercased()
        guard SharedInbox.supportedExtensions.contains(ext) else {
            throw TranscriptionError.unsupportedInput("Nicht unterstützte Dateiendung '.\(ext)'.")
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: request.audioURL.path, isDirectory: &isDir), !isDir.boolValue else {
            throw TranscriptionError.unsupportedInput(request.audioURL.lastPathComponent)
        }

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
            // Direkt vor dem eigentlichen Start erneut prüfen (nach Wartezeit im Gate).
            guard let recognizer = SFSpeechRecognizer(locale: targetLocale),
                  recognizer.isAvailable,
                  recognizer.supportsOnDeviceRecognition else {
                throw TranscriptionError.onDeviceRecognitionUnavailable(targetLocale.identifier)
            }

            let start = Date()
            let (rawText, segments) = try await recognizeOffline(
                recognizer: recognizer,
                audioURL: request.audioURL,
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
                        box.finish(throwing: TranscriptionError.engineFailed(error.localizedDescription))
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
