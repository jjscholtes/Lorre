import Foundation
#if canImport(AVFoundation)
@preconcurrency import AVFoundation
#endif
#if canImport(FluidAudio)
@preconcurrency import FluidAudio
#endif

/// Runs optional neural acoustic echo cancellation (LocalVQE) on `Microphone + system audio` stems
/// so far-end speaker audio leaking into the microphone is suppressed before ASR and diarization.
actor LocalVQEEchoCanceller {
    static let shared = LocalVQEEchoCanceller()

    #if canImport(FluidAudio)
    private var manager: LocalVqeManager?
    #endif

    static func mixSamples(mic: [Float], system: [Float]) -> [Float] {
        let count = max(mic.count, system.count)
        guard count > 0 else { return [] }
        var mixed = Array(repeating: Float(0), count: count)
        for index in 0..<count {
            let m = index < mic.count ? mic[index] : 0
            let s = index < system.count ? system[index] : 0
            let value = ((m * 0.70710677) + (s * 0.70710677)) * 0.8
            mixed[index] = max(-0.98, min(0.98, value))
        }
        return mixed
    }

    func makeEchoCancelledMix(
        microphoneURL: URL,
        systemAudioURL: URL,
        destinationURL: URL
    ) async throws -> URL {
        #if canImport(FluidAudio) && canImport(AVFoundation)
        let vqeManager: LocalVqeManager
        if let existing = manager {
            vqeManager = existing
        } else {
            let loaded = try await LocalVqeManager()
            manager = loaded
            vqeManager = loaded
        }

        let cleanMic = try await vqeManager.process(micURL: microphoneURL, referenceURL: systemAudioURL)
        let systemSamples = try AudioConverter().resampleAudioFile(systemAudioURL)
        let mixed = Self.mixSamples(mic: cleanMic, system: systemSamples)

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(LocalVqeManager.sampleRate),
            channels: 1,
            interleaved: false
        ) else {
            throw LorreError.processingFailed("Could not create 16 kHz output format for echo-cancelled mix.")
        }

        let buffer = try RecorderAudioUtilities.makePCMBuffer(from: mixed, format: format)
        if FileManager.default.fileExists(atPath: destinationURL.path(percentEncoded: false)) {
            try? FileManager.default.removeItem(at: destinationURL)
        }
        let outputFile = try AVAudioFile(forWriting: destinationURL, settings: format.settings)
        try outputFile.write(from: buffer)
        return destinationURL
        #else
        _ = microphoneURL
        _ = systemAudioURL
        _ = destinationURL
        throw LorreError.processingFailed("LocalVQE echo cancellation is unavailable in this build.")
        #endif
    }
}
