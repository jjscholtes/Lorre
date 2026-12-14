import Foundation

actor ProcessingCoordinator {
    private let store: any SessionStore
    private let transcriptionService: any TranscriptionService
    private let diarizationService: any SpeakerDiarizationService

    init(
        store: any SessionStore,
        transcriptionService: any TranscriptionService,
        diarizationService: any SpeakerDiarizationService
    ) {
        self.store = store
        self.transcriptionService = transcriptionService
        self.diarizationService = diarizationService
    }

    func process(
        sessionId: UUID,
        enableDiarization: Bool = true,
        diarizationExpectedSpeakers: DiarizationSpeakerCountHint = .auto,
        exportDiarizationDebugArtifact: Bool = false,
        deleteAudioAfterTranscription: Bool = false,
        enableEchoCancellation: Bool = false,
        onProgress: @escaping @Sendable (ProcessingUpdate) async -> Void
    ) async throws -> TranscriptDocument {
        guard var session = try await store.loadSession(id: sessionId) else {
            throw LorreError.sessionNotFound
        }

        do {
            try Task.checkCancellation()
            try await updateSession(&session, status: .processing, phase: .preparing, label: "Preparing models", fraction: 0.05)
            await onProgress(
                ProcessingUpdate(
                    phase: .preparing,
                    component: .registry,
                    label: "Preparing models",
                    detail: "Checking model cache and runtime configuration…",
                    fraction: 0.05
                )
            )

            let transcriptionPrepRange: ClosedRange<Double> = enableDiarization ? 0.05...0.22 : 0.05...0.28
            try await transcriptionService.ensureModelsReady { update in
                await onProgress(self.scale(update, into: transcriptionPrepRange))
            }
            try Task.checkCancellation()
            if enableDiarization {
                try await diarizationService.ensureModelsReady { update in
                    await onProgress(self.scale(update, into: 0.22...0.32))
                }
            }
            try Task.checkCancellation()

            let sessionDir = await store.sessionDirectoryURL(for: sessionId)
            try RecordingRecovery.restoreAudioIfNeeded(for: session, in: sessionDir)
            let audioURL = try SafeSessionFileResolver.fileURL(named: session.audioFileName, in: sessionDir)

            var processingAudioURL = audioURL
            var temporaryEchoCancelledURL: URL?
            if enableEchoCancellation,
               session.recordingSource == .microphoneAndSystemAudio,
               let micName = session.microphoneStemFileName,
               let sysName = session.systemAudioStemFileName,
               let micURL = try? SafeSessionFileResolver.fileURL(named: micName, in: sessionDir),
               let sysURL = try? SafeSessionFileResolver.fileURL(named: sysName, in: sessionDir),
               FileManager.default.fileExists(atPath: micURL.path(percentEncoded: false)),
               FileManager.default.fileExists(atPath: sysURL.path(percentEncoded: false)) {
                await onProgress(
                    ProcessingUpdate(
                        phase: .preparing,
                        label: "Suppressing speaker echo (LocalVQE)",
                        fraction: 0.29
                    )
                )
                let aecURL = sessionDir.appendingPathComponent("aec-mix-\(UUID().uuidString).caf")
                if let cleanedURL = try? await LocalVQEEchoCanceller.shared.makeEchoCancelledMix(
                    microphoneURL: micURL,
                    systemAudioURL: sysURL,
                    destinationURL: aecURL
                ) {
                    processingAudioURL = cleanedURL
                    temporaryEchoCancelledURL = cleanedURL
                }
            }
            defer {
                if let temporaryEchoCancelledURL {
                    try? FileManager.default.removeItem(at: temporaryEchoCancelledURL)
                }
            }

            let audioCache = ProcessingAudioCache(audioURL: processingAudioURL)
            let (transcription, diarization): (TranscriptionResult, DiarizationResult?) =
                try await ProcessingAudioContext.$current.withValue(audioCache) {
                    try await updateSession(&session, status: .processing, phase: .transcribing, label: "Transcribing audio", fraction: 0.3)
                    await onProgress(ProcessingUpdate(phase: .transcribing, label: "Transcribing audio", fraction: 0.3))
                    let transcription = try await transcriptionService.transcribe(
                        url: processingAudioURL,
                        sessionTitle: session.displayTitle,
                        source: session.recordingSource
                    )
                    try Task.checkCancellation()

                    if enableDiarization {
                        try await updateSession(
                            &session,
                            status: .processing,
                            phase: .assembling,
                            label: "Saving draft transcript",
                            fraction: 0.52
                        )
                        await onProgress(ProcessingUpdate(phase: .assembling, label: "Saving draft transcript", fraction: 0.52))

                        let draftTranscript = TranscriptTextNormalizationSupport.normalize(
                            TranscriptAssembler.assemble(
                                sessionId: sessionId,
                                transcription: transcription,
                                diarization: nil
                            )
                        )
                        try await store.saveTranscript(draftTranscript)
                        session = try await store.updateSession(id: session.id) { session in
                            session.transcriptFileName = "transcript.json"
                            session.updatedAt = Date()
                        }
                        try Task.checkCancellation()

                        try await updateSession(
                            &session,
                            status: .processing,
                            phase: .diarizing,
                            label: "Draft transcript ready • assigning speakers",
                            fraction: 0.58
                        )
                        await onProgress(
                            ProcessingUpdate(
                                phase: .diarizing,
                                label: "Draft transcript ready • assigning speakers",
                                fraction: 0.58
                            )
                        )
                    }

                    let diarization: DiarizationResult?
                    if enableDiarization {
                        try await updateSession(&session, status: .processing, phase: .diarizing, label: "Assigning speakers", fraction: 0.6)
                        await onProgress(ProcessingUpdate(phase: .diarizing, label: "Assigning speakers", fraction: 0.6))
                        diarization = try await diarizationService.diarize(
                            url: processingAudioURL,
                            expectedDurationSeconds: session.durationSeconds,
                            expectedSpeakers: diarizationExpectedSpeakers,
                            onProgress: { update in
                                await onProgress(self.scale(update, into: 0.60...0.80))
                            }
                        )
                    } else {
                        try await updateSession(&session, status: .processing, phase: .diarizing, label: "Skipping speaker diarization", fraction: 0.6)
                        await onProgress(ProcessingUpdate(phase: .diarizing, label: "Skipping speaker diarization", fraction: 0.6))
                        diarization = nil
                    }

                    return (transcription, diarization)
                }
            try Task.checkCancellation()
            let adjustedDiarization = diarization?.applyingSpeakerCountHint(diarizationExpectedSpeakers)

            try await updateSession(&session, status: .processing, phase: .assembling, label: "Assembling transcript", fraction: 0.82)
            await onProgress(ProcessingUpdate(phase: .assembling, label: "Assembling transcript", fraction: 0.82))
            let transcript = TranscriptTextNormalizationSupport.normalize(
                TranscriptAssembler.assemble(
                    sessionId: sessionId,
                    transcription: transcription,
                    diarization: adjustedDiarization
                )
            )

            if exportDiarizationDebugArtifact {
                try await writeDiarizationDebugArtifact(
                    sessionId: sessionId,
                    sourceEngine: transcription.engineName,
                    transcription: transcription,
                    diarization: adjustedDiarization,
                    transcript: transcript,
                    expectedSpeakers: diarizationExpectedSpeakers
                )
            }
            try Task.checkCancellation()

            try await updateSession(&session, status: .processing, phase: .saving, label: "Saving transcript", fraction: 0.95)
            await onProgress(ProcessingUpdate(phase: .saving, label: "Saving transcript", fraction: 0.95))
            try Task.checkCancellation()
            try await store.saveTranscript(transcript)
            try Task.checkCancellation()
            if deleteAudioAfterTranscription {
                try await deleteAudioArtifacts(for: session, in: sessionDir)
            }

            // Re-encode the uncompressed recordings losslessly now that ASR and
            // diarization are done. Best effort: a failure keeps the original files.
            var compaction = AudioStorageCompactor.Outcome()
            if !deleteAudioAfterTranscription {
                await onProgress(ProcessingUpdate(phase: .saving, label: "Compacting audio", fraction: 0.97))
                compaction = AudioStorageCompactor.encode(
                    fileNames: [session.audioFileName, session.microphoneStemFileName, session.systemAudioStemFileName]
                        .compactMap { $0 },
                    in: sessionDir
                )
            }
            let renamedFiles = compaction.renamedFiles

            let audioDeletedAt = deleteAudioAfterTranscription ? Date() : nil
            session = try await store.updateSession(id: session.id) { session in
                if let compacted = renamedFiles[session.audioFileName] {
                    session.audioFileName = compacted
                }
                if let name = session.microphoneStemFileName, let compacted = renamedFiles[name] {
                    session.microphoneStemFileName = compacted
                }
                if let name = session.systemAudioStemFileName, let compacted = renamedFiles[name] {
                    session.systemAudioStemFileName = compacted
                }
                session.status = .ready
                session.transcriptFileName = "transcript.json"
                session.audioDeletedAt = audioDeletedAt
                session.lastErrorMessage = nil
                session.updatedAt = Date()
                session.processing = ProcessingSummary(
                    queuedAt: session.processing.queuedAt,
                    startedAt: session.processing.startedAt,
                    completedAt: Date(),
                    progressPhase: nil,
                    progressLabel: "Ready",
                    progressFraction: 1
                )
            }
            // The manifest now names the compacted files, so the originals can go.
            AudioStorageCompactor.removeOriginals(of: compaction, in: sessionDir)
            await onProgress(ProcessingUpdate(phase: .saving, label: "Ready", fraction: 1))
            return transcript
        } catch let error as CancellationError {
            throw error
        } catch {
            let message = error.localizedDescription
            let typedError = error as? LorreError
            _ = try? await store.updateSession(id: session.id) { session in
                session.status = .error
                session.updatedAt = Date()
                session.lastErrorMessage = message
                session.processing = ProcessingSummary(
                    queuedAt: session.processing.queuedAt,
                    startedAt: session.processing.startedAt,
                    completedAt: Date(),
                    progressPhase: nil,
                    progressLabel: "Error",
                    progressFraction: session.processing.progressFraction
                )
            }
            if let typedError {
                throw typedError
            }
            throw LorreError.processingFailed(message)
        }
    }

    func prepareModels(
        includeDiarization: Bool = true,
        onProgress: @escaping @Sendable (ProcessingUpdate) async -> Void
    ) async throws {
        await onProgress(
            ProcessingUpdate(
                phase: .preparing,
                component: .registry,
                label: "Preparing models",
                detail: "Checking model cache and runtime configuration…",
                fraction: 0.02
            )
        )
        let transcriptionRange: ClosedRange<Double> = includeDiarization ? 0.02...0.62 : 0.02...1.0
        try await transcriptionService.ensureModelsReady { update in
            await onProgress(self.scale(update, into: transcriptionRange))
        }
        if includeDiarization {
            try await diarizationService.ensureModelsReady { update in
                await onProgress(self.scale(update, into: 0.62...1.0))
            }
        }
    }

    private func deleteAudioArtifacts(for session: SessionManifest, in sessionDir: URL) async throws {
        let fileManager = FileManager.default
        var fileNames: [String] = []
        for candidate in [session.microphoneStemFileName, session.systemAudioStemFileName, session.audioFileName].compactMap({ $0 }) {
            if !fileNames.contains(candidate) {
                fileNames.append(candidate)
            }
        }

        for fileName in fileNames {
            let fileURL = try SafeSessionFileResolver.fileURL(named: fileName, in: sessionDir)
            guard fileManager.fileExists(atPath: fileURL.path(percentEncoded: false)) else { continue }
            do {
                try fileManager.removeItem(at: fileURL)
            } catch {
                throw LorreError.persistenceFailed("The transcript was saved, but Lorre could not delete \(fileName).")
            }
        }
    }

    private func updateSession(
        _ session: inout SessionManifest,
        status: SessionStatus,
        phase: ProcessingPhase,
        label: String,
        fraction: Double
    ) async throws {
        let now = Date()
        session = try await store.updateSession(id: session.id) { session in
            session.status = status
            session.updatedAt = now
            session.processing = ProcessingSummary(
                queuedAt: session.processing.queuedAt ?? now,
                startedAt: session.processing.startedAt ?? now,
                completedAt: nil,
                progressPhase: phase,
                progressLabel: label,
                progressFraction: fraction
            )
        }
    }

    private func writeDiarizationDebugArtifact(
        sessionId: UUID,
        sourceEngine: String,
        transcription: TranscriptionResult,
        diarization: DiarizationResult?,
        transcript: TranscriptDocument,
        expectedSpeakers: DiarizationSpeakerCountHint
    ) async throws {
        let sessionDir = await store.sessionDirectoryURL(for: sessionId)
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        let fileURL = sessionDir.appendingPathComponent("diarization-debug.json")

        let payload = DiarizationDebugArtifact(
            generatedAt: Date(),
            sessionId: sessionId,
            sourceEngine: sourceEngine,
            expectedSpeakers: expectedSpeakers.normalized(),
            transcriptionUtterances: transcription.utterances.map(DiarizationDebugArtifact.TranscriptionUtterancePayload.init),
            diarizationSpans: (diarization?.spans ?? []).map(DiarizationDebugArtifact.DiarizationSpanPayload.init),
            transcriptSegments: transcript.segments.map(DiarizationDebugArtifact.TranscriptSegmentPayload.init)
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(payload)
        try AtomicFileWriter.write(data, to: fileURL)
    }

    private func scale(_ update: ProcessingUpdate, into range: ClosedRange<Double>) -> ProcessingUpdate {
        let localFraction = min(max(update.fraction ?? 0, 0), 1)
        let scaledFraction = range.lowerBound + ((range.upperBound - range.lowerBound) * localFraction)
        return ProcessingUpdate(
            phase: update.phase,
            component: update.component,
            label: update.label,
            detail: update.detail,
            fraction: scaledFraction
        )
    }
}

private struct DiarizationDebugArtifact: Encodable {
    let generatedAt: Date
    let sessionId: UUID
    let sourceEngine: String
    let expectedSpeakers: DiarizationSpeakerCountHint
    let transcriptionUtterances: [TranscriptionUtterancePayload]
    let diarizationSpans: [DiarizationSpanPayload]
    let transcriptSegments: [TranscriptSegmentPayload]

    struct TranscriptionTokenPayload: Encodable {
        let startMs: Int
        let endMs: Int
        let text: String
        let confidence: Double?

        init(_ token: TranscriptionTokenTiming) {
            self.startMs = token.startMs
            self.endMs = token.endMs
            self.text = token.text
            self.confidence = token.confidence
        }
    }

    struct TranscriptionUtterancePayload: Encodable {
        let startMs: Int
        let endMs: Int
        let text: String
        let confidence: Double?
        let tokenTimings: [TranscriptionTokenPayload]

        init(_ utterance: TranscriptionUtterance) {
            self.startMs = utterance.startMs
            self.endMs = utterance.endMs
            self.text = utterance.text
            self.confidence = utterance.confidence
            self.tokenTimings = (utterance.tokenTimings ?? []).map(TranscriptionTokenPayload.init)
        }
    }

    struct DiarizationSpanPayload: Encodable {
        let startMs: Int
        let endMs: Int
        let speakerId: String
        let sourceSpeakerId: String?

        init(_ span: DiarizationSpan) {
            self.startMs = span.startMs
            self.endMs = span.endMs
            self.speakerId = span.speakerId
            self.sourceSpeakerId = span.sourceSpeakerId
        }
    }

    struct TranscriptSegmentPayload: Encodable {
        let startMs: Int
        let endMs: Int
        let text: String
        let speakerId: String?
        let sourceSpeakerId: String?
        let confidence: Double?

        init(_ segment: TranscriptSegment) {
            self.startMs = segment.startMs
            self.endMs = segment.endMs
            self.text = segment.text
            self.speakerId = segment.speakerId
            self.sourceSpeakerId = segment.sourceSpeakerId
            self.confidence = segment.confidence
        }
    }
}
