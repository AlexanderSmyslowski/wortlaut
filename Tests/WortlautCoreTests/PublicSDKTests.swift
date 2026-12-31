import Foundation
import Testing
import WortlautCore

/// Prüft die öffentliche Swift-Package-Schnittstelle bewusst ohne `@testable`,
/// genau so, wie externe iOS- und macOS-Apps `WortlautCore` einbinden.
private struct PublicEchoEngine: TranscriptionEngine {
    func transcribe(_ request: TranscriptionRequest, vocabulary: Vocabulary) async throws -> TranscriptionResult {
        let mode = request.translateToEnglish ? "translate" : "transcribe"
        let applied = vocabulary.apply(to: "Test für Wort laut in \(request.language.rawValue) (\(request.format.rawValue), \(mode))")
        return TranscriptionResult(
            sourceName: request.audioURL.lastPathComponent,
            text: applied,
            format: request.format,
            detectedLanguage: request.language.rawValue,
            durationMs: 5
        )
    }
}

@Test("Öffentliche SDK-Fassade WortlautTranscriber funktioniert ohne @testable")
func publicSDKFacadeWorksExternally() async throws {
    let vocab = Vocabulary(rules: [
        VocabRule(canonical: "Wortlaut", aliases: ["Wort laut"]),
    ])
    let base = WortlautTranscriber(engine: PublicEchoEngine())
    let configured = base.withVocabulary(vocab)

    let dummyURL = URL(fileURLWithPath: "/tmp/demo.wav")
    let result = try await configured.transcribeFile(at: dummyURL, language: .german, format: .text)

    #expect(result.sourceName == "demo.wav")
    #expect(result.text == "Test für Wortlaut in de (text, transcribe)")
    #expect(result.detectedLanguage == "de")
    #expect(WortlautTranscriber.sdkVersion == "0.2.0")

    let srtTranslated = try await configured.transcribeFile(
        at: dummyURL,
        language: .english,
        format: .srt,
        translateToEnglish: true
    )
    #expect(srtTranslated.format == .srt)
    #expect(srtTranslated.detectedLanguage == "en")
    #expect(srtTranslated.text == "Test für Wortlaut in en (srt, translate)")

    // Prüft zusätzlich, dass localDefault() auf macOS/iOS öffentlich kompiliert.
    let local = WortlautTranscriber.localDefault(vocabulary: vocab)
    #expect(local.vocabulary == vocab)
}
