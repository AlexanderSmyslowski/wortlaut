# WortlautCore als Swift-Package einbinden

`WortlautCore` ist die eigenständige, UI-freie Kernbibliothek von Wortlaut (Swift 6, iOS 18+, macOS 15+, keine Dritt-Abhängigkeiten). Sie lässt sich direkt in eigene iOS- und macOS-Apps einbinden.

## 1. Abhängigkeit hinzufügen

### `Package.swift`

```swift
dependencies: [
    .package(url: "https://github.com/AlexanderSmyslowski/wortlaut.git", from: "0.2.0"),
],
targets: [
    .target(
        name: "MeineApp",
        dependencies: [
            .product(name: "WortlautCore", package: "wortlaut"),
        ]
    ),
]
```

### Xcode

**File → Add Package Dependencies…** öffnen, `https://github.com/AlexanderSmyslowski/wortlaut.git` eingeben (ab Version `0.2.0`) und das Produkt **`WortlautCore`** dem App-Target zuordnen.

## 2. Lokale Audiodatei offline transkribieren

```swift
import Foundation
import WortlautCore

let vocabulary = Vocabulary(rules: [
    VocabRule(canonical: "Wortlaut", aliases: ["Wort laut", "Wortlauf"]),
])

let transcriber = WortlautTranscriber.localDefault(vocabulary: vocabulary)
let result = try await transcriber.transcribeFile(
    at: audioURL,
    language: .german,
    format: .text
)
print(result.text)
```

`WortlautTranscriber.localDefault` wählt automatisch:
- **iOS 18+:** `AppleSpeechEngine` (`SFSpeechRecognizer` mit `requiresOnDeviceRecognition = true` – bricht mit klarer Meldung ab, falls das Offline-Sprachpaket fehlt, und sendet niemals Daten in die Cloud).
- **macOS 15+:** `WhisperBloodEngine` (`whisper_blood` + `ffmpeg` mit `-protocol_whitelist file`).
  - **Laufzeitvoraussetzungen auf macOS:** Apple Silicon, externes Sprachmodell (`~/.local/share/whisper-blood/models/ggml-small.bin`), ausführbares `whisper_blood` (`~/.local/bin/whisper_blood`) und `ffmpeg`. In streng sandboxed macOS-Apps (App Sandbox) lassen sich externe Programme außerhalb des App-Bundles nicht direkt starten – dort müssen eigene Programme eingebettet oder eine eigene `TranscriptionEngine` übergeben werden.

## 3. Live-Aufnahme + Offline-Transkription

```swift
import Foundation
import WortlautCore

@MainActor
final class DictationController {
    private let recorder = AudioRecorder()
    private let transcriber = WortlautTranscriber.localDefault()

    func start() async throws {
        _ = try await recorder.startRecording()
    }

    func stopAndTranscribe() async throws -> String {
        let wavURL = try recorder.stopRecording()
        defer { try? FileManager.default.removeItem(at: wavURL.deletingLastPathComponent()) }
        let result = try await transcriber.transcribeFile(at: wavURL, language: .german)
        return result.text
    }

    func cancel() {
        recorder.cancelRecording()
    }
}
```

### Erforderliche `Info.plist`-Hinweise

- **iOS:** `NSMicrophoneUsageDescription` (für `AudioRecorder`) und `NSSpeechRecognitionUsageDescription` (für `AppleSpeechEngine`).
- **macOS:** `NSMicrophoneUsageDescription` (für `AudioRecorder`).

## 4. Eigene Offline-Engine anbinden (z. B. TinyASR oder CoreML)

Jede eigene Engine muss lediglich das Protokoll `TranscriptionEngine` erfüllen:

```swift
import WortlautCore

struct CustomOfflineEngine: TranscriptionEngine {
    func transcribe(_ request: TranscriptionRequest, vocabulary: Vocabulary) async throws -> TranscriptionResult {
        // Lokale Modellausführung ...
        let rawText = "Erkannter Text"
        return TranscriptionResult(
            sourceName: request.audioURL.lastPathComponent,
            text: vocabulary.apply(to: rawText),
            format: request.format,
            detectedLanguage: request.language.rawValue,
            durationMs: 120
        )
    }
}

let transcriber = WortlautTranscriber(engine: CustomOfflineEngine(), vocabulary: vocabulary)
```

## Enthaltene Bausteine in `WortlautCore`

| Baustein | Plattform | Zweck |
|---|---|---|
| `WortlautTranscriber` | iOS, macOS | Kompakter Einstieg für Offline-Transkription + Wörterbuch |
| `AudioRecorder` | iOS, macOS | 16-kHz-Mono-16-Bit-PCM-WAV-Aufnahme mit Freigabeprüfung |
| `Vocabulary` / `VocabularyStore` | iOS, macOS | Wortgrenzengenaue Einmal-Ersetzung ohne Kaskaden + JSON-Speicher |
| `SRTFormatter` | iOS, macOS | Gruppiert zeitgestempelte Segmente in gültige SRT-Untertitel |
| `SharedInbox` | iOS, macOS | Atomare Übergabe geteilter Audiodateien per App Group (Symlink- & Größenprüfung) |
| `AppleSpeechEngine` | iOS | Strikte Offline-Spracherkennung über Apples Speech-Framework |
| `WhisperBloodEngine` | macOS | Lokale Metal-Transkription mit `whisper_blood` + `ffmpeg` |
| `TranscribeBloodEngine` | macOS | Optionale Metal-Engine für `chocochu/transcribe.blood` (Cohere Transcribe 2 Nano, Parakeet Ultra, Qwen3-ASR) mit strikt lokalem `.gguf`-Pfad |
| `LocalAPIServer` | macOS | Rein lokaler `127.0.0.1`-Endpunkt (`/v1/audio/transcriptions`) |
| `FolderWatcher` | macOS | Überwacht einen lokalen oder iCloud-Eingangsordner |
