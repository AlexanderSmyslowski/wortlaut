import Foundation

/// Kompakter Einstiegspunkt für Dritt-Apps, die `WortlautCore` als Swift-Package einbinden.
/// Bündelt eine Offline-Engine (`AppleSpeechEngine` als 0-Klick-Standard auf iOS & macOS,
/// oder `WhisperBloodEngine` auf macOS, wenn lokal eingerichtet) mit einem persönlichen Wörterbuch.
public struct WortlautTranscriber: Sendable {
    public static let sdkVersion = "1.0.0"

    public let engine: any TranscriptionEngine
    public let vocabulary: Vocabulary

    public init(engine: any TranscriptionEngine, vocabulary: Vocabulary = Vocabulary()) {
        self.engine = engine
        self.vocabulary = vocabulary
    }

    #if os(macOS) || os(iOS)
    /// Erstellt einen Transcriber mit der passenden lokalen Standard-Engine für die aktuelle Plattform.
    /// Auf macOS wird `WhisperBloodEngine` genutzt, wenn Programm, Modell und `ffmpeg` lokal vorhanden sind;
    /// ansonsten greift sofort `AppleSpeechEngine` ohne Zusatzprogramme.
    public static func localDefault(vocabulary: Vocabulary = Vocabulary()) -> WortlautTranscriber {
        #if os(macOS)
        let whisper = WhisperBloodEngine()
        let fm = FileManager.default
        if fm.isExecutableFile(atPath: whisper.binaryURL.path),
           fm.fileExists(atPath: whisper.modelURL.path),
           fm.isExecutableFile(atPath: whisper.ffmpegURL.path) {
            return WortlautTranscriber(engine: whisper, vocabulary: vocabulary)
        }
        return WortlautTranscriber(engine: AppleSpeechEngine(), vocabulary: vocabulary)
        #elseif os(iOS)
        return WortlautTranscriber(engine: AppleSpeechEngine(), vocabulary: vocabulary)
        #endif
    }
    #endif

    /// Gibt eine Kopie mit aktualisiertem Wörterbuch zurück.
    public func withVocabulary(_ vocabulary: Vocabulary) -> WortlautTranscriber {
        WortlautTranscriber(engine: engine, vocabulary: vocabulary)
    }

    /// Transkribiert eine lokale Audiodatei über die konfigurierte Engine (mit den eingebauten Standard-Engines vollständig offline).
    public func transcribeFile(
        at url: URL,
        language: TranscriptionLanguage = .german,
        format: OutputFormat = .text,
        translateToEnglish: Bool = false
    ) async throws -> TranscriptionResult {
        let request = TranscriptionRequest(
            audioURL: url,
            language: language,
            format: format,
            translateToEnglish: translateToEnglish
        )
        return try await engine.transcribe(request, vocabulary: vocabulary)
    }
}
