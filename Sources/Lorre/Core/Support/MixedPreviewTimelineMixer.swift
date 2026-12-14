import Foundation

/// Aligns and mixes microphone and system-audio preview buffers onto a shared monotonic timeline.
///
/// Incoming buffers carry host-clock start timestamps. The mixer holds a short jitter window so
/// slightly delayed packets from the second source land at their true timeline offset instead of
/// being emitted sequentially after the first source.
struct MixedPreviewTimelineMixer: Sendable {
    enum Source: Sendable {
        case microphone
        case systemAudio
    }

    private struct TimelineTrack: Sendable {
        private var storage: [Float] = []
        private var startIndex = 0
        var writtenEndSample = 0
        var hasReceivedAudio = false

        var count: Int { storage.count - startIndex }

        func sample(at relativeIndex: Int) -> Float {
            guard relativeIndex >= 0, relativeIndex < count else { return 0 }
            return storage[startIndex + relativeIndex]
        }

        mutating func prependSilence(_ sampleCount: Int) {
            guard sampleCount > 0, count > 0 else { return }
            let liveSamples = Array(storage[startIndex...])
            storage = Array(repeating: Float(0), count: sampleCount)
            storage.append(contentsOf: liveSamples)
            startIndex = 0
            writtenEndSample += sampleCount
        }

        mutating func write(
            _ incoming: [Float],
            atTimelineSample targetStart: Int,
            readHead: Int,
            maxBufferedSamples: Int
        ) {
            guard !incoming.isEmpty else { return }

            let effectiveStart = max(targetStart, readHead)
            let dropPrefix = effectiveStart - targetStart
            guard dropPrefix < incoming.count else { return }

            let relativeStart = effectiveStart - readHead
            guard relativeStart < maxBufferedSamples else { return }

            let availableIncoming = incoming.count - dropPrefix
            let writeCount = min(availableIncoming, maxBufferedSamples - relativeStart)
            let neededLength = relativeStart + writeCount

            if count < neededLength {
                storage.append(contentsOf: repeatElement(Float(0), count: neededLength - count))
            }

            let destBase = startIndex + relativeStart
            for offset in 0..<writeCount {
                storage[destBase + offset] = incoming[dropPrefix + offset]
            }

            writtenEndSample = max(writtenEndSample, readHead + neededLength)
            hasReceivedAudio = true
        }

        mutating func advance(by frameCount: Int, newReadHead: Int) {
            let removeCount = min(max(frameCount, 0), count)
            startIndex += removeCount
            writtenEndSample = max(writtenEndSample, newReadHead)
            compactIfNeeded()
        }

        private mutating func compactIfNeeded() {
            guard startIndex > 0, startIndex > max(4096, storage.count / 2) else { return }
            storage.removeFirst(startIndex)
            startIndex = 0
        }
    }

    let sampleRate: Double
    let chunkSize: Int
    let jitterWaitSamples: Int
    let maxBufferedSamples: Int
    let continuitySnapSamples: Int

    private var originTimeSeconds: Double?
    private var readHeadSample = 0
    private var microphoneTrack = TimelineTrack()
    private var systemTrack = TimelineTrack()

    init(
        sampleRate: Double = 16_000,
        chunkSize: Int = 1_600,
        jitterWaitSamples: Int = 4_000,
        maxBufferedSamples: Int = 1_600 * 24,
        continuitySnapSamples: Int = 320
    ) {
        self.sampleRate = sampleRate
        self.chunkSize = max(1, chunkSize)
        self.jitterWaitSamples = max(0, jitterWaitSamples)
        self.maxBufferedSamples = max(self.chunkSize, maxBufferedSamples)
        self.continuitySnapSamples = max(0, continuitySnapSamples)
    }

    mutating func append(
        _ samples: [Float],
        source: Source,
        startTimeSeconds: Double
    ) -> [[Float]] {
        guard !samples.isEmpty else { return [] }

        if originTimeSeconds == nil {
            originTimeSeconds = startTimeSeconds
        }

        var rawTimelineStart = Int(((startTimeSeconds - (originTimeSeconds ?? startTimeSeconds)) * sampleRate).rounded())

        // If the second source delivers its first packet slightly earlier than the initial origin
        // before any audio has been emitted, shift the timeline origin back to preserve alignment.
        if readHeadSample == 0, rawTimelineStart < 0, -rawTimelineStart <= maxBufferedSamples / 2 {
            let shift = -rawTimelineStart
            microphoneTrack.prependSilence(shift)
            systemTrack.prependSilence(shift)
            originTimeSeconds = startTimeSeconds
            rawTimelineStart = 0
        }

        switch source {
        case .microphone:
            let targetStart = resolvedTargetStart(rawTimelineStart, for: microphoneTrack)
            microphoneTrack.write(
                samples,
                atTimelineSample: targetStart,
                readHead: readHeadSample,
                maxBufferedSamples: maxBufferedSamples
            )
        case .systemAudio:
            let targetStart = resolvedTargetStart(rawTimelineStart, for: systemTrack)
            systemTrack.write(
                samples,
                atTimelineSample: targetStart,
                readHead: readHeadSample,
                maxBufferedSamples: maxBufferedSamples
            )
        }

        return drain(flushAll: false)
    }

    mutating func flush() -> [[Float]] {
        drain(flushAll: true)
    }

    private func resolvedTargetStart(_ rawTimelineStart: Int, for track: TimelineTrack) -> Int {
        guard track.hasReceivedAudio else { return rawTimelineStart }
        if abs(rawTimelineStart - track.writtenEndSample) <= continuitySnapSamples {
            return track.writtenEndSample
        }
        return rawTimelineStart
    }

    private mutating func drain(flushAll: Bool) -> [[Float]] {
        var chunks: [[Float]] = []

        while true {
            let minEnd = min(microphoneTrack.writtenEndSample, systemTrack.writtenEndSample)
            let maxEnd = max(microphoneTrack.writtenEndSample, systemTrack.writtenEndSample)
            let emitEnd: Int
            if flushAll {
                emitEnd = maxEnd
            } else {
                let jitterFallbackEnd = max(readHeadSample, maxEnd - jitterWaitSamples)
                emitEnd = max(minEnd, jitterFallbackEnd)
            }

            let availableToEmit = emitEnd - readHeadSample
            let frameCount: Int
            if availableToEmit >= chunkSize {
                frameCount = chunkSize
            } else if flushAll, availableToEmit > 0 {
                frameCount = availableToEmit
            } else {
                break
            }

            var mixed = Array(repeating: Float(0), count: frameCount)
            for index in 0..<frameCount {
                let microphone = microphoneTrack.sample(at: index)
                let system = systemTrack.sample(at: index)
                let value = ((microphone * 0.70710677) + (system * 0.70710677)) * 0.8
                mixed[index] = max(-0.98, min(0.98, value))
            }

            readHeadSample += frameCount
            microphoneTrack.advance(by: frameCount, newReadHead: readHeadSample)
            systemTrack.advance(by: frameCount, newReadHead: readHeadSample)
            chunks.append(mixed)
        }

        return chunks
    }
}
