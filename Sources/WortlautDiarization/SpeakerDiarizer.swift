import Accelerate
import AVFoundation
import CoreML
import Darwin
import Foundation
import WortlautCore

public enum SpeakerDiarizationError: LocalizedError, Sendable {
    case modelsMissing
    case audioReadFailed(String)
    case inferenceFailed(String)

    public var errorDescription: String? {
        switch self {
        case .modelsMissing:
            return "Die lokalen Core-ML-Modelle für die Sprechertrennung wurden im App-Bundle nicht gefunden."
        case .audioReadFailed(let detail):
            return "Audiodaten für die Sprechertrennung konnten nicht gelesen werden: \(detail)"
        case .inferenceFailed(let detail):
            return "Lokale Sprechertrennung fehlgeschlagen: \(detail)"
        }
    }
}

/// Flüchtige Beobachtung eines lokalen Sprechers innerhalb eines 10-Sekunden-Fensters.
/// Lebt ausschließlich kurzzeitig im Arbeitsspeicher während des Clusterings und wird nie persistiert.
public struct SpeakerWindowObservation: Sendable {
    public var windowStartSeconds: TimeInterval
    public var embedding: [Float]
    public var weight: Float
    public var activeSpans: [(start: TimeInterval, end: TimeInterval)]

    public init(
        windowStartSeconds: TimeInterval,
        embedding: [Float],
        weight: Float = 1.0,
        activeSpans: [(start: TimeInterval, end: TimeInterval)]
    ) {
        self.windowStartSeconds = max(0, windowStartSeconds)
        self.embedding = embedding
        self.weight = max(0.01, weight)
        self.activeSpans = activeSpans
    }
}

/// Globales, deterministisches Cosinus-Clustering über alle flüchtigen Fenster-Beobachtungen einer Sitzung.
/// Garantiert konsistente Sprecher-IDs (`speaker-1`, `speaker-2`, …) über beliebig viele 90-Sekunden-Chunks hinweg.
public enum SpeakerClustering {
    public static let defaultDistanceThreshold: Float = 0.50
    public static let defaultMaxSpeakers = 6
    public static let maxExactClusterNodes = 160

    public static func l2Normalize(_ vector: [Float]) -> [Float]? {
        guard !vector.isEmpty else { return nil }
        for v in vector where !v.isFinite { return nil }
        var sumSq: Float = 0
        vDSP_dotpr(vector, 1, vector, 1, &sumSq, vDSP_Length(vector.count))
        let norm = sqrt(Double(sumSq))
        guard norm > 1e-6 else { return nil }
        var inv = Float(1.0 / norm)
        var out = [Float](repeating: 0, count: vector.count)
        vDSP_vsmul(vector, 1, &inv, &out, 1, vDSP_Length(vector.count))
        return out
    }

