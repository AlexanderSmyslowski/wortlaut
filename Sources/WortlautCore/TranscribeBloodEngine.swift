#if os(macOS)
import Darwin
import Foundation

/// Unterstützte lokale GGUF-Modell-Voreinstellungen für `chocochu/transcribe.blood` (Apple Metal).
public enum TranscribeBloodModelPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case cohereNano = "cohere-nano"
    case parakeetUltra = "parakeet-ultra"
    case cohere = "cohere"
    case qwen = "qwen"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .cohereNano: return "Cohere Transcribe 2 Nano (528 MB, 14 Sprachen)"
        case .parakeetUltra: return "Parakeet Ultra (740 MB, 25 Sprachen)"
        case .cohere: return "Cohere Transcribe 2 (2,35 GB, 14 Sprachen)"
        case .qwen: return "Qwen3-ASR 1.7B (2,19 GB, mehrsprachig)"
        }
    }

    /// Typische Dateinamen im lokalen Cache (`~/Library/Application Support/transcribe.blood/models/`).
    public var candidateFilenames: [String] {
        switch self {
        case .cohereNano:
            return ["cohere-nano.gguf", "cohere-transcribe-2.0-nano-Q8_0.gguf"]
        case .parakeetUltra:
            return ["parakeet-ultra.gguf", "parakeet-ultra-Q8_0.gguf"]
        case .cohere:
            return ["cohere.gguf", "cohere-transcribe-2.0-Q8_0.gguf"]
        case .qwen:
            return ["qwen.gguf", "Qwen3-ASR-1.7B-Q8_0.gguf"]
        }
    }
}

/// Optionale zweite Offline-Engine auf macOS mit `chocochu/transcribe.blood` (Cohere Transcribe 2, Parakeet, Qwen3-ASR).
/// Übergibt ausschließlich einen geprüften lokalen `.gguf`-Dateipfad an `-m`, damit die CLI zur Laufzeit
/// niemals selbstständig Modelle aus dem Internet herunterlädt.
public struct TranscribeBloodEngine: TranscriptionEngine, Sendable {
    public let binaryURL: URL
    public let modelURL: URL
    public let ffmpegURL: URL
    public let timeoutSeconds: Int
    private let gpuGate: GPUJobGate

    public init(
        binaryURL: URL = TranscribeBloodEngine.defaultBinaryURL(),
        modelURL: URL = TranscribeBloodEngine.defaultModelURL(for: .cohereNano),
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
        let candidates = [
            "/opt/homebrew/bin/transcribe",
            "/usr/local/bin/transcribe",
            home.appendingPathComponent(".local/bin/transcribe").path,
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate) {
            return URL(fileURLWithPath: candidate)
        }
        return URL(fileURLWithPath: "/opt/homebrew/bin/transcribe")
    }

    public static func defaultCacheDirectoryURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/transcribe.blood/models", isDirectory: true)
    }

    public static func defaultModelURL(for preset: TranscribeBloodModelPreset = .cohereNano) -> URL {
        let modelsDir = defaultCacheDirectoryURL()
        let rootDir = modelsDir.deletingLastPathComponent()
        for dir in [modelsDir, rootDir] {
            for filename in preset.candidateFilenames {
                let candidate = dir.appendingPathComponent(filename)
                if FileManager.default.fileExists(atPath: candidate.path) {
                    return candidate
                }
            }
        }
        return modelsDir.appendingPathComponent(preset.candidateFilenames[0])
    }

    public func transcribe(_ request: TranscriptionRequest, vocabulary: Vocabulary) async throws -> TranscriptionResult {
        guard request.format == .text else {
            throw TranscriptionError.unsupportedFormat(
                "Untertitel (SRT) werden von transcribe.blood derzeit nicht unterstützt. Bitte wählen Sie „Text“ oder wechseln Sie zu whisper.blood."
            )
        }
        guard !request.translateToEnglish else {
            throw TranscriptionError.unsupportedTranslation
        }
        guard FileManager.default.isExecutableFile(atPath: binaryURL.path) else {
            throw TranscriptionError.missingBinary(binaryURL.path)
        }
        try validateLocalModelFile(modelURL)

        guard request.audioURL.isFileURL else {
            throw TranscriptionError.unsupportedInput("Nur lokale Dateien sind erlaubt.")
        }
        let ext = request.audioURL.pathExtension.lowercased()
        guard WhisperBloodEngine.supportedExtensions.contains(ext) else {
            throw TranscriptionError.unsupportedInput("Nicht unterstützte Dateiendung '.\(ext)'.")
        }
        try validateRegularNonSymlinkFile(request.audioURL, isModel: false)

        return try await gpuGate.withPermit {
            // Unmittelbar vor Ausführung erneut via lstat prüfen (kein URL-Cache), damit kein Symlink-Tausch erfolgt ist.
            try validateLocalModelFile(modelURL)
            try validateRegularNonSymlinkFile(request.audioURL, isModel: false)

            let start = Date()
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("wortlaut-tb-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let wavURL = tempDir.appendingPathComponent("input_16k.wav")
            guard FileManager.default.isExecutableFile(atPath: ffmpegURL.path) else {
                throw TranscriptionError.missingFfmpeg(ffmpegURL.path)
            }

            // Strikte Offline-Absicherung für ffmpeg: nur lokales file:-Protokoll.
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
            try validateLocalModelFile(modelURL)

            // Absoluter lokaler Dateipfad verhindert jeglichen automatischen Modell-Download durch die CLI.
            let args = [
                "-m", modelURL.standardizedFileURL.path,
                "-l", request.language.rawValue,
                wavURL.path,
            ]

            let output = try await runLocalSubprocess(
                executable: binaryURL,
                arguments: args,
                toolName: "transcribe.blood",
                timeoutSeconds: timeoutSeconds
            )

            let rawText = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawText.isEmpty else {
                throw TranscriptionError.emptyOutput
            }
            let cleaned = vocabulary.apply(to: rawText)
            let elapsedMs = max(1, Int(Date().timeIntervalSince(start) * 1000))

            return TranscriptionResult(
                sourceName: request.audioURL.lastPathComponent,
                text: cleaned,
                format: .text,
                detectedLanguage: request.language.rawValue,
                durationMs: elapsedMs
            )
        }
    }

    private func validateLocalModelFile(_ url: URL) throws {
        guard url.isFileURL else {
            throw TranscriptionError.missingModel(url.path)
        }
        guard url.pathExtension.lowercased() == "gguf" else {
            throw TranscriptionError.missingModel("Nur lokale .gguf-Modelldateien sind erlaubt (\(url.path)).")
        }
        try validateRegularNonSymlinkFile(url, isModel: true)
    }

    private func validateRegularNonSymlinkFile(_ url: URL, isModel: Bool) throws {
        var st = stat()
        guard Darwin.lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            if isModel {
                throw TranscriptionError.missingModel(url.path)
            } else {
                throw TranscriptionError.unsupportedInput(url.lastPathComponent)
            }
        }
    }
}
#endif
