import Foundation
#if canImport(AVFoundation)
@preconcurrency import AVFoundation
#endif
import Testing
@testable import Lorre

@Suite("AppViewModelWorkflowTests")
struct AppViewModelWorkflowTests {
    #if canImport(AVFoundation)

    @Test
    func testMixToCanonicalFileKeepsDifferentSampleRatesOnTargetTimeline() throws {
        let root = makeTemporaryRoot(named: "LorreMixTimelineTests")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let microphoneURL = root.appendingPathComponent("microphone.caf")
        let systemURL = root.appendingPathComponent("system.caf")
        let mixedURL = root.appendingPathComponent("mixed.caf")
        let durationSeconds = 3.0
        let impulseSeconds = 2.0

        try writeImpulseAudio(
            to: microphoneURL,
            sampleRate: 48_000,
            durationSeconds: durationSeconds,
            impulseSeconds: impulseSeconds
        )
        try writeImpulseAudio(
            to: systemURL,
            sampleRate: 44_100,
            durationSeconds: durationSeconds,
            impulseSeconds: impulseSeconds
        )

        try RecorderAudioUtilities.mixToCanonicalFile(
            microphoneURL: microphoneURL,
            systemAudioURL: systemURL,
            destinationURL: mixedURL
        )

        let mixedSamples = try RecorderAudioUtilities.loadSamples(
            from: mixedURL,
            targetFormat: RecorderAudioUtilities.previewFormat
        )
        let expectedFrameCount = Int(durationSeconds * RecorderAudioUtilities.previewFormat.sampleRate)
        let expectedImpulseIndex = Int(impulseSeconds * RecorderAudioUtilities.previewFormat.sampleRate)
        let peakIndex = mixedSamples.indices.max { abs(mixedSamples[$0]) < abs(mixedSamples[$1]) }

        XCTAssertLessThanOrEqual(abs(mixedSamples.count - expectedFrameCount), 2)
        XCTAssertNotNil(peakIndex)
        XCTAssertLessThanOrEqual(abs((peakIndex ?? 0) - expectedImpulseIndex), 4)
    }

    @MainActor @Test
    func metadataWriteFailureAfterCaptureKeepsPlayableSessionForRestart() async throws {
        let root = makeTemporaryRoot(named: "CaptureMetadataFailure")
        let store = FileSessionStore(baseURL: root)
        let recorder = ControlledRecorderService(stopBehavior: .finalize { audio in
            try writeImpulseAudio(to: audio, sampleRate: 16_000, durationSeconds: 1, impulseSeconds: 0.2)
            // Make the manifest unavailable between finalizing audio and updating duration.
            let manifest = audio.deletingLastPathComponent().appendingPathComponent("session.json")
            try FileManager.default.moveItem(at: manifest, to: manifest.appendingPathExtension("backup"))
        })
        let dependencies = makeTestDependencies(root: root, store: store, recorder: recorder)
        let model = AppViewModel(dependencies: dependencies)
        model.startRecordingTapped()
        try await waitUntil { await model.isRecording }
        model.stopRecordingTapped()
        try await waitUntil { await !model.isStoppingRecording }
        let directory = try #require(await recorder.lastStartRequest?.sessionDirectory)
        #expect(try AVAudioFile(forReading: directory.appendingPathComponent("audio.caf")).length == 16_000)
        let manifest = directory.appendingPathComponent("session.json")
        try FileManager.default.moveItem(at: manifest.appendingPathExtension("backup"), to: manifest)
        let reopened = AppViewModel(dependencies: dependencies)
        await reopened.start()
        let interrupted = try #require(reopened.sessions.first)
        #expect(interrupted.status == .error)
        #expect(reopened.canPerformSessionAction(.retryProcessing, for: interrupted))
    }

