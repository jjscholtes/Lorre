import Foundation
import Testing
@testable import Lorre

struct ProcessingAudioCacheTests {
    @Test
    func resamplesOnceAndReusesAcrossStagesInSameJob() async throws {
        let url = URL(fileURLWithPath: "/tmp/lorre-cache-test/audio.caf")
        let expected: [Float] = [0.1, -0.2, 0.3, -0.4]
        let cache = ProcessingAudioCache(audioURL: url) { _ in expected }

        let (first, second, third) = try await ProcessingAudioContext.$current.withValue(cache) {
            let a = try await ProcessingAudioContext.loadSamples(for: url)
            let b = try await ProcessingAudioContext.loadSamples(for: url)
            let c = try await ProcessingAudioContext.loadSamples(for: url)
            return (a, b, c)
        }

        #expect(first == expected)
        #expect(second == expected)
        #expect(third == expected)
        #expect(await cache.loadCount == 1)
    }

    @Test
    func differentURLBypassesCacheWithoutOverwritingTarget() async throws {
        let targetURL = URL(fileURLWithPath: "/tmp/lorre-cache-test/session-a.caf")
        let otherURL = URL(fileURLWithPath: "/tmp/lorre-cache-test/session-b.caf")
        let cache = ProcessingAudioCache(audioURL: targetURL) { url in
            url.lastPathComponent == "session-a.caf" ? [1.0] : [2.0]
        }

        let targetSamples = try await cache.samples(for: targetURL)
        let otherSamples = try await cache.samples(for: otherURL)
        let targetAgain = try await cache.samples(for: targetURL)

        #expect(targetSamples == [1.0])
        #expect(otherSamples == [2.0])
        #expect(targetAgain == [1.0])
        #expect(await cache.loadCount == 1)
    }

    @Test
    func loadsViaFallbackWhenNoJobContextIsActive() async throws {
        let url = URL(fileURLWithPath: "/tmp/lorre-cache-test/standalone.caf")
        let samples = try await ProcessingAudioContext.loadSamples(for: url) { _ in
            [0.25, 0.5]
        }

        #expect(ProcessingAudioContext.current == nil)
        #expect(samples == [0.25, 0.5])
    }

    @Test
    func coordinatorBindsAudioContextDuringTranscriptionAndDiarization() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreAudioCacheCoordinator-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = FileSessionStore(baseURL: tempDir)
        let session = try await store.createSession(
            NewSessionDraft(
                title: "Cache Context Test",
                status: .processing,
                durationSeconds: 1.0,
                recordingSource: .microphone,
                audioFileName: "audio.caf"
            )
        )
        let sessionDir = await store.sessionDirectoryURL(for: session.id)
        try Data("stub".utf8).write(to: sessionDir.appendingPathComponent("audio.caf"))

        final class ContextRecorder: @unchecked Sendable {
            private let lock = NSLock()
            var transcriptionCacheID: ObjectIdentifier?
            var diarizationCacheID: ObjectIdentifier?

            func recordTranscription(_ cache: ProcessingAudioCache?) {
                lock.lock()
                transcriptionCacheID = cache.map(ObjectIdentifier.init)
                lock.unlock()
            }

            func recordDiarization(_ cache: ProcessingAudioCache?) {
                lock.lock()
                diarizationCacheID = cache.map(ObjectIdentifier.init)
                lock.unlock()
            }
        }

        struct ContextCheckingTranscriptionService: TranscriptionService {
            let recorder: ContextRecorder
            func ensureModelsReady(onProgress: (@Sendable (ProcessingUpdate) async -> Void)?) async throws {}
            func setVocabularyBoostingConfiguration(_ configuration: VocabularyBoostingConfiguration) async {}
            func setBatchTranscriptionConfiguration(_ configuration: BatchTranscriptionConfiguration) async {}
            func transcribe(url: URL, sessionTitle: String, source: RecordingSource) async throws -> TranscriptionResult {
                recorder.recordTranscription(ProcessingAudioContext.current)
                return TranscriptionResult(
                    engineName: "Mock",
                    utterances: [TranscriptionUtterance(startMs: 0, endMs: 1000, text: "Hello world", confidence: 0.99)],
                    languageCode: "en"
                )
            }
        }

        struct ContextCheckingDiarizationService: SpeakerDiarizationService {
            let recorder: ContextRecorder
            func ensureModelsReady(onProgress: (@Sendable (ProcessingUpdate) async -> Void)?) async throws {}
            func setKnownSpeakers(_ speakers: [KnownSpeaker]) async {}
            func setDiarizationEngine(_ engine: DiarizationEngine) async {}
            func diarize(
                url: URL,
                expectedDurationSeconds: Double?,
                expectedSpeakers: DiarizationSpeakerCountHint,
                onProgress: (@Sendable (ProcessingUpdate) async -> Void)?
            ) async throws -> DiarizationResult? {
                recorder.recordDiarization(ProcessingAudioContext.current)
                return DiarizationResult(
                    spans: [DiarizationSpan(startMs: 0, endMs: 1000, speakerId: "S1")],
                    speakerProfiles: []
                )
            }
        }

        let recorder = ContextRecorder()
        let coordinator = ProcessingCoordinator(
            store: store,
            transcriptionService: ContextCheckingTranscriptionService(recorder: recorder),
            diarizationService: ContextCheckingDiarizationService(recorder: recorder)
        )

        _ = try await coordinator.process(sessionId: session.id, enableDiarization: true) { _ in }

        #expect(recorder.transcriptionCacheID != nil)
        #expect(recorder.transcriptionCacheID == recorder.diarizationCacheID)
        #expect(ProcessingAudioContext.current == nil)
    }
}
