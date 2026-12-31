# App-Store-Metadaten – Wortlaut (iOS)

Fertige Texte für App Store Connect (Deutsch, ohne Floskeln, Sie-Form).

## Grunddaten

- **Name (max. 30 Zeichen):** `Wortlaut – Offline Diktat` (25 Zeichen)
- **Untertitel (max. 30 Zeichen):** `Sprachmemos lokal zu Text` (25 Zeichen)
- **Kategorie:** Produktivität (Sekundär: Dienstprogramme)
- **Preis:** Kostenlos (Open Source, kein Abo, keine In-App-Käufe)
- **Bundle-ID (App):** `de.commcats.wortlaut.ios`
- **Bundle-ID (Share Extension):** `de.commcats.wortlaut.ios.share`
- **App Group:** `group.de.commcats.wortlaut`
- **Datenschutz-URL:** `https://github.com/AlexanderSmyslowski/wortlaut/blob/main/docs/privacy.md`
- **Support-URL:** `https://github.com/AlexanderSmyslowski/wortlaut/issues`
- **App-Datenschutz-Label:** **Daten werden nicht erhoben** (`NSPrivacyCollectedDataTypes = []`, kein Tracking)

## Werbetext (max. 170 Zeichen)

> Sprachnachrichten und Diktate direkt auf Ihrem iPhone in Text verwandeln – ohne Cloud, ohne Konto und ohne Abo. Mit eigenem Wörterbuch und Teilen-Erweiterung.

## Beschreibung

Wortlaut verwandelt Sprachaufnahmen, Sprachmemos und geteilte Sprachnachrichten direkt auf Ihrem iPhone in sauberen Text oder SRT-Untertitel.

Alle Standard-Erkennungen laufen lokal über Apples On-Device-Spracherkennung (`requiresOnDeviceRecognition = true`). Ihre Aufnahmen werden nicht auf fremde Server hochgeladen – Sie brauchen weder ein Benutzerkonto noch ein Abo.

**Funktionen:**
- **Einhand-Aufnahme:** Aufnahme direkt am unteren Bildschirmrand starten, pausenfrei sichern und in Text oder SRT-Untertitel umwandeln.
- **Teilen aus anderen Apps:** Sprachnachrichten aus WhatsApp oder Apple Sprachmemos über das Teilen-Menü direkt an Wortlaut übergeben und offline transkribieren.
- **Datei-Import:** M4A, MP3, WAV, OPUS, OGG, FLAC und MP4 aus der Dateien-App übernehmen.
- **Eigenes Wörterbuch:** Fachbegriffe, Namen und Firmenbezeichnungen hinterlegen – Wortlaut korrigiert typische Hörfehler automatisch beim Transkribieren.
- **Kopieren & Teilen:** Fertigen Text mit einem Tipp kopieren oder direkt an E-Mails, Notizen und andere Apps weitergeben.
- **Quelloffen:** Vollständiger Quelltext auf GitHub unter MIT-Lizenz.

**Hinweis:** Für die Offline-Erkennung nutzt Wortlaut die auf Ihrem iPhone installierten Apple-Offline-Sprachpakete (Einstellungen → Allgemein → Tastatur → Diktierfunktion).

## Schlüsselwörter (max. 100 Zeichen)

`diktieren,transkribieren,sprachmemo,offline,sprachnachricht,whatsapp,untertitel,srt,text,lokal`

## Hinweise für das App-Review-Team (Apple)

> Wortlaut requires no account or login. All speech recognition runs strictly on-device via Apple's Speech framework with `requiresOnDeviceRecognition = true`. To test:
> 1. Tap "Aufnahme starten" at the bottom, speak a short sentence, and tap "Beenden".
> 2. Alternatively, share any audio file (e.g. from Voice Memos or Files) to "Wortlaut" via the iOS Share Sheet and open Wortlaut to transcribe it offline.
> Note: On-device speech recognition requires an on-device dictation language installed on the test device (German or English).
