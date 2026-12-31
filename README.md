# Wortlaut

Quelloffene, 100 % lokale Diktier- und Transkriptions-App für Apple-Geräte – ohne Cloud, ohne Abo, ohne Fremd-Server.

![Wortlaut auf macOS](docs/wortlaut-macos.png)

<p align="left">
  <img src="docs/wortlaut-ios.png" alt="Wortlaut auf iOS" width="280" />
</p>

**Wortlaut** besteht aus drei Bausteinen:
- **`WortlautCore` (Swift Package):** Offline-Transkriptions-Schnittstelle, 16-kHz-PCM-Recorder (macOS & iOS), Apple-On-Device-Engine für iOS (`requiresOnDeviceRecognition = true`), SRT-Formatierung, eigenes Wörterbuch (wortgrenzengenau, umlautsicher, lokal oder in iCloud Drive), App-Group-Eingang für die Share Extension, rein lokaler OpenAI-kompatibler Endpunkt (`127.0.0.1`) und Ordner-Wächter für macOS.
- **`WortlautMac` (native SwiftUI-App für macOS):** Live-Mikrofon-Aufnahme (`⌘R`), Drag & Drop für M4A/MP3/WAV/MP4, Menüleisten-Zugriff, eigenes Wörterbuch mit iCloud-Drive-Speicherort, Ein/Aus-Schalter für die lokale API (für Tools wie T3 Code, Raycast oder Skripte) und automatische Transkription aus einem iCloud- oder lokalen Eingangsordner.
- **`WortlautIOS` + `WortlautShareExtension` (native SwiftUI-App für iOS 18+):** Einhand-Aufnahme direkt auf dem iPhone, Datei-Import aus „Dateien“, Share Extension für WhatsApp-Sprachnachrichten und Apple Sprachmemos, eigenes lokales Wörterbuch und strikt lokale On-Device-Spracherkennung.

## Ausbaustufen

1. **Stufe 1 (umgesetzt):** `WortlautCore` + `WortlautMac` auf Apple Silicon mit [`whisper.blood`](https://github.com/Heman10x-NGU/whisper.blood) (Multilingual / Deutsch, null Netzwerkzugriff), Wörterbuch, lokalem `/v1/audio/transcriptions`-Endpunkt und iCloud-Eingangsordner.
2. **Stufe 2 (umgesetzt):** Native **iOS-App** (`WortlautIOS`) + **Share Extension** (`WortlautShareExtension`) mit strikt lokaler Apple-On-Device-Spracherkennung, App-Group-Übergabe und Build-Skript (`scripts/build-tinyasr-xcframework.sh`) für die optionale [TinyASR](https://github.com/dkaraush/tinyasr)-Engine (~35 MB, 75 Sprachen, Apache 2.0).
3. **Stufe 3 (geplant):** Eigenständige Veröffentlichung von `WortlautCore` als einbindbares Swift-Package für fremde iOS- und macOS-Apps.

## Voraussetzungen

- **macOS (`WortlautMac`):** Apple Silicon Mac, macOS 15+, Xcode / Swift 6, `whisper_blood` unter `~/.local/bin/whisper_blood`, Sprachmodell `ggml-small.bin` unter `~/.local/share/whisper-blood/models/ggml-small.bin`, `ffmpeg` (`brew install ffmpeg`).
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

## Lokale API für andere Apps (macOS)

Wenn in **Wortlaut → Integration** die lokale API aktiviert ist, lauscht sie ausschließlich auf `127.0.0.1:48123` (nie im Netzwerk):

```sh
curl -s http://127.0.0.1:48123/health
curl -s -F file=@sprachmemo.m4a -F language=de \
  http://127.0.0.1:48123/v1/audio/transcriptions
```

## Lizenz

MIT – siehe [LICENSE](LICENSE).
