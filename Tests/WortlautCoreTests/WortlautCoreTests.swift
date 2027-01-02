import Foundation
import Network
import Testing
@testable import WortlautCore
@testable import WortlautDiarization

@Test("Wörterbuch ersetzt Aliase wortgrenzengenau ohne Kaskaden")
func vocabularyWordBoundariesAndNoCascade() {
    let vocab = Vocabulary(rules: [
        VocabRule(canonical: "AgenturOS", aliases: ["Agenturos", "Agentur OS"]),
        VocabRule(canonical: "Codex", aliases: ["Kodex"]),
        VocabRule(canonical: "Wortlaut", aliases: ["Wort laut"]),
        VocabRule(canonical: "Öl", aliases: ["Oel"]),
        // Kaskaden-Test: A -> B darf nicht durch B -> C weitergereicht werden
        VocabRule(canonical: "Beta", aliases: ["Alpha"]),
        VocabRule(canonical: "Gamma", aliases: ["Beta"]),
    ])

    let input = "Wir nutzen Agentur OS mit Kodex und Wort laut sowie Oel – Olivenoel bleibt, Alpha wird Beta."
    let output = vocab.apply(to: input)
    #expect(output == "Wir nutzen AgenturOS mit Codex und Wortlaut sowie Öl – Olivenoel bleibt, Beta wird Gamma.")
}

@Test("Wörterbuch JSON speichern und laden")
func vocabularyPersistenceRoundtrip() throws {
    let tmp = FileManager.default.temporaryDirectory
        .appendingPathComponent("wortlaut-test-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: tmp) }

    let vocab = Vocabulary(rules: [
        VocabRule(canonical: "EventOS", aliases: ["Event OS", "Eventos"]),
    ])
    try vocab.save(to: tmp)
    let loaded = try Vocabulary.load(from: tmp)
    #expect(loaded == vocab)
}

@Test("VocabularyStore führt lokales und iCloud-Wörterbuch verlustfrei zusammen und bereinigt Duplikate")
func vocabularyStoreMerge() {
    let primary = Vocabulary(rules: [
        VocabRule(canonical: "   ", aliases: ["leer"]),
        VocabRule(canonical: "AgenturOS", aliases: ["Agenturos", "agenturos", "AgenturOS"]),
        VocabRule(canonical: "agenturos", aliases: ["Agentur-OS"]),
        VocabRule(canonical: "Wortlaut", aliases: ["Wort laut"]),
    ])
    let secondary = Vocabulary(rules: [
        VocabRule(canonical: "", aliases: []),
        VocabRule(canonical: "agenturos", aliases: ["Agenturos", "Agentur OS"]),
        VocabRule(canonical: "EventOS", aliases: ["Event OS", "event os"]),
    ])

    let merged = VocabularyStore.merge(primary: primary, secondary: secondary)
    #expect(merged.rules.count == 3)
    let agentur = merged.rules.first { $0.canonical == "AgenturOS" }
    // Case-insensitiv identisches "Agenturos" wird als redundant bereinigt; echte Varianten bleiben erhalten.
    #expect(agentur?.aliases == ["Agentur-OS", "Agentur OS"])
    let eventos = merged.rules.first { $0.canonical == "EventOS" }
    #expect(eventos?.aliases == ["Event OS"])
}

@Test("AudioRecorder meldet Fehler beim Stoppen ohne laufende Aufnahme")
@MainActor
func audioRecorderStopWithoutStart() {
    let rec = AudioRecorder()
    #expect(!rec.isRecording)
    #expect(rec.elapsedSeconds == 0)
    #expect(throws: RecordingError.self) {
        _ = try rec.stopRecording()
    }
    // Abbrechen ohne laufende Aufnahme bleibt sicher no-op
    rec.cancelRecording()
    #expect(!rec.isRecording)
}

@Test("Sprachcodes akzeptieren alle 99 Whisper-Codes und lehnen unbekannte ab")
func languageCodesValidation() {
    #expect(TranscriptionLanguage.supportedISOCodes.count == 99)
    for code in TranscriptionLanguage.supportedISOCodes {
        let parsed = TranscriptionLanguage(isoCode: code)
        #expect(parsed != nil)
        #expect(parsed?.rawValue == code)
    }
    #expect(TranscriptionLanguage(isoCode: "auto") == .auto)
    #expect(TranscriptionLanguage(isoCode: "zz") == nil)
    #expect(TranscriptionLanguage(isoCode: "../etc") == nil)
}

@Test("MultipartParser liest Datei sauber und lehnt unvollständige Körper oder falschen Medientyp ab")
func multipartStrictParsing() throws {
    let boundary = "----WortlautBoundary123"
    #expect(MultipartParser.extractBoundary(from: "multipart/form-data; boundary=\"\(boundary)\"") == boundary)
    #expect(MultipartParser.extractBoundary(from: "text/plain; boundary=\(boundary)") == nil)

    // Binärdaten enthalten zufällig "--<boundary>" ohne führendes CRLF + abschließendes CRLF
    let payload = Data([0x52, 0x49, 0x46, 0x46]) + Data("--\(boundary)FAKE".utf8) + Data([0x00, 0x01])
    var body = Data()
    body.append(Data("--\(boundary)\r\n".utf8))
    body.append(Data("Content-Disposition: form-data; name=\"language\"\r\n\r\n".utf8))
    body.append(Data("fr\r\n".utf8))
    body.append(Data("--\(boundary)\r\n".utf8))
    body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"memo.wav\"\r\n".utf8))
    body.append(Data("Content-Type: audio/wav\r\n\r\n".utf8))
    body.append(payload)
    body.append(Data("\r\n--\(boundary)--\r\n".utf8))

    let parts = try MultipartParser.parse(body: body, boundary: boundary)
    #expect(parts.count == 2)
    #expect(parts[0].name == "language")
    #expect(String(data: parts[0].data, encoding: .utf8) == "fr")
    #expect(parts[1].data == payload)

    // Unvollständiges Formular ohne Abschluss-Boundary muss fehlschlagen
    let truncated = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"\r\n\r\nABC".utf8)
    #expect(throws: MultipartError.self) {
        _ = try MultipartParser.parse(body: truncated, boundary: boundary)
    }
}

