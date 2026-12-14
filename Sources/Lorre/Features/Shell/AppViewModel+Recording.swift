import Foundation
import SwiftUI
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#endif

extension AppViewModel {
    func showRecorderScreenTapped() {
        selectSession(nil)
    }

    func startRecordingTapped() {
        startRecording(source: selectedRecordingSource, startReason: "manual")
    }

    func startRecording(source: RecordingSource, startReason: String) {
        guard !isStartingRecording, !isRecording, !isStoppingRecording, !isGlobalDictationBusy else { return }
        let enableLiveTranscript = isLiveTranscriptionSupported && isLiveTranscriptionEnabled
        stopPlaybackAndResetState()
        banner = nil
        exportMessage = nil
        selectedSessionID = nil
        activeTranscript = nil
        isStartingRecording = true
        activeRecordingSource = source
        recorderStatusText = "Starting capture…"
        Task { [weak self] in
            guard let self else { return }
            do {
                await MainActor.run {
                    self.applyCurrentRuntimeConfiguration()
                }
                await self.pushKnownSpeakersToServices()
                await self.dependencies.recorder.setLiveTranscriptionEnabled(enableLiveTranscript)
                let now = Date()
                let fileLayout = await self.dependencies.recorder.recordingFileLayout(for: source)
                let title = "Session \(now.formatted(date: .abbreviated, time: .shortened))"
                let draft = NewSessionDraft(
                    title: title,
                    folderId: self.currentDraftFolderID(),
                    status: .recording,
                    durationSeconds: nil,
                    recordingSource: source,
                    audioFileName: fileLayout.audioFileName,
                    microphoneStemFileName: fileLayout.microphoneStemFileName,
                    systemAudioStemFileName: fileLayout.systemAudioStemFileName,
                    recordedAt: now
                )
                let session = try await self.dependencies.store.createSession(draft)
                self.recordingSession = session
                let sessionDirectory = await self.dependencies.store.sessionDirectoryURL(for: session.id)
                try await self.dependencies.recorder.startRecording(
                    RecordingRequest(source: source, liveTranscriptionEnabled: enableLiveTranscript, sessionDirectory: sessionDirectory)
                )
                await self.dependencies.metrics.log(
                    name: "record_started",
                    attributes: ["source": source.rawValue, "start_reason": startReason]
                )
                self.liveTranscriptPreview = nil
                self.isStartingRecording = false
                self.isRecording = true
                self.isStoppingRecording = false
                self.recordingElapsedSeconds = 0
                self.currentRecordingStartedAt = Date()
                self.recorderStatusText = "Recording live"
                self.startRecordingTimers()
            } catch {
                if let draft = self.recordingSession {
                    let directory = await self.dependencies.store.sessionDirectoryURL(for: draft.id)
                    let contents = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
                    if contents == ["session.json"] {
                        try? await self.dependencies.store.deleteSession(id: draft.id)
                    } else {
                        await self.markInterrupted(draft, message: error.localizedDescription)
                    }
                    self.recordingSession = nil
                    await self.reloadSessions(selectMostRecentIfNeeded: false)
                }
                if let lorreError = error as? LorreError {
                    if case .recordingSourceSelectionCancelled = lorreError {
                        self.isStartingRecording = false
                        self.activeRecordingSource = nil
                        self.recorderStatusText = "Ready to record"
                        await self.dependencies.metrics.log(
                            name: "record_source_selection_cancelled",
                            attributes: ["source": source.rawValue, "start_reason": startReason]
                        )
                        return
                    }
                }
                self.isStartingRecording = false
                self.activeRecordingSource = nil
                self.presentError(error, defaultTitle: "Could not start recording")
                await self.dependencies.metrics.log(
                    name: "record_start_failed",
                    attributes: [
                        "source": source.rawValue,
                        "start_reason": startReason,
                        "error": error.localizedDescription
                    ]
                )
            }
        }
    }

