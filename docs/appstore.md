# App-Store-Metadaten – Wortlaut (iOS)

Fertige Texte für App Store Connect (Deutsch, ohne Floskeln, Sie-Form).

## Grunddaten

- **Name (max. 30 Zeichen):** `Wortlaut – Offline Diktat` (25 Zeichen)
- **Untertitel (max. 30 Zeichen):** `Sprachmemos lokal zu Text` (25 Zeichen)
- **Kategorie:** Produktivität (Sekundär: Dienstprogramme)
- **Preis:** Kostenlos (Open Source, kein Abo, keine In-App-Käufe)
- **Bundle-ID (App):** `de.commcats.wortlaut.ios`
- **Bundle-ID (Share Extension):** `de.commcats.wortlaut.ios.share`
- **Bundle-ID (Keyboard Extension):** `de.commcats.wortlaut.ios.keyboard`
- **App Group:** `group.de.commcats.wortlaut`
- **Datenschutz-URL:** `https://github.com/AlexanderSmyslowski/wortlaut/blob/main/docs/privacy.md`
- **Support-URL:** `https://github.com/AlexanderSmyslowski/wortlaut/issues`
- **App-Datenschutz-Label:** **Daten werden nicht erhoben** (`NSPrivacyCollectedDataTypes = []`, kein Tracking)
- **Export-Compliance-Hinweis:** Wortlaut nutzt für den optionalen Ende-zu-Ende-iCloud-Sync ausschließlich Apples Betriebssystem-Kryptografie (`CryptoKit` AES-256-GCM & `Security`/iCloud-Schlüsselbund, keinerlei Drittanbieter-Kryptobibliotheken). Nach Apples Export-Compliance-Richtlinien erfordert ausschließliche Apple-OS-Standardkryptografie keine separate Export-Compliance-Dokumentation (`ITSAppUsesNonExemptEncryption = false`). Vor einer öffentlichen App-Store-Einreichung (insbesondere bei Vertrieb in Frankreich) Export-Compliance-Angaben in App Store Connect einmalig gegenprüfen.

## Werbetext (max. 170 Zeichen)

> Sprachnachrichten und Diktate direkt auf Ihrem iPhone in Text verwandeln – 100 % lokal ab Start, ohne Konto und ohne Abo. Mit Wörterbuch, Tastatur und Teilen-Menü.

## Beschreibung

Wortlaut verwandelt Sprachaufnahmen, Sprachmemos und geteilte Sprachnachrichten direkt auf Ihrem iPhone in sauberen Text oder SRT-Untertitel.

Alle Standard-Erkennungen laufen lokal über Apples On-Device-Spracherkennung (`requiresOnDeviceRecognition = true`). Ab Start bleibt alles zu 100 % lokal auf Ihrem Gerät – ohne Cloud-Konto, ohne eigene Server und ohne Abo. Erst auf Ihren ausdrücklichen Wunsch (Opt-in in den Einstellungen) können Sie Wörterbuch und Verlauf separat **Ende-zu-Ende-verschlüsselt** (AES-256-GCM über Ihren Apple-iCloud-Schlüsselbund) zwischen iPhone und Mac abgleichen – weder CommCats noch Apple können Inhalte lesen.

**Funktionen:**
- **Einhand-Aufnahme & direktes Bearbeiten:** Aufnahme am unteren Bildschirmrand starten, Text direkt antippen und ausbessern; Wortkorrekturen lassen sich mit einem Tipp als Wörterbuch-Regel merken.
- **Wortlaut-Tastatur & Teilen-Erweiterung:** Vollwertige deutsche QWERTZ-Tastatur ohne „Vollen Zugriff“ (komplett netzwerkfrei) mit oberer 1-Tipp-Leiste für Ihre bis zu 3 zuletzt freigegebenen Offline-Diktate – plus 1-Klick-Diktat über iPhone-Aktionstaste und Kurzbefehle. Sprachnachrichten aus WhatsApp oder Sprachmemos lassen sich direkt über das Teilen-Menü offline übernehmen.
- **Datei-Import:** M4A, MP3, WAV, OPUS, OGG, FLAC und MP4 aus der Dateien-App übernehmen.
- **Eigenes Wörterbuch:** Fachbegriffe hinterlegen oder das neutrale Starterset laden – optional über Ihr privates Apple-iCloud-Konto mit anderen eigenen Geräten abgleichbar.
- **Lokaler Verlauf (optionaler iCloud-Abgleich):** Die letzten 50 Transkripte bleiben lokal auf dem Gerät erhalten (jederzeit einzeln oder komplett löschbar) und lassen sich auf Wunsch in den Einstellungen mit Ihrem Mac abgleichen.
- **Quelloffen:** Vollständiger Quelltext auf GitHub unter MIT-Lizenz.

**Hinweis:** Für die Offline-Erkennung nutzt Wortlaut die auf Ihrem iPhone installierten Apple-Offline-Sprachpakete (Einstellungen → Allgemein → Tastatur → Diktierfunktion).

## Schlüsselwörter (max. 100 Zeichen)

`diktieren,transkribieren,sprachmemo,offline,sprachnachricht,whatsapp,untertitel,srt,text,lokal`

## Hinweise für das App-Review-Team (Apple)

> Wortlaut requires no account or login and operates no backend servers. All speech recognition runs strictly on-device via Apple's Speech framework with `requiresOnDeviceRecognition = true`. Audio files never leave the device.
> - Both iCloud sync options (vocabulary and transcript history) are OFF by default (strictly 100% local out of the box; separate opt-in toggles in Einstellungen / Wörterbuch). When enabled, payloads are encrypted end-to-end on-device with Apple CryptoKit (AES-256-GCM) using a key stored in Apple iCloud Keychain (fail-closed; no external servers, no third-party crypto).
> - Custom keyboard is a full German QWERTZ keyboard with `RequestsOpenAccess = false` (no Full Access required; strictly read-only App Group access for the top 3-dictation insertion bar, no external app launches per Guideline 4.4.1).
> - AppIntent ("Diktat für Tastatur starten") is exposed for iPhone Action Button / Shortcuts (`openAppWhenRun = true`, `requiresLocalDeviceAuthentication`).
> To test:
> 1. Tap "Aufnahme starten" at the bottom, speak a short sentence, and tap "Beenden".
> 2. Tap directly into the recognized text to edit a word and optionally tap "Merken" on the suggestion chip.
> 3. Alternatively, tap "Importieren" (top right) or share an audio file to "Wortlaut" via the iOS Share Sheet to transcribe offline.
> Note: On-device speech recognition requires an on-device dictation language installed on the test device (German or English).
