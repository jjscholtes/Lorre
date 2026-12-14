#if canImport(AVFoundation)
@preconcurrency import AVFoundation
#if canImport(AppKit)
import AppKit
#endif
#if canImport(ScreenCaptureKit)
import CoreGraphics
import CoreMedia
@preconcurrency import ScreenCaptureKit
#endif
import Foundation

actor AVFoundationRecorderService: RecorderService {
    private enum PermissionSettingsPane {
        case microphone
        case screenCapture
    }


    private var microphoneEngine: AVAudioEngine?
    private var microphoneWriter: CaptureFileWriterBox?
    private var microphoneConfigurationObserver: NSObjectProtocol?
    #if canImport(ScreenCaptureKit)
    private var systemCapture: SystemAudioCaptureBox?
    #endif
    private var liveMonitorBridge: LiveMonitorBridgeBox?
    private var combinedMeterBox: CombinedMeterBox?
    private var previewMixer: MixedPreviewMixerBox?
    private var writesToSessionDirectory = false
    private var temporaryCanonicalURL: URL?
    private var temporaryMicrophoneURL: URL?
    private var temporarySystemAudioURL: URL?
    private var startedAt: Date?
    private var liveStartupTask: Task<Void, Never>?
    private var activeRecordingToken: UUID?
    private var activeRecordingSource: RecordingSource?
    private var isLiveTranscriptionEnabled = false
    private var liveTranscriptionPreset: LiveTranscriptionPreset = .balanced
    private var livePreviewFallback: LiveTranscriptPreview?
    private let speakerEnrollmentService: any SpeakerEnrollmentService
    private let knownSpeakerReferenceAudioProvider: (@Sendable (KnownSpeaker) async -> URL?)?
    private var knownSpeakers: [KnownSpeaker] = []
    #if canImport(FluidAudio)
    private var liveRecognizer: FluidAudioLiveStreamingRecognizer?
    #endif

    init(
        speakerEnrollmentService: any SpeakerEnrollmentService,
        knownSpeakerReferenceAudioProvider: (@Sendable (KnownSpeaker) async -> URL?)? = nil
    ) {
        self.speakerEnrollmentService = speakerEnrollmentService
        self.knownSpeakerReferenceAudioProvider = knownSpeakerReferenceAudioProvider
    }

    func startRecording(_ request: RecordingRequest) async throws {
        guard activeRecordingSource == nil else {
            throw LorreError.recordingStartFailed("Another recording is already in progress.")
        }

        try await ensurePermissions(for: request.source)
        #if canImport(ScreenCaptureKit)
        let selectedFilter: SCContentFilter? = request.source.includesSystemAudio ? try await pickSystemAudioFilter() : nil
        #else
        if request.source.includesSystemAudio {
            throw LorreError.recordingStartFailed("System audio capture is unavailable in this build.")
        }
        #endif

        writesToSessionDirectory = request.sessionDirectory != nil
        let tempDir = request.sessionDirectory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("Lorre", isDirectory: true)
            .appendingPathComponent("recording-tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let layout = await recordingFileLayout(for: request.source)
        func captureURL(named name: String) -> URL {
            if let directory = request.sessionDirectory {
                return directory.appendingPathComponent(name)
            }
            return tempDir.appendingPathComponent(UUID().uuidString).appendingPathExtension("caf")
        }

        let monitorBridge = LiveMonitorBridgeBox()
        let combinedMeter = request.source == .microphoneAndSystemAudio ? CombinedMeterBox() : nil
        let shouldRunLiveTranscription: Bool
        if request.liveTranscriptionEnabled {
            shouldRunLiveTranscription = await supportsLiveTranscription(for: request.source)
        } else {
            shouldRunLiveTranscription = false
        }
        isLiveTranscriptionEnabled = shouldRunLiveTranscription
        if shouldRunLiveTranscription {
            monitorBridge.prepareRecognitionBuffering()
        }
        let previewMixer = request.source == .microphoneAndSystemAudio
            ? MixedPreviewMixerBox { monitorBridge.enqueueRecognitionBuffer($0) }
            : nil

        do {
            let micStart: MicrophoneCaptureStartResult?
            if request.source.includesMicrophone {
                micStart = try startMicrophoneCapture(
                    at: captureURL(named: layout.microphoneStemFileName ?? layout.audioFileName),
                    combinedMeter: combinedMeter,
                    previewBridge: monitorBridge,
                    previewMixer: previewMixer,
                    source: request.source
                )
                microphoneEngine = micStart?.engine
                microphoneWriter = micStart?.writer
                microphoneConfigurationObserver = micStart?.configurationObserver
                temporaryMicrophoneURL = micStart?.tempURL
            } else {
                micStart = nil
            }

            #if canImport(ScreenCaptureKit)
            let systemStart: SystemCaptureStartResult?
            if request.source.includesSystemAudio, let filter = selectedFilter {
                systemStart = try await startSystemAudioCapture(
                    filter: filter,
                    at: captureURL(named: layout.systemAudioStemFileName ?? layout.audioFileName),
                    combinedMeter: combinedMeter,
                    previewBridge: monitorBridge,
                    previewMixer: previewMixer,
                    source: request.source
                )
            } else {
                systemStart = nil
            }
            #endif

            let startedAt = Date()
            self.liveMonitorBridge = monitorBridge
            self.combinedMeterBox = combinedMeter
            self.previewMixer = previewMixer
            #if canImport(ScreenCaptureKit)
            self.systemCapture = systemStart?.capture
            #endif
            self.startedAt = startedAt
            self.activeRecordingSource = request.source
            self.activeRecordingToken = UUID()

            switch request.source {
            case .microphone:
                self.temporaryCanonicalURL = micStart?.tempURL
            case .systemAudio:
                #if canImport(ScreenCaptureKit)
                self.temporaryCanonicalURL = systemStart?.tempURL
                #endif
            case .microphoneAndSystemAudio:
                self.temporaryCanonicalURL = nil
                self.temporaryMicrophoneURL = micStart?.tempURL
                #if canImport(ScreenCaptureKit)
                self.temporarySystemAudioURL = systemStart?.tempURL
                #endif
            }

            if shouldRunLiveTranscription {
                livePreviewFallback = LiveTranscriptPreview(
                    confirmedText: "",
                    partialText: "Preparing live transcript… recording has already started.",
                    isFinalizing: false,
                    errorMessage: nil,
                    updatedAt: Date()
                )
                monitorBridge.setPreview(livePreviewFallback)
                if let recordingToken = activeRecordingToken {
                    startLiveStreamingStartupTask(for: recordingToken)
                }
            } else {
                livePreviewFallback = nil
            }
        } catch {
            try? await cleanupPartialRecordingState(removeTemporaryFiles: !writesToSessionDirectory)
            throw error
        }
    }

    func cancelRecording() async throws {
        guard activeRecordingSource != nil else {
            throw LorreError.recordingNotStarted
        }
        try await cleanupPartialRecordingState(removeTemporaryFiles: true)
    }

    func stopRecording(in directoryURL: URL, fileLayout: RecordingFileLayout) async throws -> RecordingCapture {
        guard let startedAt, let source = activeRecordingSource else {
            throw LorreError.recordingNotStarted
        }

        let endedAt = Date()
        let durationSeconds = max(endedAt.timeIntervalSince(startedAt), 0)
        let canonicalTempURL = temporaryCanonicalURL
        let microphoneTempURL = temporaryMicrophoneURL
        let systemAudioTempURL = temporarySystemAudioURL

        activeRecordingToken = nil
        liveStartupTask?.cancel()
        liveStartupTask = nil

        do {
            try await stopCapturePipelines()
            await stopLiveStreamingCaptureIfNeeded()

            let microphoneWriteFailure = microphoneWriter?.failureMessage()
            #if canImport(ScreenCaptureKit)
            let systemWriteFailure = systemCapture?.failure()
            #else
            let systemWriteFailure: String? = nil
            #endif

            clearActiveRecordingState()

            if let microphoneWriteFailure {
                throw LorreError.recordingStopFailed("Could not write microphone audio. \(microphoneWriteFailure)")
            }
            if let systemWriteFailure {
                throw LorreError.recordingStopFailed("Could not write system audio. \(systemWriteFailure)")
            }

            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let canonicalDestinationURL = directoryURL.appendingPathComponent(fileLayout.audioFileName)

            switch source {
            case .microphone, .systemAudio:
                guard let canonicalTempURL else {
                    throw LorreError.recordingStopFailed("Recorded audio was not captured.")
                }
                try moveRecordingFile(from: canonicalTempURL, to: canonicalDestinationURL)
            case .microphoneAndSystemAudio:
                guard let microphoneTempURL, let systemAudioTempURL else {
                    throw LorreError.recordingStopFailed("Recorded stems are incomplete.")
                }
                guard let microphoneStemFileName = fileLayout.microphoneStemFileName,
                      let systemAudioStemFileName = fileLayout.systemAudioStemFileName else {
                    throw LorreError.recordingStopFailed("Recording file layout is missing stem destinations.")
                }

                let mic = directoryURL.appendingPathComponent(microphoneStemFileName)
                let system = directoryURL.appendingPathComponent(systemAudioStemFileName)
                try moveRecordingFile(from: microphoneTempURL, to: mic)
                try moveRecordingFile(from: systemAudioTempURL, to: system)
                try RecorderAudioUtilities.publishMix(microphone: mic, system: system, destination: canonicalDestinationURL)
            }
        } catch {
            await stopLiveStreamingCaptureIfNeeded()
            clearActiveRecordingState()
            if !writesToSessionDirectory {
                removeTemporaryRecordingFiles([canonicalTempURL, microphoneTempURL, systemAudioTempURL])
            }
            if let error = error as? LorreError {
                throw error
            }
            throw LorreError.recordingStopFailed(error.localizedDescription)
        }

        return RecordingCapture(startedAt: startedAt, endedAt: endedAt, durationSeconds: durationSeconds)
    }

    func currentMeterLevel() async -> Double {
        liveMonitorBridge?.currentMeterLevel() ?? 0.05
    }

    func recordingFileLayout(for source: RecordingSource) async -> RecordingFileLayout {
        switch source {
        case .microphone, .systemAudio:
            return RecordingFileLayout(audioFileName: "audio.caf", microphoneStemFileName: nil, systemAudioStemFileName: nil)
        case .microphoneAndSystemAudio:
            return RecordingFileLayout(
                audioFileName: "audio.caf",
                microphoneStemFileName: "microphone.caf",
                systemAudioStemFileName: "system-audio.caf"
            )
        }
    }

    func supportsLiveTranscription(for source: RecordingSource) async -> Bool {
        #if canImport(FluidAudio)
        #if canImport(ScreenCaptureKit)
        return source == .microphone || source == .systemAudio || source == .microphoneAndSystemAudio
        #else
        return source == .microphone
        #endif
        #else
        _ = source
        return false
        #endif
    }

    func prepareLiveTranscriptionEngine(
        onProgress: (@Sendable (ProcessingUpdate) async -> Void)?
    ) async throws {
        #if canImport(FluidAudio)
        let recognizer = liveRecognizer ?? FluidAudioLiveStreamingRecognizer(
            speakerEnrollmentService: speakerEnrollmentService,
            knownSpeakerReferenceAudioProvider: knownSpeakerReferenceAudioProvider,
            preset: liveTranscriptionPreset
        )
        await recognizer.setPreset(liveTranscriptionPreset)
        await recognizer.setKnownSpeakers(knownSpeakers)
        try await recognizer.prepareModels(onProgress: onProgress)
        self.liveRecognizer = recognizer
        #else
        if let onProgress {
            await onProgress(
                ProcessingUpdate(
                    phase: .preparing,
                    component: .livePreview,
                    label: "Live preview unavailable",
                    detail: "This build does not include the live preview engine.",
                    fraction: 1.0
                )
            )
        }
        #endif
    }

    func setKnownSpeakers(_ speakers: [KnownSpeaker]) async {
        knownSpeakers = speakers.sorted {
            $0.safeDisplayName.localizedCaseInsensitiveCompare($1.safeDisplayName) == .orderedAscending
        }
        #if canImport(FluidAudio)
        await liveRecognizer?.setKnownSpeakers(knownSpeakers)
        #endif
    }

    func setLiveTranscriptionEnabled(_ isEnabled: Bool) async {
        isLiveTranscriptionEnabled = isEnabled
        if !isEnabled {
            liveStartupTask?.cancel()
            liveStartupTask = nil
            livePreviewFallback = nil
            #if canImport(FluidAudio)
            if activeRecordingSource == nil {
                await liveRecognizer?.cancel()
                liveRecognizer = nil
            }
            #endif
        }
    }

    func setLiveTranscriptionPreset(_ preset: LiveTranscriptionPreset) async {
        guard liveTranscriptionPreset != preset else { return }
        liveTranscriptionPreset = preset
        #if canImport(FluidAudio)
        await liveRecognizer?.setPreset(preset)
        if activeRecordingSource == nil {
            await liveRecognizer?.cancel()
            liveRecognizer = nil
        }
        #endif
    }

    func currentLiveTranscriptPreview() async -> LiveTranscriptPreview? {
        guard isLiveTranscriptionEnabled else { return nil }
        if let bridgePreview = liveMonitorBridge?.currentPreview(),
           bridgePreview.hasContent || bridgePreview.errorMessage != nil || bridgePreview.isFinalizing {
            return bridgePreview
        }
        #if canImport(FluidAudio)
        if let liveRecognizer {
            let preview = await liveRecognizer.latestPreview()
            if preview.hasContent || preview.errorMessage != nil || preview.isFinalizing {
                return preview
            }
            return livePreviewFallback ?? preview
        }
        #endif
        return livePreviewFallback
    }

    func makeLiveMonitorStream() async -> AsyncStream<RecorderLiveMonitorEvent>? {
        liveMonitorBridge?.makeMonitorStream()
    }

    private func ensurePermissions(for source: RecordingSource) async throws {
        if source.includesMicrophone, !(await requestMicrophonePermission()) {
            await MainActor.run {
                Self.openSystemSettings(for: .microphone)
            }
            throw LorreError.microphonePermissionDenied
        }
    }

    private func requestMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    @MainActor
    private static func openSystemSettings(for pane: PermissionSettingsPane) {
        #if canImport(AppKit)
        let candidateURLs: [URL]
        switch pane {
        case .microphone:
            candidateURLs = [
                URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Microphone"),
                URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
            ].compactMap { $0 }
        case .screenCapture:
            candidateURLs = [
                URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture"),
                URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
            ].compactMap { $0 }
        }

        for url in candidateURLs where NSWorkspace.shared.open(url) {
            return
        }
        _ = NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
        #endif
    }

    #if canImport(ScreenCaptureKit)
    private func pickSystemAudioFilter() async throws -> SCContentFilter {
        let pickerObserver = await MainActor.run { ScreenCapturePickerObserverBox() }
        return try await pickerObserver.present()
    }
    #endif

    private func startMicrophoneCapture(
        at tempURL: URL,
        combinedMeter: CombinedMeterBox?,
        previewBridge: LiveMonitorBridgeBox,
        previewMixer: MixedPreviewMixerBox?,
        source: RecordingSource
    ) throws -> MicrophoneCaptureStartResult {
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.inputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw LorreError.recordingStartFailed("No usable microphone input device is available.")
        }
        let writer = try CaptureFileWriterBox(file: AVAudioFile(forWriting: tempURL, settings: inputFormat.settings))
        let engineBox = AudioEngineBox(engine)
        let configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [engineBox, writer] _ in
            writer.markFailure("The audio input device changed during recording.")
            engineBox.stop()
        }
        let targetFrames = Int((inputFormat.sampleRate * 0.45).rounded())
        let bufferSize = AVAudioFrameCount(max(4096, min(32_768, targetFrames)))

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: inputFormat) { buffer, when in
            writer.write(buffer)
            let meterLevel = buffer.lorre_meterLevel()
            if let combinedMeter {
                previewBridge.setMeterLevel(combinedMeter.update(meterLevel, for: .microphone))
            } else {
                previewBridge.setMeterLevel(meterLevel)
            }

            if source == .microphoneAndSystemAudio {
                let hostNow = ProcessInfo.processInfo.systemUptime
                let bufferDuration = Double(buffer.frameLength) / max(buffer.format.sampleRate, 1)
                let hostSeconds = when.isHostTimeValid ? AVAudioTime.seconds(forHostTime: when.hostTime) : .nan
                let startTimeSeconds = (hostSeconds.isFinite && abs(hostSeconds - hostNow) < 5.0)
                    ? hostSeconds
                    : max(0, hostNow - bufferDuration)
                previewMixer?.enqueue(buffer, source: .microphone, startTimeSeconds: startTimeSeconds)
            } else {
                previewBridge.enqueueRecognitionBuffer(buffer)
            }
        }

        do {
            try engine.start()
        } catch {
            NotificationCenter.default.removeObserver(configurationObserver)
            inputNode.removeTap(onBus: 0)
            throw LorreError.recordingStartFailed("AVAudioEngine failed to start. \(error.localizedDescription)")
        }

        return MicrophoneCaptureStartResult(engine: engine, writer: writer, tempURL: tempURL, configurationObserver: configurationObserver)
    }

    #if canImport(ScreenCaptureKit)
    private func startSystemAudioCapture(
        filter: SCContentFilter,
        at tempURL: URL,
        combinedMeter: CombinedMeterBox?,
        previewBridge: LiveMonitorBridgeBox,
        previewMixer: MixedPreviewMixerBox?,
        source: RecordingSource
    ) async throws -> SystemCaptureStartResult {
        let capture = try SystemAudioCaptureBox(
            filter: filter,
            outputURL: tempURL,
            onPCMBuffer: { buffer, startTimeSeconds in
                if source == .microphoneAndSystemAudio {
                    previewMixer?.enqueue(buffer, source: .systemAudio, startTimeSeconds: startTimeSeconds)
                } else {
                    previewBridge.enqueueRecognitionBuffer(buffer)
                }
            },
            onMeterLevel: { level in
                if let combinedMeter {
                    previewBridge.setMeterLevel(combinedMeter.update(level, for: .systemAudio))
                } else {
                    previewBridge.setMeterLevel(level)
                }
            }
        )
        do {
            try await capture.start()
        } catch {
            await capture.cancel()
            if Self.isScreenCapturePermissionError(error) {
                await MainActor.run {
                    Self.openSystemSettings(for: .screenCapture)
                }
                throw LorreError.screenCapturePermissionDenied
            }
            throw LorreError.recordingStartFailed("System audio capture failed to start. \(error.localizedDescription)")
        }
        return SystemCaptureStartResult(capture: capture, tempURL: tempURL)
    }
    #endif

    private func startLiveStreamingStartupTask(for recordingToken: UUID) {
        liveStartupTask?.cancel()
        liveStartupTask = Task { [weak self] in
            await self?.completeLiveStreamingStartup(for: recordingToken)
        }
    }

    private func completeLiveStreamingStartup(for recordingToken: UUID) async {
        guard !Task.isCancelled else { return }
        guard activeRecordingSource != nil, activeRecordingToken == recordingToken else { return }
        do {
            try await startLiveRecognizerIfNeeded(for: recordingToken)
            guard activeRecordingSource != nil, activeRecordingToken == recordingToken else { return }
            livePreviewFallback = LiveTranscriptPreview(
                confirmedText: "",
                partialText: "Listening for speech…",
                isFinalizing: false,
                errorMessage: nil,
                updatedAt: Date()
            )
            liveMonitorBridge?.setPreview(livePreviewFallback)
        } catch is CancellationError {
            return
        } catch {
            guard activeRecordingSource != nil, activeRecordingToken == recordingToken else { return }
            livePreviewFallback = LiveTranscriptPreview(
                confirmedText: "",
                partialText: "",
                isFinalizing: false,
                errorMessage: "Live transcript unavailable: \(error.localizedDescription)",
                updatedAt: Date()
            )
            liveMonitorBridge?.setPreview(livePreviewFallback)
        }
    }

    private func startLiveRecognizerIfNeeded(for recordingToken: UUID) async throws {
        #if canImport(FluidAudio)
        guard isLiveTranscriptionEnabled else { return }
        try Task.checkCancellation()
        guard activeRecordingSource != nil, activeRecordingToken == recordingToken else {
            throw CancellationError()
        }

        let recognizer = liveRecognizer ?? FluidAudioLiveStreamingRecognizer(
            speakerEnrollmentService: speakerEnrollmentService,
            knownSpeakerReferenceAudioProvider: knownSpeakerReferenceAudioProvider,
            preset: liveTranscriptionPreset
        )
        await recognizer.setPreset(liveTranscriptionPreset)
        await recognizer.setKnownSpeakers(knownSpeakers)
        let previewBridge = self.liveMonitorBridge
        try await recognizer.start { [weak previewBridge] preview in
            previewBridge?.setPreview(preview)
        }
        guard !Task.isCancelled,
              activeRecordingSource != nil,
              activeRecordingToken == recordingToken else {
            _ = try? await recognizer.finish()
            throw CancellationError()
        }
        self.liveRecognizer = recognizer
        previewBridge?.setRecognizer(recognizer)
        try Task.checkCancellation()
        #endif
    }

    private func stopLiveStreamingCaptureIfNeeded() async {
        previewMixer?.flushRemaining()
        liveMonitorBridge?.setMeterLevel(0.05)

        #if canImport(FluidAudio)
        // A prewarmed recognizer may still be starting. Only drain a queue with an attached consumer.
        guard let liveRecognizer = liveMonitorBridge?.currentRecognizer() else {
            self.liveRecognizer = nil
            await liveMonitorBridge?.discardRecognitionWork()
            liveMonitorBridge?.finishMonitoring()
            return
        }

        await liveMonitorBridge?.drainRecognitionWork()

        do {
            _ = try await liveRecognizer.finish()
            livePreviewFallback = nil
        } catch {
            livePreviewFallback = LiveTranscriptPreview(
                confirmedText: "",
                partialText: "",
                isFinalizing: false,
                errorMessage: "Live transcript ended with an error: \(error.localizedDescription)",
                updatedAt: Date()
            )
            liveMonitorBridge?.setPreview(livePreviewFallback)
        }
        await liveMonitorBridge?.discardRecognitionWork()
        self.liveRecognizer = nil
        #else
        await liveMonitorBridge?.discardRecognitionWork()
        #endif

        liveMonitorBridge?.finishMonitoring()
    }

    private func stopCapturePipelines() async throws {
        if let engine = microphoneEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        if let microphoneConfigurationObserver {
            NotificationCenter.default.removeObserver(microphoneConfigurationObserver)
            self.microphoneConfigurationObserver = nil
        }
        #if canImport(ScreenCaptureKit)
        if let systemCapture {
            try await systemCapture.stop()
        }
        #endif
    }

    private func cleanupPartialRecordingState(removeTemporaryFiles: Bool = true) async throws {
        activeRecordingToken = nil
        liveStartupTask?.cancel()
        liveStartupTask = nil

        try? await stopCapturePipelines()
        await stopLiveStreamingCaptureIfNeeded()

        let tempURLs = [temporaryCanonicalURL, temporaryMicrophoneURL, temporarySystemAudioURL]

        self.microphoneEngine = nil
        self.microphoneWriter = nil
        if let microphoneConfigurationObserver {
            NotificationCenter.default.removeObserver(microphoneConfigurationObserver)
            self.microphoneConfigurationObserver = nil
        }
        #if canImport(ScreenCaptureKit)
        self.systemCapture = nil
        #endif
        self.liveMonitorBridge = nil
        self.combinedMeterBox = nil
        self.previewMixer = nil
        self.startedAt = nil
        self.activeRecordingSource = nil
        self.temporaryCanonicalURL = nil
        self.temporaryMicrophoneURL = nil
        self.temporarySystemAudioURL = nil
        self.livePreviewFallback = nil

        guard removeTemporaryFiles else { return }
        for tempURL in tempURLs {
            guard let tempURL else { continue }
            let path = tempURL.path(percentEncoded: false)
            if FileManager.default.fileExists(atPath: path) {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }
    }

    private func clearActiveRecordingState() {
        self.microphoneEngine = nil
        self.microphoneWriter = nil
        if let microphoneConfigurationObserver {
            NotificationCenter.default.removeObserver(microphoneConfigurationObserver)
            self.microphoneConfigurationObserver = nil
        }
        #if canImport(ScreenCaptureKit)
        self.systemCapture = nil
        #endif
        self.liveMonitorBridge = nil
        self.combinedMeterBox = nil
        self.previewMixer = nil
        self.startedAt = nil
        self.activeRecordingSource = nil
        self.temporaryCanonicalURL = nil
        self.temporaryMicrophoneURL = nil
        self.temporarySystemAudioURL = nil
        self.livePreviewFallback = nil
    }

    private func removeTemporaryRecordingFiles(_ tempURLs: [URL?]) {
        for tempURL in tempURLs {
            guard let tempURL else { continue }
            let path = tempURL.path(percentEncoded: false)
            if FileManager.default.fileExists(atPath: path) {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }
    }

    private func moveRecordingFile(from sourceURL: URL, to destinationURL: URL) throws {
        if sourceURL.standardizedFileURL == destinationURL.standardizedFileURL {
            guard FileManager.default.fileExists(atPath: sourceURL.path) else {
                throw LorreError.recordingStopFailed("The recorded audio file is missing.")
            }
            return
        }
        try FileManager.default.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: destinationURL.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        try FileManager.default.moveItem(at: sourceURL, to: destinationURL)
    }

    private static func isScreenCapturePermissionError(_ error: Error) -> Bool {
        #if canImport(ScreenCaptureKit)
        let nsError = error as NSError
        guard nsError.domain == SCStreamErrorDomain else {
            return false
        }

        return nsError.code == -3801 || nsError.code == -3802 || nsError.code == -3818
        #else
        _ = error
        return false
        #endif
    }
}
#endif
