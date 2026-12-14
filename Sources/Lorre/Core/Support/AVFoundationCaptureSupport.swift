#if canImport(AVFoundation)
@preconcurrency import AVFoundation
#if canImport(ScreenCaptureKit)
import CoreGraphics
import CoreMedia
@preconcurrency import ScreenCaptureKit
#endif
import Foundation

extension AVFoundationRecorderService {
    final class CaptureFileWriterBox: @unchecked Sendable {
        private let file: AVAudioFile
        private let lock = NSLock()
        private var writeFailureMessage: String?

        init(file: AVAudioFile) {
            self.file = file
        }

        func write(_ buffer: AVAudioPCMBuffer) {
            lock.lock()
            defer { lock.unlock() }
            guard writeFailureMessage == nil else { return }
            do {
                try file.write(from: buffer)
            } catch {
                writeFailureMessage = error.localizedDescription
            }
        }

        func failureMessage() -> String? {
            lock.lock()
            defer { lock.unlock() }
            return writeFailureMessage
        }

        func markFailure(_ message: String) {
            lock.lock()
            if writeFailureMessage == nil {
                writeFailureMessage = message
            }
            lock.unlock()
        }
    }

    final class PCMBufferBox: @unchecked Sendable {
        let buffer: AVAudioPCMBuffer

        init(_ buffer: AVAudioPCMBuffer) {
            self.buffer = buffer
        }
    }

    final class AudioEngineBox: @unchecked Sendable {
        private let engine: AVAudioEngine

        init(_ engine: AVAudioEngine) {
            self.engine = engine
        }

        func stop() {
            engine.stop()
        }
    }

    final class CombinedMeterBox: @unchecked Sendable {
        private let lock = NSLock()
        private var microphoneLevel: Double = 0.05
        private var systemLevel: Double = 0.05

        enum Source {
            case microphone
            case systemAudio
        }

        func update(_ level: Double, for source: Source) -> Double {
            lock.lock()
            switch source {
            case .microphone:
                microphoneLevel = level
            case .systemAudio:
                systemLevel = level
            }
            let combined = max(microphoneLevel, systemLevel)
            lock.unlock()
            return combined
        }

        func reset() {
            lock.lock()
            microphoneLevel = 0.05
            systemLevel = 0.05
            lock.unlock()
        }
    }

    final class MixedPreviewMixerBox: @unchecked Sendable {
        typealias Source = MixedPreviewTimelineMixer.Source

        private let workQueue = DispatchQueue(label: "Lorre.MixedPreviewMixer")
        private var timelineMixer: MixedPreviewTimelineMixer
        private let outputFormat = RecorderAudioUtilities.previewFormat
        private let microphoneConverter: RecorderAudioUtilities.ReusableConverterBox
        private let systemConverter: RecorderAudioUtilities.ReusableConverterBox
        private let outputHandler: @Sendable (AVAudioPCMBuffer) -> Void

        init(outputHandler: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
            self.outputHandler = outputHandler
            self.timelineMixer = MixedPreviewTimelineMixer(sampleRate: outputFormat.sampleRate)
            self.microphoneConverter = RecorderAudioUtilities.ReusableConverterBox(outputFormat: outputFormat)
            self.systemConverter = RecorderAudioUtilities.ReusableConverterBox(outputFormat: outputFormat)
        }

        func enqueue(_ buffer: AVAudioPCMBuffer, source: Source, startTimeSeconds: Double) {
            guard let copiedBuffer = buffer.lorre_deepCopy() else { return }
            let bufferBox = PCMBufferBox(copiedBuffer)
            workQueue.async { [weak self, bufferBox] in
                self?.process(bufferBox.buffer, source: source, startTimeSeconds: startTimeSeconds)
            }
        }

        func flushRemaining() {
            workQueue.sync {
                let chunks = timelineMixer.flush()
                emit(chunks)
            }
        }

        private func process(_ buffer: AVAudioPCMBuffer, source: Source, startTimeSeconds: Double) {
            let converter = source == .microphone ? microphoneConverter : systemConverter
            guard let converted = try? converter.convert(buffer),
                  let channelData = converted.floatChannelData else { return }
            let samples = Array(UnsafeBufferPointer(start: channelData[0], count: Int(converted.frameLength)))
            let chunks = timelineMixer.append(samples, source: source, startTimeSeconds: startTimeSeconds)
            emit(chunks)
        }

        private func emit(_ chunks: [[Float]]) {
            for chunk in chunks {
                guard let buffer = try? RecorderAudioUtilities.makePCMBuffer(from: chunk, format: outputFormat) else {
                    continue
                }
                outputHandler(buffer)
            }
        }
    }

