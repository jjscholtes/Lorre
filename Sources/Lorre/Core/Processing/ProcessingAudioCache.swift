import Foundation
#if canImport(FluidAudio)
import FluidAudio
#endif

/// Task-local scope carrying a per-job resampled audio cache across transcription and diarization stages.
enum ProcessingAudioContext {
    @TaskLocal static var current: ProcessingAudioCache?

    static func loadSamples(
        for url: URL,
        fallbackLoader: ProcessingAudioCache.AudioSampleLoader = ProcessingAudioCache.defaultLoader
    ) async throws -> [Float] {
        if let cache = current {
            return try await cache.samples(for: url)
        }
        return try fallbackLoader(url)
    }
}

/// Lazily resamples a session's audio file to 16 kHz mono Float32 at most once per processing job.
///
/// The cache is scoped to a single processing run so its sample buffer is released as soon as
/// transcription and diarization finish.
actor ProcessingAudioCache {
    typealias AudioSampleLoader = @Sendable (URL) throws -> [Float]

    private let targetURL: URL
    private let loader: AudioSampleLoader
    private var cachedSamples: [Float]?
    private(set) var loadCount = 0

    init(
        audioURL: URL,
        loader: @escaping AudioSampleLoader = ProcessingAudioCache.defaultLoader
    ) {
        self.targetURL = audioURL.standardizedFileURL
        self.loader = loader
    }

    func samples(for url: URL) throws -> [Float] {
        guard url.standardizedFileURL == targetURL else {
            return try loader(url)
        }
        if let cachedSamples {
            return cachedSamples
        }
        let loaded = try loader(url)
        cachedSamples = loaded
        loadCount += 1
        return loaded
    }

    static var defaultLoader: AudioSampleLoader {
        #if canImport(FluidAudio)
        return { url in
            try AudioConverter().resampleAudioFile(url)
        }
        #else
        return { _ in
            throw LorreError.processingFailed("FluidAudio is unavailable in this build.")
        }
        #endif
    }
}
