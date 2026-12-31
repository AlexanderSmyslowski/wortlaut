import Foundation
import Network
import Testing
@testable import WortlautCore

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
#endif
