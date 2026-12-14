import Foundation
#if canImport(AVFoundation)
@preconcurrency import AVFoundation
#endif
import Testing
@testable import Lorre

@Suite("ProcessingCoordinatorTests")
struct ProcessingCoordinatorTests {
    @Test
    func testProcessingCoordinatorPreservesUserManifestEditsDuringProcessing() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreProcessingManifestMergeTests-\(UUID().uuidString)", isDirectory: true)
        let store = FileSessionStore(baseURL: root)
        let session = try await store.createSession(
            NewSessionDraft(
                title: "Original Title",
                folderId: nil,
                status: .processing,
                durationSeconds: 8.0,
                recordingSource: .microphone,
                audioFileName: "audio.m4a",
                microphoneStemFileName: nil,
                systemAudioStemFileName: nil,
                recordedAt: Date()
            )
        )
        let coordinator = ProcessingCoordinator(
            store: store,
            transcriptionService: RenameDuringTranscriptionService(store: store, sessionID: session.id),
            diarizationService: MockSpeakerDiarizationService()
        )

        _ = try await coordinator.process(
            sessionId: session.id,
            enableDiarization: false,
            onProgress: { _ in }
        )

        let loaded = try await store.loadSession(id: session.id)
        XCTAssertEqual(loaded?.displayTitle, "User Renamed Title")
        XCTAssertEqual(loaded?.status, .ready)
        XCTAssertEqual(loaded?.transcriptFileName, "transcript.json")
    }

    @Test
    func testMockCohereQualityPassPreservesPrimaryTranscriptAndAddsAlternative() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreMockCohereQualityPassTests-\(UUID().uuidString)", isDirectory: true)
        let audioURL = root.appendingPathComponent("audio.m4a")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("mock-audio".utf8).write(to: audioURL)

        let service = MockTranscriptionService()
        await service.setBatchTranscriptionConfiguration(
            BatchTranscriptionConfiguration(
                mode: .parakeetV3WithCohereQualityPass,
                languageCode: "nl"
            )
        )

        let result = try await service.transcribe(url: audioURL, sessionTitle: "Quality Pass", source: .microphone)

        XCTAssertFalse(result.utterances.isEmpty)
        XCTAssertEqual(result.engineName, "MockAsrService")
        XCTAssertEqual(result.languageCode, "nl")
        XCTAssertEqual(result.alternatives.count, 1)
        XCTAssertEqual(result.alternatives.first?.engineName, "MockCohereQualityPass")
        XCTAssertEqual(result.alternatives.first?.languageCode, "nl")
    }

    @Test
    func testUnavailableTranscriptionServiceFailsInsteadOfReturningMockTranscript() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreUnavailableTranscriptionTests-\(UUID().uuidString)", isDirectory: true)
        let audioURL = root.appendingPathComponent("audio.m4a")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: audioURL)

        let service = UnavailableTranscriptionService()

        do {
            _ = try await service.transcribe(url: audioURL, sessionTitle: "Unavailable", source: .microphone)
            XCTFail("Expected unavailable transcription to throw instead of returning mock text.")
        } catch let error as LorreError {
            XCTAssertTrue(error.localizedDescription.contains("FluidAudio is not linked"))
        }
    }

    @Test
    func testProcessingCoordinatorWritesDiarizationDebugArtifactWhenEnabled() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreDiarDebugArtifactTests-\(UUID().uuidString)", isDirectory: true)
        let store = FileSessionStore(baseURL: root)
        let session = try await store.createSession(
            NewSessionDraft(
                title: "Debug Artifact Test",
                folderId: nil,
                status: .processing,
                durationSeconds: 8.0,
                recordingSource: .microphone,
                audioFileName: "audio.m4a",
                microphoneStemFileName: nil,
                systemAudioStemFileName: nil,
                recordedAt: Date()
            )
        )

        let coordinator = ProcessingCoordinator(
            store: store,
            transcriptionService: MockTranscriptionService(),
            diarizationService: MockSpeakerDiarizationService()
        )

        _ = try await coordinator.process(
            sessionId: session.id,
            enableDiarization: true,
            diarizationExpectedSpeakers: .exact(2),
            exportDiarizationDebugArtifact: true,
            onProgress: { _ in }
        )

        let sessionDir = await store.sessionDirectoryURL(for: session.id)
        let debugURL = sessionDir.appendingPathComponent("diarization-debug.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: debugURL.path(percentEncoded: false)))

        let data = try Data(contentsOf: debugURL)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"expectedSpeakers\""))
        XCTAssertTrue(text.contains("\"mode\" : \"exact\""))
        XCTAssertTrue(text.contains("\"transcriptSegments\""))
        XCTAssertTrue(text.contains("\"diarizationSpans\""))
    }

    @Test
    func testProcessingCoordinatorPublishesDiarizationRunProgress() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreDiarizationProgressTests-\(UUID().uuidString)", isDirectory: true)
        let store = FileSessionStore(baseURL: root)
        let session = try await store.createSession(
            NewSessionDraft(
                title: "Diarization Progress Test",
                folderId: nil,
                status: .processing,
                durationSeconds: 8.0,
                recordingSource: .microphone,
                audioFileName: "audio.m4a",
                microphoneStemFileName: nil,
                systemAudioStemFileName: nil,
                recordedAt: Date()
            )
        )
        let collector = ProcessingUpdateCollector()
        let coordinator = ProcessingCoordinator(
            store: store,
            transcriptionService: MockTranscriptionService(),
            diarizationService: MockSpeakerDiarizationService()
        )

        _ = try await coordinator.process(
            sessionId: session.id,
            enableDiarization: true,
            diarizationExpectedSpeakers: .exact(2),
            onProgress: { update in
                await collector.append(update)
            }
        )

        let diarizationUpdates = await collector.snapshot().filter { $0.phase == .diarizing }
        XCTAssertTrue(
            diarizationUpdates.contains { update in
                update.component == .diarization
                    && update.label == "Assigning mock speakers"
                    && (update.fraction ?? 0) > 0.60
                    && (update.fraction ?? 1) <= 0.80
            }
        )
    }

    @Test
    func testProcessingCoordinatorCancellationDoesNotRecreateDeletedSession() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreProcessingCancellationTests-\(UUID().uuidString)", isDirectory: true)
        let store = FileSessionStore(baseURL: root)
        let session = try await store.createSession(
            NewSessionDraft(
                title: "Cancellation Test",
                folderId: nil,
                status: .processing,
                durationSeconds: 8.0,
                recordingSource: .microphone,
                audioFileName: "audio.m4a",
                microphoneStemFileName: nil,
                systemAudioStemFileName: nil,
                recordedAt: Date()
            )
        )
        let coordinator = ProcessingCoordinator(
            store: store,
            transcriptionService: MockTranscriptionService(),
            diarizationService: MockSpeakerDiarizationService()
        )

        let task = Task {
            try await coordinator.process(
                sessionId: session.id,
                enableDiarization: true,
                diarizationExpectedSpeakers: .exact(2),
                onProgress: { _ in }
            )
        }

        try await Task.sleep(for: .milliseconds(80))
        task.cancel()
        try await store.deleteSession(id: session.id)

        do {
            _ = try await task.value
            XCTFail("Expected processing task to be cancelled")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let loadedSession = try await store.loadSession(id: session.id)
        XCTAssertNil(loadedSession)
        let sessionDir = await store.sessionDirectoryURL(for: session.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sessionDir.path(percentEncoded: false)))
    }

    @Test
    func testProcessingCoordinatorDeletesAudioArtifactsAfterSuccessfulTranscriptionWhenEnabled() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreDeleteAudioAfterProcessingTests-\(UUID().uuidString)", isDirectory: true)
        let store = FileSessionStore(baseURL: root)
        let session = try await store.createSession(
            NewSessionDraft(
                title: "Privacy Session",
                folderId: nil,
                status: .processing,
                durationSeconds: 8.0,
                recordingSource: .microphoneAndSystemAudio,
                audioFileName: "audio.m4a",
                microphoneStemFileName: "microphone.m4a",
                systemAudioStemFileName: "system-audio.m4a",
                recordedAt: Date()
            )
        )

        let sessionDir = await store.sessionDirectoryURL(for: session.id)
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: sessionDir.appendingPathComponent("audio.m4a"))
        try Data("mic".utf8).write(to: sessionDir.appendingPathComponent("microphone.m4a"))
        try Data("sys".utf8).write(to: sessionDir.appendingPathComponent("system-audio.m4a"))

        let coordinator = ProcessingCoordinator(
            store: store,
            transcriptionService: MockTranscriptionService(),
            diarizationService: MockSpeakerDiarizationService()
        )

        _ = try await coordinator.process(
            sessionId: session.id,
            enableDiarization: true,
            diarizationExpectedSpeakers: .exact(2),
            exportDiarizationDebugArtifact: false,
            deleteAudioAfterTranscription: true,
            onProgress: { _ in }
        )

        let updated = try await store.loadSession(id: session.id)
        XCTAssertEqual(updated?.status, .ready)
        XCTAssertNotNil(updated?.audioDeletedAt)
        XCTAssertEqual(updated?.hasRetainedAudio, false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sessionDir.appendingPathComponent("audio.m4a").path(percentEncoded: false)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sessionDir.appendingPathComponent("microphone.m4a").path(percentEncoded: false)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sessionDir.appendingPathComponent("system-audio.m4a").path(percentEncoded: false)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sessionDir.appendingPathComponent("transcript.json").path(percentEncoded: false)))
    }

    @Test
    func testFluidAudioDiarizationServiceQualityTunedConfigEnablesEmbeddingSkipStrategy() {
        let config = FluidAudioDiarizationService.makeQualityTunedConfig(expectedSpeakers: .auto)

        XCTAssertEqual(config.segmentationStepRatio, 0.1)
        XCTAssertEqual(config.minSegmentDuration, 0.45)
        XCTAssertEqual(config.clusteringThreshold, FluidAudioDiarizationService.qualityTunedClusteringThreshold)
        XCTAssertGreaterThanOrEqual(config.clusteringThreshold, 0.6)
        XCTAssertTrue(config.zeroVoteReembed.enabled)
        XCTAssertEqual(config.minGapDuration, 0.18)

        switch config.embeddingSkipStrategy {
        case let .maskSimilarity(threshold):
            XCTAssertEqual(threshold, FluidAudioDiarizationService.qualityTunedEmbeddingSkipThreshold)
        case .none:
            XCTFail("Expected mask-similarity embedding skipping for quality-tuned diarization.")
        }
    }
}