    @Test func interruptedMixRebuildsFromPlayableStems() throws {
        let directory = makeTemporaryRoot(named: "RecoverMixedAudio")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let session = SessionManifest(title: "Call", status: .error, recordingSource: .microphoneAndSystemAudio,
            audioFileName: "audio.caf", microphoneStemFileName: "mic.caf", systemAudioStemFileName: "system.caf")
        let mic = directory.appendingPathComponent("mic.caf")
        let system = directory.appendingPathComponent("system.caf")
        let mixed = directory.appendingPathComponent("audio.caf")
        try writeImpulseAudio(to: mic, sampleRate: 16_000, durationSeconds: 1, impulseSeconds: 0.2)
        #expect(RecordingRecovery.hasSource(for: session, in: directory))
        try RecordingRecovery.restoreAudioIfNeeded(for: session, in: directory)
        #expect(try AVAudioFile(forReading: mixed).length == 16_000)
        try FileManager.default.removeItem(at: mixed)
        try Data("damaged".utf8).write(to: system)
        #expect(throws: (any Error).self) { try RecordingRecovery.restoreAudioIfNeeded(for: session, in: directory) }
        #expect(!FileManager.default.fileExists(atPath: mixed.path))
        #expect(try AVAudioFile(forReading: mic).length == 16_000)
        try writeImpulseAudio(to: system, sampleRate: 16_000, durationSeconds: 1, impulseSeconds: 0.5)
        try RecordingRecovery.restoreAudioIfNeeded(for: session, in: directory)
        #expect(try AVAudioFile(forReading: mixed).length == 16_000)
        #expect(try AVAudioFile(forReading: system).length == 16_000)
    }

