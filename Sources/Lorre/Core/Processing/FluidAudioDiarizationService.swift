import Foundation
#if canImport(FluidAudio)
@preconcurrency import FluidAudio

actor FluidAudioDiarizationService: SpeakerDiarizationService {
    static let qualityTunedEmbeddingSkipThreshold: Float = 0.95
    static let qualityTunedClusteringThreshold: Double = 0.6

    private let enrollmentService: any SpeakerEnrollmentService
    private var diarizationEngine: DiarizationEngine = .offlineVbx
    private var offlineManager: OfflineDiarizerManager?
    private var offlinePreparedSpeakerHint: DiarizationSpeakerCountHint = .auto
    private var sortformerModels: SortformerModels?
    private var sortformerDiarizer: SortformerDiarizer?
    private var lsEendModel: LSEENDModel?
    private var lsEendDiarizer: LSEENDDiarizer?
    private var knownSpeakers: [KnownSpeaker] = []
    private let representativeAudioLimitSeconds: Double = 10.0
    private let knownSpeakerMatchThreshold: Float = 0.36
    private static let diarizationInputSampleRate = 16_000.0
    private static let sortformerConfig = SortformerConfig.balancedV2_1

    init(enrollmentService: any SpeakerEnrollmentService) {
        self.enrollmentService = enrollmentService
    }

    static func makeQualityTunedConfig(expectedSpeakers: DiarizationSpeakerCountHint) -> OfflineDiarizerConfig {
        // Favor transcript readability over ultra-fine turn segmentation. The default config can
        // over-fragment one person into several short clusters, which then chops sentences apart.
        var config = OfflineDiarizerConfig.default.withSpeakers(min: 1, max: 8)
        let normalizedHint = expectedSpeakers.normalized()
        switch normalizedHint.mode {
        case .auto:
            break
        case .exact:
            if let exact = normalizedHint.exactCount {
                config = config.withSpeakers(exactly: exact)
            }
        case .range:
            config = config.withSpeakers(min: normalizedHint.minCount, max: normalizedHint.maxCount)
        }
        config.segmentationStepRatio = 0.1
        // At this overlap, neighboring segmentation windows are often redundant enough to reuse
        // embeddings without sacrificing transcript-level speaker readability.
        config.embeddingSkipStrategy = .maskSimilarity(threshold: qualityTunedEmbeddingSkipThreshold)
        config.minSegmentDuration = 0.45
        // The threshold is the AHC cut distance: embeddings closer than it merge, so a LOWER value
        // yields MORE speakers. The previous 0.54 split one person into several speaker IDs.
        // Keep the pyannote community-1 value that the VBx parameters were tuned with.
        config.clusteringThreshold = qualityTunedClusteringThreshold
        // Frames that received no clustering vote were silently given to cluster 0, which absorbed
        // whole turns of one speaker into another. Re-embed those spans and pick the closest speaker.
        config.zeroVoteReembed = OfflineDiarizerConfig.ZeroVoteReembed(enabled: true, minDurationSeconds: 0.4)
        // Stitch brief pauses back together so sentence-level rows stay intact more often.
        config.minGapDuration = 0.18
        return config
    }

    private func qualityTunedConfig(expectedSpeakers: DiarizationSpeakerCountHint) -> OfflineDiarizerConfig {
        Self.makeQualityTunedConfig(expectedSpeakers: expectedSpeakers)
    }

    func ensureModelsReady(
        onProgress: (@Sendable (ProcessingUpdate) async -> Void)? = nil
    ) async throws {
        switch diarizationEngine {
        case .offlineVbx:
            try await ensureOfflineModelsReady(expectedSpeakers: .auto, onProgress: onProgress)
        case .sortformer:
            try await ensureSortformerPrepared(onProgress: onProgress)
        case .lsEend:
            try await ensureLSEENDPrepared(onProgress: onProgress)
        }
    }

    func setKnownSpeakers(_ speakers: [KnownSpeaker]) async {
        knownSpeakers = speakers.sorted { $0.id < $1.id }
    }

    func setDiarizationEngine(_ engine: DiarizationEngine) async {
        diarizationEngine = engine
    }

    private func ensureOfflineModelsReady(
        expectedSpeakers: DiarizationSpeakerCountHint,
        onProgress: (@Sendable (ProcessingUpdate) async -> Void)? = nil
    ) async throws {
        let normalizedHint = expectedSpeakers.normalized()
        if offlineManager != nil, normalizedHint == offlinePreparedSpeakerHint {
            if let onProgress {
                await onProgress(
                    FluidAudioProgressSupport.readyUpdate(
                        phase: .preparing,
                        component: .diarization,
                        label: "Diarization ready",
                        detail: "Offline diarization models are already prepared."
                    )
                )
            }
            return
        }

        if let onProgress {
            await onProgress(
                ProcessingUpdate(
                    phase: .preparing,
                    component: .diarization,
                    label: "Preparing diarization models",
                    detail: "Checking offline speaker models…",
                    fraction: 0.01
                )
            )
        }

        let manager = OfflineDiarizerManager(config: qualityTunedConfig(expectedSpeakers: normalizedHint))
        let progressDispatcher = SerialProgressDispatcher(onProgress: onProgress)
        let models: OfflineDiarizerModels
        do {
            models = try await OfflineDiarizerModels.load(
                progressHandler: { progress in
                    guard onProgress != nil else { return }
                    let update = FluidAudioProgressSupport.makeUpdate(
                        phase: .preparing,
                        component: .diarization,
                        label: "Preparing diarization models",
                        progress: progress
                    )
                    let scaled = FluidAudioProgressSupport.scale(update, into: 0.0...0.94)
                    progressDispatcher.submit(scaled)
                }
            )
        } catch {
            await progressDispatcher.drain()
            throw error
        }
        await progressDispatcher.drain()
        manager.initialize(models: models)
        if let onProgress {
            await onProgress(
                ProcessingUpdate(
                    phase: .preparing,
                    component: .diarization,
                    label: "Warming diarization models",
                    detail: "Running an initial speaker pass to reduce first-use latency…",
                    fraction: 0.97
                )
            )
        }
        do {
            _ = try await manager.process(audio: Array(repeating: 0, count: 32_000))
        } catch OfflineDiarizationError.noSpeechDetected {
            // Expected for silence-only warmup audio; the model graph has still been exercised.
        } catch {
            throw error
        }
        self.offlineManager = manager
        self.offlinePreparedSpeakerHint = normalizedHint
        if let onProgress {
            await onProgress(
                FluidAudioProgressSupport.readyUpdate(
                    phase: .preparing,
                    component: .diarization,
                    label: "Diarization ready",
                    detail: "Offline speaker models are warmed and ready."
                )
            )
        }
    }

    private func ensureSortformerPrepared(
        onProgress: (@Sendable (ProcessingUpdate) async -> Void)? = nil
    ) async throws {
        if sortformerDiarizer != nil {
            if let onProgress {
                await onProgress(
                    FluidAudioProgressSupport.readyUpdate(
                        phase: .preparing,
                        component: .diarization,
                        label: "Diarization ready",
                        detail: "Sortformer diarization is already prepared."
                    )
                )
            }
            return
        }

        if let onProgress {
            await onProgress(
                ProcessingUpdate(
                    phase: .preparing,
                    component: .diarization,
                    label: "Preparing diarization models",
                    detail: "Checking Sortformer diarization models…",
                    fraction: 0.01
                )
            )
        }

        if sortformerModels == nil {
            let progressDispatcher = SerialProgressDispatcher(onProgress: onProgress)
            do {
                sortformerModels = try await SortformerModels.loadFromHuggingFace(
                    config: Self.sortformerConfig,
                    progressHandler: { progress in
                        guard onProgress != nil else { return }
                        let update = FluidAudioProgressSupport.makeUpdate(
                            phase: .preparing,
                            component: .diarization,
                            label: "Preparing diarization models",
                            progress: progress
                        )
                        progressDispatcher.submit(update)
                    }
                )
            } catch {
                await progressDispatcher.drain()
                throw error
            }
            await progressDispatcher.drain()
        }

        guard let sortformerModels else {
            throw LorreError.processingFailed("Sortformer diarization models are unavailable.")
        }

        let diarizer = SortformerDiarizer(config: Self.sortformerConfig)
        diarizer.initialize(models: sortformerModels)
        sortformerDiarizer = diarizer

        if let onProgress {
            await onProgress(
                FluidAudioProgressSupport.readyUpdate(
                    phase: .preparing,
                    component: .diarization,
                    label: "Diarization ready",
                    detail: "Sortformer diarization models are loaded."
                )
            )
        }
    }

    private func ensureLSEENDPrepared(
        onProgress: (@Sendable (ProcessingUpdate) async -> Void)? = nil
    ) async throws {
        if lsEendDiarizer != nil {
            if let onProgress {
                await onProgress(
                    FluidAudioProgressSupport.readyUpdate(
                        phase: .preparing,
                        component: .diarization,
                        label: "Diarization ready",
                        detail: "LS-EEND diarization is already prepared."
                    )
                )
            }
            return
        }

        if let onProgress {
            await onProgress(
                ProcessingUpdate(
                    phase: .preparing,
                    component: .diarization,
                    label: "Preparing diarization models",
                    detail: "Checking LS-EEND diarization models…",
                    fraction: 0.01
                )
            )
        }

        if lsEendModel == nil {
            let progressDispatcher = SerialProgressDispatcher(onProgress: onProgress)
            do {
                lsEendModel = try await LSEENDModel.loadFromHuggingFace(
                    variant: .dihard3,
                    progressHandler: { progress in
                        guard onProgress != nil else { return }
                        let update = FluidAudioProgressSupport.makeUpdate(
                            phase: .preparing,
                            component: .diarization,
                            label: "Preparing diarization models",
                            progress: progress
                        )
                        progressDispatcher.submit(update)
                    }
                )
            } catch {
                await progressDispatcher.drain()
                throw error
            }
            await progressDispatcher.drain()
        }

        guard let lsEendModel else {
            throw LorreError.processingFailed("LS-EEND diarization models are unavailable.")
        }

        let diarizer = LSEENDDiarizer()
        try diarizer.initialize(model: lsEendModel)
        lsEendDiarizer = diarizer

        if let onProgress {
            await onProgress(
                FluidAudioProgressSupport.readyUpdate(
                    phase: .preparing,
                    component: .diarization,
                    label: "Diarization ready",
                    detail: "LS-EEND diarization models are loaded."
                )
            )
        }
    }

    func diarize(
        url: URL,
        expectedDurationSeconds: Double?,
        expectedSpeakers: DiarizationSpeakerCountHint,
        onProgress: (@Sendable (ProcessingUpdate) async -> Void)? = nil
    ) async throws -> DiarizationResult? {
        _ = expectedDurationSeconds
        let spans: [DiarizationSpan]
        let audioData: [Float]?
        let engineLabel: String
        switch diarizationEngine {
        case .offlineVbx:
            engineLabel = "offline VBx"
            spans = try await diarizeOffline(url: url, expectedSpeakers: expectedSpeakers, onProgress: onProgress)
            audioData = knownSpeakers.isEmpty ? nil : try await ProcessingAudioContext.loadSamples(for: url)
        case .sortformer:
            engineLabel = "Sortformer"
            let loadedAudioData = try await ProcessingAudioContext.loadSamples(for: url)
            spans = try await diarizeSortformer(audioData: loadedAudioData, onProgress: onProgress)
            audioData = loadedAudioData
        case .lsEend:
            engineLabel = "LS-EEND"
            let loadedAudioData = try await ProcessingAudioContext.loadSamples(for: url)
            spans = try await diarizeLSEEND(audioData: loadedAudioData, onProgress: onProgress)
            audioData = loadedAudioData
        }

        if let onProgress {
            await onProgress(
                ProcessingUpdate(
                    phase: .diarizing,
                    component: .diarization,
                    label: "Finished \(engineLabel) diarization",
                    detail: "Found \(spans.count) speaker span\(spans.count == 1 ? "" : "s").",
                    fraction: knownSpeakers.isEmpty ? 1.0 : 0.88
                )
            )
        }
        guard !spans.isEmpty else { return nil }
        guard let audioData else {
            return DiarizationResult(spans: spans, speakerProfiles: [])
        }

        if let onProgress, !knownSpeakers.isEmpty {
            await onProgress(
                ProcessingUpdate(
                    phase: .diarizing,
                    component: .diarization,
                    label: "Matching known speakers",
                    detail: "Comparing diarized speaker spans with saved speaker profiles.",
                    fraction: 0.92
                )
            )
        }
        let relabeled = try await relabelKnownSpeakers(in: spans, audioData: audioData)
        if let onProgress {
            await onProgress(
                ProcessingUpdate(
                    phase: .diarizing,
                    component: .diarization,
                    label: "Speaker assignment complete",
                    detail: "Speaker labels are ready for transcript assembly.",
                    fraction: 1.0
                )
            )
        }
        return DiarizationResult(spans: relabeled.spans, speakerProfiles: relabeled.profiles)
    }

    private func diarizeOffline(
        url: URL,
        expectedSpeakers: DiarizationSpeakerCountHint,
        onProgress: (@Sendable (ProcessingUpdate) async -> Void)?
    ) async throws -> [DiarizationSpan] {
        try await ensureOfflineModelsReady(expectedSpeakers: expectedSpeakers, onProgress: nil)
        guard let offlineManager else {
            throw LorreError.processingFailed("Offline diarizer is not initialized.")
        }

        let progressDispatcher = SerialProgressDispatcher(onProgress: onProgress)
        let diarizedSpans: [(start: Double, end: Double, speakerId: String)]
        do {
            let result = try await offlineManager.process(
                url,
                progressCallback: { processedChunks, totalChunks in
                    guard onProgress != nil else { return }
                    let update = Self.chunkProgressUpdate(
                        engine: "offline VBx",
                        processedChunks: processedChunks,
                        totalChunks: totalChunks
                    )
                    progressDispatcher.submit(update)
                }
            )
            diarizedSpans = result.segments.map { segment in
                (
                    start: Double(segment.startTimeSeconds),
                    end: Double(segment.endTimeSeconds),
                    speakerId: segment.speakerId
                )
            }
        } catch {
            await progressDispatcher.drain()
            throw error
        }
        await progressDispatcher.drain()

        return diarizedSpans.compactMap { segment -> DiarizationSpan? in
            let start = segment.start
            let end = segment.end
            guard end > start else { return nil }
            let startMs = max(0, Int(start * 1000))
            let endMs = max(startMs + 1, Int(end * 1000))
            guard endMs > startMs else { return nil }
            let sourceSpeakerID = normalizedClusterLabel(from: segment.speakerId)
            return DiarizationSpan(
                startMs: startMs,
                endMs: endMs,
                speakerId: sourceSpeakerID,
                sourceSpeakerId: sourceSpeakerID
            )
        }
    }

    private func diarizeSortformer(
        audioData: [Float],
        onProgress: (@Sendable (ProcessingUpdate) async -> Void)?
    ) async throws -> [DiarizationSpan] {
        try await ensureSortformerPrepared(onProgress: nil)
        guard let sortformerDiarizer else {
            throw LorreError.processingFailed("Sortformer diarizer is not initialized.")
        }

        sortformerDiarizer.reset()
        let progressDispatcher = SerialProgressDispatcher(onProgress: onProgress)
        let timeline: DiarizerTimeline
        do {
            timeline = try sortformerDiarizer.processComplete(
                audioData,
                sourceSampleRate: Self.diarizationInputSampleRate,
                keepingEnrolledSpeakers: false,
                finalizeOnCompletion: true,
                progressCallback: { processedSamples, totalSamples, chunksProcessed in
                    guard onProgress != nil else { return }
                    let update = Self.sampleProgressUpdate(
                        engine: "Sortformer",
                        processedSamples: processedSamples,
                        totalSamples: totalSamples,
                        chunksProcessed: chunksProcessed
                    )
                    progressDispatcher.submit(update)
                }
            )
        } catch {
            await progressDispatcher.drain()
            throw error
        }
        await progressDispatcher.drain()

        return diarizerSpans(from: timeline.speakers.values.flatMap(\.finalizedSegments))
    }

    private func diarizeLSEEND(
        audioData: [Float],
        onProgress: (@Sendable (ProcessingUpdate) async -> Void)?
    ) async throws -> [DiarizationSpan] {
        try await ensureLSEENDPrepared(onProgress: nil)
        guard let lsEendDiarizer else {
            throw LorreError.processingFailed("LS-EEND diarizer is not initialized.")
        }

        lsEendDiarizer.reset()
        let progressDispatcher = SerialProgressDispatcher(onProgress: onProgress)
        let timeline: DiarizerTimeline
        do {
            timeline = try lsEendDiarizer.processComplete(
                audioData,
                sourceSampleRate: Self.diarizationInputSampleRate,
                keepingEnrolledSpeakers: false,
                finalizeOnCompletion: true,
                progressCallback: { processedSamples, totalSamples, chunksProcessed in
                    guard onProgress != nil else { return }
                    let update = Self.sampleProgressUpdate(
                        engine: "LS-EEND",
                        processedSamples: processedSamples,
                        totalSamples: totalSamples,
                        chunksProcessed: chunksProcessed
                    )
                    progressDispatcher.submit(update)
                }
            )
        } catch {
            await progressDispatcher.drain()
            throw error
        }
        await progressDispatcher.drain()

        return diarizerSpans(from: timeline.speakers.values.flatMap(\.finalizedSegments))
    }

    private static func chunkProgressUpdate(
        engine: String,
        processedChunks: Int,
        totalChunks: Int
    ) -> ProcessingUpdate {
        let safeTotal = max(totalChunks, 1)
        let safeProcessed = min(max(processedChunks, 0), safeTotal)
        return ProcessingUpdate(
            phase: .diarizing,
            component: .diarization,
            label: "Assigning speakers with \(engine)",
            detail: "Processed \(safeProcessed)/\(safeTotal) diarization chunks.",
            fraction: Double(safeProcessed) / Double(safeTotal)
        )
    }

    private static func sampleProgressUpdate(
        engine: String,
        processedSamples: Int,
        totalSamples: Int,
        chunksProcessed: Int
    ) -> ProcessingUpdate {
        let safeTotal = max(totalSamples, 1)
        let safeProcessed = min(max(processedSamples, 0), safeTotal)
        let processedTime = formatDuration(seconds: Double(safeProcessed) / diarizationInputSampleRate)
        let totalTime = formatDuration(seconds: Double(safeTotal) / diarizationInputSampleRate)
        return ProcessingUpdate(
            phase: .diarizing,
            component: .diarization,
            label: "Assigning speakers with \(engine)",
            detail: "Processed \(processedTime) / \(totalTime) across \(max(chunksProcessed, 0)) chunks.",
            fraction: Double(safeProcessed) / Double(safeTotal)
        )
    }

    private static func formatDuration(seconds: Double) -> String {
        let totalSeconds = max(0, Int(seconds.rounded()))
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%d:%02d", minutes, seconds)
    }

    private func normalizedClusterLabel(from rawSpeakerID: String) -> String {
        DiarizationSpeakerLabelNormalizer.normalize(rawSpeakerID)
    }

    private func diarizerSpans(from segments: [DiarizerSegment]) -> [DiarizationSpan] {
        segments
            .sorted { lhs, rhs in
                if lhs.startFrame == rhs.startFrame {
                    if lhs.endFrame == rhs.endFrame {
                        return lhs.speakerIndex < rhs.speakerIndex
                    }
                    return lhs.endFrame < rhs.endFrame
                }
                return lhs.startFrame < rhs.startFrame
            }
            .compactMap { segment -> DiarizationSpan? in
                let startMs = max(0, Int((Double(segment.startTime) * 1000.0).rounded()))
                let endMs = max(startMs + 1, Int((Double(segment.endTime) * 1000.0).rounded()))
                guard endMs > startMs else { return nil }
                let sourceSpeakerID = "S\(segment.speakerIndex + 1)"
                return DiarizationSpan(
                    startMs: startMs,
                    endMs: endMs,
                    speakerId: sourceSpeakerID,
                    sourceSpeakerId: sourceSpeakerID
                )
            }
    }

    private func relabelKnownSpeakers(
        in spans: [DiarizationSpan],
        audioData: [Float]
    ) async throws -> (spans: [DiarizationSpan], profiles: [SpeakerProfile]) {
        guard !knownSpeakers.isEmpty else { return (spans, []) }

        let grouped = Dictionary(grouping: spans) { $0.sourceSpeakerId ?? $0.speakerId }
        var candidates: [(clusterID: String, speaker: KnownSpeaker, distance: Float)] = []

        for (clusterID, clusterSpans) in grouped {
            guard let embedding = try await representativeEmbedding(
                for: clusterSpans,
                audioData: audioData
            ) else {
                continue
            }

            for knownSpeaker in knownSpeakers {
                let distance = KnownSpeakerSimilarity.cosineDistance(
                    embedding,
                    knownSpeaker.embedding
                )
                if distance <= knownSpeakerMatchThreshold {
                    candidates.append((clusterID: clusterID, speaker: knownSpeaker, distance: distance))
                }
            }
        }

        let sortedCandidates = candidates.sorted { lhs, rhs in
            if lhs.distance == rhs.distance {
                return (lhs.clusterID, lhs.speaker.id) < (rhs.clusterID, rhs.speaker.id)
            }
            return lhs.distance < rhs.distance
        }

        var usedClusters = Set<String>()
        var usedSpeakerIDs = Set<String>()
        var assignments: [String: KnownSpeaker] = [:]
        for candidate in sortedCandidates {
            guard !usedClusters.contains(candidate.clusterID) else { continue }
            guard !usedSpeakerIDs.contains(candidate.speaker.id) else { continue }
            assignments[candidate.clusterID] = candidate.speaker
            usedClusters.insert(candidate.clusterID)
            usedSpeakerIDs.insert(candidate.speaker.id)
        }

        let relabeledSpans = spans.map { span -> DiarizationSpan in
            let sourceID = span.sourceSpeakerId ?? span.speakerId
            guard let knownSpeaker = assignments[sourceID] else { return span }
            return DiarizationSpan(
                startMs: span.startMs,
                endMs: span.endMs,
                speakerId: knownSpeaker.id,
                sourceSpeakerId: sourceID
            )
        }

        let profiles = assignments.values
            .sorted { $0.safeDisplayName.localizedCaseInsensitiveCompare($1.safeDisplayName) == .orderedAscending }
            .map(\.speakerProfile)
        return (relabeledSpans, profiles)
    }

    private func representativeEmbedding(
        for spans: [DiarizationSpan],
        audioData: [Float]
    ) async throws -> [Float]? {
        let sorted = spans.sorted {
            let lhsDuration = $0.endMs - $0.startMs
            let rhsDuration = $1.endMs - $1.startMs
            if lhsDuration == rhsDuration {
                return $0.startMs < $1.startMs
            }
            return lhsDuration > rhsDuration
        }

        var selectedSamples: [Float] = []
        let sampleLimit = Int(representativeAudioLimitSeconds * 16_000.0)

        for span in sorted {
            let startIndex = max(0, Int((Double(span.startMs) / 1000.0) * 16_000.0))
            let endIndex = min(audioData.count, Int((Double(span.endMs) / 1000.0) * 16_000.0))
            guard endIndex > startIndex else { continue }
            let slice = Array(audioData[startIndex..<endIndex])
            guard slice.count >= 4_800 else { continue }
            selectedSamples.append(contentsOf: slice)
            if selectedSamples.count >= sampleLimit {
                selectedSamples = Array(selectedSamples.prefix(sampleLimit))
                break
            }
        }

        guard selectedSamples.count >= 16_000 else { return nil }
        return try await enrollmentService.extractEmbedding(from: selectedSamples)
    }
}
#endif
