# Wortlaut

Quelloffene, 100 % lokale Diktier- und Transkriptions-App für Apple-Geräte – ohne Cloud, ohne Abo, ohne Fremd-Server.

![Wortlaut auf macOS](docs/wortlaut-macos.png)

**Wortlaut** besteht aus zwei Bausteinen:
- **`WortlautCore` (Swift Package):** Offline-Transkriptions-Schnittstelle, eigenes Wörterbuch (wortgrenzengenau, umlautsicher, JSON-Export für iCloud-Sync), ein rein lokaler OpenAI-kompatibler Endpunkt (`127.0.0.1`) und ein Ordner-Wächter für eingehende Sprachmemos.
- **`WortlautMac` (native SwiftUI-App):** Ruhige Drag-&-Drop-Oberfläche für M4A/MP3/WAV/MP4, eigenes Wörterbuch, Ein/Aus-Schalter für die lokale API (für Tools wie T3 Code, Raycast oder Skripte) und automatische Transkription aus einem iCloud- oder lokalen Eingangsordner.

## Ausbaustufen

1. **Stufe 1 (umgesetzt):** `WortlautCore` + `WortlautMac` auf Apple Silicon mit [`whisper.blood`](https://github.com/Heman10x-NGU/whisper.blood) (Multilingual / Deutsch, null Netzwerkzugriff), Wörterbuch, lokalem `/v1/audio/transcriptions`-Endpunkt und iCloud-Eingangsordner.
2. **Stufe 2 (geplant):** Native **iOS-App** (`WortlautIOS`) mit [TinyASR](https://github.com/dkaraush/tinyasr) (~35 MB, 75 Sprachen, Apache 2.0), Share Extension (WhatsApp-Sprachnachrichten & Sprachmemos direkt offline auf dem iPhone transkribieren), 1-Tap-Diktat und iCloud-Sync für das gemeinsame Wörterbuch.
3. **Stufe 3 (geplant):** Eigenständige Veröffentlichung von `WortlautCore` als einbindbares Swift-Package für fremde iOS- und macOS-Apps.

## Voraussetzungen (Stufe 1 · macOS)

- Apple Silicon Mac, macOS 15+, Xcode / Swift 6
- `whisper_blood` mit Multilingual-Unterstützung unter `~/.local/bin/whisper_blood`
- Sprachmodell `ggml-small.bin` unter `~/.local/share/whisper-blood/models/ggml-small.bin`
- `ffmpeg` (`brew install ffmpeg`)

## Bauen & Testen

```sh
swift test
swift run WortlautMac
```

## Lokale API für andere Apps

Wenn in **Wortlaut → Integration** die lokale API aktiviert ist, lauscht sie ausschließlich auf `127.0.0.1:48123` (nie im Netzwerk):

```sh
curl -s http://127.0.0.1:48123/health
curl -s -F file=@sprachmemo.m4a -F language=de \
  http://127.0.0.1:48123/v1/audio/transcriptions
```

## Lizenz

MIT – siehe [LICENSE](LICENSE).
