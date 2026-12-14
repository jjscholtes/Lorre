import Foundation
import Testing
@testable import Lorre

#if canImport(FluidAudio)
import FluidAudio
#endif

@Suite("AudioQualityAndDiarizationTests")
struct AudioQualityAndDiarizationTests {
    @Test
    func cohereTranscriptModePersistsAndDefaultsToVerbatimForLegacySettings() async throws {
        let root = makeTemporaryRoot(named: "CohereTranscriptMode")
        let store = AppSettingsStore(baseURL: root)

        let updated = try await store.setBatchTranscriptionConfiguration(
            BatchTranscriptionConfiguration(
                mode: .parakeetV3WithCohereQualityPass,
                languageCode: "nl",
                cohereTranscriptMode: .clean
            )
        )
        #expect(updated.batchTranscription.cohereTranscriptMode == .clean)

        let reloaded = try await store.load()
        #expect(reloaded.batchTranscription.cohereTranscriptMode == .clean)

        // Legacy JSON without cohereTranscriptMode decodes cleanly as .verbatim.
        let legacyJSON = #"{"mode":"parakeetV3WithCohereQualityPass","languageCode":"nl","parallelChunkConcurrency":4}"#
        let decoded = try JSONDecoder().decode(BatchTranscriptionConfiguration.self, from: Data(legacyJSON.utf8))
        #expect(decoded.cohereTranscriptMode == .verbatim)

        #if canImport(FluidAudio)
        #expect(FluidAudioTranscriptionService.cohereTranscriptMode(for: .clean) == .clean)
        #expect(FluidAudioTranscriptionService.cohereTranscriptMode(for: .verbatim) == .verbatim)
        #endif
    }

    @Test
    func nemotron3DiarizationEnginePersistsAndExtractsSpansWithHysteresis() async throws {
        let root = makeTemporaryRoot(named: "Nemotron3Engine")
        let store = AppSettingsStore(baseURL: root)

        _ = try await store.setDiarizationEngine(.nemotron3)
        let reloaded = try await store.load()
        #expect(reloaded.diarizationEngine == .nemotron3)

        #if canImport(FluidAudio)
        // 60 frames at 10 ms = 600 ms, 8 speakers.
        // Speaker 0: active frames 5..<25 (200 ms), brief dip at 25..<30 (50 ms <= 250 ms merge gap), active 30..<45 -> merges to [50, 450).
        // Speaker 1: tiny blip frames 10..<13 (30 ms < 120 ms minDuration) -> dropped.
        // Speaker 2: active frames 40..<58 (180 ms) -> kept as [400, 580).
        let frameCount = 60
        let speakerCount = 8
        var probs = Array(repeating: Float(0), count: frameCount * speakerCount)
        for f in 5..<25 { probs[f * speakerCount + 0] = 0.80 }
        for f in 30..<45 { probs[f * speakerCount + 0] = 0.75 }
        for f in 10..<13 { probs[f * speakerCount + 1] = 0.90 }
        for f in 40..<58 { probs[f * speakerCount + 2] = 0.65 }

        let spans = FluidAudioDiarizationService.spansFromNemotron3Probabilities(
            probs,
            frameCount: frameCount,
            speakerCount: speakerCount
        )

        #expect(spans.count == 2)
        #expect(spans[0].speakerId == "S1")
        #expect(spans[0].startMs == 50)
        #expect(spans[0].endMs == 450)
        #expect(spans[1].speakerId == "S3")
        #expect(spans[1].startMs == 400)
        #expect(spans[1].endMs == 580)
        #endif
    }

    @Test
    func reapplyingSpeakersPreservesManualEditsAndUpdatesSpeakerLabels() {
        let sessionID = UUID()
        let original = TranscriptDocument(
            sessionId: sessionID,
            languageHint: "nl",
            sourceEngine: "FluidAudio-AsrManager-Ultra",
            segments: [
                TranscriptSegment(startMs: 0, endMs: 2_000, text: "Handmatig bewerkte zin een.", speakerId: "S1", confidence: 0.92),
                TranscriptSegment(startMs: 2_100, endMs: 4_500, text: "Tweede spreker aan het woord.", speakerId: "S1", confidence: 0.88)
            ],
            speakers: [SpeakerProfile.defaultProfile(id: "S1")],
            alternatives: [
                TranscriptAlternative(engineName: "FluidAudio-CohereTranscribe-2.0-Nano", languageCode: "nl", text: "Alt draft", processingSeconds: 0.4)
            ]
        )

        let newDiarization = DiarizationResult(
            spans: [
                DiarizationSpan(startMs: 0, endMs: 2_050, speakerId: "S1"),
                DiarizationSpan(startMs: 2_050, endMs: 4_600, speakerId: "S2")
            ],
            speakerProfiles: [
                SpeakerProfile.defaultProfile(id: "S1"),
                SpeakerProfile(id: "S2", displayName: "Jesse", styleVariant: .outline, isUserRenamed: false)
            ]
        )

        let updated = TranscriptAssembler.reapplyingSpeakers(to: original, diarization: newDiarization)
        #expect(updated.segments.count == 2)
        #expect(updated.segments[0].text == "Handmatig bewerkte zin een.")
        #expect(updated.segments[0].speakerId == "S1")
        #expect(updated.segments[1].text == "Tweede spreker aan het woord.")
        #expect(updated.segments[1].speakerId == "S2")
        #expect(updated.speakers.map(\.id) == ["S1", "S2"])
        #expect(updated.speakers[1].displayName == "Jesse")
        #expect(updated.alternatives == original.alternatives)
    }

