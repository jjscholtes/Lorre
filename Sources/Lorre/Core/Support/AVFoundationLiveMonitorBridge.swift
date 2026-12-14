#if canImport(AVFoundation)
@preconcurrency import AVFoundation
#if canImport(ScreenCaptureKit)
import CoreGraphics
import CoreMedia
@preconcurrency import ScreenCaptureKit
#endif
import Foundation

extension AVFoundationRecorderService {
    final class LiveMonitorBridgeBox: @unchecked Sendable {
        private let lock = NSLock()
        private var meterLevel: Double = 0.05
        private var preview: LiveTranscriptPreview?
        private var monitorStream: AsyncStream<RecorderLiveMonitorEvent>?
        private var monitorContinuation: AsyncStream<RecorderLiveMonitorEvent>.Continuation?
        private var lastMeterEmitUptime: TimeInterval = 0
        private let meterEmitIntervalSeconds: TimeInterval = 0.05
        #if canImport(FluidAudio)
        private actor RecognitionBufferQueue {
            private let maxBufferedBuffers: Int
            private var pendingBuffers: [LiveTranscriptionPCMBufferBox] = []
            private var suspendedConsumer: CheckedContinuation<LiveTranscriptionPCMBufferBox?, Never>?
            private var drainContinuations: [CheckedContinuation<Void, Never>] = []
            private var inFlightBufferCount = 0
            private var isClosed = false

            init(maxBufferedBuffers: Int) {
                self.maxBufferedBuffers = maxBufferedBuffers
            }

            func enqueue(_ buffer: LiveTranscriptionPCMBufferBox) {
                guard !isClosed else { return }

                if let suspendedConsumer {
                    self.suspendedConsumer = nil
                    inFlightBufferCount += 1
                    suspendedConsumer.resume(returning: buffer)
                    return
                }

                pendingBuffers.append(buffer)
                if pendingBuffers.count > maxBufferedBuffers {
                    pendingBuffers.removeFirst(pendingBuffers.count - maxBufferedBuffers)
                }
            }

            func next() async -> LiveTranscriptionPCMBufferBox? {
                if !pendingBuffers.isEmpty {
                    inFlightBufferCount += 1
                    return pendingBuffers.removeFirst()
                }
                if isClosed {
                    return nil
                }
                return await withCheckedContinuation { continuation in
                    suspendedConsumer = continuation
                }
            }

            func finishProcessingCurrentBuffer() {
                if inFlightBufferCount > 0 {
                    inFlightBufferCount -= 1
                }
                resumeDrainContinuationsIfNeeded()
            }

            func drain() async {
                guard !pendingBuffers.isEmpty || inFlightBufferCount > 0 else { return }
                await withCheckedContinuation { continuation in
                    drainContinuations.append(continuation)
                }
            }

            func finish() {
                isClosed = true
                pendingBuffers.removeAll(keepingCapacity: false)
                if let suspendedConsumer {
                    self.suspendedConsumer = nil
                    suspendedConsumer.resume(returning: nil)
                }
                resumeDrainContinuationsIfNeeded()
            }

            private func resumeDrainContinuationsIfNeeded() {
                guard pendingBuffers.isEmpty, inFlightBufferCount == 0 else { return }
                let continuations = drainContinuations
                drainContinuations.removeAll(keepingCapacity: false)
                continuations.forEach { $0.resume() }
            }
        }

        private var recognizer: FluidAudioLiveStreamingRecognizer?
        private let maxBufferedRecognitionBuffers = 16
        private var recognitionQueue: RecognitionBufferQueue?
        private var recognitionWorkerTask: Task<Void, Never>?
        private var recognitionWorkerGeneration = 0
        #endif

        func setMeterLevel(_ level: Double) {
            lock.lock()
            meterLevel = level
            let shouldEmit = (ProcessInfo.processInfo.systemUptime - lastMeterEmitUptime) >= meterEmitIntervalSeconds
            if shouldEmit {
                lastMeterEmitUptime = ProcessInfo.processInfo.systemUptime
            }
            let continuation = shouldEmit ? monitorContinuation : nil
            lock.unlock()
            if shouldEmit {
                continuation?.yield(RecorderLiveMonitorEvent(meterLevel: level, preview: nil))
            }
        }

        func currentMeterLevel() -> Double {
            lock.lock()
            defer { lock.unlock() }
            return meterLevel
        }

        func setPreview(_ preview: LiveTranscriptPreview?) {
            lock.lock()
            self.preview = preview
            let continuation = monitorContinuation
            lock.unlock()
            continuation?.yield(RecorderLiveMonitorEvent(meterLevel: nil, preview: preview))
        }

        func currentPreview() -> LiveTranscriptPreview? {
            lock.lock()
            defer { lock.unlock() }
            return preview
        }

        func makeMonitorStream() -> AsyncStream<RecorderLiveMonitorEvent> {
            lock.lock()
            if let monitorStream {
                lock.unlock()
                return monitorStream
            }

            let currentMeter = meterLevel
            let currentPreview = preview
            var continuationRef: AsyncStream<RecorderLiveMonitorEvent>.Continuation?
            let stream = AsyncStream<RecorderLiveMonitorEvent>(bufferingPolicy: .bufferingNewest(128)) { continuation in
                continuationRef = continuation
            }
            monitorStream = stream
            monitorContinuation = continuationRef
            let continuation = monitorContinuation
            lock.unlock()

            continuation?.yield(RecorderLiveMonitorEvent(meterLevel: currentMeter, preview: currentPreview))
            return stream
        }

