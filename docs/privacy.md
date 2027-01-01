# Datenschutzerklärung – Wortlaut (iOS & macOS)

Stand: 01.01.2027

## 1. Grundsatz

**Wortlaut** verarbeitet Sprache vollständig lokal auf Ihrem Gerät. Der Anbieter betreibt keine eigenen Server für Audio-, Transkriptions- oder Nutzerdaten.

## 2. Welche Daten verarbeitet die App lokal?

- **Mikrofonaufnahmen und importierte/geteilte Audiodateien:** Werden ausschließlich lokal auf Ihrem Gerät transkribiert (`Apple On-Device Spracherkennung` mit `requiresOnDeviceRecognition = true` auf iOS, `whisper_blood` oder `transcribe.blood` auf macOS). Audiodateien verlassen Ihr Gerät zu keinem Zeitpunkt über die App. Temporäre Aufnahmen werden nach abgeschlossener Transkription automatisch gelöscht.
- **Diktat-Verlauf und optionaler iCloud-Abgleich (iPhone ↔ Mac):** Die letzten Transkripte (bis zu 50 Einträge) werden geschützt lokal auf Ihrem Gerät gespeichert (`Application Support`, vom iCloud-Gerätebackup ausgenommen). **Standardmäßig bleibt der Verlauf zu 100 % lokal.** Erst wenn Sie in den Einstellungen aktiv **„Verlauf über iCloud synchronisieren“** einschalten (Opt-in), gleicht Wortlaut die jüngsten Transkripte über Apples privaten **iCloud Key-Value-Speicher** (`NSUbiquitousKeyValueStore`, Standard-iCloud-Schutz von Apple, derzeit noch ohne Ende-zu-Ende-Verschlüsselung; kein Fremdserver) zwischen Ihren eigenen Apple-Geräten ab. Bitte synchronisieren Sie darüber keine sensiblen Kundendaten oder Passwörter.
- **Löschverhalten:** Wenn Sie einen Verlaufseintrag oder den gesamten Verlauf löschen, wird der Text sofort lokal sowie aus der lokalen Tastatur-Brücke entfernt. Bei aktiviertem iCloud-Abgleich wird eine dauerhafte Löschmarke (nur Eintrag-ID und Zeitstempel, ohne Textinhalt) abgeglichen, damit der gelöschte Eintrag auch auf Ihren anderen Geräten entfernt wird und nicht zurückkehrt.
- **Eigenes Wörterbuch und optionaler iCloud-Abgleich:** Ihr persönliches Wörterbuch (nur Schreibweisen und Varianten, niemals Audio) wird **standardmäßig zu 100 % lokal** auf Ihrem Gerät gespeichert (`Application Support`). Erst wenn Sie den Schalter **„Wörterbuch über iCloud synchronisieren“** bewusst aktivieren (Opt-in), gleicht Wortlaut die Begriffe über Apples privaten **iCloud Key-Value-Speicher** (`NSUbiquitousKeyValueStore`, Standard-iCloud-Schutz von Apple) zwischen Ihren eigenen Apple-Geräten ab. Bei einem Wechsel des Apple-iCloud-Kontos wird der Abgleich für Wörterbuch und Verlauf jeweils getrennt pausiert, bis Sie ausdrücklich zustimmen.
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

Wortlaut processes all voice recordings and shared audio files strictly on-device (`requiresOnDeviceRecognition = true` on iOS). Audio files never leave your device. Out of the box, everything—including your personal vocabulary and recent transcript history (up to 50 entries, excluded from iCloud device backup)—stays 100% local with no cloud account required. You can optionally opt in to separate private Apple iCloud Key-Value Storage (`NSUbiquitousKeyValueStore`) toggles in Settings for vocabulary and/or recent transcript history across your own Apple devices (standard Apple iCloud protection, not yet end-to-end encrypted; please do not sync sensitive client data or passwords). Deleting an entry removes it locally, clears any matching keyboard-bridge copy, and propagates a lightweight deletion marker (ID + timestamp only) if sync is enabled. We operate no servers and do not collect, track, or share any personal data or analytics. Source code is open under the MIT license at https://github.com/AlexanderSmyslowski/wortlaut.
