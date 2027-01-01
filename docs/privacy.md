# Datenschutzerklärung – Wortlaut (iOS & macOS)

Stand: 01.01.2027

## 1. Grundsatz

**Wortlaut** verarbeitet Sprache vollständig lokal auf Ihrem Gerät. Der Anbieter betreibt keine eigenen Server für Audio-, Transkriptions- oder Nutzerdaten.

## 2. Welche Daten verarbeitet die App lokal?

- **Mikrofonaufnahmen, Besprechungen und importierte/geteilte Audiodateien:** Werden ausschließlich lokal auf Ihrem Gerät transkribiert (`Apple On-Device Spracherkennung` mit `requiresOnDeviceRecognition = true` auf iOS, `whisper_blood` oder `transcribe.blood` auf macOS). Audiodateien verlassen Ihr Gerät zu keinem Zeitpunkt über die App. Im sichtbaren **Besprechungs- & Begehungs-Modus** verlangt Wortlaut vor jedem Start Ihre Bestätigung, dass alle Anwesenden einverstanden sind; temporäre Audio-Abschnitte werden nach erfolgreicher Transkription automatisch gelöscht.
- **Diktat-Verlauf und optionaler Ende-zu-Ende-iCloud-Abgleich (iPhone ↔ Mac):** Die letzten Transkripte (bis zu 50 Einträge) werden geschützt lokal auf Ihrem Gerät gespeichert (`Application Support`, vom iCloud-Gerätebackup ausgenommen). **Standardmäßig bleibt der Verlauf zu 100 % lokal.** Erst wenn Sie in den Einstellungen aktiv **„Verlauf über iCloud synchronisieren“** einschalten (Opt-in), verschlüsselt Wortlaut die jüngsten Transkripte vor dem Verlassen Ihres Geräts **Ende-zu-Ende per AES-256-GCM (`Apple CryptoKit`)** mit einem zufälligen 256-Bit-Schlüssel, der ausschließlich in Ihrem **Apple-iCloud-Schlüsselbund** liegt (`kSecAttrSynchronizable = true`). Weder CommCats noch Apple können die Inhalte im Klartext lesen. Ist der iCloud-Schlüsselbund auf einem Gerät ausgeschaltet oder fehlt der Schlüssel noch, werden niemals Klartextdaten hochgeladen und andere Geräte entschlüsseln erst nach Schlüsselübertragung (Fail-Closed).
- **Löschverhalten:** Wenn Sie einen Verlaufseintrag oder den gesamten Verlauf löschen, wird der Text sofort lokal entfernt. Bei aktiviertem iCloud-Abgleich wird eine dauerhafte Löschmarke (nur Eintrag-ID und Zeitstempel, innerhalb des verschlüsselten Umschlags) abgeglichen, damit der gelöschte Eintrag auch auf Ihren anderen Geräten entfernt wird und nicht zurückkehrt.
- **Eigenes Wörterbuch und optionaler Ende-zu-Ende-iCloud-Abgleich:** Ihr persönliches Wörterbuch (nur Schreibweisen und Varianten, niemals Audio) wird **standardmäßig zu 100 % lokal** auf Ihrem Gerät gespeichert (`Application Support`). Erst wenn Sie den Schalter **„Wörterbuch über iCloud synchronisieren“** bewusst aktivieren (Opt-in), gleicht Wortlaut die Begriffe **Ende-zu-Ende-verschlüsselt (AES-256-GCM)** über denselben Apple-iCloud-Schlüsselbund-Schlüssel zwischen Ihren eigenen Apple-Geräten ab. Bei einem Wechsel des Apple-iCloud-Kontos wird der Abgleich für Wörterbuch und Verlauf jeweils getrennt pausiert, bis Sie ausdrücklich zustimmen.
- **Teilen-Erweiterung & Zwischenablage (iOS):** Die Teilen-Erweiterung kopiert eine von Ihnen aktiv geteilte Audiodatei ausschließlich lokal in die App-Gruppe auf Ihrem iPhone. Auf Wunsch (in den Einstellungen abschaltbar) kopiert Wortlaut ein fertiggestelltes Diktat oder eine bewusst abgeschlossene Textbearbeitung im Vordergrund automatisch in die lokale iOS-Zwischenablage; bei Hintergrund-Sync oder App-Start wird die Zwischenablage niemals verändert.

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

Wortlaut processes all voice recordings and shared audio files strictly on-device (`requiresOnDeviceRecognition = true` on iOS). Audio files never leave your device. Out of the box, everything—including your personal vocabulary and recent transcript history (up to 50 entries, excluded from iCloud device backup)—stays 100% local with no cloud account required. If you explicitly opt in to private Apple iCloud sync in Settings, Wortlaut encrypts vocabulary and/or recent transcript history end-to-end on-device with AES-256-GCM (Apple CryptoKit) using a random 256-bit key stored exclusively in your Apple iCloud Keychain (`kSecAttrSynchronizable = true`), so neither CommCats nor Apple can read your synced content (fail-closed: never writes plaintext; other devices only decrypt once Apple iCloud Keychain delivers the key). Deleting an entry removes it locally and propagates a lightweight deletion marker inside the encrypted envelope if sync is enabled. When enabled in Settings, completed foreground dictations or edits are copied directly to the local iOS pasteboard (never touched during background sync or launch). We operate no servers and do not collect, track, or share any personal data or analytics. Source code is open under the MIT license at https://github.com/AlexanderSmyslowski/wortlaut.
