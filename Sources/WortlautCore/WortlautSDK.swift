import Foundation

/// Kompakter Einstiegspunkt für Dritt-Apps, die `WortlautCore` als Swift-Package einbinden.
/// Bündelt eine Offline-Engine (`WhisperBloodEngine` auf macOS, `AppleSpeechEngine` auf iOS)
/// mit einem persönlichen Wörterbuch.
public struct WortlautTranscriber: Sendable {
    public static let sdkVersion = "0.2.0"

    public let engine: any TranscriptionEngine
    public let vocabulary: Vocabulary

    public init(engine: any TranscriptionEngine, vocabulary: Vocabulary = Vocabulary()) {
        self.engine = engine
        self.vocabulary = vocabulary
    }

    #if os(macOS) || os(iOS)
    /// Erstellt einen Transcriber mit der passenden lokalen Standard-Engine für die aktuelle Plattform.
    public static func localDefault(vocabulary: Vocabulary = Vocabulary()) -> WortlautTranscriber {
        #if os(macOS)
        return WortlautTranscriber(engine: WhisperBloodEngine(), vocabulary: vocabulary)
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