    @Test
    func echoCancellationSettingPersistsAndMixSamplesClampsSafely() async throws {
        let root = makeTemporaryRoot(named: "EchoCancellationSetting")
        let store = AppSettingsStore(baseURL: root)

        let initial = try await store.load()
        #expect(initial.isEchoCancellationEnabled == false)

        _ = try await store.setEchoCancellationEnabled(true)
        let reloaded = try await store.load()
        #expect(reloaded.isEchoCancellationEnabled == true)

        let mixed = LocalVQEEchoCanceller.mixSamples(mic: [1.0, 0.25], system: [1.0, 0.25, 0.5])
        #expect(mixed.count == 3)
        #expect(mixed[0] <= 0.98)
        let expectedMiddle = ((0.25 * Float(0.70710677)) + (0.25 * Float(0.70710677))) * 0.8
        #expect(abs(mixed[1] - expectedMiddle) < 0.0001)
        let expectedTail = (0.5 * Float(0.70710677)) * 0.8
        #expect(abs(mixed[2] - expectedTail) < 0.0001)
    }

    @Test
    func quickSettingsProfilesApplyAndDetectActiveProfile() async throws {
        let root = makeTemporaryRoot(named: "QuickSettingsProfiles")
        let dependencies = makeTestDependencies(root: root, recorder: ControlledRecorderService())
        let viewModel = await MainActor.run { AppViewModel(dependencies: dependencies) }
        await viewModel.start()

        await MainActor.run {
            viewModel.applyQuickProfile(.teamsCallNL)
            #expect(viewModel.activeQuickProfile == .teamsCallNL)
            #expect(viewModel.selectedRecordingSource == .microphoneAndSystemAudio)
            #expect(viewModel.batchTranscriptionConfiguration.mode == .parakeetUltra)
            #expect(viewModel.batchTranscriptionConfiguration.languageCode == "nl")
            #expect(viewModel.liveTranscriptionPreset == .dutchUnified)
            #expect(viewModel.isSpeakerDiarizationEnabled == true)
            #expect(viewModel.isEchoCancellationEnabled == true)
            #expect(viewModel.callWatcherConfiguration.isEnabled == true)
        }

        await MainActor.run {
            viewModel.applyQuickProfile(.teamsCallEN)
            #expect(viewModel.activeQuickProfile == .teamsCallEN)
            #expect(viewModel.selectedRecordingSource == .microphoneAndSystemAudio)
            #expect(viewModel.batchTranscriptionConfiguration.languageCode == "en")
            #expect(viewModel.liveTranscriptionPreset == .balanced)
            #expect(viewModel.isEchoCancellationEnabled == true)
        }

        await MainActor.run {
            viewModel.applyQuickProfile(.dutchConversation)
            #expect(viewModel.activeQuickProfile == .dutchConversation)
            #expect(viewModel.selectedRecordingSource == .microphone)
            #expect(viewModel.batchTranscriptionConfiguration.mode == .parakeetUltra)
            #expect(viewModel.batchTranscriptionConfiguration.languageCode == "nl")
            #expect(viewModel.liveTranscriptionPreset == .dutchUnified)
            #expect(viewModel.isSpeakerDiarizationEnabled == true)
            #expect(viewModel.diarizationEngine == .offlineVbx)
            #expect(viewModel.isEchoCancellationEnabled == false)
            #expect(viewModel.isDeleteAudioAfterTranscriptionEnabled == false)
        }

        await MainActor.run {
            viewModel.applyQuickProfile(.englishInterview)
            #expect(viewModel.activeQuickProfile == .englishInterview)
            #expect(viewModel.selectedRecordingSource == .microphone)
            #expect(viewModel.batchTranscriptionConfiguration.mode == .parakeetUltra)
            #expect(viewModel.batchTranscriptionConfiguration.languageCode == "en")
            #expect(viewModel.liveTranscriptionPreset == .balanced)
            #expect(viewModel.isSpeakerDiarizationEnabled == true)
        }

        await MainActor.run {
            viewModel.applyQuickProfile(.quickDictation)
            #expect(viewModel.activeQuickProfile == .quickDictation)
            #expect(viewModel.selectedRecordingSource == .microphone)
            #expect(viewModel.batchTranscriptionConfiguration.mode == .parakeetV3)
            #expect(viewModel.isSpeakerDiarizationEnabled == false)
            #expect(viewModel.globalDictationConfiguration.isEnabled == true)
        }

        await MainActor.run {
            viewModel.applyQuickProfile(.privacyLight)
            #expect(viewModel.activeQuickProfile == .privacyLight)
            #expect(viewModel.batchTranscriptionConfiguration.mode == .parakeetV3)
            #expect(viewModel.isSpeakerDiarizationEnabled == false)
            #expect(viewModel.isDeleteAudioAfterTranscriptionEnabled == true)
        }
    }
}
