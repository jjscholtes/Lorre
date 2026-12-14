import Foundation
import Testing
@testable import Lorre

struct MixedPreviewTimelineMixerTests {
    private let mixGain: Float = 0.70710677 * 0.8

    @Test
    func mixesSynchronizedSourcesIntoSingleChunkWithoutDelay() {
        var mixer = MixedPreviewTimelineMixer(sampleRate: 16_000, chunkSize: 1_600, jitterWaitSamples: 4_000)
        let mic = Array(repeating: Float(0.4), count: 1_600)
        let system = Array(repeating: Float(0.2), count: 1_600)

        let afterMic = mixer.append(mic, source: .microphone, startTimeSeconds: 100.0)
        #expect(afterMic.isEmpty)

        let afterSystem = mixer.append(system, source: .systemAudio, startTimeSeconds: 100.0)
        #expect(afterSystem.count == 1)
        #expect(afterSystem[0].count == 1_600)

        let expected = (0.4 + 0.2) * mixGain
        #expect(abs(afterSystem[0][0] - expected) < 0.0001)
        #expect(abs(afterSystem[0][1_599] - expected) < 0.0001)
    }

    @Test
    func alignsDelayedSystemAudioByTimestampInsteadOfDoublingDuration() {
        var mixer = MixedPreviewTimelineMixer(sampleRate: 16_000, chunkSize: 1_600, jitterWaitSamples: 4_000)
        let mic = Array(repeating: Float(0.5), count: 3_200) // 200 ms at t = 10.00
        let system = Array(repeating: Float(0.3), count: 3_200) // 200 ms at t = 10.05 (800 samples later)

        let afterMic = mixer.append(mic, source: .microphone, startTimeSeconds: 10.0)
        #expect(afterMic.isEmpty)

        let afterSystem = mixer.append(system, source: .systemAudio, startTimeSeconds: 10.05)
        // Both tracks cover [0, 3200), so two 1600-sample chunks emit immediately.
        #expect(afterSystem.count == 2)

        let micOnly = 0.5 * mixGain
        let both = (0.5 + 0.3) * mixGain
        // First 50 ms (samples 0..<800) only has microphone audio.
        #expect(abs(afterSystem[0][0] - micOnly) < 0.0001)
        #expect(abs(afterSystem[0][799] - micOnly) < 0.0001)
        // From 50 ms onward (samples 800..<1600 and chunk 2), both sources overlap.
        #expect(abs(afterSystem[0][800] - both) < 0.0001)
        #expect(abs(afterSystem[1][0] - both) < 0.0001)

        // Flushing emits only the remaining 800 trailing system samples (total 4000 = 250 ms), not 6400.
        let flushed = mixer.flush()
        let totalSamples = (afterSystem + flushed).reduce(0) { $0 + $1.count }
        #expect(totalSamples == 4_000)
    }

    @Test
    func emitsActiveSourceAfterJitterWindowWhenOtherSourceIsSilent() {
        var mixer = MixedPreviewTimelineMixer(sampleRate: 16_000, chunkSize: 1_600, jitterWaitSamples: 4_000)
        let micChunk = Array(repeating: Float(0.4), count: 1_600)

        var emitted: [[Float]] = []
        for step in 0..<4 {
            emitted.append(
                contentsOf: mixer.append(
                    micChunk,
                    source: .microphone,
                    startTimeSeconds: Double(step) * 0.1
                )
            )
        }

        // At 400 ms (6400 samples), 6400 - 4000 = 2400 >= 1600, so 1 chunk is emitted while keeping the jitter window.
        #expect(emitted.count == 1)
        #expect(abs(emitted[0][0] - (0.4 * mixGain)) < 0.0001)
    }

    @Test
    func trimsLatePacketSamplesAlreadyEmittedPastReadHead() {
        var mixer = MixedPreviewTimelineMixer(sampleRate: 16_000, chunkSize: 1_600, jitterWaitSamples: 0)
        let mic = Array(repeating: Float(0.2), count: 1_600)

        // Emit [0, 1600) immediately since jitterWaitSamples == 0.
        let first = mixer.append(mic, source: .microphone, startTimeSeconds: 0.0)
        #expect(first.count == 1)

        // A late system packet covers [800, 2400): [800, 1600) is behind readHead and must be trimmed;
        // only [1600, 2400) (800 samples) remains to flush.
        let lateSystem = Array(repeating: Float(0.6), count: 1_600)
        let afterLate = mixer.append(lateSystem, source: .systemAudio, startTimeSeconds: 0.05)
        #expect(afterLate.isEmpty)

        let flushed = mixer.flush()
        #expect(flushed.count == 1)
        #expect(flushed[0].count == 800)
        #expect(abs(flushed[0][0] - (0.6 * mixGain)) < 0.0001)
    }

    @Test
    func shiftsOriginBackWhenSecondSourceStartsSlightlyEarlierBeforeFirstEmission() {
        var mixer = MixedPreviewTimelineMixer(sampleRate: 16_000, chunkSize: 1_600, jitterWaitSamples: 4_000)
        let mic = Array(repeating: Float(0.4), count: 1_600) // starts at t = 1.05
        let system = Array(repeating: Float(0.2), count: 2_400) // starts at t = 1.00 (800 samples earlier)

        #expect(mixer.append(mic, source: .microphone, startTimeSeconds: 1.05).isEmpty)
        let chunks = mixer.append(system, source: .systemAudio, startTimeSeconds: 1.00)

        #expect(chunks.count == 1)
        let systemOnly = 0.2 * mixGain
        let both = (0.4 + 0.2) * mixGain
        #expect(abs(chunks[0][0] - systemOnly) < 0.0001)
        #expect(abs(chunks[0][799] - systemOnly) < 0.0001)
        #expect(abs(chunks[0][800] - both) < 0.0001)
    }
}
