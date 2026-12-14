import Foundation
import OSLog
#if canImport(AVFoundation)
@preconcurrency import AVFoundation
#endif
#if canImport(FluidAudio)
@preconcurrency import FluidAudio

actor FluidAudioTranscriptionService: TranscriptionService {
    private let logger = Logger(subsystem: "Lorre", category: "FluidAudio")

    private struct AsrManagerBox: Sendable {
        let manager: AsrManager

        func setCustomVocabulary(_ terms: [CustomVocabularyTerm]) async {
            await manager.setCustomVocabulary(terms)
        }

        func transcribe(_ url: URL, language: Language?) async throws -> ASRResult {
            var decoderState = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
            return try await manager.transcribe(url, decoderState: &decoderState, language: language)
        }
    }

    private struct VadManagerBox: Sendable {
        let manager: VadManager

        func segmentSpeechWindows(
            _ samples: [Float],
            config: VadSegmentationConfig
        ) async throws -> [(start: Double, end: Double)] {
            let segments = try await manager.segmentSpeech(samples, config: config)
            return segments.map { segment in
                (start: Double(segment.startTime), end: Double(segment.endTime))
            }
        }
    }

    struct SpeechWindow: Sendable {
        var start: Double
        var end: Double
    }

    private var managerBox: AsrManagerBox?
    private var vadManagerBox: VadManagerBox?
    private var initialized = false
    private var vocabularyBoostingConfiguration = VocabularyBoostingConfiguration()
    private var batchTranscriptionConfiguration = BatchTranscriptionConfiguration()
    /// The model load in flight, so concurrent callers share it instead of loading twice.
    private var preparationTask: Task<Void, any Error>?
    /// Bumped whenever a configuration change invalidates the loaded models.
    private var modelGeneration = 0

    func ensureModelsReady(
        onProgress: (@Sendable (ProcessingUpdate) async -> Void)? = nil
    ) async throws {
        // Actors are reentrant: without this, two callers could both see
        // `initialized == false` and both download and load the ASR models.
        while let inFlight = preparationTask {
            _ = try? await inFlight.value
        }
        let task = Task {
            defer { self.preparationTask = nil }
            try await self.prepareModelsIfNeeded(onProgress: onProgress)
        }
        preparationTask = task
        try await task.value
    }

    private func prepareModelsIfNeeded(
        onProgress: (@Sendable (ProcessingUpdate) async -> Void)?
    ) async throws {
        if initialized {
            if let onProgress {
                await onProgress(
                    FluidAudioProgressSupport.readyUpdate(
                        phase: .preparing,
                        component: .asr,
                        label: "ASR + VAD ready",
                        detail: "Transcription models are already prepared."
                    )
                )
            }
            return
        }

        if let onProgress {
            await onProgress(
                ProcessingUpdate(
                    phase: .preparing,
                    component: .asr,
                    label: "Preparing ASR models",
                    detail: "Checking ASR cache and download registry…",
                    fraction: 0.01
                )
            )
        }

        let asrProgressDispatcher = SerialProgressDispatcher(onProgress: onProgress)
        let generation = modelGeneration
        let loadConfiguration = batchTranscriptionConfiguration
        let modelVersion = Self.asrModelVersion(for: loadConfiguration.mode)
        let models: AsrModels
        do {
            models = try await AsrModels.downloadAndLoad(
                version: modelVersion,
                progressHandler: { progress in
                    guard onProgress != nil else { return }
                    let update = FluidAudioProgressSupport.makeUpdate(
                        phase: .preparing,
                        component: .asr,
                        label: "Preparing ASR models",
                        progress: progress
                    )
                    let scaled = FluidAudioProgressSupport.scale(update, into: 0.0...0.78)
                    asrProgressDispatcher.submit(scaled)
                }
            )
        } catch {
            await asrProgressDispatcher.drain()
            throw error
        }
        await asrProgressDispatcher.drain()
        let manager = AsrManager(
            config: ASRConfig(
                parallelChunkConcurrency: loadConfiguration.parallelChunkConcurrency,
                streamingEnabled: true
            )
        )
        try await manager.loadModels(models)
        if let onProgress {
            await onProgress(
                ProcessingUpdate(
                    phase: .preparing,
                    component: .vad,
                    label: "Preparing VAD model",
                    detail: "ASR ready. Loading voice-activity detector…",
                    fraction: 0.80
                )
            )
        }
        let vadProgressDispatcher = SerialProgressDispatcher(onProgress: onProgress)
        let vadManager: VadManager
        do {
            vadManager = try await VadManager(
                progressHandler: { progress in
                    guard onProgress != nil else { return }
                    let update = FluidAudioProgressSupport.makeUpdate(
                        phase: .preparing,
                        component: .vad,
                        label: "Preparing VAD model",
                        progress: progress
                    )
                    let scaled = FluidAudioProgressSupport.scale(update, into: 0.78...1.0)
                    vadProgressDispatcher.submit(scaled)
                }
            )
        } catch {
            await vadProgressDispatcher.drain()
            throw error
        }
        await vadProgressDispatcher.drain()

        guard generation == modelGeneration else {
            // The model or chunking changed while loading; load what is configured now.
            try await prepareModelsIfNeeded(onProgress: onProgress)
            return
        }
        self.managerBox = AsrManagerBox(manager: manager)
        self.vadManagerBox = VadManagerBox(manager: vadManager)
        self.initialized = true
    }

    func setVocabularyBoostingConfiguration(_ configuration: VocabularyBoostingConfiguration) async {
        vocabularyBoostingConfiguration = configuration
    }

    func setBatchTranscriptionConfiguration(_ configuration: BatchTranscriptionConfiguration) async {
        let normalized = configuration.normalized
        let concurrencyChanged = normalized.parallelChunkConcurrency != batchTranscriptionConfiguration.parallelChunkConcurrency
        let modelVersionChanged = Self.asrModelVersion(for: normalized.mode) != Self.asrModelVersion(for: batchTranscriptionConfiguration.mode)
        batchTranscriptionConfiguration = normalized
        if concurrencyChanged || modelVersionChanged {
            managerBox = nil
            initialized = false
            modelGeneration += 1
        }
    }

    func transcribe(url: URL, sessionTitle: String, source: RecordingSource) async throws -> TranscriptionResult {
        try await ensureModelsReady(onProgress: nil)
        while managerBox == nil {
            // A model switch landed after loading finished; load the new model.
            try Task.checkCancellation()
            try await ensureModelsReady(onProgress: nil)
        }
        // Snapshot everything this run depends on. The actor is reentrant, so a
        // settings change can land between the awaits below; it must not change
        // the language, quality pass or vocabulary of a run that already started.
        let configuration = batchTranscriptionConfiguration
        let vocabulary = vocabularyBoostingConfiguration
        let vadManagerBox = self.vadManagerBox
        guard let managerBox else {
            throw LorreError.processingFailed("ASR manager is not initialized.")
        }

        logger.debug("transcribing session=\"\(sessionTitle, privacy: .private)\" source=\(source.rawValue, privacy: .public)")
        let jobAudioCache = ProcessingAudioContext.current ?? ProcessingAudioCache(audioURL: url)
        return try await ProcessingAudioContext.$current.withValue(jobAudioCache) {
            let decodeVocabularyTerms = Self.decodeTimeCustomVocabularyTerms(
                for: vocabulary,
                mode: configuration.mode
            )
            await managerBox.setCustomVocabulary(decodeVocabularyTerms)

            var result = try await managerBox.transcribe(
                url,
                language: parakeetLanguageHint(for: configuration)
            )
            if Self.usesParakeetV2(configuration.mode) {
                result = await applyVocabularyBoostingIfNeeded(to: result, audioURL: url, configuration: vocabulary)
            }
            let speechWindows = await loadSpeechWindowsIfAvailable(from: url, using: vadManagerBox)
            let fallbackEndMs = audioDurationMilliseconds(for: url) ?? 1000
            let utterances = buildUtterances(from: result, speechWindows: speechWindows, fallbackEndMs: fallbackEndMs)
            let alternatives = await makeAlternativesIfNeeded(for: url, configuration: configuration)
            let languageCode = configuration.languageCode
            let engineName = Self.engineName(
                for: configuration.mode,
                hasVocabularyBoost: !decodeVocabularyTerms.isEmpty || result.ctcAppliedTerms?.isEmpty == false
            )

            if !utterances.isEmpty {
                return TranscriptionResult(
                    engineName: engineName,
                    utterances: utterances,
                    languageCode: languageCode,
                    alternatives: alternatives
                )
            }

            let trimmed = result.text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
            let fallbackText = trimmed.isEmpty ? "No speech detected." : trimmed
            return TranscriptionResult(
                engineName: engineName,
                utterances: [
                    TranscriptionUtterance(startMs: 0, endMs: fallbackEndMs, text: fallbackText, confidence: nil)
                ],
                languageCode: languageCode,
                alternatives: alternatives
            )
        }
    }

    private func applyVocabularyBoostingIfNeeded(
        to result: ASRResult,
        audioURL: URL,
        configuration: VocabularyBoostingConfiguration
    ) async -> ASRResult {
        guard configuration.isEnabled else { return result }
        let terms = configuration.runtimeSimpleFormatTerms
        guard !terms.isEmpty else { return result }
        guard let tokenTimings = result.tokenTimings, !tokenTimings.isEmpty else { return result }

        do {
            let vocabURL = try writeRuntimeVocabularyFile(terms)
            let (customVocab, ctcModels) = try await CustomVocabularyContext.loadWithCtcTokens(from: vocabURL.path)
            guard !customVocab.terms.isEmpty else { return result }

            let samples = try await ProcessingAudioContext.loadSamples(for: audioURL)
            let blankId = ctcModels.vocabulary.count
            let spotter = CtcKeywordSpotter(models: ctcModels, blankId: blankId)
            let spotResult = try await spotter.spotKeywordsWithLogProbs(
                audioSamples: samples,
                customVocabulary: customVocab,
                minScore: nil
            )
            guard !spotResult.logProbs.isEmpty else { return result }

            let rescorer = try await VocabularyRescorer.create(
                spotter: spotter,
                vocabulary: customVocab,
                config: .default,
                ctcModelDirectory: CtcModels.defaultCacheDirectory(for: ctcModels.variant)
            )
            let output = rescorer.ctcTokenRescore(
                transcript: result.text,
                tokenTimings: tokenTimings,
                logProbs: spotResult.logProbs,
                frameDuration: spotResult.frameDuration
            )
            guard output.wasModified else { return result }
            let applied = output.replacements
                .filter(\.shouldReplace)
                .compactMap(\.replacementWord)
            let detected = spotResult.detections.map(\.term.text)
            return result.withRescoring(text: output.text, detected: detected, applied: applied)
        } catch {
            logger.error("vocabulary boosting failed: \(error.localizedDescription, privacy: .public)")
            return result
        }
    }

    private func writeRuntimeVocabularyFile(_ terms: String) throws -> URL {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lorre", isDirectory: true)
            .appendingPathComponent("Runtime", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("custom-vocabulary.txt")
        try terms.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func makeAlternativesIfNeeded(
        for url: URL,
        configuration: BatchTranscriptionConfiguration
    ) async -> [TranscriptAlternative] {
        guard configuration.mode == .parakeetV3WithCohereQualityPass else {
            return []
        }
        guard Self.parakeetLanguage(for: configuration.languageCode) != nil else {
            return []
        }
        guard let language = Self.cohereLanguage(for: configuration.languageCode) else {
            return []
        }
        guard #available(macOS 14, iOS 17, *) else {
            return []
        }

        do {
            let samples = try await ProcessingAudioContext.loadSamples(for: url)
            let cohereModel: CohereAsrConfig.Model = .transcribe2Nano
            let modelDir = try await ensureCohereModelDirectory(for: cohereModel)
            let models = try await CoherePipeline.loadModels(
                encoderDir: modelDir,
                decoderDir: modelDir,
                vocabDir: modelDir,
                model: cohereModel
            )
            let result = try await CoherePipeline().transcribeLong(
                audio: samples,
                models: models,
                language: language,
                transcriptMode: Self.cohereTranscriptMode(for: configuration.cohereTranscriptMode),
                skipSilentWindows: true
            )
            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return [] }
            return [
                TranscriptAlternative(
                    engineName: "FluidAudio-CohereTranscribe-2.0-Nano",
                    languageCode: language.rawValue,
                    text: text,
                    processingSeconds: result.totalSeconds
                )
            ]
        } catch {
            logger.error("cohere quality pass failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    private func ensureCohereModelDirectory(for model: CohereAsrConfig.Model = .transcribe2Nano) async throws -> URL {
        let modelsBaseDirectory = AsrModels.defaultCacheDirectory().deletingLastPathComponent()
        try await ModelHub.download(model.repo, to: modelsBaseDirectory)
        return modelsBaseDirectory.appendingPathComponent(model.repo.folderName, isDirectory: true)
    }

    static func decodeTimeCustomVocabularyTerms(
        for configuration: VocabularyBoostingConfiguration,
        mode: BatchTranscriptionMode
    ) -> [CustomVocabularyTerm] {
        guard configuration.isEnabled, !usesParakeetV2(mode) else {
            return []
        }
        return configuration.simpleFormatEntries.map { entry in
            CustomVocabularyTerm(
                text: entry.term,
                aliases: entry.aliases.isEmpty ? nil : entry.aliases
            )
        }
    }

    static func asrModelVersion(for mode: BatchTranscriptionMode) -> AsrModelVersion {
        switch mode {
        case .parakeetV2English:
            return .v2
        case .parakeetV3, .parakeetV3WithCohereQualityPass:
            return .v3
        case .parakeetUltra:
            // Same v3 contract and languages; ships for macOS 14+, unlike Redux/Phonon-2.
            return .ultra
        }
    }

    private static func usesParakeetV2(_ mode: BatchTranscriptionMode) -> Bool {
        asrModelVersion(for: mode) == .v2
    }

    private static func engineName(
        for mode: BatchTranscriptionMode,
        hasVocabularyBoost: Bool
    ) -> String {
        let baseName: String
        switch asrModelVersion(for: mode) {
        case .v2: baseName = "FluidAudio-AsrManager-v2"
        case .ultra: baseName = "FluidAudio-AsrManager-Ultra"
        default: baseName = "FluidAudio-AsrManager-v3"
        }
        return hasVocabularyBoost ? "\(baseName)+Vocabulary" : baseName
    }

    private func parakeetLanguageHint(for configuration: BatchTranscriptionConfiguration) -> Language? {
        guard !Self.usesParakeetV2(configuration.mode) else { return nil }
        return Self.parakeetLanguage(for: configuration.languageCode)
    }

    static func parakeetLanguage(for languageCode: String) -> Language? {
        switch BatchTranscriptionConfiguration.normalizedLanguageCode(languageCode) {
        case "en": return .english
        case "fr": return .french
        case "de": return .german
        case "es": return .spanish
        case "it": return .italian
        case "pt": return .portuguese
        case "nl": return .dutch
        case "pl": return .polish
        default: return nil
        }
    }

    static func cohereTranscriptMode(for mode: CohereTranscriptMode) -> CohereAsrConfig.TranscriptMode {
        switch mode {
        case .verbatim: return .verbatim
        case .clean: return .clean
        }
    }

    static func cohereLanguage(for languageCode: String) -> CohereAsrConfig.Language? {
        switch BatchTranscriptionConfiguration.normalizedLanguageCode(languageCode) {
        case "en": return .english
        case "fr": return .french
        case "de": return .german
        case "es": return .spanish
        case "it": return .italian
        case "pt": return .portuguese
        case "nl": return .dutch
        case "pl": return .polish
        default: return nil
        }
    }

    private func loadSpeechWindowsIfAvailable(
        from url: URL,
        using vadManagerBox: VadManagerBox?
    ) async -> [SpeechWindow]? {
        guard let vadManagerBox else { return nil }

        do {
            let samples = try await ProcessingAudioContext.loadSamples(for: url)
            let config = VadSegmentationConfig(
                minSpeechDuration: 0.18,
                minSilenceDuration: 0.38,
                maxSpeechDuration: 12.0,
                speechPadding: 0.08
            )
            let segments = try await vadManagerBox.segmentSpeechWindows(samples, config: config)
            let windows = segments.compactMap { segment -> SpeechWindow? in
                let start = max(0.0, segment.start)
                let end = max(start, segment.end)
                guard end > start else { return nil }
                return SpeechWindow(start: start, end: end)
            }
            return windows.isEmpty ? nil : windows
        } catch {
            logger.error("VAD speech-window segmentation failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func buildUtterances(
        from result: ASRResult,
        speechWindows: [SpeechWindow]?,
        fallbackEndMs: Int
    ) -> [TranscriptionUtterance] {
        let tokenTimings = VocabularyAlignment.tokens(for: result)
        if tokenTimings.isEmpty {
            let text = result.text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
            guard !text.isEmpty else { return [] }
            return [
                TranscriptionUtterance(
                    startMs: 0,
                    endMs: fallbackEndMs,
                    text: text,
                    confidence: Double(result.confidence),
                    tokenTimings: nil
                )
            ]
        }

        var utterances: [TranscriptionUtterance] = []
        var bufferText = ""
        var bufferStart: Double?
        var bufferEnd: Double?
        var bufferSpeechWindowIndex: Int?
        var confidences: [Float] = []
        var bufferTokenTimings: [TranscriptionTokenTiming] = []
        let gapThreshold: Double = (speechWindows?.isEmpty == false) ? 0.55 : 0.8
        let maxSegmentDuration: Double = 8.5
        let tokenWindowIndices: [Int?] = {
            guard let speechWindows, !speechWindows.isEmpty else {
                return Array(repeating: nil, count: tokenTimings.count)
            }
            return tokenTimings.map { token in
                speechWindowIndex(
                    forTokenStart: token.startTime,
                    end: token.endTime,
                    speechWindows: speechWindows
                )
            }
        }()

        func flush() {
            let text = bufferText.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
            guard var start = bufferStart, var end = bufferEnd, !text.isEmpty else {
                bufferText = ""
                bufferStart = nil
                bufferEnd = nil
                bufferSpeechWindowIndex = nil
                confidences.removeAll(keepingCapacity: true)
                bufferTokenTimings.removeAll(keepingCapacity: true)
                return
            }

            if let speechWindows,
               let bufferSpeechWindowIndex,
               speechWindows.indices.contains(bufferSpeechWindowIndex) {
                let window = speechWindows[bufferSpeechWindowIndex]
                start = max(start, window.start)
                end = min(end, window.end)
            }

            guard end > start else {
                bufferText = ""
                bufferStart = nil
                bufferEnd = nil
                bufferSpeechWindowIndex = nil
                confidences.removeAll(keepingCapacity: true)
                bufferTokenTimings.removeAll(keepingCapacity: true)
                return
            }

            let meanConfidence: Double?
            if confidences.isEmpty {
                meanConfidence = nil
            } else {
                meanConfidence = Double(confidences.reduce(0, +)) / Double(confidences.count)
            }

            let utteranceStartMs = max(0, Int(start * 1000))
            let utteranceEndMs = max(utteranceStartMs + 1, Int(end * 1000))
            let clippedTokenTimings = bufferTokenTimings.compactMap { token -> TranscriptionTokenTiming? in
                let clippedStart = max(utteranceStartMs, token.startMs)
                let clippedEnd = min(utteranceEndMs, token.endMs)
                guard clippedEnd > clippedStart else { return nil }
                return TranscriptionTokenTiming(
                    startMs: clippedStart,
                    endMs: clippedEnd,
                    text: token.text,
                    confidence: token.confidence
                )
            }

            utterances.append(
                TranscriptionUtterance(
                    startMs: utteranceStartMs,
                    endMs: utteranceEndMs,
                    text: text,
                    confidence: meanConfidence,
                    tokenTimings: clippedTokenTimings.isEmpty ? nil : clippedTokenTimings
                )
            )
            bufferText = ""
            bufferStart = nil
            bufferEnd = nil
            bufferSpeechWindowIndex = nil
            confidences.removeAll(keepingCapacity: true)
            bufferTokenTimings.removeAll(keepingCapacity: true)
        }

        for (index, token) in tokenTimings.enumerated() {
            if bufferStart == nil {
                bufferStart = token.startTime
            }
            bufferEnd = token.endTime
            if bufferSpeechWindowIndex == nil {
                bufferSpeechWindowIndex = tokenWindowIndices[index]
            }
            bufferText += token.token
            confidences.append(token.confidence)
            let tokenStartMs = max(0, Int((token.startTime * 1000).rounded()))
            let tokenEndMs = max(tokenStartMs + 1, Int((token.endTime * 1000).rounded()))
            bufferTokenTimings.append(
                TranscriptionTokenTiming(
                    startMs: tokenStartMs,
                    endMs: tokenEndMs,
                    text: token.token,
                    confidence: Double(token.confidence)
                )
            )

            let next = tokenTimings.indices.contains(index + 1) ? tokenTimings[index + 1] : nil
            let gapToNext: Double = next.map { max(0.0, $0.startTime - token.endTime) } ?? 0
            let currentDuration = (bufferEnd ?? token.endTime) - (bufferStart ?? token.startTime)
            let punctuationBoundary = token.token.contains(".") || token.token.contains("!") || token.token.contains("?")
            let largeGapBoundary = gapToNext >= gapThreshold
            let durationBoundary = currentDuration >= maxSegmentDuration && punctuationBoundary
            let speechWindowBoundary = index < tokenTimings.count - 1 && tokenWindowIndices[index] != tokenWindowIndices[index + 1]
            let finalToken = index == tokenTimings.count - 1
            let intraWordContinuationBoundary = next.map { nextToken in
                looksLikeIntraWordContinuation(currentToken: token.token, nextToken: nextToken.token)
            } ?? false

            let shouldFlush =
                finalToken ||
                ((speechWindowBoundary || largeGapBoundary || durationBoundary) && !intraWordContinuationBoundary)

            if shouldFlush {
                flush()
            }
        }

        if utterances.isEmpty {
            let text = result.text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
            guard !text.isEmpty else { return [] }
            return normalizePunctuationArtifacts(in: [
                TranscriptionUtterance(
                    startMs: 0,
                    endMs: max(1, Int((tokenTimings.last?.endTime ?? 1) * 1000)),
                    text: text,
                    confidence: Double(result.confidence),
                    tokenTimings: nil
                )
            ])
        }

        return normalizePunctuationArtifacts(in: utterances)
    }

    private func audioDurationMilliseconds(for url: URL) -> Int? {
        #if canImport(AVFoundation)
        guard let file = try? AVAudioFile(forReading: url), file.fileFormat.sampleRate > 0 else { return nil }
        let seconds = Double(file.length) / file.fileFormat.sampleRate
        guard seconds.isFinite, seconds > 0 else { return nil }
        return max(1, Int((seconds * 1000).rounded()))
        #else
        _ = url
        return nil
        #endif
    }

    private func normalizePunctuationArtifacts(in utterances: [TranscriptionUtterance]) -> [TranscriptionUtterance] {
        guard !utterances.isEmpty else { return [] }

        var normalized: [TranscriptionUtterance] = []
        normalized.reserveCapacity(utterances.count)

        for var utterance in utterances {
            utterance.text = collapseEdgeWhitespace(in: utterance.text)
            let trimmed = utterance.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            if let (prefixPunctuation, remainderText) = splitLeadingPunctuationPrefix(from: utterance.text),
               !normalized.isEmpty {
                var previous = normalized.removeLast()
                previous.text = appendPunctuation(prefixPunctuation, to: previous.text)
                previous.endMs = max(previous.endMs, utterance.startMs)
                normalized.append(previous)
                utterance.text = remainderText
            }

            let currentTrimmed = utterance.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !currentTrimmed.isEmpty else { continue }

            if isPunctuationOnlyToken(currentTrimmed), !normalized.isEmpty {
                var previous = normalized.removeLast()
                previous.text = appendPunctuation(currentTrimmed, to: previous.text)
                previous.endMs = max(previous.endMs, utterance.endMs)
                previous.confidence = mergedConfidence(previous.confidence, utterance.confidence)
                normalized.append(previous)
                continue
            }

            utterance.text = currentTrimmed
            normalized.append(utterance)
        }

        // If the first row was punctuation-only and couldn't be merged initially, attach it to the next row.
        if normalized.count >= 2,
           let first = normalized.first,
           isPunctuationOnlyToken(first.text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            var rows = normalized
            let punctuation = rows.removeFirst().text.trimmingCharacters(in: .whitespacesAndNewlines)
            var next = rows.removeFirst()
            next.text = "\(punctuation) \(next.text)".trimmingCharacters(in: .whitespacesAndNewlines)
            next.startMs = min(first.startMs, next.startMs)
            next.confidence = mergedConfidence(first.confidence, next.confidence)
            rows.insert(next, at: 0)
            return rows
        }

        return normalized
    }

    private func splitLeadingPunctuationPrefix(from text: String) -> (String, String)? {
        let trimmedLeading = text.drop(while: { $0.isWhitespace })
        guard !trimmedLeading.isEmpty else { return nil }

        let punctuationSet = CharacterSet(charactersIn: ".,!?;:…")
        var prefixEnd = trimmedLeading.startIndex
        while prefixEnd < trimmedLeading.endIndex,
              let scalar = trimmedLeading[prefixEnd].unicodeScalars.first,
              punctuationSet.contains(scalar) {
            prefixEnd = trimmedLeading.index(after: prefixEnd)
        }

        guard prefixEnd > trimmedLeading.startIndex else { return nil }

        let prefix = String(trimmedLeading[..<prefixEnd])
        let remainder = String(trimmedLeading[prefixEnd...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !remainder.isEmpty else { return nil }
        return (prefix, remainder)
    }

    private func isPunctuationOnlyToken(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        var hasPunctuation = false
        for scalar in trimmed.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                return false
            }
            if CharacterSet.punctuationCharacters.contains(scalar) || CharacterSet.symbols.contains(scalar) {
                hasPunctuation = true
            }
        }
        return hasPunctuation
    }

    private func appendPunctuation(_ punctuation: String, to text: String) -> String {
        let cleanedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedPunctuation = punctuation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedPunctuation.isEmpty else { return cleanedText }
        if cleanedText.isEmpty { return cleanedPunctuation }
        return cleanedText + cleanedPunctuation
    }

    private func mergedConfidence(_ lhs: Double?, _ rhs: Double?) -> Double? {
        switch (lhs, rhs) {
        case let (l?, r?):
            return (l + r) / 2
        case let (l?, nil):
            return l
        case let (nil, r?):
            return r
        case (nil, nil):
            return nil
        }
    }

    private func collapseEdgeWhitespace(in text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func looksLikeIntraWordContinuation(currentToken: String, nextToken: String) -> Bool {
        guard let currentLast = currentToken.last,
              let nextFirst = nextToken.first else { return false }

        if nextFirst.isWhitespace { return false }
        if !currentLast.isLetter && !currentLast.isNumber { return false }
        if !nextFirst.isLetter && !nextFirst.isNumber { return false }

        // Typical artifact: "Do" + "ordat" split by timing/VAD boundary.
        // If the next token starts lowercase without a leading space, treat it as same-word continuation.
        if nextFirst.isLetter, nextFirst.isLowercase {
            return true
        }

        return false
    }

    private func speechWindowIndex(
        forTokenStart start: Double,
        end: Double,
        speechWindows: [SpeechWindow]
    ) -> Int? {
        guard !speechWindows.isEmpty else { return nil }
        let midpoint = (start + end) / 2

        if let midpointMatch = speechWindows.firstIndex(where: { midpoint >= $0.start && midpoint <= $0.end }) {
            return midpointMatch
        }

        var bestIndex: Int?
        var bestOverlap: Double = 0
        for (index, window) in speechWindows.enumerated() {
            let overlap = min(end, window.end) - max(start, window.start)
            if overlap > bestOverlap {
                bestOverlap = overlap
                bestIndex = index
            }
        }
        return bestOverlap > 0 ? bestIndex : nil
    }
}
#endif
