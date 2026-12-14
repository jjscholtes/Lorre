import Foundation
#if canImport(FluidAudio)
@preconcurrency import FluidAudio
#endif

/// Delivers synchronous progress callbacks from FluidAudio onto an async progress handler in FIFO order.
final class SerialProgressDispatcher: Sendable {
    private let continuation: AsyncStream<ProcessingUpdate>.Continuation?
    private let consumerTask: Task<Void, Never>?

    init(onProgress: (@Sendable (ProcessingUpdate) async -> Void)?) {
        guard let onProgress else {
            self.continuation = nil
            self.consumerTask = nil
            return
        }
        let (stream, continuation) = AsyncStream.makeStream(of: ProcessingUpdate.self)
        self.continuation = continuation
        self.consumerTask = Task {
            for await update in stream {
                await onProgress(update)
            }
        }
    }

    func submit(_ update: ProcessingUpdate) {
        continuation?.yield(update)
    }

    func drain() async {
        continuation?.finish()
        await consumerTask?.value
    }
}

enum DiarizationSpeakerLabelNormalizer {
    static func normalize(_ rawSpeakerID: String) -> String {
        let trimmed = rawSpeakerID.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "UNK" }
        if trimmed.uppercased().hasPrefix("S") { return trimmed.uppercased() }
        if let numeric = Int(trimmed) {
            return "S\(max(1, numeric + 1))"
        }
        return "S\(trimmed)"
    }
}

enum FluidAudioIntegrationProbe {
    static var isAvailable: Bool {
        #if canImport(FluidAudio)
        true
        #else
        false
        #endif
    }

    static var statusSummary: String {
        #if canImport(FluidAudio)
        if runtimeCapabilities.supportsTextNormalization {
            return "FluidAudio available (ASR + VAD + diarization + ITN enabled)"
        }
        return "FluidAudio available (ASR + VAD + diarization enabled; \(TextNormalizationRuntimeSupport.runtimeSummary.lowercased()))"
        #else
        return "FluidAudio adapter seam ready (package not linked in this prototype build)"
        #endif
    }

    static var runtimeCapabilities: RuntimeCapabilities {
        #if canImport(FluidAudio)
        let textNormalizationState = TextNormalizationRuntimeSupport.runtimeState
        return RuntimeCapabilities(
            pipeline: .fluidAudio,
            supportsSpeechToText: true,
            supportsVoiceActivityDetection: true,
            supportsSpeakerDiarization: true,
            supportsSpeakerEnrollment: true,
            supportsLivePreview: true,
            supportsTextNormalization: textNormalizationState.isNativeAvailable,
            supportsVocabularyBoosting: true,
            supportsCohereQualityPass: true
        )
        #else
        return .mock
        #endif
    }

    #if canImport(FluidAudio)
    static func referencedTypes() -> [Any.Type] {
        [
            AsrManager.self,
            VadManager.self,
            OfflineDiarizerManager.self,
            SortformerDiarizer.self,
            LSEENDDiarizer.self,
            Nemotron3Diarizer.self,
            LocalVqeManager.self
        ]
    }
    #endif
}