    #if canImport(ScreenCaptureKit)
    final class SystemAudioCaptureBox: NSObject, SCStreamOutput, @unchecked Sendable {
        private let filter: SCContentFilter
        private let outputURL: URL
        private let writer: CaptureFileWriterBox
        private let outputQueue = DispatchQueue(label: "Lorre.SystemAudioCapture")
        private let outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false)!
        private let converter: RecorderAudioUtilities.ReusableConverterBox
        private let onPCMBuffer: @Sendable (AVAudioPCMBuffer, Double) -> Void
        private let onMeterLevel: @Sendable (Double) -> Void
        private let lock = NSLock()
        private var failureMessage: String?
        private var stream: SCStream?

        init(
            filter: SCContentFilter,
            outputURL: URL,
            onPCMBuffer: @escaping @Sendable (AVAudioPCMBuffer, Double) -> Void,
            onMeterLevel: @escaping @Sendable (Double) -> Void
        ) throws {
            self.filter = filter
            self.outputURL = outputURL
            self.converter = RecorderAudioUtilities.ReusableConverterBox(outputFormat: outputFormat)
            self.writer = try CaptureFileWriterBox(file: AVAudioFile(forWriting: outputURL, settings: outputFormat.settings))
            self.onPCMBuffer = onPCMBuffer
            self.onMeterLevel = onMeterLevel
        }

        func start() async throws {
            let configuration = SCStreamConfiguration()
            configuration.capturesAudio = true
            configuration.excludesCurrentProcessAudio = true
            configuration.sampleRate = 48_000
            configuration.channelCount = 2
            configuration.width = 2
            configuration.height = 2

            let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: outputQueue)
            do {
                try await stream.startCapture()
                self.stream = stream
            } catch {
                try? stream.removeStreamOutput(self, type: .audio)
                throw error
            }
        }

        func stop() async throws {
            guard let stream else { return }
            try await stream.stopCapture()
            try? stream.removeStreamOutput(self, type: .audio)
            self.stream = nil
        }

        func cancel() async {
            try? await stop()
        }

        func failure() -> String? {
            lock.lock()
            defer { lock.unlock() }
            return failureMessage ?? writer.failureMessage()
        }

        func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
            guard type == .audio else { return }
            guard CMSampleBufferIsValid(sampleBuffer) else { return }
            do {
                let buffer = try RecorderAudioUtilities.extractPCMBuffer(from: sampleBuffer)
                let converted = try converter.convert(buffer)
                let bufferDuration = Double(converted.frameLength) / max(converted.format.sampleRate, 1)
                let hostNow = ProcessInfo.processInfo.systemUptime
                let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                let ptsSeconds = (pts.isValid && pts.isNumeric) ? CMTimeGetSeconds(pts) : .nan
                let startTimeSeconds = (ptsSeconds.isFinite && abs(ptsSeconds - hostNow) < 5.0)
                    ? ptsSeconds
                    : max(0, hostNow - bufferDuration)
                writer.write(converted)
                onMeterLevel(converted.lorre_meterLevel())
                onPCMBuffer(converted, startTimeSeconds)
            } catch {
                lock.lock()
                if failureMessage == nil {
                    failureMessage = error.localizedDescription
                }
                lock.unlock()
            }
        }
    }

    @MainActor
    final class ScreenCapturePickerObserverBox: NSObject, SCContentSharingPickerObserver {
        private var continuation: CheckedContinuation<SCContentFilter, Error>?
        private let picker = SCContentSharingPicker.shared

        func present() async throws -> SCContentFilter {
            var configuration = picker.defaultConfiguration
            configuration.allowedPickerModes = [
                .singleWindow,
                .multipleWindows,
                .singleApplication,
                .multipleApplications,
                .singleDisplay,
            ]
            configuration.allowsChangingSelectedContent = false
            configuration.excludedBundleIDs = [Bundle.main.bundleIdentifier].compactMap { $0 }
            picker.defaultConfiguration = configuration
            picker.maximumStreamCount = 1
            picker.isActive = true
            picker.add(self)

            return try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                picker.present()
            }
        }

        nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
            _ = picker
            _ = stream
            Task { @MainActor in
                self.finish(with: .failure(LorreError.recordingSourceSelectionCancelled))
            }
        }

        nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
            _ = picker
            _ = stream
            Task { @MainActor in
                self.finish(with: .success(filter))
            }
        }

        nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
            Task { @MainActor in
                self.finish(with: .failure(error))
            }
        }

        private func finish(with result: Result<SCContentFilter, Error>) {
            guard let continuation else { return }
            self.continuation = nil
            picker.remove(self)
            picker.isActive = false
            switch result {
            case let .success(filter):
                continuation.resume(returning: filter)
            case let .failure(error):
                continuation.resume(throwing: error)
            }
        }
    }
    #endif

    struct MicrophoneCaptureStartResult {
        var engine: AVAudioEngine
        var writer: CaptureFileWriterBox
        var tempURL: URL
        var configurationObserver: NSObjectProtocol?
    }

    #if canImport(ScreenCaptureKit)
    struct SystemCaptureStartResult {
        var capture: SystemAudioCaptureBox
        var tempURL: URL
    }
    #endif
}
#endif
