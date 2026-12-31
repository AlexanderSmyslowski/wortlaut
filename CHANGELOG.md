# Änderungsprotokoll

## 0.2.0 – 2026-12-31

### Neu
- **Stufe 2 (`WortlautIOS` + `WortlautShareExtension`):** Native SwiftUI-App für iOS 18+ mit Einhand-Aufnahme, Datei-Import, Share Extension für WhatsApp-Sprachnachrichten und Apple Sprachmemos, lokalem Wörterbuch und strikter Offline-Spracherkennung (`AppleSpeechEngine` mit `requiresOnDeviceRecognition = true`).
- **Stufe 3 (`WortlautCore`-SDK):** Öffentliche Fassade `WortlautTranscriber`, `SRTFormatter`, `SharedInbox`, Integrationsanleitung in `docs/SDK.md` und externer SDK-Test ohne `@testable`.
- **macOS v0.2:** Live-Mikrofon-Aufnahme (`⌘R`), Menüleisten-Zugriff, Finder-„Öffnen mit“, iCloud-Drive-Wörterbuch und `scripts/build-app.sh` für `dist/Wortlaut.app`.
- **TinyASR-Vorbereitung:** Build-Skript `scripts/build-tinyasr-xcframework.sh` (mit `--features c-api`) für Stufe 2b.
- **CI:** GitHub-Actions-Prüfung für `swift test`, `swift build` und den iOS-Simulator-Build (`WortlautIOS` + `WortlautShareExtension`).

## 0.1.0 – 2026-12-31

### Neu
- **Stufe 1 (`WortlautCore` + `WortlautMac`):** Offline-Transkription auf Apple Silicon mit `whisper.blood`, Drag & Drop, eigenes Wörterbuch, lokaler `127.0.0.1`-API-Endpunkt (`/v1/audio/transcriptions`) und Eingangsordner-Wächter.
