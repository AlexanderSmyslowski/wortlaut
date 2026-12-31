#if os(macOS)
import Foundation
import Network

/// Lokaler, strikt auf `127.0.0.1` gebundener HTTP-Server für OpenAI-kompatible Transkriptionen
/// (`POST /v1/audio/transcriptions` und `GET /health`), abgesichert gegen DNS-Rebinding (`Host`/`Origin`),
/// `Expect: 100-continue`-tauglich und mit strikten Header-/Body-/Zeitlimits.
public actor LocalAPIServer {
    public static let defaultPort: UInt16 = 48123
    private static let maxHeaderBytes = 16 * 1024 // 16 KiB
    private static let maxBodyBytes = 100 * 1024 * 1024 // 100 MB
    private static let ioTimeoutSeconds: UInt64 = 15

    private static let singleValueHeaders: Set<String> = [
        "host", "content-length", "content-type", "transfer-encoding", "origin", "expect"
    ]

    private struct ActiveConnection {
        let connection: NWConnection
        let task: Task<Void, Never>
    }

    private let engine: any TranscriptionEngine
    private let vocabularyProvider: @Sendable () async -> Vocabulary
    private let defaultLanguageProvider: @Sendable () async -> TranscriptionLanguage
    private var listener: NWListener?
    private var activeConnections: [UUID: ActiveConnection] = [:]
    private var lifecycleGeneration: UInt64 = 0
    public private(set) var boundPort: UInt16 = 0
    public private(set) var isRunning: Bool = false

    public init(
        engine: any TranscriptionEngine,
        vocabularyProvider: @escaping @Sendable () async -> Vocabulary,
        defaultLanguageProvider: @escaping @Sendable () async -> TranscriptionLanguage = { .german }
    ) {
        self.engine = engine
        self.vocabularyProvider = vocabularyProvider
        self.defaultLanguageProvider = defaultLanguageProvider
    }

    public func start(port: UInt16 = LocalAPIServer.defaultPort) async throws -> UInt16 {
        if isRunning { return boundPort }
        lifecycleGeneration &+= 1
        let gen = lifecycleGeneration

        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host("127.0.0.1"),
            port: NWEndpoint.Port(rawValue: port) ?? .any
        )

        let nwListener = try NWListener(using: params)
        // Listener sofort speichern, damit ein paralleles stop() ihn jederzeit abbrechen kann.
        self.listener = nwListener
        let queue = DispatchQueue(label: "de.commcats.wortlaut.local-api")

        let readyPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
            final class ResumeGuard: @unchecked Sendable {
                private let lock = NSLock()
                private var done = false
                func claim() -> Bool {
                    lock.lock()
                    defer { lock.unlock() }
                    if done { return false }
                    done = true
                    return true
                }
            }
            let guardBox = ResumeGuard()

            nwListener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if guardBox.claim() {
                        continuation.resume(returning: nwListener.port?.rawValue ?? port)
                    }
                case .failed(let err):
                    if guardBox.claim() {
                        continuation.resume(throwing: err)
                    }
                case .cancelled:
                    if guardBox.claim() {
                        continuation.resume(throwing: CancellationError())
                    }
                default:
                    break
                }
            }

            nwListener.newConnectionHandler = { [weak self] connection in
                guard let self else {
                    connection.cancel()
                    return
                }
                Task {
                    await self.acceptConnection(connection, expectedGeneration: gen, queue: queue)
                }
            }

            nwListener.start(queue: queue)
        }

        // Falls zwischenzeitlich stop() aufgerufen wurde, sofort wieder sauber beenden.
        guard gen == lifecycleGeneration else {
            nwListener.cancel()
            throw CancellationError()
        }

        self.boundPort = readyPort
        self.isRunning = true
        return readyPort
    }

    public func stop() {
        lifecycleGeneration &+= 1
        listener?.cancel()
        listener = nil
        for entry in activeConnections.values {
            entry.task.cancel()
            entry.connection.cancel()
        }
        activeConnections.removeAll()
        isRunning = false
        boundPort = 0
    }

    private func acceptConnection(_ connection: NWConnection, expectedGeneration: UInt64, queue: DispatchQueue) {
        // Verspätete Verbindungen nach stop()/Neustart sofort abweisen.
        guard expectedGeneration == lifecycleGeneration, isRunning else {
            connection.cancel()
            return
        }
        let connID = UUID()
        let currentPort = boundPort
        let task = Task { [weak self] in
            guard let self else {
                connection.cancel()
                return
            }
            await self.handleConnection(connID: connID, connection: connection, boundPort: currentPort, queue: queue)
        }
        activeConnections[connID] = ActiveConnection(connection: connection, task: task)
    }

    private func handleConnection(connID: UUID, connection: NWConnection, boundPort: UInt16, queue: DispatchQueue) async {
        connection.start(queue: queue)

        defer {
            activeConnections.removeValue(forKey: connID)
            connection.cancel()
        }

        do {
            try Task.checkCancellation()
            let request = try await readHTTPRequest(from: connection, boundPort: boundPort)
            try Task.checkCancellation()
            let response = await route(request)
            try Task.checkCancellation()
            try await sendWithTimeout(response, over: connection)
        } catch is CancellationError {
            return
        } catch let httpErr as HTTPProtocolError {
            let errResponse = httpJSONResponse(status: httpErr.statusLine, json: [
                "error": ["message": httpErr.message]
            ])
            try? await sendWithTimeout(errResponse, over: connection)
        } catch {
            let errResponse = httpJSONResponse(status: "400 Bad Request", json: [
                "error": ["message": error.localizedDescription]
            ])
            try? await sendWithTimeout(errResponse, over: connection)
        }
    }

    private struct RawHTTPRequest {
        var method: String
        var path: String
        var headers: [String: String]
        var body: Data
    }

    private struct HTTPProtocolError: Error {
        let statusLine: String
        let message: String
    }

    private func isAllowedHost(_ hostHeader: String, boundPort: UInt16) -> Bool {
        let h = hostHeader.trimmingCharacters(in: .whitespaces).lowercased()
        return h == "127.0.0.1:\(boundPort)"
            || h == "localhost:\(boundPort)"
            || h == "[::1]:\(boundPort)"
            || (boundPort == 80 && (h == "127.0.0.1" || h == "localhost"))
    }

    private func isAllowedOrigin(_ originHeader: String) -> Bool {
        guard let url = URL(string: originHeader),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }

    private func readHTTPRequest(from connection: NWConnection, boundPort: UInt16) async throws -> RawHTTPRequest {
        var buffer = Data()
        let headerSep = Data("\r\n\r\n".utf8)
        var headerEnd: Data.Index?
        var method = ""
        var path = ""
        var headers: [String: String] = [:]
        var expectedBodyLength = 0

        while headerEnd == nil {
            let chunk = try await receiveChunkWithTimeout(from: connection)
            if chunk.isEmpty {
                throw HTTPProtocolError(statusLine: "400 Bad Request", message: "Verbindung vor vollständigen Headern beendet.")
            }
            buffer.append(chunk)
            if let sep = buffer.range(of: headerSep) {
                if sep.lowerBound > Self.maxHeaderBytes {
                    throw HTTPProtocolError(statusLine: "431 Request Header Fields Too Large", message: "HTTP-Header überschreiten 16 KiB.")
                }
                headerEnd = sep.upperBound
                guard let headerText = String(data: buffer[..<sep.lowerBound], encoding: .utf8) else {
                    throw HTTPProtocolError(statusLine: "400 Bad Request", message: "Ungültige HTTP-Header.")
                }
                let lines = headerText.components(separatedBy: "\r\n")
                guard let requestLine = lines.first else {
                    throw HTTPProtocolError(statusLine: "400 Bad Request", message: "Fehlende Request-Zeile.")
                }
                let pieces = requestLine.split(separator: " ")
                guard pieces.count >= 2 else {
                    throw HTTPProtocolError(statusLine: "400 Bad Request", message: "Ungültige Request-Zeile.")
                }
                method = String(pieces[0]).uppercased()
                path = String(pieces[1])

                for line in lines.dropFirst() where !line.isEmpty {
                    guard let idx = line.firstIndex(of: ":") else {
                        throw HTTPProtocolError(statusLine: "400 Bad Request", message: "Ungültige Header-Zeile.")
                    }
                    let key = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
                    let val = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
                    if headers[key] != nil, Self.singleValueHeaders.contains(key) {
                        throw HTTPProtocolError(statusLine: "400 Bad Request", message: "Doppelter Header '\(key)' ist nicht erlaubt.")
                    }
                    headers[key] = val
                }
            } else if buffer.count > Self.maxHeaderBytes {
                throw HTTPProtocolError(statusLine: "431 Request Header Fields Too Large", message: "HTTP-Header überschreiten 16 KiB.")
            }
        }

        // DNS-Rebinding- und Browser-Origin-Schutz vor jeglicher Body-Annahme.
        guard let hostHeader = headers["host"], isAllowedHost(hostHeader, boundPort: boundPort) else {
            throw HTTPProtocolError(statusLine: "403 Forbidden", message: "Nur lokale Host-Header (127.0.0.1 / localhost) sind erlaubt.")
        }
        if let originHeader = headers["origin"], !originHeader.isEmpty, !isAllowedOrigin(originHeader) {
            throw HTTPProtocolError(statusLine: "403 Forbidden", message: "Fremde Browser-Origins sind nicht erlaubt.")
        }

        if let te = headers["transfer-encoding"], te.lowercased().contains("chunked") {
            throw HTTPProtocolError(statusLine: "501 Not Implemented", message: "Transfer-Encoding: chunked wird nicht unterstützt; bitte Content-Length senden.")
        }

        if let clRaw = headers["content-length"] {
            let strictlyDigits = !clRaw.isEmpty && clRaw.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
            guard strictlyDigits, let parsed = Int(clRaw), parsed >= 0 else {
                throw HTTPProtocolError(statusLine: "400 Bad Request", message: "Ungültiger Content-Length-Header.")
            }
            if parsed > Self.maxBodyBytes {
                throw HTTPProtocolError(statusLine: "413 Payload Too Large", message: "Audiodatei überschreitet das Limit von 100 MB.")
            }
            expectedBodyLength = parsed
        } else if method == "POST" || method == "PUT" {
            throw HTTPProtocolError(statusLine: "411 Length Required", message: "Content-Length fehlt.")
        }

        // curl -F sendet bei größeren Dateien `Expect: 100-continue` – nach erfolgreicher Header-Prüfung sofort bestätigen.
        if let expect = headers["expect"], expect.lowercased() == "100-continue" {
            try await sendWithTimeout(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), over: connection)
        }

        let hEnd = headerEnd!
        while buffer.count - hEnd < expectedBodyLength {
            let chunk = try await receiveChunkWithTimeout(from: connection)
            if chunk.isEmpty {
                throw HTTPProtocolError(statusLine: "400 Bad Request", message: "Verbindung vor vollständigem Request-Body beendet.")
            }
            buffer.append(chunk)
            if buffer.count - hEnd > Self.maxBodyBytes {
                throw HTTPProtocolError(statusLine: "413 Payload Too Large", message: "Audiodatei überschreitet das Limit von 100 MB.")
            }
        }

        let bodyEnd = hEnd + expectedBodyLength
        return RawHTTPRequest(
            method: method,
            path: path,
            headers: headers,
            body: Data(buffer[hEnd..<bodyEnd])
        )
    }

    private func receiveChunkWithTimeout(from connection: NWConnection) async throws -> Data {
        let timeoutTask = Task {
            try? await Task.sleep(nanoseconds: Self.ioTimeoutSeconds * 1_000_000_000)
            if !Task.isCancelled {
                connection.cancel()
            }
        }
        defer { timeoutTask.cancel() }

        return try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if isComplete {
                    continuation.resume(returning: Data())
                } else {
                    continuation.resume(returning: Data())
                }
            }
        }
    }

    private func sendWithTimeout(_ data: Data, over connection: NWConnection) async throws {
        let timeoutTask = Task {
            try? await Task.sleep(nanoseconds: Self.ioTimeoutSeconds * 1_000_000_000)
            if !Task.isCancelled {
                connection.cancel()
            }
        }
        defer { timeoutTask.cancel() }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    private func route(_ req: RawHTTPRequest) async -> Data {
        let cleanPath = req.path.split(separator: "?").first.map(String.init) ?? req.path

        if req.method == "GET" && (cleanPath == "/health" || cleanPath == "/v1/health") {
            return httpJSONResponse(status: "200 OK", json: [
                "status": "ok",
                "engine": "whisper.blood",
                "offline": true,
            ])
        }

        if req.method == "POST" && (cleanPath == "/v1/audio/transcriptions" || cleanPath == "/v1/audio/translations") {
            let isTranslate = cleanPath == "/v1/audio/translations"
            return await handleTranscription(req, translate: isTranslate)
        }

        return httpJSONResponse(status: "404 Not Found", json: [
            "error": ["message": "Unbekannter Endpunkt: \(cleanPath)"]
        ])
    }

    private func handleTranscription(_ req: RawHTTPRequest, translate: Bool) async -> Data {
        guard let contentType = req.headers["content-type"],
              let boundary = MultipartParser.extractBoundary(from: contentType) else {
            return httpJSONResponse(status: "400 Bad Request", json: [
                "error": ["message": "Erwartet multipart/form-data mit Feld 'file'."]
            ])
        }

        let parts: [MultipartPart]
        do {
            parts = try MultipartParser.parse(body: req.body, boundary: boundary)
        } catch {
            return httpJSONResponse(status: "400 Bad Request", json: [
                "error": ["message": error.localizedDescription]
            ])
        }

        guard let filePart = parts.first(where: { $0.name == "file" }), !filePart.data.isEmpty else {
            return httpJSONResponse(status: "400 Bad Request", json: [
                "error": ["message": "Feld 'file' fehlt oder ist leer."]
            ])
        }

        let langField = parts.first(where: { $0.name == "language" })
            .flatMap { String(data: $0.data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) }
        let defaultLang = await defaultLanguageProvider()
        let language: TranscriptionLanguage
        if let langField, !langField.isEmpty {
            guard let parsed = TranscriptionLanguage(isoCode: langField) else {
                return httpJSONResponse(status: "400 Bad Request", json: [
                    "error": ["message": TranscriptionError.unsupportedLanguage(langField).localizedDescription]
                ])
            }
            language = parsed
        } else {
            language = defaultLang
        }

        let fmtField = parts.first(where: { $0.name == "response_format" })
            .flatMap { String(data: $0.data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            ?? "json"
        let allowedFormats: Set<String> = ["json", "text", "srt", "verbose_json"]
        guard allowedFormats.contains(fmtField) else {
            return httpJSONResponse(status: "400 Bad Request", json: [
                "error": ["message": "Unbekanntes response_format '\(fmtField)' (erlaubt: json, text, srt, verbose_json)."]
            ])
        }
        let outputFormat: OutputFormat = (fmtField == "srt") ? .srt : .text

        let rawExt = URL(fileURLWithPath: filePart.filename ?? "audio.wav").pathExtension.lowercased()
        let chosenExt = rawExt.isEmpty ? "wav" : rawExt
        guard WhisperBloodEngine.supportedExtensions.contains(chosenExt) else {
            return httpJSONResponse(status: "400 Bad Request", json: [
                "error": ["message": "Nicht unterstützte Dateiendung '.\(chosenExt)'."]
            ])
        }

        do {
            let tmpDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("wortlaut-api-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmpDir) }

            let tmpAudio = tmpDir.appendingPathComponent("upload.\(chosenExt)")
            try filePart.data.write(to: tmpAudio, options: .atomic)

            let vocab = await vocabularyProvider()
            let result = try await engine.transcribe(
                TranscriptionRequest(
                    audioURL: tmpAudio,
                    language: language,
                    format: outputFormat,
                    translateToEnglish: translate
                ),
                vocabulary: vocab
            )

            if fmtField == "text" || fmtField == "srt" {
                return httpTextResponse(status: "200 OK", text: result.text)
            }
            if fmtField == "verbose_json" {
                return httpJSONResponse(status: "200 OK", json: [
                    "text": result.text,
                    "language": result.detectedLanguage,
                    "duration_ms": result.durationMs,
                ])
            }
            return httpJSONResponse(status: "200 OK", json: ["text": result.text])
        } catch {
            return httpJSONResponse(status: "500 Internal Server Error", json: [
                "error": ["message": error.localizedDescription]
            ])
        }
    }

    private func httpJSONResponse(status: String, json: [String: Any]) -> Data {
        let body = (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])) ?? Data("{}".utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var out = Data(header.utf8)
        out.append(body)
        return out
    }

    private func httpTextResponse(status: String, text: String) -> Data {
        let body = Data(text.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var out = Data(header.utf8)
        out.append(body)
        return out
    }
}
#endif