private actor RenameDuringTranscriptionService: TranscriptionService {
    let store: FileSessionStore
    let sessionID: UUID

    init(store: FileSessionStore, sessionID: UUID) {
        self.store = store
        self.sessionID = sessionID
    }

    func ensureModelsReady(
        onProgress: (@Sendable (ProcessingUpdate) async -> Void)?
    ) async throws {
        if let onProgress {
            await onProgress(ProcessingUpdate(phase: .preparing, component: .asr, label: "Ready", fraction: 1))
        }
    }

    func setVocabularyBoostingConfiguration(_ configuration: VocabularyBoostingConfiguration) async {
        _ = configuration
    }

    func setBatchTranscriptionConfiguration(_ configuration: BatchTranscriptionConfiguration) async {
        _ = configuration
    }

    func transcribe(url: URL, sessionTitle: String, source: RecordingSource) async throws -> TranscriptionResult {
        _ = url
        _ = sessionTitle
        _ = source
        _ = try await store.updateSession(id: sessionID) { manifest in
            manifest.title = "User Renamed Title"
            manifest.updatedAt = Date()
        }
        return TranscriptionResult(
            engineName: "RenameDuringTranscriptionService",
            utterances: [
                TranscriptionUtterance(startMs: 0, endMs: 1_000, text: "hello", confidence: 0.95)
            ],
            languageCode: "en"
        )
    }
}