@Test("SRTFormatter gruppiert Segmente sauber, wendet Wörterbuch an und formatiert Zeitstempel korrekt")
func srtFormatterGroupsAndAppliesVocabulary() {
    let vocab = Vocabulary(rules: [
        VocabRule(canonical: "Wortlaut", aliases: ["Wort laut"]),
    ])
    let segments = [
        TimedSegment(startTime: 0.0, duration: 0.5, text: "Hallo"),
        TimedSegment(startTime: 0.5, duration: 0.6, text: "Wort laut."),
        TimedSegment(startTime: 2.0, duration: 1.25, text: "Komplett offline."),
    ]
    let srt = SRTFormatter.format(segments: segments, vocabulary: vocab)
    #expect(srt == """
    1
    00:00:00,000 --> 00:00:01,100
    Hallo Wortlaut.

    2
    00:00:02,000 --> 00:00:03,250
    Komplett offline.
    """)
    // Rundung auf volle Sekunde darf niemals ",1000" liefern
    #expect(SRTFormatter.formatTimestamp(59.9999) == "00:01:00,000")
    #expect(SRTFormatter.formatTimestamp(-2.5) == "00:00:00,000")
}

@Test("SharedInbox übernimmt Audiodateien atomar, prüft Endungen/Größe und schützt beim Löschen")
func sharedInboxStagingAndSecurity() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("wortlaut-inbox-\(UUID().uuidString)", isDirectory: true)
    let inboxDir = root.appendingPathComponent("SharedInbox", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let inbox = SharedInbox(directoryURL: inboxDir, maxFileBytes: 4096)

    // Ungültige Dateiendung ablehnen
    #expect(throws: SharedInboxError.self) {
        _ = try inbox.stageData(Data("hello".utf8), fileExtension: "exe")
    }
    // Leere Daten ablehnen
    #expect(throws: SharedInboxError.self) {
        _ = try inbox.stageData(Data(), fileExtension: "m4a")
    }
    // Zu große Datei ablehnen
    #expect(throws: SharedInboxError.self) {
        _ = try inbox.stageData(Data(repeating: 0x01, count: 5000), fileExtension: "wav")
    }

    // Gültige Datei stagen und in Reihenfolge abrufen
    let staged = try inbox.stageData(Data("FAKEOPUS".utf8), fileExtension: "opus", preferredName: "../WhatsApp Audio!!")
    #expect(staged.pathExtension == "opus")
    #expect(!staged.lastPathComponent.contains(".."))
    #expect(staged.deletingLastPathComponent().standardizedFileURL == inboxDir.standardizedFileURL)

    // Versteckte Staging-Datei darf nicht in pendingFiles auftauchen
    let hiddenStaging = inboxDir.appendingPathComponent(".staging-temp.m4a")
    try Data("partial".utf8).write(to: hiddenStaging)

    let pending = try inbox.pendingFiles()
    #expect(pending.count == 1)
    #expect(pending.first?.lastPathComponent == staged.lastPathComponent)

    // Pfad außerhalb des Eingangs darf niemals gelöscht werden
    let outside = root.appendingPathComponent("keep.txt")
    try "bleibt".write(to: outside, atomically: true, encoding: .utf8)
    inbox.removeItem(at: outside)
    #expect(FileManager.default.fileExists(atPath: outside.path))

    // Gültige Datei aus dem Eingang entfernen
    inbox.removeItem(at: staged)
    #expect(try inbox.pendingFiles().isEmpty)
}

@Test("SharedInbox lehnt Symlinks und Verzeichnisse ab und unterstützt verstecktes Staging mit Commit/Abbruch")
func sharedInboxSymlinkAndHiddenCommit() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("wortlaut-inbox-sec-\(UUID().uuidString)", isDirectory: true)
    let inboxDir = root.appendingPathComponent("SharedInbox", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let inbox = SharedInbox(directoryURL: inboxDir, maxFileBytes: 4096)

    // Echte reguläre Datei + Symlink darauf
    let realAudio = root.appendingPathComponent("echt.m4a")
    try Data("FAKEM4A".utf8).write(to: realAudio)
    let symlinkAudio = root.appendingPathComponent("link.m4a")
    try FileManager.default.createSymbolicLink(at: symlinkAudio, withDestinationURL: realAudio)

    // Symlinks müssen in stageFile und stageHiddenCopy strikt abgelehnt werden
    #expect(throws: SharedInboxError.self) {
        _ = try inbox.stageFile(from: symlinkAudio)
    }
    #expect(throws: SharedInboxError.self) {
        _ = try inbox.stageHiddenCopy(from: symlinkAudio)
    }

    // Verzeichnisse müssen ebenfalls abgelehnt werden
    let subDir = root.appendingPathComponent("ordner.wav", isDirectory: true)
    try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
    #expect(throws: SharedInboxError.self) {
        _ = try inbox.stageFile(from: subDir)
    }

    // Verstecktes Staging darf vor Commit nicht in pendingFiles erscheinen
    let hidden = try inbox.stageHiddenCopy(from: realAudio, preferredName: "Sprachmemo")
    #expect(try inbox.pendingFiles().isEmpty)

    // Abbruch: Löschen der versteckten Datei hinterlässt keinen sichtbaren Eintrag
    inbox.removeItem(at: hidden.stagingURL)
    #expect(try inbox.pendingFiles().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: hidden.stagingURL.path))

    // Regulärer Commit macht die Datei atomar sichtbar
    let hidden2 = try inbox.stageHiddenCopy(from: realAudio, preferredName: "Sprachmemo")
    let committed = try inbox.commitStagedFile(stagingURL: hidden2.stagingURL, finalName: hidden2.finalName)
    let pending = try inbox.pendingFiles()
    #expect(pending.count == 1)
    #expect(pending.first?.lastPathComponent == committed.lastPathComponent)
}

final class InMemoryKVSyncBackend: KeyValueSyncBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: KeyValueReadResult] = [:]
    var shouldFailSynchronize: Bool = false

    func readEntry(forKey key: String) -> KeyValueReadResult {
        lock.withLock { storage[key] ?? .missing }
    }

    func readData(forKey key: String) -> Data? {
        switch readEntry(forKey: key) {
        case .data(let d): return d
        default: return nil
        }
    }

    func writeData(_ data: Data, forKey key: String) {
        lock.withLock { storage[key] = .data(data) }
    }

    func removeObject(forKey key: String) {
        _ = lock.withLock { storage.removeValue(forKey: key) }
    }

    func writeUnexpectedType(forKey key: String) {
        lock.withLock { storage[key] = .unexpectedType }
    }

    func synchronize() -> Bool {
        lock.withLock { !shouldFailSynchronize }
    }
}

final class InMemorySyncKeyProvider: SyncKeyProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [SyncKeyMaterial]
    var shouldFailKeychain: Bool = false

    init(keys: [SyncKeyMaterial] = []) {
        self.keys = keys
    }

    func loadAllKeys() throws -> [SyncKeyMaterial] {
        try lock.withLock {
            if shouldFailKeychain {
                throw SyncCryptoError.keychainUnavailable("Simulierter Schlüsselbund-Ausfall")
            }
            return keys.sorted { $0.keyId < $1.keyId }
        }
    }

    func storeNewKey(_ material: SyncKeyMaterial) throws {
        try lock.withLock {
            if shouldFailKeychain {
                throw SyncCryptoError.keychainUnavailable("Simulierter Schlüsselbund-Ausfall")
            }
            if !keys.contains(where: { $0.keyId == material.keyId }) {
                keys.append(material)
            }
        }
    }

    func copyKeys(from other: InMemorySyncKeyProvider) throws {
        let incoming = try other.loadAllKeys()
        for k in incoming {
            try storeNewKey(k)
        }
    }
}

@Test("VocabularySyncState führt Regeln kommutativ zusammen, vereinigt Aliase und verhindert Rückkehr alter Aliase nach Löschung")
func vocabularySyncStateMergeAndTombstones() {
    let t0 = Date(timeIntervalSince1970: 1_750_000_000)
    let t1 = t0.addingTimeInterval(60)
    let t2 = t0.addingTimeInterval(120)
    let oldTombstone = t0.addingTimeInterval(-200 * 86_400)

    var deviceA = VocabularySyncState()
    deviceA.upsertRule(VocabRule(canonical: "GitHub", aliases: ["Gitap"]), at: t0)
    deviceA.upsertRule(VocabRule(canonical: "iCloud", aliases: ["Ei Cloud"]), at: t0)
    deviceA.upsertRule(VocabRule(canonical: "AltBegriff", aliases: ["AlterAlias"]), at: t0)
    deviceA.removeRule(canonical: "Uralt", at: oldTombstone)

    var deviceB = VocabularySyncState()
    // Gleichzeitige Ergänzung eines weiteren Aliases für GitHub auf Gerät B
    deviceB.upsertRule(VocabRule(canonical: "GitHub", aliases: ["Git App"]), at: t0)
    // Gerät B löscht AltBegriff später
    deviceB.removeRule(canonical: "AltBegriff", at: t1)
    // Gerät B ergänzt eine neue Regel
    deviceB.upsertRule(VocabRule(canonical: "TestFlight", aliases: ["Testfleit"]), at: t1)

    let ab = VocabularySyncState.merge(local: deviceA, remote: deviceB, now: t2)
    let ba = VocabularySyncState.merge(local: deviceB, remote: deviceA, now: t2)
    #expect(ab == ba)

    let vocab = ab.vocabulary
    let gh = vocab.rules.first { $0.canonical == "GitHub" }
    #expect(gh?.aliases == ["Git App", "Gitap"])
    #expect(vocab.rules.contains { $0.canonical == "iCloud" })
    #expect(vocab.rules.contains { $0.canonical == "TestFlight" })
    #expect(!vocab.rules.contains { $0.canonical == "AltBegriff" })
    #expect(ab.tombstones["altbegriff"] == t1)
    // Dauerhafter Tombstone bleibt auch nach 200 Tagen erhalten
    #expect(ab.tombstones["uralt"] == oldTombstone)

    // Späteres Wiederanlegen auf B mit neuem Alias darf beim Merge mit A NICHT den alten Alias zurückholen!
    var revivedOnB = deviceB
    revivedOnB.upsertRule(VocabRule(canonical: "AltBegriff", aliases: ["NeuerAlias"]), at: t2)
    let afterReviveAB = VocabularySyncState.merge(local: deviceA, remote: revivedOnB, now: t2)
    let afterReviveBA = VocabularySyncState.merge(local: revivedOnB, remote: deviceA, now: t2)
    #expect(afterReviveAB == afterReviveBA)
    let revivedRule = afterReviveAB.vocabulary.rules.first { $0.canonical == "AltBegriff" }
    #expect(revivedRule?.aliases == ["NeuerAlias"])
    #expect(afterReviveAB.tombstones["altbegriff"] == t1)
}

@Test("VocabularyKVSSync synchronisiert zwei Geräte Ende-zu-Ende, lehnt Übergröße/defekte Daten/Symlinks/Sync-Fehler ab und übernimmt externe Änderungen")
func vocabularyKVSSyncRoundtripAndGuards() throws {
    let backend = InMemoryKVSyncBackend()
    let keyProvider = InMemorySyncKeyProvider()
    let sync = VocabularyKVSSync(backend: backend, keyProvider: keyProvider)
    let t0 = Date(timeIntervalSince1970: 1_760_000_000)

    var iphone = VocabularySyncState()
    iphone.upsertRule(VocabRule(canonical: "GitHub", aliases: ["Gitap"]), at: t0)
    let firstPush = try sync.sync(localState: iphone, now: t0)
    #expect(firstPush.didPushRemote)
    #expect(firstPush.merged.didCompleteLegacyMigration)
    #expect(firstPush.merged.vocabulary == iphone.vocabulary)

    // Im KVS-Speicher liegt ausschließlich Ciphertext (kein Klartext "GitHub" oder "Gitap")!
    let rawStored = try #require(backend.readData(forKey: VocabularyKVSSync.storageKey))
    let rawStoredString = String(data: rawStored, encoding: .utf8) ?? ""
    #expect(!rawStoredString.contains("GitHub"))
    #expect(!rawStoredString.contains("Gitap"))
    #expect(rawStoredString.contains("AES-256-GCM"))

    var mac = VocabularySyncState()
    mac.upsertRule(VocabRule(canonical: "PDF", aliases: ["Pe De Ef"]), at: t0.addingTimeInterval(10))
    let macSync = try sync.sync(localState: mac, now: t0.addingTimeInterval(20))
    #expect(macSync.didChangeLocal)
    #expect(macSync.didPushRemote)
    #expect(macSync.merged.vocabulary.rules.count == 2)

    let iphonePull = try sync.sync(localState: iphone, now: t0.addingTimeInterval(30))
    #expect(iphonePull.didChangeLocal)
    #expect(!iphonePull.didPushRemote)
    #expect(iphonePull.merged.vocabulary.rules.count == 2)

    // Fehlgeschlagene Synchronisation wird als Fehler gemeldet
    backend.shouldFailSynchronize = true
    #expect(throws: VocabularySyncError.self) {
        _ = try sync.pullRemoteState()
    }
    backend.shouldFailSynchronize = false

    // Falscher Datentyp im KVS-Schlüssel gilt als fremde Daten und wird NICHT überschrieben
    backend.writeUnexpectedType(forKey: VocabularyKVSSync.storageKey)
    #expect(throws: VocabularySyncError.self) {
        _ = try sync.sync(localState: iphonePull.merged, now: t0.addingTimeInterval(34))
    }
    #expect(backend.readEntry(forKey: VocabularyKVSSync.storageKey) == .unexpectedType)

    // Leere KVS-Daten (0 Bytes) gelten als korrupt und werden NICHT ungeprüft überschrieben
    backend.writeData(Data(), forKey: VocabularyKVSSync.storageKey)
    #expect(throws: VocabularySyncError.self) {
        _ = try sync.sync(localState: iphonePull.merged, now: t0.addingTimeInterval(35))
    }
    #expect(backend.readData(forKey: VocabularyKVSSync.storageKey) == Data())

    // Wiederanlage mit 0,1 ms Abstand nach Löschung überlebt ISO8601-Roundtrip (10-ms-Mindestabstand!)
    let sameSecondBackend = InMemoryKVSyncBackend()
    let sameSecondSync = VocabularyKVSSync(backend: sameSecondBackend, keyProvider: keyProvider)
    var fastState = VocabularySyncState()
    fastState.upsertRule(VocabRule(canonical: "FastTerm", aliases: ["Old"]), at: t0)
    fastState.removeRule(canonical: "FastTerm", at: t0.addingTimeInterval(0.0001))
    fastState.upsertRule(VocabRule(canonical: "FastTerm", aliases: ["New"]), at: t0.addingTimeInterval(0.0002))
    _ = try sameSecondSync.sync(localState: fastState, now: t0.addingTimeInterval(0.0003))
    let pulledFast = try #require(try sameSecondSync.pullRemoteState())
    let mergedFast = VocabularySyncState.merge(local: fastState, remote: pulledFast, now: t0.addingTimeInterval(1))
    #expect(mergedFast.vocabulary.rules.first { $0.canonical == "FastTerm" }?.aliases == ["New"])

    // Defekte Remote-Daten werfen Fehler, ohne lokalen Stand anzufassen oder Cloud zu überschreiben
    let corruptPayload = Data("not-json".utf8)
    backend.writeData(corruptPayload, forKey: VocabularyKVSSync.storageKey)
    #expect(throws: SyncCryptoError.self) {
        _ = try sync.sync(localState: iphonePull.merged, now: t0.addingTimeInterval(40))
    }
    #expect(backend.readData(forKey: VocabularyKVSSync.storageKey) == corruptPayload)

    // Neuere Schema-Version im entschlüsselten Inhalt wird abgelehnt
    let activeKey = try keyProvider.loadOrCreatePrimaryKey()
    let futurePlain = Data("{\"schemaVersion\":99,\"entries\":{},\"tombstones\":{}}".utf8)
    let futureSealed = try SyncEnvelopeCipher.seal(plaintext: futurePlain, storageKey: VocabularyKVSSync.storageKey, using: activeKey)
    backend.writeData(futureSealed, forKey: VocabularyKVSSync.storageKey)
    #expect(throws: VocabularySyncError.self) {
        _ = try sync.pullRemoteState()
    }

    // Übergröße (> 512 KB) wird beim Lesen abgelehnt
    backend.writeData(Data(repeating: 0x20, count: VocabularyKVSSync.maxPayloadBytes + 16), forKey: VocabularyKVSSync.storageKey)
    #expect(throws: VocabularySyncError.self) {
        _ = try sync.pullRemoteState()
    }

    // Lokaler Sidecar-Roundtrip + externe Bearbeitung & Löschung in vocabulary.json
    let tmpDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("wortlaut-sync-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    let vocabURL = tmpDir.appendingPathComponent("vocabulary.json")
    try VocabularyKVSSync.saveLocalState(iphonePull.merged, vocabularyURL: vocabURL)
    let sidecarURL = VocabularyKVSSync.syncSidecarURL(for: vocabURL)

    // Externe Bearbeitung innerhalb derselben Sekunde: Alias bei GitHub entfernen+ersetzen und PDF löschen (OHNE mtime-Hack!)
    var editedVocab = try Vocabulary.load(from: vocabURL)
    editedVocab.rules = editedVocab.rules.compactMap { rule in
        if rule.canonical == "PDF" { return nil }
        if rule.canonical == "GitHub" {
            return VocabRule(id: rule.id, canonical: rule.canonical, aliases: ["Githab"])
        }
        return rule
    }
    try editedVocab.save(to: vocabURL)

    let reloaded = try VocabularyKVSSync.loadLocalState(vocabularyURL: vocabURL, now: t0.addingTimeInterval(60))
    let ghAliases = reloaded.vocabulary.rules.first { $0.canonical == "GitHub" }?.aliases ?? []
    #expect(ghAliases == ["Githab"])
    #expect(!reloaded.vocabulary.rules.contains { $0.canonical == "PDF" })
    #expect(reloaded.tombstones["pdf"] != nil)
    // Merge mit altem Remote-Stand darf den extern entfernten Alias "Gitap" NICHT zurückbringen!
    let mergedAfterAliasRemoval = VocabularySyncState.merge(local: reloaded, remote: iphonePull.merged, now: t0.addingTimeInterval(65))
    #expect(mergedAfterAliasRemoval.vocabulary.rules.first { $0.canonical == "GitHub" }?.aliases == ["Githab"])

    // Fehlt vocabulary.json vorübergehend bei vorhandenem Sidecar, bleiben alle Einträge ohne Massentombstones erhalten
    try VocabularyKVSSync.saveLocalState(iphonePull.merged, vocabularyURL: vocabURL)
    try FileManager.default.removeItem(at: vocabURL)
    let preservedState = try VocabularyKVSSync.loadLocalState(vocabularyURL: vocabURL, now: t0.addingTimeInterval(70))
    #expect(preservedState.vocabulary.rules.count == 2)
    #expect(preservedState.tombstones.isEmpty)
    try VocabularyKVSSync.saveLocalState(iphonePull.merged, vocabularyURL: vocabURL)

    // Gemeinsame Sicherung legt Backups für beide Dateien an
    try VocabularyKVSSync.backupCorruptFiles(vocabularyURL: vocabURL, suffix: "test-backup")
    #expect(FileManager.default.fileExists(atPath: tmpDir.appendingPathComponent("vocabulary.test-backup.json").path))
    #expect(FileManager.default.fileExists(atPath: tmpDir.appendingPathComponent("vocabulary-sync-state.test-backup.json").path))

    // Korrupter Sidecar muss werfen (darf Tombstones niemals still verlieren)
    try Data("{broken".utf8).write(to: sidecarURL)
    #expect(throws: VocabularySyncError.self) {
        _ = try VocabularyKVSSync.loadLocalState(vocabularyURL: vocabURL)
    }

    // Symlink als Sidecar muss über O_NOFOLLOW strikt werfen
    let dummySecret = tmpDir.appendingPathComponent("secret.json")
    try Data("{\"schemaVersion\":1,\"entries\":{},\"tombstones\":{}}".utf8).write(to: dummySecret)
    try FileManager.default.removeItem(at: sidecarURL)
    try FileManager.default.createSymbolicLink(at: sidecarURL, withDestinationURL: dummySecret)
    #expect(throws: VocabularySyncError.self) {
        _ = try VocabularyKVSSync.loadLocalState(vocabularyURL: vocabURL)
    }
}

@Test("CorrectionLearner schlägt gezielte Wortkorrekturen vor und bleibt bei Umformulierungen/Funktionswörtern still")
func correctionLearnerHeuristics() {
    // 1. Typische Hörfehler: einzelnes Wort und Mehrwort-Ausdruck
    let single = CorrectionLearner.suggestRules(
        original: "Bitte prüfe den PR auf Gitap heute noch.",
        edited: "Bitte prüfe den PR auf GitHub heute noch."
    )
    #expect(single == [LearnedRuleSuggestion(alias: "Gitap", canonical: "GitHub")])

    let multi = CorrectionLearner.suggestRules(
        original: "Ich habe die Datei in Wort laut gespeichert.",
        edited: "Ich habe die Datei in Wortlaut gespeichert."
    )
    #expect(multi == [LearnedRuleSuggestion(alias: "Wort laut", canonical: "Wortlaut")])

    // 2. Binnenmajuskel/Kürzel vorschlagen, Satzanfangs-Großschreibung ignorieren
    let specialCase = CorrectionLearner.suggestRules(
        original: "Schick mir das als pdf über github.",
        edited: "Schick mir das als PDF über GitHub."
    )
    #expect(specialCase == [
        LearnedRuleSuggestion(alias: "pdf", canonical: "PDF"),
        LearnedRuleSuggestion(alias: "github", canonical: "GitHub"),
    ])

    let plainCase = CorrectionLearner.suggestRules(
        original: "hallo Welt",
        edited: "Hallo Welt"
    )
    #expect(plainCase.isEmpty)

    // 3. Funktionswörter (Grammatik-Korrektur) niemals als globale Regel vorschlagen
    let grammarFix = CorrectionLearner.suggestRules(
        original: "Ich fahre mit der Bahn.",
        edited: "Ich fahre ohne die Bahn."
    )
    #expect(grammarFix.isEmpty)

    // 4. Größere Satz-Umformulierung bleibt komplett still
    let rewrite = CorrectionLearner.suggestRules(
        original: "Morgen treffen wir uns früh im Büro zur kurzen Abstimmung.",
        edited: "Am Freitag sprechen wir telefonisch über den neuen Zeitplan."
    )
    #expect(rewrite.isEmpty)

    // 5. Bereits bekannte Regel wird übersprungen
    let existing = Vocabulary(rules: [VocabRule(canonical: "GitHub", aliases: ["Gitap"])])
    let alreadyCovered = CorrectionLearner.suggestRules(
        original: "Push auf Gitap.",
        edited: "Push auf GitHub.",
        existing: existing
    )
    #expect(alreadyCovered.isEmpty)
}

@Test("VocabularyStarterPack ist neutral und korrekt aufgebaut; Recording-Titel formatiert ruhig")
func starterPackAndRecordingTitle() {
    let pack = VocabularyStarterPack.techAndOffice
    #expect(pack.rules.count == 16)
    let vocab = Vocabulary(rules: pack.rules)
    #expect(vocab.apply(to: "Bitte die Email über Gitap im W Lan senden.") == "Bitte die E-Mail über GitHub im WLAN senden.")

    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Europe/Berlin")!
    let now = cal.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 17, minute: 30))!
    let today = cal.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 17, minute: 13))!
    let yesterday = cal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 9, minute: 5))!
    let older = cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 14, minute: 45))!

    #expect(TranscriptionResult.recordingDisplayTitle(for: today, now: now, calendar: cal) == "Heute, 17:13")
    #expect(TranscriptionResult.recordingDisplayTitle(for: yesterday, now: now, calendar: cal) == "Gestern, 09:05")
    #expect(TranscriptionResult.recordingDisplayTitle(for: older, now: now, calendar: cal) == "20.12.2026, 14:45")
}

@Test("TranscriptHistoryStore & KVSSync synchronisieren iPhone ↔ Mac konfliktfrei, wahren 56-KB-Budget und lehnen Symlinks/Defekte ab")
func transcriptHistoryStorePersistenceAndSync() throws {
    let tmpDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("wortlaut-history-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    let historyURL = tmpDir.appendingPathComponent("history.json")
    let store = TranscriptHistoryStore(fileURL: historyURL, maxEntries: 3)

    // Nicht vorhandene Datei liefert leeren Verlauf
    #expect(try store.loadState().entries.isEmpty)

    let t0 = Date(timeIntervalSince1970: 1_767_286_380.123)
    var localState = TranscriptHistorySyncState()
    let entries = (1...5).map { idx in
        TranscriptionResult(
            sourceName: "Heute, 18:0\(idx)",
            text: "Eintrag Nummer \(idx)",
            format: .text,
            detectedLanguage: "de",
            durationMs: 200 + idx,
            createdAt: t0.addingTimeInterval(Double(idx))
        )
    }
    for e in entries {
        localState.upsert(e, at: e.createdAt)
    }

    try store.saveState(localState)
    let loaded = try store.loadState()
    let ordered = loaded.orderedResults(maxEntries: 3)
    #expect(ordered.count == 3)
    // Neueste zuerst (5, 4, 3)
    #expect(ordered.map(\.text) == ["Eintrag Nummer 5", "Eintrag Nummer 4", "Eintrag Nummer 3"])

    // Vom iCloud-Backup ausgenommen
    let rv = try historyURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(rv.isExcludedFromBackup == true)

    // Zwei-Geräte-Sync Ende-zu-Ende (iPhone -> Mac -> Bearbeitung auf Mac -> Löschung auf iPhone)
    let backend = InMemoryKVSyncBackend()
    let keyProvider = InMemorySyncKeyProvider()
    let sync = TranscriptHistoryKVSSync(backend: backend, keyProvider: keyProvider)

    var iphoneState = TranscriptHistorySyncState()
    var dictation = TranscriptionResult(
        sourceName: "Heute, 18:30",
        text: "Bitte PR auf Gitap prüfen.",
        format: .text,
        detectedLanguage: "de",
        durationMs: 220,
        createdAt: t0.addingTimeInterval(10)
    )
    iphoneState.upsert(dictation, at: t0.addingTimeInterval(10))
    let push1 = try sync.sync(localState: iphoneState)
    #expect(push1.didPushRemote)

    // Im KVS liegt kein Klartext des Diktats!
    let rawHistoryStored = try #require(backend.readData(forKey: TranscriptHistoryKVSSync.storageKey))
    #expect(!(String(data: rawHistoryStored, encoding: .utf8) ?? "").contains("Gitap"))

    // Mac empfängt iPhone-Transkript
    var macState = TranscriptHistorySyncState()
    let macPull = try sync.sync(localState: macState)
    #expect(macPull.didChangeLocal)
    macState = macPull.merged
    #expect(macState.orderedResults().first?.text == "Bitte PR auf Gitap prüfen.")

    // Mac bearbeitet das Transkript und synchronisiert zurück
    dictation.text = "Bitte PR auf GitHub prüfen."
    macState.upsert(dictation, at: t0.addingTimeInterval(20))
    let macPush = try sync.sync(localState: macState)
    #expect(macPush.didPushRemote)

    let iphoneAfterEdit = try sync.sync(localState: iphoneState)
    #expect(iphoneAfterEdit.didChangeLocal)
    iphoneState = iphoneAfterEdit.merged
    #expect(iphoneState.orderedResults().first?.text == "Bitte PR auf GitHub prüfen.")

    // Kommutativität & Löschung per Tombstone auf iPhone entfernt Eintrag auch auf Mac
    iphoneState.delete(id: dictation.id, at: t0.addingTimeInterval(30))
    let delPush = try sync.sync(localState: iphoneState)
    #expect(delPush.didPushRemote)
    let macAfterDelete = try sync.sync(localState: macState)
    #expect(macAfterDelete.didChangeLocal)
    #expect(macAfterDelete.merged.orderedResults().isEmpty)

    // 56-KB-Cloud-Budget (inkl. AES-GCM + Base64-Overhead): riesiges Einzel-Transkript (> 32 KB) bleibt lokal, normales Transkript synct weiter sauber!
    var budgetState = TranscriptHistorySyncState()
    let giant = TranscriptionResult(
        sourceName: "Langes Meeting.m4a",
        text: String(repeating: "Wort ", count: 8_000), // ~40 KB UTF-8
        format: .text,
        detectedLanguage: "de",
        durationMs: 9000,
        createdAt: t0.addingTimeInterval(40)
    )
    let compact = TranscriptionResult(
        sourceName: "Heute, 18:35",
        text: "Kurzes Diktat für den Mac.",
        format: .text,
        detectedLanguage: "de",
        durationMs: 180,
        createdAt: t0.addingTimeInterval(41)
    )
    budgetState.upsert(giant, at: t0.addingTimeInterval(40))
    budgetState.upsert(compact, at: t0.addingTimeInterval(41))
    let activeKey = try keyProvider.loadOrCreatePrimaryKey()
    let projection = try TranscriptHistoryKVSSync.makeEncryptedCloudProjection(from: budgetState, using: activeKey)
    #expect(projection.sealedData.count <= TranscriptHistoryKVSSync.maxCloudPayloadBytes)
    #expect(projection.state.entries[compact.id] != nil)
    #expect(projection.state.entries[giant.id] == nil)

    // Falscher Datentyp im Verlaufsschlüssel wird nicht überschrieben
    backend.writeUnexpectedType(forKey: TranscriptHistoryKVSSync.storageKey)
    #expect(throws: TranscriptHistoryError.self) {
        _ = try sync.sync(localState: budgetState)
    }
    #expect(backend.readEntry(forKey: TranscriptHistoryKVSSync.storageKey) == .unexpectedType)

    // Zu viele Tombstones überschreiten verschlüsselt 56 KB -> Fehler statt stilles Verwerfen von Löschmarken
    var hugeTombstones = TranscriptHistorySyncState()
    for i in 0..<800 {
        hugeTombstones.tombstones[UUID()] = t0.addingTimeInterval(Double(i))
    }
    #expect(throws: TranscriptHistoryError.self) {
        _ = try TranscriptHistoryKVSSync.makeEncryptedCloudProjection(from: hugeTombstones, using: activeKey)
    }

    // Leere oder defekte KVS-Daten werfen Fehler statt blind zu überschreiben
    backend.writeData(Data(), forKey: TranscriptHistoryKVSSync.storageKey)
    #expect(throws: TranscriptHistoryError.self) {
        _ = try sync.sync(localState: budgetState)
    }
    #expect(backend.readData(forKey: TranscriptHistoryKVSSync.storageKey) == Data())

    // Korrupte lokale Datei wirft Fehler und lässt sich vor Reset sichern
    try Data("{kaputt".utf8).write(to: historyURL)
    #expect(throws: TranscriptHistoryError.self) {
        _ = try store.loadState()
    }
    try store.backupAndPrepareReset(suffix: "test-backup")
    #expect(FileManager.default.fileExists(atPath: tmpDir.appendingPathComponent("history.test-backup.json").path))

    // Fremde Schema-Version wird abgelehnt
    try Data("{\"schemaVersion\":99,\"entries\":{},\"tombstones\":{}}".utf8).write(to: historyURL)
    #expect(throws: TranscriptHistoryError.self) {
        _ = try store.loadState()
    }

    // Symlink wird sowohl beim Laden als auch beim Speichern strikt abgelehnt
    let secret = tmpDir.appendingPathComponent("secret.json")
    try Data("{\"schemaVersion\":1,\"entries\":{},\"tombstones\":{}}".utf8).write(to: secret)
    try FileManager.default.removeItem(at: historyURL)
    try FileManager.default.createSymbolicLink(at: historyURL, withDestinationURL: secret)
    #expect(throws: TranscriptHistoryError.self) {
        _ = try store.loadState()
    }
    #expect(throws: TranscriptHistoryError.self) {
        try store.saveState(budgetState)
    }

    // backupAndPrepareReset entfernt den Symlink sauber ohne Zielkopie
    try store.backupAndPrepareReset(suffix: "symlink-reset")
    #expect(!FileManager.default.fileExists(atPath: tmpDir.appendingPathComponent("history.symlink-reset.json").path))
    try store.saveState(budgetState)
    #expect(try store.loadState().entries.count == 2)
}

@Test("E2E-Sync prüft AAD/Manipulation, schützt vor Key-Race, migriert Build-3-Klartext und bleibt ohne Schlüsselbund Fail-Closed")
func e2eCryptoAADKeyRaceMigrationAndFailClosed() throws {
    let t0 = Date(timeIntervalSince1970: 1_767_290_000)

    // 1. AES-256-GCM Umschlag: frische Nonces, AAD-Bindung gegen Key-Verwechslung & Bit-Flip-Manipulation
    let key = try SyncKeyMaterial.generate()
    let secretText = Data("Streng vertrauliches Diktat".utf8)
    let sealed1 = try SyncEnvelopeCipher.seal(plaintext: secretText, storageKey: VocabularyKVSSync.storageKey, using: key)
    let sealed2 = try SyncEnvelopeCipher.seal(plaintext: secretText, storageKey: VocabularyKVSSync.storageKey, using: key)
    let env1 = try SyncEnvelopeCipher.decodeEnvelope(from: sealed1)
    let env2 = try SyncEnvelopeCipher.decodeEnvelope(from: sealed2)
    #expect(env1.nonce != env2.nonce)
    #expect(try SyncEnvelopeCipher.open(envelope: env1, storageKey: VocabularyKVSSync.storageKey, using: key) == secretText)

    // Cross-Key-AAD-Angriff (Wörterbuch-Umschlag als Verlaufs-Schlüssel entschlüsseln) muss scheitern!
    #expect(throws: SyncCryptoError.decryptionFailed) {
        _ = try SyncEnvelopeCipher.open(envelope: env1, storageKey: TranscriptHistoryKVSSync.storageKey, using: key)
    }

    // Manipuliertes Ciphertext-Byte muss an GCM-Authentifizierung scheitern!
    var tampered = env1
    tampered.ct[0] ^= 0xFF
    #expect(throws: SyncCryptoError.decryptionFailed) {
        _ = try SyncEnvelopeCipher.open(envelope: tampered, storageKey: VocabularyKVSSync.storageKey, using: key)
    }

    // 2. Fail-Closed ohne iCloud-Schlüsselbund: niemals Klartext schreiben!
    let failBackend = InMemoryKVSyncBackend()
    let brokenKeychain = InMemorySyncKeyProvider()
    brokenKeychain.shouldFailKeychain = true
    let failVocabSync = VocabularyKVSSync(backend: failBackend, keyProvider: brokenKeychain)
    var localVocab = VocabularySyncState()
    localVocab.upsertRule(VocabRule(canonical: "Wortlaut", aliases: ["Wort laut"]), at: t0)
    #expect(throws: SyncCryptoError.self) {
        _ = try failVocabSync.sync(localState: localVocab, now: t0)
    }
    #expect(failBackend.readEntry(forKey: VocabularyKVSSync.storageKey) == .missing)
    #expect(failBackend.readEntry(forKey: VocabularyKVSSync.legacyPlaintextKey) == .missing)

    // 3. Key-Race-Schutz: Gerät A schreibt verschlüsseltes Wörterbuch mit K1; Gerät B hat K1 noch nicht.
    // Gerät B darf WEDER beim Wörterbuch NOCH beim Verlauf einen zweiten Schlüssel K2 erzeugen oder KVS überschreiben!
    let sharedCloud = InMemoryKVSyncBackend()
    let deviceAKeychain = InMemorySyncKeyProvider()
    let deviceBKeychain = InMemorySyncKeyProvider()

    let vocabSyncA = VocabularyKVSSync(backend: sharedCloud, keyProvider: deviceAKeychain)
    _ = try vocabSyncA.sync(localState: localVocab, now: t0)
    let keyA = try #require(try deviceAKeychain.loadAllKeys().first)
    let originalCiphertext = try #require(sharedCloud.readData(forKey: VocabularyKVSSync.storageKey))

    let vocabSyncB = VocabularyKVSSync(backend: sharedCloud, keyProvider: deviceBKeychain)
    let historySyncB = TranscriptHistoryKVSSync(backend: sharedCloud, keyProvider: deviceBKeychain)
    #expect(throws: SyncCryptoError.waitingForKey(keyId: keyA.keyId)) {
        _ = try vocabSyncB.sync(localState: VocabularySyncState(), now: t0)
    }
    var localHistB = TranscriptHistorySyncState()
    localHistB.upsert(TranscriptionResult(sourceName: "Heute, 19:00", text: "Test", format: .text, detectedLanguage: "de", durationMs: 100, createdAt: t0), at: t0)
    #expect(throws: SyncCryptoError.waitingForKey(keyId: keyA.keyId)) {
        _ = try historySyncB.sync(localState: localHistB)
    }
    #expect(try deviceBKeychain.loadAllKeys().isEmpty)
    #expect(sharedCloud.readData(forKey: VocabularyKVSSync.storageKey) == originalCiphertext)

    // Sobald K1 per iCloud-Schlüsselbund auf Gerät B ankommt, klappt der Abgleich sofort
    try deviceBKeychain.copyKeys(from: deviceAKeychain)
    let syncedB = try vocabSyncB.sync(localState: VocabularySyncState(), now: t0)
    #expect(syncedB.merged.vocabulary.rules.contains { $0.canonical == "Wortlaut" })

    // 4. Offline-Dual-Key-Konvergenz (Gerät A erzeugt K1 offline, Gerät B erzeugt K2 offline):
    // Sobald beide Schlüssel im iCloud-Schlüsselbund ankommen, entschlüsseln und konvergieren beide Geräte
    // verlustfrei auf den kanonischen Schlüssel (kleinste keyId) und behalten Daten beider Geräte!
    let dualCloud = InMemoryKVSyncBackend()
    let key1 = try SyncKeyMaterial.generate()
    let key2 = try SyncKeyMaterial.generate()
    let canonicalKeyId = min(key1.keyId, key2.keyId)
    let kcA = InMemorySyncKeyProvider(keys: [key1, key2])
    let kcB = InMemorySyncKeyProvider(keys: [key1, key2])

    var stateA = VocabularySyncState()
    stateA.upsertRule(VocabRule(canonical: "BegriffA", aliases: ["AliasA"]), at: t0)
    var stateB = VocabularySyncState()
    stateB.upsertRule(VocabRule(canonical: "BegriffB", aliases: ["AliasB"]), at: t0.addingTimeInterval(5))

    // Simuliere: B hat mit dem größeren (nicht-kanonischen) Schlüssel geschrieben
    let nonCanonicalKey = key1.keyId > key2.keyId ? key1 : key2
    let syncBDirect = VocabularyKVSSync(backend: dualCloud, keyProvider: kcB)
    try syncBDirect.pushState(stateB, using: nonCanonicalKey)

    // Gerät A synct: entschlüsselt B mit nonCanonicalKey, führt A+B zusammen und konvergiert auf canonicalKeyId!
    let syncA = VocabularyKVSSync(backend: dualCloud, keyProvider: kcA)
    let convA = try syncA.sync(localState: stateA, now: t0.addingTimeInterval(10))
    #expect(convA.merged.vocabulary.rules.contains { $0.canonical == "BegriffA" })
    #expect(convA.merged.vocabulary.rules.contains { $0.canonical == "BegriffB" })
    #expect(convA.didPushRemote)
    let convEnvelope = try SyncEnvelopeCipher.decodeEnvelope(from: try #require(dualCloud.readData(forKey: VocabularyKVSSync.storageKey)))
    #expect(convEnvelope.keyId == canonicalKeyId)

    // 5. Saubere Migration von Build-3-Klartext (Wörterbuch & Verlauf inkl. 35-KB-Transkript) -> verschlüsselt + Schutz vor Alt-Reinjektion
    let migBackend = InMemoryKVSyncBackend()
    let migKeychain = InMemorySyncKeyProvider()

    var legacyVocab = VocabularySyncState()
    legacyVocab.upsertRule(VocabRule(canonical: "LegacyBegriff", aliases: ["Legazi"]), at: t0)
    let legacyVocabEncoder = JSONEncoder()
    legacyVocabEncoder.dateEncodingStrategy = .iso8601
    migBackend.writeData(try legacyVocabEncoder.encode(legacyVocab), forKey: VocabularyKVSSync.legacyPlaintextKey)

    var legacyHist = TranscriptHistorySyncState()
    legacyHist.upsert(TranscriptionResult(sourceName: "Heute, 18:00", text: "Alter Build-3-Text", format: .text, detectedLanguage: "de", durationMs: 150, createdAt: t0), at: t0)
    // 35 KB großes Build-3-Transkript (zwischen 32 und 40 KB) muss lokal verlustfrei erhalten bleiben!
    let mediumLegacyText = String(repeating: "Text ", count: 7_000)
    legacyHist.upsert(TranscriptionResult(sourceName: "Langes Memo", text: mediumLegacyText, format: .text, detectedLanguage: "de", durationMs: 4000, createdAt: t0.addingTimeInterval(1)), at: t0.addingTimeInterval(1))
    migBackend.writeData(try legacyVocabEncoder.encode(legacyHist), forKey: TranscriptHistoryKVSSync.legacyPlaintextKey)

    // Ohne Schlüsselbund darf Migration den Alt-Klartext nicht anrühren
    migKeychain.shouldFailKeychain = true
    let migVocabSync = VocabularyKVSSync(backend: migBackend, keyProvider: migKeychain)
    #expect(throws: SyncCryptoError.self) {
        _ = try migVocabSync.sync(localState: VocabularySyncState(), now: t0)
    }
    #expect(migBackend.readData(forKey: VocabularyKVSSync.legacyPlaintextKey) != nil)

    // Mit Schlüsselbund: Alt-Daten werden übernommen, authentifiziert markiert und erst NACH lokaler Sicherung bereinigt
    migKeychain.shouldFailKeychain = false
    let migVocabRes = try migVocabSync.sync(localState: VocabularySyncState(), now: t0)
    #expect(migVocabRes.merged.vocabulary.rules.contains { $0.canonical == "LegacyBegriff" })
    #expect(migVocabRes.merged.didCompleteLegacyMigration == true)
    #expect(migVocabRes.shouldScrubLegacyKey == true)
    // Vor explizitem scrubLegacyPlaintextKey (nach lokalem Speichern) liegt Alt-Schlüssel noch unverändert vor
    #expect(migBackend.readData(forKey: VocabularyKVSSync.legacyPlaintextKey) != nil)
    migVocabSync.scrubLegacyPlaintextKey()
    #expect(migBackend.readEntry(forKey: VocabularyKVSSync.legacyPlaintextKey) == .missing)
    let migVocabRaw = try #require(migBackend.readData(forKey: VocabularyKVSSync.storageKey))
    #expect(!(String(data: migVocabRaw, encoding: .utf8) ?? "").contains("LegacyBegriff"))

    // Nach abgeschlossener Migration darf erneutes Einschleusen von Klartext in den Alt-Schlüssel NICHT übernommen werden!
    var injectedLegacy = VocabularySyncState()
    injectedLegacy.upsertRule(VocabRule(canonical: "Eingeschleust", aliases: ["Bad"]), at: t0.addingTimeInterval(60))
    migBackend.writeData(try legacyVocabEncoder.encode(injectedLegacy), forKey: VocabularyKVSSync.legacyPlaintextKey)
    let afterInjection = try migVocabSync.sync(localState: migVocabRes.merged, now: t0.addingTimeInterval(65))
    #expect(!afterInjection.merged.vocabulary.rules.contains { $0.canonical == "Eingeschleust" })

    // Verlauf-Migration: scheitert die lokale Sicherung, bleibt Cloud unberührt (kein vorzeitiges didCompleteLegacyMigration)
    let migHistSync = TranscriptHistoryKVSSync(backend: migBackend, keyProvider: migKeychain)
    #expect(throws: NSError.self) {
        _ = try migHistSync.sync(localState: TranscriptHistorySyncState()) { _ in
            throw NSError(domain: "test", code: 1)
        }
    }
    #expect(migBackend.readEntry(forKey: TranscriptHistoryKVSSync.storageKey) == .missing)
    #expect(migBackend.readData(forKey: TranscriptHistoryKVSSync.legacyPlaintextKey) != nil)

    // Bei erfolgreicher lokaler Sicherung bleiben sowohl kurzer Text als auch 35-KB-Text verlustfrei erhalten
    let migHistRes = try migHistSync.sync(localState: TranscriptHistorySyncState()) { merged in
        Set(merged.entries.keys)
    }
    #expect(migHistRes.merged.orderedResults().count == 2)
    #expect(migHistRes.merged.orderedResults().contains { $0.text == "Alter Build-3-Text" })
    #expect(migHistRes.merged.orderedResults().contains { $0.text == mediumLegacyText })
    #expect(migHistRes.merged.didCompleteLegacyMigration == true)
    #expect(migHistRes.shouldScrubLegacyKey == true)
    migHistSync.scrubLegacyPlaintextKey()
    #expect(migBackend.readEntry(forKey: TranscriptHistoryKVSSync.legacyPlaintextKey) == .missing)
    let migHistRaw = try #require(migBackend.readData(forKey: TranscriptHistoryKVSSync.storageKey))
    #expect(!(String(data: migHistRaw, encoding: .utf8) ?? "").contains("Alter Build-3-Text"))
}

#if os(macOS)
struct StubEngine: TranscriptionEngine {
    func transcribe(_ request: TranscriptionRequest, vocabulary: Vocabulary) async throws -> TranscriptionResult {
        let text = vocabulary.apply(to: "Hallo aus Kodex in Agentur OS")
        return TranscriptionResult(
            sourceName: request.audioURL.lastPathComponent,
            text: text,
            format: request.format,
            detectedLanguage: request.language.rawValue,
            durationMs: 42
        )
    }
}

actor FlakyEngine: TranscriptionEngine {
    private var attempts = 0
    func transcribe(_ request: TranscriptionRequest, vocabulary: Vocabulary) async throws -> TranscriptionResult {
        attempts += 1
        if attempts == 1 {
            throw TranscriptionError.processFailed(tool: "stub", code: 1, stderr: "transient")
        }
        return TranscriptionResult(
            sourceName: request.audioURL.lastPathComponent,
            text: "Erfolgreich im zweiten Versuch",
            format: request.format,
            detectedLanguage: "de",
            durationMs: 10
        )
    }
}

private func sendRawHTTP(port: UInt16, raw: Data) async throws -> String {
    let conn = NWConnection(
        host: NWEndpoint.Host("127.0.0.1"),
        port: NWEndpoint.Port(rawValue: port)!,
        using: .tcp
    )
    let queue = DispatchQueue(label: "wortlaut.test.raw-http")
    conn.start(queue: queue)
    defer { conn.cancel() }

    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
        conn.send(content: raw, completion: .contentProcessed { err in
            if let err { cont.resume(throwing: err) } else { cont.resume() }
        })
    }

    var acc = Data()
    while true {
        let chunk: Data = try await withCheckedThrowingContinuation { cont in
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, err in
                if let err { cont.resume(throwing: err) }
                else if let data, !data.isEmpty { cont.resume(returning: data) }
                else if isComplete { cont.resume(returning: Data()) }
                else { cont.resume(returning: Data()) }
            }
        }
        if chunk.isEmpty { break }
        acc.append(chunk)
    }
    return String(data: acc, encoding: .utf8) ?? ""
}

@Test("Lokale API schützt gegen fremde Host/Origin-Header, unterstützt 100-continue und prüft Fehlercodes")
func localAPIServerSecurityAndProtocol() async throws {
    let vocab = Vocabulary(rules: [
        VocabRule(canonical: "Codex", aliases: ["Kodex"]),
        VocabRule(canonical: "AgenturOS", aliases: ["Agentur OS"]),
    ])
    let server = LocalAPIServer(engine: StubEngine(), vocabularyProvider: { vocab })
    let port = try await server.start(port: 0)
    defer { Task { await server.stop() } }

    // 1. Fremder Host-Header (DNS-Rebinding) -> 403
    let evilHost = try await sendRawHTTP(
        port: port,
        raw: Data("GET /health HTTP/1.1\r\nHost: evil.attacker.example:\(port)\r\n\r\n".utf8)
    )
    #expect(evilHost.hasPrefix("HTTP/1.1 403 Forbidden"))

    // 2. Fremder Browser-Origin -> 403
    let evilOrigin = try await sendRawHTTP(
        port: port,
        raw: Data("GET /health HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nOrigin: https://evil.example\r\n\r\n".utf8)
    )
    #expect(evilOrigin.hasPrefix("HTTP/1.1 403 Forbidden"))

    // 3. Expect: 100-continue + Multipart POST -> 100 Continue + 200 OK
    let boundary = "WortlautTestBoundary"
    let bodyStr = [
        "--\(boundary)\r\nContent-Disposition: form-data; name=\"language\"\r\n\r\nde\r\n",
        "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"test.wav\"\r\nContent-Type: audio/wav\r\n\r\nFAKEWAV\r\n",
        "--\(boundary)--\r\n",
    ].joined()
    let body = Data(bodyStr.utf8)
    let continueHeader = [
        "POST /v1/audio/transcriptions HTTP/1.1\r\n",
        "Host: 127.0.0.1:\(port)\r\n",
        "Content-Type: multipart/form-data; boundary=\(boundary)\r\n",
        "Content-Length: \(body.count)\r\n",
        "Expect: 100-continue\r\n\r\n",
    ].joined()
    let continueResp = try await sendRawHTTP(port: port, raw: Data(continueHeader.utf8) + body)
    #expect(continueResp.contains("HTTP/1.1 100 Continue"))
    #expect(continueResp.contains("HTTP/1.1 200 OK"))
    #expect(continueResp.contains("Hallo aus Codex in AgenturOS"))

    // 4. Ungültiger Sprachcode -> 400 Bad Request
    let badLangBodyStr = [
        "--\(boundary)\r\nContent-Disposition: form-data; name=\"language\"\r\n\r\nxx\r\n",
        "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"test.wav\"\r\n\r\nFAKEWAV\r\n",
        "--\(boundary)--\r\n",
    ].joined()
    let badLangBody = Data(badLangBodyStr.utf8)
    let badLangHeader = [
        "POST /v1/audio/transcriptions HTTP/1.1\r\n",
        "Host: 127.0.0.1:\(port)\r\n",
        "Content-Type: multipart/form-data; boundary=\(boundary)\r\n",
        "Content-Length: \(badLangBody.count)\r\n\r\n",
    ].joined()
    let badLangResp = try await sendRawHTTP(port: port, raw: Data(badLangHeader.utf8) + badLangBody)
    #expect(badLangResp.hasPrefix("HTTP/1.1 400 Bad Request"))

    // 5. Doppelter Host-Header (Smuggling) -> 400 Bad Request
    let dupHostResp = try await sendRawHTTP(
        port: port,
        raw: Data("GET /health HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nHost: 127.0.0.1:\(port)\r\n\r\n".utf8)
    )
    #expect(dupHostResp.hasPrefix("HTTP/1.1 400 Bad Request"))

    // 6. Nicht-numerische Content-Length (+5) -> 400 Bad Request
    let badCLResp = try await sendRawHTTP(
        port: port,
        raw: Data("POST /v1/audio/transcriptions HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nContent-Length: +5\r\n\r\nhello".utf8)
    )
    #expect(badCLResp.hasPrefix("HTTP/1.1 400 Bad Request"))
}

@Test("Lokale API verkraftet schnelle Start/Stopp-Folgen sauber")
func localAPIRapidStartStop() async throws {
    let server = LocalAPIServer(engine: StubEngine(), vocabularyProvider: { Vocabulary() })
    for _ in 0..<5 {
        let port = try await server.start(port: 0)
        #expect(port > 0)
        #expect(await server.isRunning == true)
        await server.stop()
        #expect(await server.isRunning == false)
    }
}

@Test("FolderWatcher wiederholt fehlgeschlagene Dateien nach Abkühlzeit und überschreibt keine vorhandenen .txt")
func folderWatcherRetryAndNoOverwrite() async throws {
    let tmpDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("wortlaut-watch-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    let audioURL = tmpDir.appendingPathComponent("memo.wav")
    try Data("FAKEWAVDATA".utf8).write(to: audioURL)

    // Bestehende Datei mit eigenem .txt-Inhalt darf niemals überschrieben werden
    let protectedAudio = tmpDir.appendingPathComponent("existing.wav")
    let protectedTxt = tmpDir.appendingPathComponent("existing.txt")
    try Data("FAKEWAVDATA".utf8).write(to: protectedAudio)
    try "Bestehende Notiz".write(to: protectedTxt, atomically: true, encoding: .utf8)

    let watcher = FolderWatcher(
        engine: FlakyEngine(),
        vocabularyProvider: { Vocabulary() },
        languageProvider: { .german },
        onResult: { _ in },
        onError: { _ in },
        retryCooldownSeconds: 0
    )

    // 1. Versuch schlägt fehl -> keine .txt angelegt, Datei nicht dauerhaft blockiert
    await watcher.scanOnce(folderURL: tmpDir)
    let txtURL = tmpDir.appendingPathComponent("memo.txt")
    #expect(!FileManager.default.fileExists(atPath: txtURL.path))
    #expect(try String(contentsOf: protectedTxt, encoding: .utf8) == "Bestehende Notiz")

    // 2. Versuch klappt -> .txt wird erzeugt, bestehende bleibt unberührt
    await watcher.scanOnce(folderURL: tmpDir)
    #expect(FileManager.default.fileExists(atPath: txtURL.path))
    let saved = try String(contentsOf: txtURL, encoding: .utf8)
    #expect(saved == "Erfolgreich im zweiten Versuch")
    #expect(try String(contentsOf: protectedTxt, encoding: .utf8) == "Bestehende Notiz")
}

@Test("Echter Offline-E2E-Test mit lokalem whisper_blood, -protocol_whitelist file und deutscher Sprache", .enabled(if: FileManager.default.isExecutableFile(atPath: WhisperBloodEngine.defaultBinaryURL().path) && FileManager.default.fileExists(atPath: WhisperBloodEngine.defaultModelURL().path)))
func liveWhisperBloodGermanE2E() async throws {
    let tmpDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("wortlaut-e2e-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    let aiffURL = tmpDir.appendingPathComponent("heidelberg.aiff")
    let say = Process()
    say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    say.arguments = ["-v", "Anna", "-o", aiffURL.path, "Guten Tag aus Heidelberg. Wortlaut läuft komplett offline."]
    try say.run()
    say.waitUntilExit()
    #expect(say.terminationStatus == 0)

    let vocab = Vocabulary(rules: [
        VocabRule(canonical: "Wortlaut", aliases: ["Wort laut", "Wortlauf"]),
    ])
    let server = LocalAPIServer(engine: WhisperBloodEngine(), vocabularyProvider: { vocab })
    let port = try await server.start(port: 0)
    defer { Task { await server.stop() } }

    let boundary = "WortlautLiveBoundary"
    var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/audio/transcriptions")!)
    req.httpMethod = "POST"
    req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
    let audioBytes = try Data(contentsOf: aiffURL)
    var body = Data()
    body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"language\"\r\n\r\nde\r\n".utf8))
    body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"heidelberg.aiff\"\r\nContent-Type: audio/aiff\r\n\r\n".utf8))
    body.append(audioBytes)
    body.append(Data("\r\n--\(boundary)--\r\n".utf8))
    req.httpBody = body

    let (data, resp) = try await URLSession.shared.data(for: req)
    let http = try #require(resp as? HTTPURLResponse)
    #expect(http.statusCode == 200)
    let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    let text = try #require(json?["text"] as? String)
    #expect(text.contains("Heidelberg"))
    #expect(text.contains("offline"))
}

@Test("TranscribeBloodEngine nutzt strikten lokalen .gguf-Pfad, wendet Wörterbuch an und lehnt SRT/Übersetzung/Symlinks ab")
func transcribeBloodEngineOfflineGuardsAndInvocation() async throws {
    let tmpDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("wortlaut-tb-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    // Fake-ffmpeg (schreibt gültige Dummy-WAV) und Fake-transcribe (prüft exakte CLI-Argumente)
    let fakeFfmpeg = tmpDir.appendingPathComponent("fake-ffmpeg.sh")
    try """
    #!/bin/sh
    out=""
    for arg in "$@"; do out="$arg"; done
    printf 'RIFF0000WAVEfmt ' > "$out"
    """.write(to: fakeFfmpeg, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeFfmpeg.path)

    let argsLog = tmpDir.appendingPathComponent("argv.txt")
    let fakeTranscribe = tmpDir.appendingPathComponent("fake-transcribe.sh")
    try """
    #!/bin/sh
    printf '%s\\n' "$@" > "\(argsLog.path)"
    echo "Hallo aus Wort laut mit Cohere"
    """.write(to: fakeTranscribe, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeTranscribe.path)

    let modelFile = tmpDir.appendingPathComponent("cohere-nano.gguf")
    try Data("GGUF".utf8).write(to: modelFile)
    let audioFile = tmpDir.appendingPathComponent("memo.wav")
    try Data("FAKEWAV".utf8).write(to: audioFile)

    let engine = TranscribeBloodEngine(
        binaryURL: fakeTranscribe,
        modelURL: modelFile,
        ffmpegURL: fakeFfmpeg
    )
    let vocab = Vocabulary(rules: [
        VocabRule(canonical: "Wortlaut", aliases: ["Wort laut"]),
    ])

    // 1. Regulärer Aufruf: exakt -m <lokaler .gguf-Pfad> -l de <16k.wav> + Wörterbuch
    let res = try await engine.transcribe(
        TranscriptionRequest(audioURL: audioFile, language: .german, format: .text),
        vocabulary: vocab
    )
    #expect(res.text == "Hallo aus Wortlaut mit Cohere")
    #expect(res.detectedLanguage == "de")
    let recordedArgs = try String(contentsOf: argsLog, encoding: .utf8)
        .split(separator: "\n")
        .map(String.init)
    #expect(recordedArgs.count == 5)
    #expect(recordedArgs[0] == "-m")
    #expect(recordedArgs[1] == modelFile.standardizedFileURL.path)
    #expect(recordedArgs[2] == "-l")
    #expect(recordedArgs[3] == "de")
    #expect(recordedArgs[4].hasSuffix("input_16k.wav"))

    // 2. SRT und Übersetzung werden klar abgelehnt
    await #expect(throws: TranscriptionError.self) {
        _ = try await engine.transcribe(
            TranscriptionRequest(audioURL: audioFile, language: .german, format: .srt),
            vocabulary: vocab
        )
    }
    await #expect(throws: TranscriptionError.self) {
        _ = try await engine.transcribe(
            TranscriptionRequest(audioURL: audioFile, language: .german, format: .text, translateToEnglish: true),
            vocabulary: vocab
        )
    }

    // 3. Symlink als Modell oder Nicht-.gguf-Datei werden strikt abgelehnt
    let symlinkModel = tmpDir.appendingPathComponent("link.gguf")
    try FileManager.default.createSymbolicLink(at: symlinkModel, withDestinationURL: modelFile)
    let symlinkEngine = TranscribeBloodEngine(
        binaryURL: fakeTranscribe,
        modelURL: symlinkModel,
        ffmpegURL: fakeFfmpeg
    )
    await #expect(throws: TranscriptionError.self) {
        _ = try await symlinkEngine.transcribe(
            TranscriptionRequest(audioURL: audioFile, language: .german, format: .text),
            vocabulary: vocab
        )
    }

    let wrongExtModel = tmpDir.appendingPathComponent("cohere-nano.bin")
    try Data("BIN".utf8).write(to: wrongExtModel)
    let wrongExtEngine = TranscribeBloodEngine(
        binaryURL: fakeTranscribe,
        modelURL: wrongExtModel,
        ffmpegURL: fakeFfmpeg
    )
    await #expect(throws: TranscriptionError.self) {
        _ = try await wrongExtEngine.transcribe(
            TranscriptionRequest(audioURL: audioFile, language: .german, format: .text),
            vocabulary: vocab
        )
    }

    // 4. Standard-Cachepfad zeigt auf .../transcribe.blood/models/
    #expect(TranscribeBloodEngine.defaultCacheDirectoryURL().path.hasSuffix("Library/Application Support/transcribe.blood/models"))
    #expect(TranscribeBloodEngine.defaultModelURL(for: .cohereNano).path.contains("transcribe.blood/models/"))

    // 5. Abbruch beim Warten im GPUJobGate bricht sofort ab, ohne auf laufenden Auftrag zu warten
    let gate = GPUJobGate()
    let holder = Task {
        try await gate.withPermit {
            try await Task.sleep(nanoseconds: 2_000_000_000)
            return "done"
        }
    }
    try await Task.sleep(nanoseconds: 50_000_000)

    let waitStart = Date()
    let waiter = Task {
        try await gate.withPermit { "should-not-run" }
    }
    try await Task.sleep(nanoseconds: 50_000_000)
    waiter.cancel()
    await #expect(throws: CancellationError.self) {
        _ = try await waiter.value
    }
    #expect(Date().timeIntervalSince(waitStart) < 1.0)
    holder.cancel()

    // 6. Symlink-Tausch während der Laufzeit (nach erstem Check, im Gate vor Ausführung) wird abgefangen
    let swapModel = tmpDir.appendingPathComponent("swap-target.gguf")
    try Data("GGUF".utf8).write(to: swapModel)
    let swapFfmpeg = tmpDir.appendingPathComponent("swap-ffmpeg.sh")
    try """
    #!/bin/sh
    out=""
    for arg in "$@"; do out="$arg"; done
    printf 'RIFF0000WAVEfmt ' > "$out"
    ln -sf "\(modelFile.path)" "\(swapModel.path)"
    """.write(to: swapFfmpeg, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: swapFfmpeg.path)
    let swapEngine = TranscribeBloodEngine(
        binaryURL: fakeTranscribe,
        modelURL: swapModel,
        ffmpegURL: swapFfmpeg
    )
    await #expect(throws: TranscriptionError.self) {
        _ = try await swapEngine.transcribe(
            TranscriptionRequest(audioURL: audioFile, language: .german, format: .text),
            vocabulary: vocab
        )
    }
}
#endif

@Test("Besprechungs-Modus gliedert Abschnitte, trennt Pausen-Absätze, bereinigt Markdown, schützt Einwilligung und wahrt KVS-Budget")
func meetingProtocolSectionsMarkdownConsentAndSync() async throws {
    let vocab = Vocabulary(rules: [
        VocabRule(canonical: "GitHub", aliases: ["Gitap"]),
        VocabRule(canonical: "Buffet", aliases: ["Büfet"]),
    ])

    // 1. Pausen-Absatztrennung (>= 2.2 s) + Wörterbuch
    let timedSegments = [
        TimedSegment(startTime: 0.0, duration: 0.5, text: "Wir"),
        TimedSegment(startTime: 0.6, duration: 0.4, text: "planen"),
        TimedSegment(startTime: 1.1, duration: 0.5, text: "das"),
        TimedSegment(startTime: 1.7, duration: 0.5, text: "Büfet."),
        // 3.0 s Pause -> neuer Absatz!
        TimedSegment(startTime: 5.2, duration: 0.5, text: "Danach"),
        TimedSegment(startTime: 5.8, duration: 0.5, text: "Gitap"),
        TimedSegment(startTime: 6.4, duration: 0.5, text: "prüfen."),
    ]
    let paragraphs = MeetingTranscriptFormatter.formatParagraphs(
        segments: timedSegments,
        fallbackText: "",
        vocabulary: vocab
    )
    #expect(paragraphs == "Wir planen das Buffet.\n\nDanach GitHub prüfen.")

    // 2. Abschnittsmarken (inkl. Doppeltipp < 1 s) & gemischte Chunks (mit und ohne Timestamps)
    let m1 = MeetingMarker(offsetSeconds: 0, title: "Begrüßung")
    let mDuplicate = MeetingMarker(offsetSeconds: 0.4, title: "Doppeltipp")
    let m2 = MeetingMarker(offsetSeconds: 120, title: "### Küche\n<script>`test`")
    let chunks = [
        TranscribedMeetingChunk(offsetSeconds: 0, durationSeconds: 90, text: "", segments: timedSegments),
        TranscribedMeetingChunk(offsetSeconds: 120, durationSeconds: 60, text: "Kühlhaus prüfen und Büfet aufbauen.", segments: []),
    ]
    let sections = MeetingTranscriptFormatter.buildSections(
        chunks: chunks,
        markers: [m2, mDuplicate, m1],
        vocabulary: vocab
    )
    #expect(sections.count == 2)
    #expect(sections[0].title == "Begrüßung")
    #expect(sections[0].text.contains("Wir planen das Buffet.\n\nDanach GitHub prüfen."))
    #expect(sections[1].title == "Küche ‹script›'test'")
    #expect(!sections[1].title.contains("\n"))
    #expect(!sections[1].title.hasPrefix("#"))
    #expect(sections[1].text == "Kühlhaus prüfen und Buffet aufbauen.")

    // 3. Markdown-Ausgabe & Umbenennen ohne Verlust manueller Body-Korrekturen
    var proto = MeetingProtocol(
        title: "Begehung #1\nHaus",
        recordedAt: Date(timeIntervalSince1970: 1_798_800_000),
        durationSeconds: 862,
        languageCode: "de",
        consentConfirmed: true,
        sections: sections
    )
    let initialMarkdown = proto.renderMarkdown()
    #expect(initialMarkdown.contains("# Begehung #1 Haus"))
    #expect(initialMarkdown.contains("- **Dauer:** 14:22"))
    #expect(initialMarkdown.contains("## Begrüßung (00:00)"))
    #expect(initialMarkdown.contains("## Küche ‹script›'test' (02:00)"))

    let userEditedMarkdown = initialMarkdown.replacingOccurrences(of: "Kühlhaus prüfen", with: "Kühlhaus & Strom prüfen")
    let renamedMarkdown = proto.renameSection(
        id: sections[1].id,
        to: "Küche & Strom",
        updatingMarkdown: userEditedMarkdown
    )
    #expect(renamedMarkdown.contains("## Küche & Strom (02:00)"))
    #expect(renamedMarkdown.contains("Kühlhaus & Strom prüfen"))

    // Manuell geänderte oder entfernte Überschrift darf niemals den manuell korrigierten Body verwerfen
    let manuallyAlteredHeading = renamedMarkdown.replacingOccurrences(of: "## Küche & Strom (02:00)", with: "## Eigene Überschrift (02:00)")
    let renamedAfterManualHeading = proto.renameSection(
        id: sections[1].id,
        to: "Küche Final",
        updatingMarkdown: manuallyAlteredHeading
    )
    #expect(renamedAfterManualHeading.contains("## Küche Final (02:00)"))
    #expect(renamedAfterManualHeading.contains("Kühlhaus & Strom prüfen"))

    let removedHeadingMarkdown = "# Besprechung\n\nKomplett eigener Text ohne Abschnitts-Überschriften."
    let preservedCustomMarkdown = proto.renameSection(
        id: sections[1].id,
        to: "Ignoriert",
        updatingMarkdown: removedHeadingMarkdown
    )
    #expect(preservedCustomMarkdown == removedHeadingMarkdown)

    // 3b. SRT-Zeitsegmente aus whisper_blood parsen -> Pausen-Absatztrennung auch auf macOS innerhalb eines Chunks
    let srtSample = """
    1
    00:00:00,000 --> 00:00:01,500
    Erster Satz vor Pause.

    2
    00:00:04,500 --> 00:00:06,000
    Zweiter Satz nach drei Sekunden Pause.
    """
    let parsedSRT = MeetingTranscriptFormatter.parseSRTSegments(from: srtSample)
    #expect(parsedSRT.count == 2)
    let macParagraphs = MeetingTranscriptFormatter.formatParagraphs(
        segments: parsedSRT,
        fallbackText: "",
        vocabulary: vocab
    )
    #expect(macParagraphs == "Erster Satz vor Pause.\n\nZweiter Satz nach drei Sekunden Pause.")

    // 4. Technische Einwilligungssperre im SegmentedAudioRecorder (DSGVO / § 201 StGB)
    let recorder = await MainActor.run { SegmentedAudioRecorder() }
    do {
        try await recorder.startSession(consentConfirmed: false)
        Issue.record("Ohne Einwilligung darf keine Besprechung starten.")
    } catch let err as MeetingRecordingError {
        if case .consentRequired = err {
            // erwartet
        } else {
            Issue.record("Unerwarteter Fehler: \(err)")
        }
    }

    // 5. E2E-KVS-Projektion strippt strukturiertes meetingProtocol, behält aber isMeetingProtocol=true;
    // lokaler Merge bleibt kommutativ und bewahrt lokale Struktur auch bei neuerer Cloud-Korrektur!
    let key = try SyncKeyMaterial.generate()
    let smallResult = TranscriptionResult(
        sourceName: "Besprechung · Heute, 14:00",
        text: renamedMarkdown,
        format: .text,
        detectedLanguage: "de",
        durationMs: 2500,
        meetingProtocol: proto
    )
    let hugeResult = TranscriptionResult(
        sourceName: "Lange Begehung",
        text: String(repeating: "A", count: TranscriptHistoryKVSSync.maxSingleEntryTextBytes + 4096),
        format: .text,
        detectedLanguage: "de",
        durationMs: 9000,
        meetingProtocol: proto
    )
    var localState = TranscriptHistorySyncState()
    localState.upsert(smallResult)
    localState.upsert(hugeResult)

    let projection = try TranscriptHistoryKVSSync.makeEncryptedCloudProjection(from: localState, using: key)
    #expect(projection.sealedData.count <= TranscriptHistoryKVSSync.maxCloudPayloadBytes)
    #expect(projection.state.entries[hugeResult.id] == nil)
    #expect(projection.state.entries[smallResult.id]?.result.meetingProtocol == nil)
    #expect(projection.state.entries[smallResult.id]?.result.isMeetingProtocol == true)
    #expect(projection.state.entries[smallResult.id]?.result.text == renamedMarkdown)

    // Neuere Bearbeitung vom Mac (ohne lokales meetingProtocol) -> Merge übernimmt neuen Text UND bewahrt lokale Struktur!
    var remoteEditedState = projection.state
    if var remoteEntry = remoteEditedState.entries[smallResult.id] {
        remoteEntry.result.text = renamedMarkdown + "\n\nNachtrag vom Mac."
        remoteEntry.updatedAt = remoteEntry.updatedAt.addingTimeInterval(10)
        remoteEditedState.entries[smallResult.id] = remoteEntry
    }
    let mergedAB = TranscriptHistorySyncState.merge(local: localState, remote: remoteEditedState)
    let mergedBA = TranscriptHistorySyncState.merge(local: remoteEditedState, remote: localState)
    #expect(mergedAB == mergedBA)
    #expect(mergedAB.entries[smallResult.id]?.result.text.contains("Nachtrag vom Mac.") == true)
    #expect(mergedAB.entries[smallResult.id]?.result.isMeetingProtocol == true)
    #expect(mergedAB.entries[smallResult.id]?.result.meetingProtocol != nil)
    #expect(mergedAB.entries[hugeResult.id] != nil)
}

@Test("Globales Sprecher-Clustering hält IDs über 12 Chunks konsistent, benennt Sprecher verlustfrei um und läuft mit CoreML-Bundle")
func speakerDiarizationClusteringRenameAndCoreML() async throws {
    // 1. Synthetische Multi-Chunk-Besprechung (12 Chunks á 90 s = 18 Minuten) mit 2 klar getrennten Stimmen:
    // Sprecher A startet in Chunk 1 und kehrt in Chunk 12 zurück -> muss exakt `speaker-1` bleiben!
    func unitVec(dominantAxis: Int, jitter: Float) -> [Float] {
        var v = [Float](repeating: 0.0, count: 256)
        v[dominantAxis] = 1.0
        v[(dominantAxis + 1) % 256] = jitter
        return SpeakerClustering.l2Normalize(v)!
    }

    var observations: [SpeakerWindowObservation] = []
    for chunkIdx in 0..<12 {
        let baseOffset = Double(chunkIdx) * 90.0
        // Sprecher A (Achse 0) spricht bei +5..+25s in jedem Chunk
        observations.append(
            SpeakerWindowObservation(
                windowStartSeconds: baseOffset + 5.0,
                embedding: unitVec(dominantAxis: 0, jitter: Float(chunkIdx) * 0.01),
                weight: 120,
                activeSpans: [(start: baseOffset + 5.0, end: baseOffset + 25.0)]
            )
        )
        // Sprecher B (Achse 100) spricht bei +35..+55s in jedem Chunk
        observations.append(
            SpeakerWindowObservation(
                windowStartSeconds: baseOffset + 35.0,
                embedding: unitVec(dominantAxis: 100, jitter: Float(chunkIdx) * 0.01),
                weight: 120,
                activeSpans: [(start: baseOffset + 35.0, end: baseOffset + 55.0)]
            )
        )
    }

    let diarized = SpeakerClustering.cluster(observations: observations)
    #expect(diarized.speakers.count == 2)
    #expect(diarized.speakers[0].id == "speaker-1")
    #expect(diarized.speakers[1].id == "speaker-2")

    // Chunk 1 (t=10s) und Chunk 12 (t=1000s) müssen beide exakt `speaker-1` zugeordnet sein!
    let chunk1Turn = diarized.turns.first { $0.startTime <= 10.0 && $0.endTime >= 10.0 }
    let chunk12Turn = diarized.turns.first { $0.startTime <= 1000.0 && $0.endTime >= 1000.0 }
    let chunk12Speaker2 = diarized.turns.first { $0.startTime <= 1030.0 && $0.endTime >= 1030.0 }
    #expect(chunk1Turn?.speakerID == "speaker-1")
    #expect(chunk12Turn?.speakerID == "speaker-1")
    #expect(chunk12Speaker2?.speakerID == "speaker-2")

    // 2. Zuordnung zu ASR-Segmenten & Markdown + Sprecher-Umbenennen ohne Verlust manueller Body-Korrekturen
    let segments = [
        TimedSegment(startTime: 6.0, duration: 1.5, text: "Guten Morgen zusammen."),
        TimedSegment(startTime: 36.0, duration: 1.5, text: "Hallo, starten wir mit der Küche."),
        TimedSegment(startTime: 996.0, duration: 1.5, text: "Abschließend noch die Technik."),
    ]
    let sections = MeetingTranscriptFormatter.buildSections(
        chunks: [TranscribedMeetingChunk(offsetSeconds: 0, durationSeconds: 1080, text: "", segments: segments)],
        markers: [MeetingMarker(offsetSeconds: 0, title: "Begehung")],
        vocabulary: Vocabulary(),
        speakerTurns: diarized.turns,
        speakers: diarized.speakers
    )
    #expect(sections.count == 1)
    #expect(sections[0].text.contains("**Sprecher 1:** Guten Morgen zusammen."))
    #expect(sections[0].text.contains("**Sprecher 2:** Hallo, starten wir mit der Küche."))
    #expect(sections[0].text.contains("**Sprecher 1:** Abschließend noch die Technik."))

    var proto = MeetingProtocol(
        title: "Begehung",
        recordedAt: Date(timeIntervalSince1970: 1_798_800_000),
        durationSeconds: 1080,
        languageCode: "de",
        consentConfirmed: true,
        sections: sections,
        speakers: diarized.speakers
    )
    let rendered = proto.renderMarkdown()
    #expect(rendered.contains("- **Sprecher (lokal, Beta):** Sprecher 1, Sprecher 2"))
    #expect(rendered.contains("rein lokale Sprecherzuordnung (ohne Stimmprofile)"))

    let editedBody = rendered.replacingOccurrences(of: "mit der Küche", with: "mit der großen Küche")
    let afterRename1 = proto.renameSpeaker(id: "speaker-1", to: "**Alexander:**", updatingMarkdown: editedBody)
    #expect(afterRename1.contains("**Alexander:** Guten Morgen zusammen."))
    #expect(afterRename1.contains("**Alexander:** Abschließend noch die Technik."))
    #expect(afterRename1.contains("mit der großen Küche"))
    #expect(afterRename1.contains("- **Sprecher (lokal, Beta):** Alexander, Sprecher 2"))

    // Duplikat-Schutz: Wenn Sprecher 2 ebenfalls "Alexander" genannt wird, darf er nicht verschmelzen
    let afterDuplicate = proto.renameSpeaker(id: "speaker-2", to: "Alexander", updatingMarkdown: afterRename1)
    #expect(proto.speakers[1].displayName == "Alexander 2")
    #expect(afterDuplicate.contains("**Alexander 2:** Hallo, starten wir mit der großen Küche."))

    // 60-Zeichen-Duplikat-Schutz: Suffix bleibt innerhalb des 60-Zeichen-Limits erhalten
    let sixtyCharName = String(repeating: "A", count: 60)
    let afterLong1 = proto.renameSpeaker(id: "speaker-1", to: sixtyCharName, updatingMarkdown: afterDuplicate)
    let afterLong2 = proto.renameSpeaker(id: "speaker-2", to: sixtyCharName, updatingMarkdown: afterLong1)
    #expect(proto.speakers[0].displayName.count == 60)
    #expect(proto.speakers[1].displayName.count <= 60)
    #expect(proto.speakers[1].displayName != proto.speakers[0].displayName)
    #expect(proto.speakers[1].displayName.hasSuffix(" 2"))
    #expect(afterLong2.contains("**\(proto.speakers[1].displayName):**"))

    // 2b. Hartes 220-Knoten-Cap bei > 260 stark streuenden Beobachtungen (darf nicht kubisch hängen!)
    var scatteredObs: [SpeakerWindowObservation] = []
    for i in 0..<260 {
        var v = [Float](repeating: 0, count: 256)
        v[i % 256] = 1.0
        scatteredObs.append(
            SpeakerWindowObservation(
                windowStartSeconds: Double(i) * 5.0,
                embedding: v,
                weight: 50,
                activeSpans: [(start: Double(i) * 5.0, end: Double(i) * 5.0 + 4.0)]
            )
        )
    }
    let scatteredStart = Date()
    let scatteredResult = SpeakerClustering.cluster(observations: scatteredObs)
    #expect(Date().timeIntervalSince(scatteredStart) < 2.0)
    #expect(scatteredResult.speakers.count <= SpeakerClustering.defaultMaxSpeakers)

    // 2c. NOTICE.txt mit MIT-Lizenztext ist im Diarization-Resource-Bundle enthalten
    let modelURLs = SpeakerDiarizer.resolveModelURLs()
    let noticeURL = modelURLs?.segmentation.deletingLastPathComponent().appendingPathComponent("NOTICE.txt")
    #expect(noticeURL.map { FileManager.default.fileExists(atPath: $0.path) } == true)

    // 3. Symlink-Schutz in SpeakerDiarizer.load16kMonoPCM
    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("wortlaut-diar-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }
    let realWav = tmpDir.appendingPathComponent("real.wav")
    try writeSynthetic16kMonoWAV(to: realWav, durationSeconds: 11.0)
    let symWav = tmpDir.appendingPathComponent("sym.wav")
    try FileManager.default.createSymbolicLink(at: symWav, withDestinationURL: realWav)
    #expect(throws: SpeakerDiarizationError.self) {
        _ = try SpeakerDiarizer.load16kMonoPCM(from: symWav)
    }

    // 4. Echter CoreML-Bundle- & Inferenz-Check auf gebündelten .mlmodelc-Modellen (ohne Netzwerk!)
    #expect(SpeakerDiarizer.areBundledModelsAvailable())
    let diarizer = SpeakerDiarizer()
    let chunk = RecordedAudioChunk(fileURL: realWav, offsetSeconds: 0, durationSeconds: 11.0)
    let liveResult = try await diarizer.diarize(chunks: [chunk])
    // Bei synthetischem Stille-/Sinuston darf CoreML sauber ohne Fehler durchlaufen und Modelle wieder entladen.
    #expect(liveResult.speakers.count <= 3)
}

@Test("AppleSpeechEngine auf macOS validiert Eingaben, Symlinks, Übersetzung und fehlenden Bundle-Hinweis ohne TCC-Abbruch")
func appleSpeechEngineMacOSValidationAndSafety() async throws {
    let engine = AppleSpeechEngine()
    let vocab = Vocabulary()

    // 1. Übersetzung ins Englische wird sauber abgelehnt
    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("wortlaut-apple-speech-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }
    let wavURL = tmpDir.appendingPathComponent("sample.wav")
    try writeSynthetic16kMonoWAV(to: wavURL, durationSeconds: 1.0)

    await #expect(throws: TranscriptionError.self) {
        _ = try await engine.transcribe(
            TranscriptionRequest(audioURL: wavURL, language: .german, format: .text, translateToEnglish: true),
            vocabulary: vocab
        )
    }

    // 2. Nicht unterstützte Dateiendung & Symlink werden abgelehnt
    let badExt = tmpDir.appendingPathComponent("notes.txt")
    try Data("hallo".utf8).write(to: badExt)
    await #expect(throws: TranscriptionError.self) {
        _ = try await engine.transcribe(TranscriptionRequest(audioURL: badExt), vocabulary: vocab)
    }

    let symWav = tmpDir.appendingPathComponent("sym.wav")
    try FileManager.default.createSymbolicLink(at: symWav, withDestinationURL: wavURL)
    await #expect(throws: TranscriptionError.self) {
        _ = try await engine.transcribe(TranscriptionRequest(audioURL: symWav), vocabulary: vocab)
    }

    // 3. Ohne NSSpeechRecognitionUsageDescription im Test-Runner-Bundle bricht AppleSpeechEngine sauber mit Fehler statt TCC-Absturz ab
    #expect(!AppleSpeechEngine.hasUsageDescriptionInMainBundle)
    #expect(await engine.ensureAuthorization() == false)
    await #expect(throws: TranscriptionError.self) {
        _ = try await engine.transcribeWithSegments(
            TranscriptionRequest(audioURL: wavURL, language: .german, format: .text),
            vocabulary: vocab
        )
    }

    // 4. Locale-Zuordnung stimmt für DE/EN/ISO
    #expect(AppleSpeechEngine.locale(for: .german).identifier == "de-DE")
    #expect(AppleSpeechEngine.locale(for: .english).identifier == "en-US")
    #expect(AppleSpeechEngine.locale(for: .code("fr")).identifier == "fr")

    // 5. Apple-Stille-Fehler (kAFAssistantErrorDomain 1110 / 203) wird sauber als emptyOutput erkannt
    let noSpeech1110 = NSError(domain: "kAFAssistantErrorDomain", code: 1110)
    let noSpeech203 = NSError(domain: "kAFAssistantErrorDomain", code: 203)
    let otherErr = NSError(domain: "kAFAssistantErrorDomain", code: 404)
    #expect(AppleSpeechEngine.isNoSpeechError(noSpeech1110))
    #expect(AppleSpeechEngine.isNoSpeechError(noSpeech203))
    #expect(!AppleSpeechEngine.isNoSpeechError(otherErr))
}

private func writeSynthetic16kMonoWAV(to url: URL, durationSeconds: Double) throws {
    let sampleRate: UInt32 = 16_000
    let numSamples = Int(Double(sampleRate) * durationSeconds)
    let dataSize = UInt32(numSamples * 2)
    var wav = Data(capacity: 44 + Int(dataSize))
    func appendLE<T: FixedWidthInteger>(_ value: T) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
    }
    wav.append(contentsOf: "RIFF".utf8)
    appendLE(UInt32(36) + dataSize)
    wav.append(contentsOf: "WAVEfmt ".utf8)
    appendLE(UInt32(16))
    appendLE(UInt16(1))
    appendLE(UInt16(1))
    appendLE(sampleRate)
    appendLE(sampleRate * 2)
    appendLE(UInt16(2))
    appendLE(UInt16(16))
    wav.append(contentsOf: "data".utf8)
    appendLE(dataSize)
    wav.append(Data(count: Int(dataSize)))
    try wav.write(to: url, options: .atomic)
}
