---
name: wortlaut-core
description: Integrate WortlautCore (Swift 6, iOS 18+, macOS 15+) for offline speech-to-text transcription, local 16 kHz PCM recording, custom non-cascading vocabulary replacement, SRT formatting, and App Group Share/Keyboard extension handoff.
---

# WortlautCore Integration Guide

Zero-dependency Swift 6 package for Apple platforms (`iOS 18+`, `macOS 15+`). Built-in default engines run strictly offline; custom engines implement `TranscriptionEngine`.

## Add Dependency

```swift
// Package.swift
dependencies: [
    .package(url: "https://github.com/AlexanderSmyslowski/wortlaut.git", from: "0.2.0"),
]
// Target dependency:
.product(name: "WortlautCore", package: "wortlaut")
```

## Public API Surface (Exact Signatures)

- **Facade (`WortlautTranscriber`, `Sendable`):**
  - `WortlautTranscriber.localDefault(vocabulary: Vocabulary = Vocabulary()) -> WortlautTranscriber` (macOS: `WhisperBloodEngine`, iOS: `AppleSpeechEngine`)
  - `WortlautTranscriber(engine: any TranscriptionEngine, vocabulary: Vocabulary = Vocabulary())`
  - `transcribeFile(at url: URL, language: TranscriptionLanguage = .german, format: OutputFormat = .text, translateToEnglish: Bool = false) async throws -> TranscriptionResult`
  - `withVocabulary(_ vocabulary: Vocabulary) -> WortlautTranscriber`
- **Custom Engine Protocol:**
  - `public protocol TranscriptionEngine: Sendable { func transcribe(_ request: TranscriptionRequest, vocabulary: Vocabulary) async throws -> TranscriptionResult }`
- **Languages & Formats:**
  - `TranscriptionLanguage`: `.german`, `.english`, `.auto`, `.code(String)` via `TranscriptionLanguage(isoCode:)` (99 Whisper ISO-639-1 codes validated).
  - `OutputFormat`: `.text`, `.srt`.
- **Built-in Offline Engines:**
  - iOS: `AppleSpeechEngine(timeoutSeconds: Int = 180)` — enforces `requiresOnDeviceRecognition = true`; throws `.onDeviceRecognitionUnavailable` if the on-device speech pack is missing (never falls back to cloud). Rejects `translateToEnglish: true`.
  - macOS: `WhisperBloodEngine(binaryURL:modelURL:ffmpegURL:timeoutSeconds:)` — runs `whisper_blood` + `ffmpeg -protocol_whitelist file` through `GPUJobGate.shared`.
  - macOS (optional): `TranscribeBloodEngine(binaryURL:modelURL:ffmpegURL:timeoutSeconds:)` — runs `chocochu/transcribe.blood` (Cohere Transcribe 2 / Parakeet Ultra / Qwen3-ASR) using a verified local `.gguf` file path (never passes bare model names that could trigger downloads). Text-only; rejects `.srt` and `translateToEnglish: true`.
- **Live Recording (`@MainActor AudioRecorder`):**
  - `startRecording() async throws -> URL` (16 kHz mono 16-bit PCM WAV in temp dir)
  - `stopRecording() throws -> URL` (always delete `url.deletingLastPathComponent()` once consumed!)
  - `cancelRecording()` (invalidates pending permission prompts and removes temp files)
- **Vocabulary (`Vocabulary`, `VocabRule`, `VocabularyStore`):**
  - Single-pass Unicode word-boundary replacement without cascading rules (`Vocabulary.apply(to:)`).
  - `Vocabulary.load(from:)` / `save(to:)` (atomic JSON); `VocabularyStore.merge(primary:secondary:)` deduplicates losslessly.
- **Subtitle & App-Extension Helpers:**
  - `SRTFormatter.format(segments: [TimedSegment], vocabulary: Vocabulary = Vocabulary()) -> String`
  - `SharedInbox.appGroup(identifier:)` — atomic `.staging-*` copy, symlink rejection, size limit, extension whitelist for Share Extensions.
  - `KeyboardBridge.appGroup(identifier:)` — `NSFileCoordinator` + single-FD `O_NOFOLLOW` + ID-guarded `markInserted(id:)` / `clearLatestResult(ifMatching:)` + strict `KeyboardDeepLink.parseDictateRequest(from:)`.

## Required `Info.plist` Keys & Constraints

- **iOS:** `NSMicrophoneUsageDescription` (`AudioRecorder`), `NSSpeechRecognitionUsageDescription` (`AppleSpeechEngine`).
- **macOS:** `NSMicrophoneUsageDescription` (`AudioRecorder`). Note: `WhisperBloodEngine` and `TranscribeBloodEngine` spawn local binaries; in App-Sandboxed macOS apps, bundle executables or supply a custom in-process `TranscriptionEngine`.
- **App Extensions:** Never call `UIApplication.shared` or undocumented URL openers from Keyboard Extensions (Apple Guideline 4.4.1 requires functionality even without Full Access). Always guard `KeyboardDeepLink` deep links with explicit user confirmation before activating the microphone.