        func finishMonitoring() {
            lock.lock()
            preview = nil
            let continuation = monitorContinuation
            monitorContinuation = nil
            monitorStream = nil
            lock.unlock()
            continuation?.finish()
        }

        #if canImport(FluidAudio)
        func prepareRecognitionBuffering() {
            lock.lock()
            if recognitionQueue == nil {
                recognitionQueue = RecognitionBufferQueue(maxBufferedBuffers: maxBufferedRecognitionBuffers)
            }
            lock.unlock()
        }

        func setRecognizer(_ recognizer: FluidAudioLiveStreamingRecognizer?) {
            let queueToFinish: RecognitionBufferQueue?
            let workerToCancel: Task<Void, Never>?
            let shouldStartWorker: Bool

            lock.lock()
            self.recognizer = recognizer
            if recognizer == nil {
                queueToFinish = recognitionQueue
                recognitionQueue = nil
                workerToCancel = recognitionWorkerTask
                recognitionWorkerTask = nil
                recognitionWorkerGeneration += 1
                shouldStartWorker = false
            } else {
                queueToFinish = nil
                workerToCancel = nil
                if recognitionQueue == nil {
                    recognitionQueue = RecognitionBufferQueue(maxBufferedBuffers: maxBufferedRecognitionBuffers)
                }
                shouldStartWorker = recognitionWorkerTask == nil
            }
            lock.unlock()

            if shouldStartWorker {
                startRecognitionWorkerIfNeeded()
            }

            if let workerToCancel {
                workerToCancel.cancel()
            }
            if let queueToFinish {
                Task {
                    await queueToFinish.finish()
                }
            }
        }

        func enqueueRecognitionBuffer(_ buffer: AVAudioPCMBuffer) {
            guard let copiedBuffer = buffer.lorre_deepCopy().map(LiveTranscriptionPCMBufferBox.init) else { return }

            let queue: RecognitionBufferQueue?
            lock.lock()
            queue = recognitionQueue
            lock.unlock()

            if let queue {
                Task {
                    await queue.enqueue(copiedBuffer)
                }
            }
        }

        func drainRecognitionWork() async {
            let queue = currentRecognitionQueue()
            if let queue {
                await queue.drain()
            }
        }

        func discardRecognitionWork() async {
            let work = takeRecognitionWorkForDiscard()
            work.workerToCancel?.cancel()
            await work.queueToFinish?.finish()
        }

        private func takeRecognitionWorkForDiscard() -> (
            queueToFinish: RecognitionBufferQueue?,
            workerToCancel: Task<Void, Never>?
        ) {
            let queueToFinish: RecognitionBufferQueue?
            let workerToCancel: Task<Void, Never>?

            lock.lock()
            defer { lock.unlock() }
            queueToFinish = recognitionQueue
            recognitionQueue = nil
            recognizer = nil
            workerToCancel = recognitionWorkerTask
            recognitionWorkerTask = nil
            recognitionWorkerGeneration += 1
            return (queueToFinish, workerToCancel)
        }

        private func startRecognitionWorkerIfNeeded() {
            let queue: RecognitionBufferQueue?
            let generation: Int

            lock.lock()
            guard recognitionWorkerTask == nil else {
                lock.unlock()
                return
            }
            guard let recognitionQueue else {
                lock.unlock()
                return
            }
            recognitionWorkerGeneration += 1
            generation = recognitionWorkerGeneration
            queue = recognitionQueue
            recognitionWorkerTask = Task { [weak self] in
                guard let self, let queue else { return }
                await self.runRecognitionWorkerLoop(using: queue, generation: generation)
            }
            lock.unlock()
        }

        func currentRecognizer() -> FluidAudioLiveStreamingRecognizer? {
            lock.lock()
            defer { lock.unlock() }
            return recognizer
        }

        private func currentRecognitionQueue() -> RecognitionBufferQueue? {
            lock.lock()
            defer { lock.unlock() }
            return recognitionQueue
        }

        private func runRecognitionWorkerLoop(using queue: RecognitionBufferQueue, generation: Int) async {
            while !Task.isCancelled {
                guard let buffer = await queue.next() else {
                    break
                }

                guard let recognizer = currentRecognizer() else {
                    await queue.finishProcessingCurrentBuffer()
                    break
                }

                await recognizer.ingest(buffer)
                await queue.finishProcessingCurrentBuffer()
            }
            clearRecognitionWorkerTaskReference(ifGenerationMatches: generation)
        }

        private func clearRecognitionWorkerTaskReference(ifGenerationMatches generation: Int) {
            lock.lock()
            if recognitionWorkerGeneration == generation {
                recognitionWorkerTask = nil
            }
            lock.unlock()
        }
        #else
        func prepareRecognitionBuffering() {}

        func setRecognizer(_ recognizer: Any?) {
            _ = recognizer
        }

        func enqueueRecognitionBuffer(_ buffer: AVAudioPCMBuffer) {
            _ = buffer
        }

        func drainRecognitionWork() async {}

        func discardRecognitionWork() async {}
        #endif
    }
}
#endif