    func cancelRecordingTapped() {
        guard isRecording, !isStoppingRecording else { return }
        isStoppingRecording = true
        recorderStatusText = "Discarding recording…"
        stopRecordingTimers()

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.dependencies.recorder.cancelRecording()
                if let draft = self.recordingSession {
                    try await self.dependencies.store.deleteSession(id: draft.id)
                    self.recordingSession = nil
                }
                await self.dependencies.metrics.log(name: "record_cancelled")

                self.isRecording = false
                self.isStoppingRecording = false
                self.currentRecordingStartedAt = nil
                self.activeRecordingSource = nil
                self.liveTranscriptPreview = nil
                self.recordingElapsedSeconds = 0
                self.recorderStatusText = "Ready to record"
                self.selectedSessionID = nil
                self.activeTranscript = nil
                self.banner = AppBanner(
                    kind: .info,
                    title: "Recording cancelled",
                    message: "The in-progress session was deleted and the recording was discarded."
                )
            } catch {
                if let draft = self.recordingSession {
                    await self.markInterrupted(draft, message: error.localizedDescription)
                    self.recordingSession = nil
                }
                await self.reloadSessions(selectMostRecentIfNeeded: false)
                self.isRecording = false
                self.isStoppingRecording = false
                self.currentRecordingStartedAt = nil
                self.activeRecordingSource = nil
                self.liveTranscriptPreview = nil
                self.recordingElapsedSeconds = 0
                self.recorderStatusText = "Ready to record"
                self.presentError(error, defaultTitle: "Could not cancel recording")
                await self.dependencies.metrics.log(
                    name: "record_cancel_failed",
                    attributes: ["error": error.localizedDescription]
                )
            }
        }
    }

    func stopRecordingTapped() {
        guard isRecording, !isStoppingRecording, let recordingSession else { return }
        isStoppingRecording = true
        recorderStatusText = "Stopping capture…"
        if var preview = liveTranscriptPreview, isLiveTranscriptionEnabled {
            preview.isFinalizing = true
            liveTranscriptPreview = preview
        }
        stopRecordingTimers()

        Task { [weak self] in
            guard let self else { return }
            do {
                let source = self.activeRecordingSource ?? self.selectedRecordingSource
                let fileLayout = await self.dependencies.recorder.recordingFileLayout(for: source)
                let sessionDirectory = await self.dependencies.store.sessionDirectoryURL(for: recordingSession.id)
                let capture = try await self.dependencies.recorder.stopRecording(
                    in: sessionDirectory,
                    fileLayout: fileLayout
                )
                let session = try await self.dependencies.store.updateSession(id: recordingSession.id) { session in
                    session.status = .processing
                    session.durationSeconds = capture.durationSeconds
                    session.recordedAt = capture.endedAt
                    session.updatedAt = Date()
                }
                await self.dependencies.metrics.log(
                    name: "record_stopped",
                    sessionId: session.id,
                    attributes: [
                        "source": session.recordingSource.rawValue,
                        "duration_seconds": String(format: "%.2f", capture.durationSeconds)
                    ]
                )

                self.isRecording = false
                self.isStoppingRecording = false
                self.currentRecordingStartedAt = nil
                self.activeRecordingSource = nil
                self.liveTranscriptPreview = nil
                self.recordingSession = nil
                self.recorderStatusText = "Processing recording"
                await self.reloadSessions(selectMostRecentIfNeeded: false)
                self.selectedSessionID = session.id
                await self.loadTranscriptForSelectedSession()
                self.launchProcessing(for: session.id)
            } catch {
                await self.markInterrupted(recordingSession, message: error.localizedDescription)
                self.recordingSession = nil
                await self.reloadSessions(selectMostRecentIfNeeded: false)
                self.selectedSessionID = recordingSession.id
                self.isRecording = false
                self.isStoppingRecording = false
                self.currentRecordingStartedAt = nil
                self.activeRecordingSource = nil
                self.liveTranscriptPreview = nil
                self.recorderStatusText = "Ready to record"
                self.presentError(error, defaultTitle: "Could not stop recording")
                await self.dependencies.metrics.log(
                    name: "record_stop_failed",
                    attributes: [
                        "source": self.selectedRecordingSource.rawValue,
                        "error": error.localizedDescription
                    ]
                )
            }
        }
    }

    func importAudioPickerCompleted(_ result: Result<URL, Error>) {
        switch result {
        case let .success(url):
            importAudioFile(at: url)
        case let .failure(error):
            let nsError = error as NSError
            if nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError {
                Task { [dependencies] in
                    await dependencies.metrics.log(name: "audio_import_cancelled")
                }
                return
            }
            presentError(error, defaultTitle: "Import failed")
            Task { [dependencies] in
                await dependencies.metrics.log(
                    name: "audio_import_picker_failed",
                    attributes: ["error": error.localizedDescription]
                )
            }
        }
    }

    func importAudioFile(at sourceURL: URL) {
        guard !isRecording, !isStoppingRecording, !isGlobalDictationBusy else { return }

        banner = nil
        exportMessage = nil
        recorderStatusText = "Importing audio…"
        applyCurrentRuntimeConfiguration()

        Task { [weak self] in
            guard let self else { return }
            var createdSessionID: UUID?
            await self.dependencies.metrics.log(
                name: "audio_import_started",
                attributes: ["file": sourceURL.lastPathComponent]
            )

            let hasScopedAccess = sourceURL.startAccessingSecurityScopedResource()
            defer {
                if hasScopedAccess {
                    sourceURL.stopAccessingSecurityScopedResource()
                }
            }

            do {
                let fileValues = try? sourceURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                let recordedAt = fileValues?.contentModificationDate ?? Date()
                let extensionComponent = normalizedImportedAudioExtension(from: sourceURL)
                let title = importedSessionTitle(from: sourceURL)

                let draft = NewSessionDraft(
                    title: title,
                    folderId: self.currentDraftFolderID(),
                    status: .processing,
                    durationSeconds: nil,
                    recordingSource: .microphone,
                    audioFileName: "audio.\(extensionComponent)",
                    microphoneStemFileName: nil,
                    systemAudioStemFileName: nil,
                    recordedAt: recordedAt
                )
                var session = try await self.dependencies.store.createSession(draft)
                createdSessionID = session.id

                let sessionDirectory = await self.dependencies.store.sessionDirectoryURL(for: session.id)
                let destinationURL = sessionDirectory.appendingPathComponent(session.audioFileName)

                try self.copyImportedAudio(from: sourceURL, to: destinationURL)

                session = try await self.dependencies.store.updateSession(id: session.id) { session in
                    session.updatedAt = Date()
                }

                await MainActor.run {
                    self.recorderStatusText = "Processing imported audio"
                    self.banner = AppBanner(
                        kind: .success,
                        title: "Audio imported",
                        message: "\(sourceURL.lastPathComponent) was added as a local session."
                    )
                }

                await self.dependencies.metrics.log(
                    name: "audio_import_succeeded",
                    sessionId: session.id,
                    attributes: [
                        "file": sourceURL.lastPathComponent,
                        "extension": extensionComponent
                    ]
                )

                await self.reloadSessions(selectMostRecentIfNeeded: false)
                await MainActor.run {
                    self.selectedSessionID = session.id
                }
                await self.loadTranscriptForSelectedSession()
                self.launchProcessing(for: session.id)
            } catch {
                if let createdSessionID {
                    try? await self.dependencies.store.deleteSession(id: createdSessionID)
                    await self.reloadSessions(selectMostRecentIfNeeded: false)
                }
                await MainActor.run {
                    self.recorderStatusText = "Ready to record"
                    self.presentError(error, defaultTitle: "Import failed")
                }
                await self.dependencies.metrics.log(
                    name: "audio_import_failed",
                    attributes: [
                        "file": sourceURL.lastPathComponent,
                        "error": error.localizedDescription
                    ]
                )
            }
        }
    }

    func startRecordingTimers() {
        stopRecordingTimers()

        recordingClockTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await MainActor.run {
                    if let started = self.currentRecordingStartedAt {
                        let roundedSeconds = Double(Int(Date().timeIntervalSince(started)))
                        if self.recordingElapsedSeconds != roundedSeconds {
                            self.recordingElapsedSeconds = roundedSeconds
                        }
                    }
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }

        liveMeterTask = Task { [weak self] in
            guard let self else { return }
            if let monitorStream = await self.dependencies.recorder.makeLiveMonitorStream() {
                for await event in monitorStream {
                    if Task.isCancelled { return }
                    await MainActor.run {
                        if let next = event.meterLevel {
                            var samples = self.liveMeterSamples
                            samples.append(next)
                            if samples.count > 28 {
                                samples.removeFirst(samples.count - 28)
                            }
                            self.liveMeterSamples = samples
                        }

                        if self.isLiveTranscriptionEnabled {
                            if let preview = event.preview, self.liveTranscriptPreview != preview {
                                self.liveTranscriptPreview = preview
                            }
                        } else if self.liveTranscriptPreview != nil {
                            self.liveTranscriptPreview = nil
                        }
                    }
                }
                return
            }

            while !Task.isCancelled {
                let next = await self.dependencies.recorder.currentMeterLevel()
                let livePreview = await self.dependencies.recorder.currentLiveTranscriptPreview()
                await MainActor.run {
                    var samples = self.liveMeterSamples
                    samples.append(next)
                    if samples.count > 28 {
                        samples.removeFirst(samples.count - 28)
                    }
                    self.liveMeterSamples = samples
                    if self.isLiveTranscriptionEnabled {
                        if self.liveTranscriptPreview != livePreview {
                            self.liveTranscriptPreview = livePreview
                        }
                    } else if self.liveTranscriptPreview != nil {
                        self.liveTranscriptPreview = nil
                    }
                }
                try? await Task.sleep(for: .milliseconds(85))
            }
        }
    }

    func stopRecordingTimers() {
        recordingClockTask?.cancel()
        recordingClockTask = nil
        liveMeterTask?.cancel()
        liveMeterTask = nil
    }

    func importedSessionTitle(from sourceURL: URL) -> String {
        let base = sourceURL.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty {
            return "Imported \(Date().formatted(date: .abbreviated, time: .shortened))"
        }
        return base
    }

    func currentDraftFolderID() -> String? {
        guard let selectedFolderID else { return nil }
        if selectedFolderID == Self.unfiledFolderSelectionID {
            return nil
        }
        return folders.contains(where: { $0.id == selectedFolderID }) ? selectedFolderID : nil
    }

    func normalizedImportedAudioExtension(from sourceURL: URL) -> String {
        let ext = sourceURL.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let allowed = CharacterSet.alphanumerics
        let sanitized = String(ext.unicodeScalars.filter { allowed.contains($0) })
        return sanitized.isEmpty ? "m4a" : sanitized
    }

    func copyImportedAudio(from sourceURL: URL, to destinationURL: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        if fileManager.fileExists(atPath: destinationURL.path(percentEncoded: false)) {
            try fileManager.removeItem(at: destinationURL)
        }

        do {
            try fileManager.copyItem(at: sourceURL, to: destinationURL)
        } catch {
            throw LorreError.importFailed(error.localizedDescription)
        }
    }

    func refreshLiveTranscriptionSupport(for source: RecordingSource) async {
        let supported = await dependencies.recorder.supportsLiveTranscription(for: source)
        await MainActor.run {
            self.isLiveTranscriptionSupported = supported
        }
    }
}