    private func writeImpulseAudio(
        to url: URL,
        sampleRate: Double,
        durationSeconds: Double,
        impulseSeconds: Double
    ) throws {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        ) else {
            XCTFail("Could not create test audio format")
            return
        }
        let frameCount = Int((durationSeconds * sampleRate).rounded())
        var samples = Array(repeating: Float(0), count: frameCount)
        let impulseIndex = min(max(0, Int((impulseSeconds * sampleRate).rounded())), frameCount - 1)
        samples[impulseIndex] = 1
        let buffer = try RecorderAudioUtilities.makePCMBuffer(from: samples, format: format)
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }
    #endif

    @MainActor

    @Test
    func testWorkStageRouteUsesSelectionInsteadOfRecordingMode() {
        let readySession = SessionManifest(
            id: UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!,
            title: "Ready Session",
            status: .ready,
            recordingSource: .microphone,
            audioFileName: "audio.m4a",
            transcriptFileName: "transcript.json"
        )
        let processingSession = SessionManifest(
            id: UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!,
            title: "Processing Session",
            status: .processing,
            recordingSource: .microphone,
            audioFileName: "audio.m4a"
        )

        XCTAssertEqual(AppViewModel.makeWorkStageRoute(selectedSession: nil), .recorder)
        XCTAssertEqual(AppViewModel.makeWorkStageRoute(selectedSession: processingSession), .processing(processingSession.id))
        XCTAssertEqual(AppViewModel.makeWorkStageRoute(selectedSession: readySession), .transcript(readySession.id))
    }

    @MainActor

    @Test
    func testSessionActionModelMatchesSessionState() async throws {
        let root = makeTemporaryRoot(named: "LorreSessionActionModelTests")
        let store = FileSessionStore(baseURL: root)
        let ready = try await store.createSession(
            NewSessionDraft(
                title: "Ready",
                folderId: nil,
                status: .ready,
                durationSeconds: nil,
                recordingSource: .microphone,
                audioFileName: "audio.m4a",
                microphoneStemFileName: nil,
                systemAudioStemFileName: nil,
                recordedAt: nil
            )
        )
        let processing = try await store.createSession(
            NewSessionDraft(
                title: "Processing",
                folderId: nil,
                status: .processing,
                durationSeconds: nil,
                recordingSource: .microphone,
                audioFileName: "audio.m4a",
                microphoneStemFileName: nil,
                systemAudioStemFileName: nil,
                recordedAt: nil
            )
        )
        let retryableError = try await store.createSession(
            NewSessionDraft(
                title: "Retryable",
                folderId: nil,
                status: .error,
                durationSeconds: nil,
                recordingSource: .microphone,
                audioFileName: "audio.m4a",
                microphoneStemFileName: nil,
                systemAudioStemFileName: nil,
                recordedAt: nil
            )
        )
        let retryDirectory = await store.sessionDirectoryURL(for: retryableError.id)
        try Data("audio".utf8).write(to: retryDirectory.appendingPathComponent(retryableError.audioFileName))
        var transcriptOnlyError = try await store.createSession(
            NewSessionDraft(
                title: "Transcript Only",
                folderId: nil,
                status: .error,
                durationSeconds: nil,
                recordingSource: .microphone,
                audioFileName: "audio.m4a",
                microphoneStemFileName: nil,
                systemAudioStemFileName: nil,
                recordedAt: nil
            )
        )
        transcriptOnlyError.audioDeletedAt = Date()
        try await store.updateSession(transcriptOnlyError)

        let viewModel = AppViewModel(
            dependencies: makeTestDependencies(
                root: root,
                store: store,
                recorder: ControlledRecorderService()
            )
        )
        await viewModel.start()

        let transcript = TranscriptDocument(
            sessionId: ready.id,
            sourceEngine: "Test",
            segments: [TranscriptSegment(startMs: 0, endMs: 1000, text: "Ready transcript", speakerId: "S1")],
            speakers: [.defaultProfile(id: "S1")]
        )

        XCTAssertTrue(viewModel.canPerformSessionAction(.exportTranscript, for: ready, transcript: transcript))
        XCTAssertFalse(viewModel.canPerformSessionAction(.exportTranscript, for: ready, transcript: nil))

        let processingActions = viewModel.sessionActions(for: .processingStage, session: processing).map(\.action)
        XCTAssertEqual(processingActions, [.revealFiles])

        XCTAssertTrue(viewModel.canPerformSessionAction(.retryProcessing, for: retryableError))
        XCTAssertFalse(viewModel.canPerformSessionAction(.retryProcessing, for: transcriptOnlyError))
        XCTAssertEqual(
            viewModel.sessionActionState(.retryProcessing, for: transcriptOnlyError).disabledReason,
            "Source audio was deleted for this session."
        )
    }

    @MainActor

    @Test
    func testRetryProcessingImmediatelyMovesFailedSessionToProcessingState() async throws {
        let root = makeTemporaryRoot(named: "LorreRetryLocalStateTests")
        let store = FileSessionStore(baseURL: root)
        let failed = try await store.createSession(
            NewSessionDraft(
                title: "Failed",
                folderId: nil,
                status: .error,
                durationSeconds: nil,
                recordingSource: .microphone,
                audioFileName: "audio.m4a",
                microphoneStemFileName: nil,
                systemAudioStemFileName: nil,
                recordedAt: nil
            )
        )
        try Data("audio".utf8).write(
            to: (await store.sessionDirectoryURL(for: failed.id)).appendingPathComponent("audio.m4a")
        )

        let viewModel = AppViewModel(
            dependencies: makeTestDependencies(
                root: root,
                store: store,
                recorder: ControlledRecorderService()
            )
        )
        await viewModel.start()

        XCTAssertEqual(viewModel.workStageRoute, .transcript(failed.id))

        viewModel.retryProcessing(failed.id)

        XCTAssertEqual(viewModel.workStageRoute, .processing(failed.id))
        XCTAssertTrue(viewModel.sessionsForViewBrowser(.processing).contains(where: { $0.id == failed.id }))
        XCTAssertFalse(viewModel.sessionsForViewBrowser(.errors).contains(where: { $0.id == failed.id }))
        XCTAssertEqual(viewModel.processingSummary(for: viewModel.selectedSession!).progressLabel, "Queued")
    }

    @MainActor

    @Test
    func testCuePlaybackPresentationMentionsActiveRecordingWhenArchiveAudioExists() {
        let presentation = AppViewModel.makeCuePlaybackPresentation(
            hasRetainedAudio: true,
            canControlPlayback: false,
            hasActiveRecording: true
        )

        XCTAssertEqual(presentation.statusLabel, "Playback paused during recording")
        XCTAssertTrue(presentation.description.localizedCaseInsensitiveContains("stop the active recording"))
        XCTAssertEqual(presentation.iconName, "record.circle.fill")
    }

    @MainActor

    @Test
    func testCuePlaybackPresentationPrioritizesPrivacyModeOverRecordingState() {
        let presentation = AppViewModel.makeCuePlaybackPresentation(
            hasRetainedAudio: false,
            canControlPlayback: false,
            hasActiveRecording: true
        )

        XCTAssertEqual(presentation.statusLabel, "Playback unavailable")
        XCTAssertTrue(presentation.description.localizedCaseInsensitiveContains("privacy mode"))
        XCTAssertEqual(presentation.iconName, "lock.fill")
    }

    @MainActor

    @Test
    func testImportFailureRemovesCreatedSession() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LorreImportFailureCleanupTests-\(UUID().uuidString)", isDirectory: true)
        let store = FileSessionStore(baseURL: root)
        let viewModel = AppViewModel(
            dependencies: makeTestDependencies(
                root: root,
                store: store,
                recorder: ControlledRecorderService()
            )
        )

        await viewModel.start()
        let missingURL = root.appendingPathComponent("missing-source.m4a")
        viewModel.importAudioPickerCompleted(.success(missingURL))

        try await waitUntil {
            await MainActor.run {
                viewModel.banner?.title == "Import failed"
            }
        }

        let sessions = try await store.loadSessions()
        XCTAssertTrue(sessions.isEmpty)
    }

    #if canImport(AVFoundation) && canImport(FluidAudio)

    @Test
    func testFluidAudioLivePresetMapsToSelectedStreamingModel() {
        XCTAssertEqual(
            FluidAudioLiveStreamingRecognizer.livePreviewModelFolderName(for: .lowLatency),
            "parakeet-eou-streaming/160ms"
        )
        XCTAssertEqual(
            FluidAudioLiveStreamingRecognizer.livePreviewModelFolderName(for: .balanced),
            "parakeet-eou-streaming/320ms"
        )
        XCTAssertEqual(
            FluidAudioLiveStreamingRecognizer.livePreviewModelFolderName(for: .highAccuracy),
            "parakeet-eou-streaming/1280ms"
        )
        XCTAssertEqual(
            FluidAudioLiveStreamingRecognizer.livePreviewModelFolderName(for: .nemotronBalanced),
            "nemotron-streaming/560ms"
        )
        XCTAssertEqual(
            FluidAudioLiveStreamingRecognizer.livePreviewModelFolderName(for: .nemotronHighAccuracy),
            "nemotron-streaming/1120ms"
        )
        XCTAssertEqual(FluidAudioLiveStreamingRecognizer.livePreviewModelFolderName(for: .dutchUnified),
                       "nemotron-labs-unified-asr/coreml")
        XCTAssertEqual(FluidAudioLiveStreamingRecognizer.livePreviewDebounceMilliseconds(for: .balanced), 1280)
        XCTAssertEqual(FluidAudioLiveStreamingRecognizer.livePreviewDebounceMilliseconds(for: .nemotronBalanced), 0)
    }


    @Test
    func testLiveSpeakerHintConfidenceUsesClampedActivity() {
        XCTAssertEqual(FluidAudioLiveStreamingRecognizer.normalizedLiveSpeakerActivity(-0.4), 0)
        XCTAssertEqual(FluidAudioLiveStreamingRecognizer.normalizedLiveSpeakerActivity(0.72), 0.72)
        XCTAssertEqual(FluidAudioLiveStreamingRecognizer.normalizedLiveSpeakerActivity(1.4), 1)
    }
    #endif

    @Test
    func testAppViewModelAutomaticallyExportsMarkdownAfterProcessing() async throws {
        let root = makeTemporaryRoot(named: "LorreAutoMarkdownExportFlowTests")
        let exportFolder = root.appendingPathComponent("auto-md", isDirectory: true)
        let store = FileSessionStore(baseURL: root)
        let dependencies = makeTestDependencies(
            root: root,
            store: store,
            recorder: ControlledRecorderService()
        )
        _ = try await dependencies.settings.saveAutomaticMarkdownExportConfiguration(
            AutomaticMarkdownExportConfiguration(
                isEnabled: true,
                folderPath: exportFolder.path(percentEncoded: false),
                fileNameTemplate: "{date}-{keywords}"
            )
        )
        let viewModel = await MainActor.run {
            AppViewModel(dependencies: dependencies)
        }

        await viewModel.start()
        await MainActor.run {
            XCTAssertTrue(viewModel.isAutomaticMarkdownExportEnabled)
            viewModel.startRecordingTapped()
        }
        try await waitUntil {
            await MainActor.run { viewModel.isRecording }
        }

        await MainActor.run {
            viewModel.stopRecordingTapped()
        }
        try await waitUntil(timeout: .seconds(4)) {
            await MainActor.run {
                viewModel.selectedSession?.status == .ready
                    && viewModel.selectedSession?.exports.contains(where: { $0.format == .markdown }) == true
            }
        }

        let files = try FileManager.default.contentsOfDirectory(
            at: exportFolder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        let markdownFiles = files.filter { $0.pathExtension == "md" }
        XCTAssertEqual(markdownFiles.count, 1)
        let expectedFileName = await MainActor.run {
            AutomaticExportFileNameBuilder.fileName(
                session: viewModel.selectedSession!,
                transcript: viewModel.activeTranscript!,
                template: "{date}-{keywords}"
            )
        }
        XCTAssertEqual(markdownFiles[0].lastPathComponent, expectedFileName)

        let markdown = try String(contentsOf: markdownFiles[0], encoding: .utf8)
        XCTAssertTrue(markdown.contains("We need a clean transcript"))
        await MainActor.run {
            XCTAssertEqual(viewModel.banner?.title, "Markdown exported")
            XCTAssertTrue(viewModel.exportMessage?.contains("Auto-exported Markdown") == true)
        }
    }

    @Test
    func testStopFailurePreservesPlayableAudioAndOffersRetry() async throws {
        let root = makeTemporaryRoot(named: "LorreStopFailureCleanupTests")
        let store = FileSessionStore(baseURL: root)
        let recorder = ControlledRecorderService(
            startDelay: .zero,
            stopBehavior: .failure("Synthetic stop failure")
        )
        let viewModel = await MainActor.run {
            AppViewModel(dependencies: makeTestDependencies(root: root, store: store, recorder: recorder))
        }

        await MainActor.run {
            viewModel.startRecordingTapped()
        }
        try await waitUntil {
            await MainActor.run { viewModel.isRecording }
        }

        let request = try #require(await recorder.lastStartRequest)
        let directory = try #require(request.sessionDirectory)
        let recorded = directory.appendingPathComponent("audio.caf")
        try writeImpulseAudio(to: recorded, sampleRate: 16_000, durationSeconds: 1, impulseSeconds: 0.5)

        await MainActor.run {
            viewModel.stopRecordingTapped()
        }
        try await waitUntil {
            await MainActor.run { !viewModel.isStoppingRecording }
        }

        let sessions = try await store.loadSessions()
        let failed = try #require(sessions.first)
        #expect(failed.status == .error)
        #expect(try AVAudioFile(forReading: recorded).length == 16_000)
        #expect(await viewModel.canPerformSessionAction(.retryProcessing, for: failed))
        await MainActor.run {
            XCTAssertFalse(viewModel.isRecording)
            XCTAssertFalse(viewModel.isStartingRecording)
            XCTAssertEqual(viewModel.recorderStatusText, "Ready to record")
        }
    }

    @Test
    func testAppViewModelIgnoresRepeatedStartWhileStartupIsInFlight() async throws {
        let root = makeTemporaryRoot(named: "LorreStartReentrancyTests")
        let recorder = ControlledRecorderService(startDelay: .milliseconds(200))
        let viewModel = await MainActor.run {
            AppViewModel(dependencies: makeTestDependencies(root: root, recorder: recorder))
        }

        await MainActor.run {
            viewModel.startRecordingTapped()
            viewModel.startRecordingTapped()
        }

        try await waitUntil {
            await recorder.startCallCount == 1
        }

        await MainActor.run {
            XCTAssertTrue(viewModel.isStartingRecording)
            XCTAssertFalse(viewModel.isRecording)
        }

        try await waitUntil {
            await MainActor.run { viewModel.isRecording }
        }

        let startCallCount = await recorder.startCallCount
        XCTAssertEqual(startCallCount, 1)
    }

    @Test
    func testAppViewModelPassesLivePreviewRequestWhenSupportedAndEnabledByDefault() async throws {
        let root = makeTemporaryRoot(named: "LorreLivePreviewStartRequestTests")
        let recorder = ControlledRecorderService(
            supportBySource: [
                .microphone: true
            ]
        )
        let viewModel = await MainActor.run {
            AppViewModel(dependencies: makeTestDependencies(root: root, recorder: recorder))
        }

        await viewModel.start()
        try await waitUntil {
            await MainActor.run { viewModel.isLiveTranscriptionSupported && viewModel.isLiveTranscriptionEnabled }
        }

        await MainActor.run {
            viewModel.startRecordingTapped()
        }

        try await waitUntil {
            await recorder.lastStartRequest != nil
        }

        let request = await recorder.lastStartRequest
        XCTAssertEqual(request?.source, .microphone)
        XCTAssertEqual(request?.liveTranscriptionEnabled, true)
    }

    @Test
    func testAppViewModelRecordingSourceChangeIgnoresStaleAsyncSupportResults() async throws {
        let root = makeTemporaryRoot(named: "LorreRecordingSourceRaceTests")
        let recorder = ControlledRecorderService(
            supportBySource: [
                .microphone: true,
                .systemAudio: false
            ],
            supportDelayBySource: [
                .microphone: .milliseconds(20),
                .systemAudio: .milliseconds(250)
            ]
        )
        let viewModel = await MainActor.run {
            AppViewModel(dependencies: makeTestDependencies(root: root, recorder: recorder))
        }

        await MainActor.run {
            viewModel.setRecordingSource(.systemAudio)
            viewModel.setRecordingSource(.microphone)
        }

        try await waitUntil {
            await MainActor.run { viewModel.isLiveTranscriptionSupported }
        }

        await MainActor.run {
            XCTAssertEqual(viewModel.selectedRecordingSource, .microphone)
            XCTAssertTrue(viewModel.isLiveTranscriptionSupported)
        }
    }
}
