# Datenschutzerklärung – Wortlaut (iOS & macOS)

Stand: 01.01.2027

## 1. Grundsatz

**Wortlaut** verarbeitet Sprache vollständig lokal auf Ihrem Gerät. Der Anbieter betreibt keine eigenen Server für Audio-, Transkriptions- oder Nutzerdaten.

## 2. Welche Daten verarbeitet die App lokal?

- **Mikrofonaufnahmen und importierte/geteilte Audiodateien:** Werden ausschließlich lokal auf Ihrem Gerät transkribiert (`Apple On-Device Spracherkennung` mit `requiresOnDeviceRecognition = true` auf iOS, `whisper_blood` oder `transcribe.blood` auf macOS). Audiodateien und Transkripte verlassen Ihr Gerät zu keinem Zeitpunkt über die App. Temporäre Aufnahmen werden nach abgeschlossener Transkription automatisch gelöscht.
- **Eigenes Wörterbuch und optionaler iCloud-Abgleich:** Ihr persönliches Wörterbuch (nur die hinterlegten Schreibweisen und Varianten, niemals Audio oder Transkripte) wird lokal auf Ihrem Gerät gespeichert (`Application Support`). Auf iOS (und entsprechend signierten macOS-Builds) kann Wortlaut das Wörterbuch über Apples privaten **iCloud Key-Value-Speicher** (`NSUbiquitousKeyValueStore`) geräteübergreifend zwischen Ihren eigenen Apple-Geräten abgleichen; dabei gelten die Datenschutzbedingungen von Apple. Sie können den iCloud-Abgleich jederzeit in der App deaktivieren, um das Wörterbuch ausschließlich lokal zu behalten. Auf macOS steht alternativ die lokale Datei oder Ihr eigener iCloud-Drive-Ordner zur Wahl.
- **Teilen- und Tastatur-Erweiterung (iOS):** Kopiert eine von Ihnen aktiv geteilte Audiodatei bzw. einen von Ihnen freigegebenen Diktattext ausschließlich lokal in die App-Gruppe auf Ihrem iPhone, damit Wortlaut offline transkribieren und Text in andere Apps einfügen kann.

## 3. Keine Weitergabe, kein Tracking, keine Werbung

Wortlaut enthält keine Analyse-SDKs, keine Werbenetzwerke, keine Absturz-Telemetrie und kein Tracking. Es werden keine personenbezogenen Daten an den Anbieter oder Dritte übermittelt.

## 4. Open Source

Der vollständige Quellcode ist öffentlich einsehbar unter:
https://github.com/AlexanderSmyslowski/wortlaut

## 5. Kontakt & Support

Alexander Smyslowski  
GitHub Issues / Support: https://github.com/AlexanderSmyslowski/wortlaut/issues

---

# Privacy Policy – Wortlaut (English Summary)

Wortlaut processes all voice recordings, shared audio files, and transcripts strictly on-device (`requiresOnDeviceRecognition = true` on iOS). Audio and transcripts never leave your device. Your personal vocabulary rules (terms and aliases only) are stored locally and can optionally sync across your own Apple devices via Apple's private iCloud Key-Value Storage (`NSUbiquitousKeyValueStore`), which you can disable at any time inside the app. We operate no servers and do not collect, track, or share any personal data or analytics. Source code is open under the MIT license at https://github.com/AlexanderSmyslowski/wortlaut.