    public static func cosineDistance(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 1.0 }
        var dot: Float = 0
        vDSP_dotpr(a, 1, b, 1, &dot, vDSP_Length(a.count))
        return max(0, min(2.0, 1.0 - dot))
    }

    /// Clustert alle Beobachtungen einer Sitzung global und erzeugt sortierte, bereinigte Sprecher-Zeitspannen.
    public static func cluster(
        observations: [SpeakerWindowObservation],
        distanceThreshold: Float = defaultDistanceThreshold,
        maxSpeakers: Int = defaultMaxSpeakers
    ) -> DiarizationResult {
        struct Node {
            var centroid: [Float]
            var totalWeight: Float
            var spans: [(start: TimeInterval, end: TimeInterval)]
            var earliestTime: TimeInterval
        }

        // 1. Gültige L2-normalisierte Beobachtungen sammeln
        var nodes: [Node] = []
        nodes.reserveCapacity(min(observations.count, maxExactClusterNodes))

        for obs in observations {
            guard let norm = l2Normalize(obs.embedding), !obs.activeSpans.isEmpty else { continue }
            let earliest = obs.activeSpans.map(\.start).min() ?? obs.windowStartSeconds

            // Harte Obergrenze (`maxExactClusterNodes = 160`): garantiert strikt beschränkte Laufzeit
            // auch bei langen 60–90-Minuten-Sitzungen mit stark streuenden Beobachtungen.
            if nodes.count >= maxExactClusterNodes {
                var bestIdx = 0
                var bestDist = cosineDistance(nodes[0].centroid, norm)
                for idx in 1..<nodes.count {
                    let d = cosineDistance(nodes[idx].centroid, norm)
                    if d < bestDist {
                        bestDist = d
                        bestIdx = idx
                    }
                }
                mergeInto(&nodes[bestIdx].centroid, weightA: nodes[bestIdx].totalWeight, b: norm, weightB: obs.weight)
                nodes[bestIdx].totalWeight += obs.weight
                nodes[bestIdx].spans.append(contentsOf: obs.activeSpans)
                nodes[bestIdx].earliestTime = min(nodes[bestIdx].earliestTime, earliest)
                continue
            }

            nodes.append(Node(
                centroid: norm,
                totalWeight: obs.weight,
                spans: obs.activeSpans,
                earliestTime: earliest
            ))
        }

        guard !nodes.isEmpty else {
            return DiarizationResult(speakers: [], turns: [])
        }

        // 2. Agglomeratives Zentroid-/Cosinus-Clustering mit inkrementeller Distanzmatrix (O(K^2) statt O(K^3 * D))
        let clampedMax = max(1, maxSpeakers)
        let threshold = max(0.05, min(1.5, distanceThreshold))
        let n = nodes.count
        var active = [Bool](repeating: true, count: n)
        var activeCount = n
        var distMatrix = [Float](repeating: .greatestFiniteMagnitude, count: n * n)

        for i in 0..<n {
            for j in (i + 1)..<n {
                let d = cosineDistance(nodes[i].centroid, nodes[j].centroid)
                distMatrix[i * n + j] = d
                distMatrix[j * n + i] = d
            }
        }

        while activeCount > 1 {
            var bestI = -1
            var bestJ = -1
            var bestDist: Float = .greatestFiniteMagnitude

            for i in 0..<(n - 1) where active[i] {
                let rowOffset = i * n
                for j in (i + 1)..<n where active[j] {
                    let d = distMatrix[rowOffset + j]
                    if d < bestDist {
                        bestDist = d
                        bestI = i
                        bestJ = j
                    }
                }
            }

            let mustMergeForLimit = activeCount > clampedMax
            guard bestI >= 0, bestJ >= 0, (bestDist <= threshold || mustMergeForLimit) else {
                break
            }

            mergeInto(
                &nodes[bestI].centroid,
                weightA: nodes[bestI].totalWeight,
                b: nodes[bestJ].centroid,
                weightB: nodes[bestJ].totalWeight
            )
            nodes[bestI].totalWeight += nodes[bestJ].totalWeight
            nodes[bestI].spans.append(contentsOf: nodes[bestJ].spans)
            nodes[bestI].earliestTime = min(nodes[bestI].earliestTime, nodes[bestJ].earliestTime)
            active[bestJ] = false
            activeCount -= 1

            // Nur die betroffene Zeile/Spalte `bestI` neu berechnen (<= K Skalarprodukte via vDSP)
            let rowI = bestI * n
            for k in 0..<n where active[k] && k != bestI {
                let d = cosineDistance(nodes[bestI].centroid, nodes[k].centroid)
                distMatrix[rowI + k] = d
                distMatrix[k * n + bestI] = d
            }
        }

        var remainingNodes: [Node] = []
        remainingNodes.reserveCapacity(activeCount)
        for i in 0..<n where active[i] {
            remainingNodes.append(nodes[i])
        }

        // 3. Deterministische Nummerierung nach erstem zeitlichen Auftreten (Sprecher 1, Sprecher 2, ...)
        remainingNodes.sort { lhs, rhs in
            if lhs.earliestTime != rhs.earliestTime {
                return lhs.earliestTime < rhs.earliestTime
            }
            return lhs.totalWeight > rhs.totalWeight
        }

        var speakers: [MeetingSpeaker] = []
        var allTurns: [DiarizedTurn] = []

        for (idx, node) in remainingNodes.enumerated() {
            let speakerID = "speaker-\(idx + 1)"
            let label = "Sprecher \(idx + 1)"
            speakers.append(MeetingSpeaker(id: speakerID, displayName: label))

            let mergedSpans = coalesceSpans(node.spans, maxGap: 0.6, minDuration: 0.25)
            for span in mergedSpans {
                allTurns.append(DiarizedTurn(speakerID: speakerID, startTime: span.start, endTime: span.end))
            }
        }

        allTurns.sort { lhs, rhs in
            if lhs.startTime != rhs.startTime { return lhs.startTime < rhs.startTime }
            return lhs.endTime < rhs.endTime
        }

        // Nur Sprecher behalten, die mindestens einen gültigen Turn haben
        let activeIDs = Set(allTurns.map(\.speakerID))
        let activeSpeakers = speakers.filter { activeIDs.contains($0.id) }
        return DiarizationResult(speakers: activeSpeakers, turns: allTurns)
    }

    private static func mergeInto(_ a: inout [Float], weightA: Float, b: [Float], weightB: Float) {
        guard a.count == b.count else { return }
        let total = max(1e-6, weightA + weightB)
        let wA = weightA / total
        let wB = weightB / total
        var sumSq: Double = 0
        for i in 0..<a.count {
            let v = a[i] * wA + b[i] * wB
            a[i] = v
            sumSq += Double(v) * Double(v)
        }
        let norm = sqrt(sumSq)
        if norm > 1e-6 {
            let inv = Float(1.0 / norm)
            for i in 0..<a.count {
                a[i] *= inv
            }
        }
    }

    private static func coalesceSpans(
        _ spans: [(start: TimeInterval, end: TimeInterval)],
        maxGap: TimeInterval,
        minDuration: TimeInterval
    ) -> [(start: TimeInterval, end: TimeInterval)] {
        let sorted = spans
            .filter { $0.end > $0.start }
            .sorted { $0.start < $1.start }
        guard !sorted.isEmpty else { return [] }

        var merged: [(start: TimeInterval, end: TimeInterval)] = [sorted[0]]
        for span in sorted.dropFirst() {
            if span.start <= merged[merged.count - 1].end + maxGap {
                merged[merged.count - 1].end = max(merged[merged.count - 1].end, span.end)
            } else {
                merged.append(span)
            }
        }
        return merged.filter { ($0.end - $0.start) >= minDuration }
    }
}

