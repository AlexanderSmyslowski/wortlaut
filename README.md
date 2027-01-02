# Wortlaut

Quelloffene Diktier- und Transkriptions-App für Apple-Geräte: die eingebauten Standard-Engines arbeiten vollständig lokal ohne Fremd-Server und ohne Abo (iCloud Drive für Wörterbuch/Eingangsordner auf macOS ist optional).

![Wortlaut auf macOS](docs/wortlaut-macos.png)

<p align="left">
  <img src="docs/wortlaut-ios.png" alt="Wortlaut auf iOS" width="280" />
</p>

**Wortlaut** besteht aus drei Bausteinen:
- **`WortlautCore` (Swift Package):** Offline-Transkriptions-Schnittstelle, 16-kHz-PCM-Recorder (macOS & iOS), Apple-On-Device-Engine für iOS & macOS (`requiresOnDeviceRecognition = true`), SRT-Formatierung, eigenes Wörterbuch (wortgrenzengenau, umlautsicher, lokal oder in iCloud Drive), App-Group-Eingang für die Share Extension, rein lokaler OpenAI-kompatibler Endpunkt (`127.0.0.1`) und Ordner-Wächter für macOS.
- **`WortlautMac` (native SwiftUI-App für macOS):** Live-Mikrofon-Aufnahme (`⌘R`), Drag & Drop für M4A/MP3/WAV/MP4, Menüleisten-Zugriff, eigenes Wörterbuch mit iCloud-Drive-Speicherort, Ein/Aus-Schalter für die lokale API (für Tools wie T3 Code, Raycast oder Skripte) und automatische Transkription aus einem iCloud- oder lokalen Eingangsordner.
- **`WortlautIOS` + `WortlautShareExtension` (native SwiftUI-App für iOS 18+):** Einhand-Aufnahme direkt auf dem iPhone, Datei-Import aus „Dateien“, Share Extension für WhatsApp-Sprachnachrichten und Apple Sprachmemos, eigenes lokales Wörterbuch und strikt lokale On-Device-Spracherkennung.

## Ausbaustufen

1. **Stufe 1 (umgesetzt):** `WortlautCore` + `WortlautMac` auf Apple Silicon mit [`whisper.blood`](https://github.com/Heman10x-NGU/whisper.blood) (Multilingual / Deutsch, null Netzwerkzugriff), Wörterbuch, lokalem `/v1/audio/transcriptions`-Endpunkt und iCloud-Eingangsordner.
2. **Stufe 2 (umgesetzt):** Native **iOS-App** (`WortlautIOS`) + **Share Extension** (`WortlautShareExtension`) mit strikt lokaler Apple-On-Device-Spracherkennung, 1-Klick-`AppIntent` (Aktionstaste / Kurzbefehle), lokalem Auto-Kopieren, sichtbarem **Besprechungs- & Begehungs-Modus** (Abschnittsmarken, Segmentierung, optionale Offline-CoreML-Sprechertrennung als Beta, Markdown-Protokoll auf iOS & macOS), optionalem Ende-zu-Ende-iCloud-Abgleich und Build-Skript (`scripts/build-tinyasr-xcframework.sh`) für die optionale [TinyASR](https://github.com/dkaraush/tinyasr)-Engine (~35 MB, 75 Sprachen, Apache 2.0).
3. **Stufe 3 (umgesetzt):** Eigenständige Einbindung von `WortlautCore` als Swift-Package (`WortlautTranscriber`, `AudioRecorder`, `Vocabulary`, `AppleSpeechEngine`, `WhisperBloodEngine`, `TranscribeBloodEngine`) für fremde iOS- und macOS-Apps – siehe [docs/SDK.md](docs/SDK.md), [SKILL.md](SKILL.md) und [CHANGELOG.md](CHANGELOG.md).
4. **Stufe 4 (geplant):** **Persönliches Stimm-Finetuning** – 15 kurze Beispielsätze einsprechen, Trainingspaket (16-kHz-WAV + Wörterbuch-Text) für ein eigenes ~35-MB-TinyASR-Modell erzeugen und danach lokal auf iPhone und Mac laden.

## Voraussetzungen

- **macOS (`WortlautMac`):** Apple Silicon Mac, macOS 15+. Startet sofort ohne Zusatzprogramme mit **Apple On-Device** (`requiresOnDeviceRecognition = true`). Optional lassen sich unter **Integration → Offline-Motor** zusätzlich schnelle lokale CLI-Engines wählen (`ffmpeg` via `brew install ffmpeg` erforderlich):
  - Optional: `whisper_blood` (`~/.local/bin/whisper_blood`) + `ggml-small.bin` (`~/.local/share/whisper-blood/models/ggml-small.bin`) – wird automatisch gewählt, wenn lokal vorhanden
  - Optional: [`transcribe.blood`](https://github.com/chocochu/transcribe.blood) (`brew install chocochu/tap/transcribe-blood && transcribe models pull cohere-nano` für Cohere Transcribe 2 Nano / Parakeet Ultra)
- **iOS (`WortlautIOS`):** Xcode 16+, iOS 18+, für physische iPhones ein eigenes Apple-Entwicklerteam + App Group `group.de.commcats.wortlaut` (für den iOS-Simulator genügt Xcode ohne Signatur).

## Bauen & Testen

```sh
# Kernbibliothek testen (inkl. macOS-Offline-E2E)
swift test

# macOS-App starten oder als eigenständiges Bundle bauen
swift run WortlautMac
sh scripts/build-app.sh
open dist/Wortlaut.app

# iOS-App + Share Extension im Simulator bauen
xcodebuild -project ios/WortlautIOS.xcodeproj \
  -scheme WortlautIOS \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build

# Optional: TinyASR-XCFramework (Stufe 2b, erfordert Rust)
sh scripts/build-tinyasr-xcframework.sh
```

## Als Swift-Package in eigene Apps einbinden

```swift
// Package.swift
.package(url: "https://github.com/AlexanderSmyslowski/wortlaut.git", from: "1.0.0")
```

```swift
import WortlautCore

let transcriber = WortlautTranscriber.localDefault(
    vocabulary: Vocabulary(rules: [VocabRule(canonical: "Wortlaut", aliases: ["Wort laut"])])
)
let result = try await transcriber.transcribeFile(at: audioURL, language: .german)
```

Ausführliche Beispiele (Live-Aufnahme, `Info.plist`-Hinweise, eigene Engine) stehen in [docs/SDK.md](docs/SDK.md); für KI-Agenten liegt zusätzlich eine kompakte [SKILL.md](SKILL.md) direkt im Repo.

## Lokale API für andere Apps (macOS)

Wenn in **Wortlaut → Integration** die lokale API aktiviert ist, lauscht sie ausschließlich auf `127.0.0.1:48123` (nie im Netzwerk):

```sh
curl -s http://127.0.0.1:48123/health
curl -s -F file=@sprachmemo.m4a -F language=de \
  http://127.0.0.1:48123/v1/audio/transcriptions
```

## Lizenz

MIT – siehe [LICENSE](LICENSE).