/// Lokale, netzwerkfreie Core-ML-Sprechertrennung auf Basis von `pyannote_segmentation.mlmodelc` (MIT)
/// und `wespeaker_v2.mlmodelc` (CC-BY-4.0, integriertes FBank-Frontend, 8-Bit-Gewichte).
/// Lädt Modelle asynchron erst bei Bedarf und gibt sie direkt nach der Besprechung wieder frei.
public actor SpeakerDiarizer {
    public static let sampleRate: Double = 16_000
    public static let windowSamples: Int = 160_000          // 10,0 s @ 16 kHz
    public static let stepSamples: Int = 80_000             // 5,0 s Überlappung (auch über 90-s-Chunk-Grenzen!)
    public static let frameCount: Int = 589                 // Exakte Ausgabe-Frames von pyannote_segmentation
    public static let powersetClassCount: Int = 7
    public static let localSpeakerSlots: Int = 3
    public static let minCleanFramesForEmbedding: Int = 24  // ~0,4 s saubere Einzelstimme pro 10-s-Fenster

    private let modelsDirectoryURL: URL?
    private var segmentationModel: MLModel?
    private var embeddingModel: MLModel?

    public init(modelsDirectoryURL: URL? = nil) {
        self.modelsDirectoryURL = modelsDirectoryURL
    }

    /// Prüft, ob beide gebündelten Core-ML-Modelle im App-/Package-Bundle vorhanden sind.
    public static func areBundledModelsAvailable(in directoryURL: URL? = nil) -> Bool {
        resolveModelURLs(in: directoryURL) != nil
    }

    public static func resolveModelURLs(in directoryURL: URL? = nil) -> (segmentation: URL, embedding: URL)? {
        let fm = FileManager.default
        var candidateDirs: [URL] = []
        if let directoryURL {
            candidateDirs.append(directoryURL)
        }
        if let moduleURL = Bundle.module.url(forResource: "Diarization", withExtension: nil) {
            candidateDirs.append(moduleURL)
        }
        if let resourceURL = Bundle.module.resourceURL {
            candidateDirs.append(resourceURL.appendingPathComponent("Diarization", isDirectory: true))
            candidateDirs.append(resourceURL)
        }
        if let mainRes = Bundle.main.resourceURL {
            candidateDirs.append(mainRes.appendingPathComponent("Wortlaut_WortlautDiarization.bundle/Diarization", isDirectory: true))
            candidateDirs.append(mainRes.appendingPathComponent("Wortlaut_WortlautDiarization.bundle/Contents/Resources/Diarization", isDirectory: true))
            candidateDirs.append(mainRes.appendingPathComponent("Diarization", isDirectory: true))
        }

        for dir in candidateDirs {
            let seg = dir.appendingPathComponent("pyannote_segmentation.mlmodelc", isDirectory: true)
            let emb = dir.appendingPathComponent("wespeaker_v2.mlmodelc", isDirectory: true)
            var isSegDir: ObjCBool = false
            var isEmbDir: ObjCBool = false
            if fm.fileExists(atPath: seg.path, isDirectory: &isSegDir), isSegDir.boolValue,
               fm.fileExists(atPath: emb.path, isDirectory: &isEmbDir), isEmbDir.boolValue {
                return (seg, emb)
            }
        }
        return nil
    }

    /// Gibt geladene Core-ML-Modelle explizit frei, um nach einer Besprechung RAM auf iPhone & Mac zu schonen.
    public func unloadModels() {
        segmentationModel = nil
        embeddingModel = nil
    }

    /// Verarbeitet eine komplette Besprechung (1 bis N 90-Sekunden-WAV-Chunks) streamend mit kleinem RAM-Budget
    /// und liefert ausschließlich anonyme Sprecher-Labels + Zeitspannen zurück (alle Embeddings werden sofort verworfen).
    public func diarize(
        chunks: [RecordedAudioChunk],
        distanceThreshold: Float = SpeakerClustering.defaultDistanceThreshold,
        maxSpeakers: Int = SpeakerClustering.defaultMaxSpeakers
    ) async throws -> DiarizationResult {
        try Task.checkCancellation()
        guard !chunks.isEmpty else {
            return DiarizationResult(speakers: [], turns: [])
        }

        let (segModel, embModel) = try loadModelsIfNeeded()
        defer {
            // Nach jeder Besprechung Core-ML-Modelle wieder freigeben (kein dauerhafter RAM-Verbrauch).
            unloadModels()
        }

        let sortedChunks = chunks.sorted { $0.offsetSeconds < $1.offsetSeconds }
        var observations: [SpeakerWindowObservation] = []
        defer {
            // Flüchtige Stimm-Vektoren explizit sofort nach dem Clustering verwerfen.
            observations.removeAll(keepingCapacity: false)
        }

        var carryTail: [Float] = []
        var carryTailStartSeconds: TimeInterval = 0
        var previousChunkEndSeconds: TimeInterval?

        for chunk in sortedChunks {
            try Task.checkCancellation()
            let pcmSamples = try Self.load16kMonoPCM(from: chunk.fileURL)
            guard !pcmSamples.isEmpty else { continue }

            let isContiguous: Bool = {
                guard let prevEnd = previousChunkEndSeconds, !carryTail.isEmpty else { return false }
                return abs(chunk.offsetSeconds - prevEnd) <= 1.2
            }()

            let buffer: [Float]
            let bufferStartSeconds: TimeInterval
            if isContiguous {
                buffer = carryTail + pcmSamples
                bufferStartSeconds = carryTailStartSeconds
            } else {
                buffer = pcmSamples
                bufferStartSeconds = chunk.offsetSeconds
            }

            // Überlappende 10-s-Fenster (Schritt 5 s) über den aktuellen Puffer schieben
            var cursor = 0
            while cursor < buffer.count {
                try Task.checkCancellation()
                let remaining = buffer.count - cursor
                // Letztes Reststück < 0,8 s am Chunk-Ende wird als Überhang in den nächsten Chunk mitgenommen
                if remaining < Int(0.8 * Self.sampleRate), cursor > 0 {
                    break
                }

                let windowStart = bufferStartSeconds + Double(cursor) / Self.sampleRate
                let validCount = min(Self.windowSamples, remaining)
                var windowPCM = [Float](repeating: 0, count: Self.windowSamples)
                windowPCM.withUnsafeMutableBufferPointer { dst in
                    buffer.withUnsafeBufferPointer { src in
                        dst.baseAddress?.update(from: src.baseAddress!.advanced(by: cursor), count: validCount)
                    }
                }

                let validDuration = Double(validCount) / Self.sampleRate
                let windowObs = try autoreleasepool {
                    try Self.analyzeWindow(
                        pcm: windowPCM,
                        windowStartSeconds: windowStart,
                        validDurationSeconds: validDuration,
                        segmentationModel: segModel,
                        embeddingModel: embModel
                    )
                }
                observations.append(contentsOf: windowObs)

                if cursor + Self.windowSamples >= buffer.count {
                    break
                }
                cursor += Self.stepSamples
            }

            // Nur die letzten 5 Sekunden (~320 KB) als Überlappung für den nächsten 90-s-Chunk im RAM behalten.
            let tailCount = min(Self.stepSamples, pcmSamples.count)
            carryTail = Array(pcmSamples.suffix(tailCount))
            let chunkDurationFromPCM = Double(pcmSamples.count) / Self.sampleRate
            carryTailStartSeconds = chunk.offsetSeconds + max(0, chunkDurationFromPCM - Double(tailCount) / Self.sampleRate)
            previousChunkEndSeconds = chunk.offsetSeconds + chunkDurationFromPCM
        }

        try Task.checkCancellation()
        return SpeakerClustering.cluster(
            observations: observations,
            distanceThreshold: distanceThreshold,
            maxSpeakers: maxSpeakers
        )
    }

    // MARK: - CoreML Inference

    private func loadModelsIfNeeded() throws -> (MLModel, MLModel) {
        if let seg = segmentationModel, let emb = embeddingModel {
            return (seg, emb)
        }
        guard let urls = Self.resolveModelURLs(in: modelsDirectoryURL) else {
            throw SpeakerDiarizationError.modelsMissing
        }
        let config = MLModelConfiguration()
        config.computeUnits = .all
        do {
            let seg = try MLModel(contentsOf: urls.segmentation, configuration: config)
            let emb = try MLModel(contentsOf: urls.embedding, configuration: config)
            self.segmentationModel = seg
            self.embeddingModel = emb
            return (seg, emb)
        } catch {
            throw SpeakerDiarizationError.inferenceFailed(error.localizedDescription)
        }
    }

    private static func analyzeWindow(
        pcm: [Float],
        windowStartSeconds: TimeInterval,
        validDurationSeconds: TimeInterval,
        segmentationModel: MLModel,
        embeddingModel: MLModel
    ) throws -> [SpeakerWindowObservation] {
        // 1. pyannote_segmentation: audio [1, 1, 160000] -> segments [1, 589, 7]
        let audioArray = try MLMultiArray(shape: [1, 1, NSNumber(value: windowSamples)], dataType: .float32)
        let audioPtr = audioArray.dataPointer.bindMemory(to: Float.self, capacity: windowSamples)
        pcm.withUnsafeBufferPointer { src in
            audioPtr.update(from: src.baseAddress!, count: windowSamples)
        }

        let segInput = try MLDictionaryFeatureProvider(dictionary: ["audio": MLFeatureValue(multiArray: audioArray)])
        let segOut = try segmentationModel.prediction(from: segInput)
        guard let segmentsArray = segOut.featureValue(for: "segments")?.multiArrayValue else {
            throw SpeakerDiarizationError.inferenceFailed("Segmentierungsausgabe fehlt.")
        }

        let frameDuration = 10.0 / Double(frameCount)
        let maxValidFrame = min(frameCount, Int((validDurationSeconds / frameDuration).rounded(.up)))

        // Powerset-Dekodierung (pyannote/segmentation-3.0: 7 Klassen -> 3 lokale Sprecher-Slots)
        // 0: {}, 1: {0}, 2: {1}, 3: {2}, 4: {0,1}, 5: {0,2}, 6: {1,2}
        var activeFrames = Array(repeating: [Bool](repeating: false, count: frameCount), count: localSpeakerSlots)
        var cleanMask = Array(repeating: [Float](repeating: 0, count: frameCount), count: localSpeakerSlots)
        var cleanCounts = [Int](repeating: 0, count: localSpeakerSlots)

        let strides = segmentsArray.strides.map(\.intValue)
        let frameStride = strides[1]
        let classStride = strides[2]
        let segPtr = segmentsArray.dataPointer.bindMemory(to: Float.self, capacity: segmentsArray.count)

        for f in 0..<maxValidFrame {
            let base = f * frameStride
            var bestClass = 0
            var bestVal = segPtr[base]
            for c in 1..<powersetClassCount {
                let v = segPtr[base + c * classStride]
                if v > bestVal {
                    bestVal = v
                    bestClass = c
                }
            }
            switch bestClass {
            case 1:
                activeFrames[0][f] = true
                cleanMask[0][f] = 1.0
                cleanCounts[0] += 1
            case 2:
                activeFrames[1][f] = true
                cleanMask[1][f] = 1.0
                cleanCounts[1] += 1
            case 3:
                activeFrames[2][f] = true
                cleanMask[2][f] = 1.0
                cleanCounts[2] += 1
            case 4:
                activeFrames[0][f] = true
                activeFrames[1][f] = true
            case 5:
                activeFrames[0][f] = true
                activeFrames[2][f] = true
            case 6:
                activeFrames[1][f] = true
                activeFrames[2][f] = true
            default:
                break
            }
        }

        guard cleanCounts.contains(where: { $0 >= minCleanFramesForEmbedding }) else {
            return []
        }

        // 2. wespeaker_v2: waveform [3, 160000], mask [3, 589] -> embedding [3, 256]
        let waveArray = try MLMultiArray(shape: [NSNumber(value: localSpeakerSlots), NSNumber(value: windowSamples)], dataType: .float32)
        let wavePtr = waveArray.dataPointer.bindMemory(to: Float.self, capacity: localSpeakerSlots * windowSamples)
        let maskArray = try MLMultiArray(shape: [NSNumber(value: localSpeakerSlots), NSNumber(value: frameCount)], dataType: .float32)
        let maskPtr = maskArray.dataPointer.bindMemory(to: Float.self, capacity: localSpeakerSlots * frameCount)

        pcm.withUnsafeBufferPointer { src in
            for s in 0..<localSpeakerSlots {
                wavePtr.advanced(by: s * windowSamples).update(from: src.baseAddress!, count: windowSamples)
                cleanMask[s].withUnsafeBufferPointer { mSrc in
                    maskPtr.advanced(by: s * frameCount).update(from: mSrc.baseAddress!, count: frameCount)
                }
            }
        }

        let embInput = try MLDictionaryFeatureProvider(dictionary: [
            "waveform": MLFeatureValue(multiArray: waveArray),
            "mask": MLFeatureValue(multiArray: maskArray),
        ])
        let embOut = try embeddingModel.prediction(from: embInput)
        guard let embArray = embOut.featureValue(for: "embedding")?.multiArrayValue else {
            throw SpeakerDiarizationError.inferenceFailed("Embedding-Ausgabe fehlt.")
        }

        let embDim = embArray.shape.last?.intValue ?? 256
        let embStrides = embArray.strides.map(\.intValue)
        let slotStride = embStrides[0]
        let dimStride = embStrides[1]
        let embPtr = embArray.dataPointer.bindMemory(to: Float.self, capacity: embArray.count)

        var observations: [SpeakerWindowObservation] = []
        for s in 0..<localSpeakerSlots {
            guard cleanCounts[s] >= minCleanFramesForEmbedding else { continue }
            var vec = [Float](repeating: 0, count: embDim)
            let rowBase = s * slotStride
            for d in 0..<embDim {
                vec[d] = embPtr[rowBase + d * dimStride]
            }
            guard let normalized = SpeakerClustering.l2Normalize(vec) else { continue }
            let spans = extractSpans(
                activeFrames: activeFrames[s],
                validFrames: maxValidFrame,
                frameDuration: frameDuration,
                windowStartSeconds: windowStartSeconds
            )
            guard !spans.isEmpty else { continue }
            observations.append(
                SpeakerWindowObservation(
                    windowStartSeconds: windowStartSeconds,
                    embedding: normalized,
                    weight: Float(cleanCounts[s]),
                    activeSpans: spans
                )
            )
        }
        return observations
    }

    private static func extractSpans(
        activeFrames: [Bool],
        validFrames: Int,
        frameDuration: TimeInterval,
        windowStartSeconds: TimeInterval
    ) -> [(start: TimeInterval, end: TimeInterval)] {
        var spans: [(start: TimeInterval, end: TimeInterval)] = []
        var runStart: Int?

        for f in 0..<validFrames {
            if activeFrames[f] {
                if runStart == nil { runStart = f }
            } else if let s = runStart {
                spans.append((
                    start: windowStartSeconds + Double(s) * frameDuration,
                    end: windowStartSeconds + Double(f) * frameDuration
                ))
                runStart = nil
            }
        }
        if let s = runStart {
            spans.append((
                start: windowStartSeconds + Double(s) * frameDuration,
                end: windowStartSeconds + Double(validFrames) * frameDuration
            ))
        }
        return spans
    }

    /// Liest eine lokale WAV/Audio-Datei sicher als 16-kHz-Mono-Float32-PCM (Symlink-geschützt, mit Resampling-Fallback).
    public static func load16kMonoPCM(from url: URL) throws -> [Float] {
        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            throw SpeakerDiarizationError.audioReadFailed("Audiodatei nicht gefunden.")
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw SpeakerDiarizationError.audioReadFailed("Ungültiger Dateityp (Symlinks sind nicht erlaubt).")
        }
        let audioFile: AVAudioFile
        do {
            audioFile = try AVAudioFile(forReading: url)
        } catch {
            throw SpeakerDiarizationError.audioReadFailed(error.localizedDescription)
        }

        let sourceFormat = audioFile.processingFormat
        let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        )!

        let frameLength = AVAudioFrameCount(audioFile.length)
        guard frameLength > 0 else { return [] }

        // Schneller Direktpfad für unsere eigenen 16-kHz-Mono-PCM-WAV-Chunks
        if abs(sourceFormat.sampleRate - sampleRate) < 1.0,
           sourceFormat.channelCount == 1,
           sourceFormat.commonFormat == .pcmFormatFloat32 {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: frameLength) else {
                throw SpeakerDiarizationError.audioReadFailed("Audio-Puffer konnte nicht angelegt werden.")
            }
            try audioFile.read(into: buffer)
            let count = Int(buffer.frameLength)
            guard count > 0, let channel = buffer.floatChannelData?[0] else { return [] }
            return Array(UnsafeBufferPointer(start: channel, count: count))
        }

        // Allgemeiner Resampling-/Mono-Konverter-Pfad
        guard let sourceBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: frameLength) else {
            throw SpeakerDiarizationError.audioReadFailed("Quellpuffer konnte nicht angelegt werden.")
        }
        try audioFile.read(into: sourceBuffer)
        guard sourceBuffer.frameLength > 0 else { return [] }

        guard let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
            throw SpeakerDiarizationError.audioReadFailed("Audiokonverter konnte nicht erstellt werden.")
        }
        let ratio = sampleRate / max(1.0, sourceFormat.sampleRate)
        let outCapacity = AVAudioFrameCount(ceil(Double(sourceBuffer.frameLength) * ratio)) + 1024
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
            throw SpeakerDiarizationError.audioReadFailed("Zielpuffer konnte nicht angelegt werden.")
        }

        final class OneShotProvider: @unchecked Sendable {
            var consumed = false
            let source: AVAudioPCMBuffer
            init(_ source: AVAudioPCMBuffer) { self.source = source }
        }
        let provider = OneShotProvider(sourceBuffer)
        var convError: NSError?
        converter.convert(to: outBuffer, error: &convError) { _, outStatus in
            if provider.consumed {
                outStatus.pointee = .endOfStream
                return nil
            }
            provider.consumed = true
            outStatus.pointee = .haveData
            return provider.source
        }
        if let convError {
            throw SpeakerDiarizationError.audioReadFailed(convError.localizedDescription)
        }
        let outCount = Int(outBuffer.frameLength)
        guard outCount > 0, let channel = outBuffer.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: outCount))
    }
}
