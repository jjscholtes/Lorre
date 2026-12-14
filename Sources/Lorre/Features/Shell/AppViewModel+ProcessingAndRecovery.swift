import Foundation
import SwiftUI
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#endif

extension AppViewModel {
    func prepareModelsTapped() {
        guard modelPreparationState != .preparing else { return }

        modelPreparationState = .preparing
        modelPreparationStatusLine = "Preparing models"
        modelPreparationDetailLine = "Downloading and warming ASR, VAD, speaker enrollment, and live preview models if needed…"
        modelPreparationProgress = 0.02

        Task { [weak self] in
            guard let self else { return }
            await self.dependencies.metrics.log(name: "models_prepare_started")

            do {
                await MainActor.run {
                    self.applyCurrentRuntimeConfiguration()
                }
                await self.pushProcessingConfigurationIfIdle()
                await self.pushKnownSpeakersToServices()
                let includeDiarization = await MainActor.run { self.isSpeakerDiarizationEnabled }
                try await self.dependencies.processingCoordinator.prepareModels(includeDiarization: includeDiarization) { [weak self] update in
                    guard let self else { return }
                    await MainActor.run {
                        self.modelPreparationState = .preparing
                        self.modelPreparationStatusLine = update.label
                        self.modelPreparationDetailLine = update.detail ?? self.fluidAudioStatus
                        self.modelPreparationProgress = min(0.78, (update.fraction ?? 0) * 0.78)
                    }
                }

                if self.supportsAdvancedFluidAudioFeatures {
                    try await self.dependencies.speakerEnrollment.ensureModelsReady { [weak self] update in
                        guard let self else { return }
                        await MainActor.run {
                            self.modelPreparationState = .preparing
                            self.modelPreparationStatusLine = update.label
                            self.modelPreparationDetailLine = update.detail ?? self.fluidAudioStatus
                            self.modelPreparationProgress = 0.78 + ((update.fraction ?? 0) * 0.12)
                        }
                    }
                } else {
                    await MainActor.run {
                        self.modelPreparationProgress = max(self.modelPreparationProgress ?? 0.0, 0.90)
                    }
                }

                if await MainActor.run(body: { self.isLiveTranscriptionSupported }) {
                    await MainActor.run {
                        self.modelPreparationState = .preparing
                        self.modelPreparationStatusLine = "Warming live transcription"
                        self.modelPreparationDetailLine = "Preparing \(self.liveTranscriptionPreset.label) streaming models for fast recorder startup…"
                        self.modelPreparationProgress = max(self.modelPreparationProgress ?? 0.0, 0.90)
                    }
                    try await self.dependencies.recorder.prepareLiveTranscriptionEngine { [weak self] update in
                        guard let self else { return }
                        await MainActor.run {
                            self.modelPreparationState = .preparing
                            self.modelPreparationStatusLine = update.label
                            self.modelPreparationDetailLine = update.detail ?? self.fluidAudioStatus
                            self.modelPreparationProgress = 0.90 + ((update.fraction ?? 0) * 0.10)
                        }
                    }
                }

                let snapshot = self.makeModelPreparationSnapshot(preparedAt: Date())
                do {
                    _ = try await self.dependencies.settings.recordModelPreparation(snapshot)
                } catch {
                    await self.dependencies.metrics.log(
                        name: "models_prepare_settings_write_failed",
                        attributes: ["error": error.localizedDescription]
                    )
                }

                await MainActor.run {
                    self.applyModelPreparationReadyState(snapshot: snapshot)
                    self.banner = AppBanner(
                        kind: .success,
                        title: "Models ready",
                        message: "FluidAudio models are prepared and ready for local transcription."
                    )
                }
                await self.dependencies.metrics.log(name: "models_prepare_succeeded")
            } catch {
                await MainActor.run {
                    self.modelPreparationState = .error(error.localizedDescription)
                    self.modelPreparationStatusLine = "Model preparation failed"
                    self.modelPreparationDetailLine = error.localizedDescription
                    self.modelPreparationProgress = nil
                    self.presentError(error, defaultTitle: "Model preparation failed")
                }
                await self.dependencies.metrics.log(
                    name: "models_prepare_failed",
                    attributes: ["error": error.localizedDescription]
                )
            }
        }
    }

    func retryProcessingSelectedSession() {
        guard let session = selectedSession else { return }
        retryProcessing(session.id)
    }

    func retryProcessing(_ sessionID: UUID) {
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        guard canPerformSessionAction(.retryProcessing, for: session) else {
            let reason = sessionActionState(.retryProcessing, for: session).disabledReason ?? "This session cannot be retried."
            banner = AppBanner(kind: .error, title: "Retry unavailable", message: reason)
            return
        }
        launchProcessing(for: session.id)
    }

    /// Processes a finished session again with the current model settings.
    /// The existing transcript, including manual edits, is copied to the session's
    /// transcript history first so a newer model never silently replaces it.
    func retranscribe(_ sessionID: UUID) {
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        guard canPerformSessionAction(.retranscribe, for: session) else {
            let reason = sessionActionState(.retranscribe, for: session).disabledReason ?? "This session cannot be re-transcribed."
            banner = AppBanner(kind: .error, title: "Re-transcribe unavailable", message: reason)
            return
        }

        Task { [weak self] in
            guard let self else { return }
            await self.transcriptPersistenceQueue.waitForPendingSaves(sessionID: sessionID)
            let directory = await self.dependencies.store.sessionDirectoryURL(for: sessionID)
            guard RecordingRecovery.hasSource(for: session, in: directory) else {
                self.banner = AppBanner(kind: .error, title: "Re-transcribe unavailable", message: "Source audio is missing. Inspect the session files.")
                return
            }
            do {
                let archived = try TranscriptHistory.archiveCurrentTranscript(in: directory)
                await self.dependencies.metrics.log(
                    name: "retranscribe_started",
                    sessionId: sessionID,
                    attributes: [
                        "mode": self.batchTranscriptionConfiguration.mode.rawValue,
                        "archived_previous": archived == nil ? "false" : "true"
                    ]
                )
            } catch {
                self.presentError(error, defaultTitle: "Could not save the current transcript version")
                return
            }
            guard let current = self.sessions.first(where: { $0.id == sessionID }),
                  self.canPerformSessionAction(.retranscribe, for: current) else { return }
            self.launchProcessing(for: sessionID)
        }
    }

    func reclusterSpeakers(_ sessionID: UUID, expectedSpeakers: DiarizationSpeakerCountHint) {
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        guard session.status == .ready, session.hasRetainedAudio else {
            banner = AppBanner(
                kind: .error,
                title: "Re-cluster unavailable",
                message: "Fast speaker re-clustering requires a finished session with retained audio."
            )
            return
        }

        let normalizedHint = expectedSpeakers.normalized()
        Task { [weak self, processingGate] in
            guard let self else { return }
            do {
                try await processingGate.acquire()
            } catch {
                return
            }
            defer { Task { await processingGate.release() } }

            await self.transcriptPersistenceQueue.waitForPendingSaves(sessionID: sessionID)
            let directory = await self.dependencies.store.sessionDirectoryURL(for: sessionID)
            guard let audioURL = try? SafeSessionFileResolver.fileURL(named: session.audioFileName, in: directory),
                  let currentTranscript = try? await self.dependencies.store.loadTranscript(sessionId: sessionID) else {
                self.banner = AppBanner(
                    kind: .error,
                    title: "Re-cluster unavailable",
                    message: "Could not locate audio or transcript for this session."
                )
                return
            }

            let canFast = await self.dependencies.diarization.canFastRecluster(audioURL: audioURL)
            guard canFast else {
                self.banner = AppBanner(
                    kind: .info,
                    title: "Cached speaker features unavailable",
                    message: "Run Re-transcribe with Offline VBx once to generate cached speaker features for instant re-clustering."
                )
                return
            }

            do {
                _ = try TranscriptHistory.archiveCurrentTranscript(in: directory)
                await self.dependencies.diarization.setKnownSpeakers(self.knownSpeakers)
                let rawDiarization = try await self.dependencies.diarization.recluster(
                    audioURL: audioURL,
                    expectedSpeakers: normalizedHint,
                    onProgress: nil
                )
                let adjusted = rawDiarization?.applyingSpeakerCountHint(normalizedHint)
                guard let adjusted, !adjusted.spans.isEmpty else {
                    self.banner = AppBanner(
                        kind: .info,
                        title: "No speaker changes",
                        message: "Re-clustering did not find any speaker spans to apply."
                    )
                    return
                }

                let updatedTranscript = TranscriptAssembler.reapplyingSpeakers(
                    to: currentTranscript,
                    diarization: adjusted
                )
                try await self.dependencies.store.saveTranscript(updatedTranscript)
                await self.dependencies.metrics.log(
                    name: "speakers_reclustered",
                    sessionId: sessionID,
                    attributes: [
                        "hint": normalizedHint.detailLabel,
                        "speaker_count": String(updatedTranscript.speakers.count)
                    ]
                )
                if self.selectedSessionID == sessionID {
                    self.activeTranscript = updatedTranscript
                }
                self.refreshTranscriptSearch()
                self.banner = AppBanner(
                    kind: .info,
                    title: "Speakers updated (\(normalizedHint.detailLabel))",
                    message: "Re-clustered into \(updatedTranscript.speakers.count) speaker\(updatedTranscript.speakers.count == 1 ? "" : "s") without re-transcribing."
                )
            } catch {
                self.presentError(error, defaultTitle: "Could not re-cluster speakers")
            }
        }
    }

    func processingSummary(for session: SessionManifest) -> ProcessingSummary {
        processingProgressSnapshots[session.id] ?? session.processing
    }

    func launchProcessing(for sessionID: UUID) {
        currentProcessingTasks[sessionID]?.cancel()
        markSessionProcessingLocally(sessionID: sessionID)
        let taskToken = UUID()
        currentProcessingTaskTokens[sessionID] = taskToken
        currentProcessingTasks[sessionID] = Task { [weak self, processingGate] in
            // One job at a time: the services are shared, so a second job would
            // overwrite this job's configuration and compete for the Neural Engine.
            // Until the gate opens the session keeps showing "Queued".
            do {
                try await processingGate.acquire()
            } catch {
                // Cancelled while queued (deleted or restarted). Tidy up only if
                // nothing replaced this task in the meantime.
                guard let self, self.currentProcessingTaskTokens[sessionID] == taskToken else { return }
                self.currentProcessingTasks[sessionID] = nil
                self.currentProcessingTaskTokens[sessionID] = nil
                await self.reloadSessions(selectMostRecentIfNeeded: false)
                return
            }
            guard let self else {
                await processingGate.release()
                return
            }
            self.activeProcessingJobCount += 1
            defer {
                self.activeProcessingJobCount -= 1
                Task { await processingGate.release() }
            }
            do {
                try Task.checkCancellation()
                await MainActor.run {
                    self.applyCurrentRuntimeConfiguration()
                }
                // Settings changed while this job waited reach the services now,
                // and stay fixed until the job finishes.
                await self.pushProcessingConfigurationToServices()
                let deleteAudioAfterTranscription = self.isDeleteAudioAfterTranscriptionEnabled
                let enableEchoCancellation = self.isEchoCancellationEnabled
                let transcript = try await self.dependencies.processingCoordinator.process(
                    sessionId: sessionID,
                    enableDiarization: self.isSpeakerDiarizationEnabled,
                    diarizationExpectedSpeakers: self.diarizationExpectedSpeakerCountHint,
                    exportDiarizationDebugArtifact: self.isDiarizationDebugExportEnabled,
                    deleteAudioAfterTranscription: deleteAudioAfterTranscription,
                    enableEchoCancellation: enableEchoCancellation,
                    onProgress: { [weak self] update in
                        guard let self else { return }
                        await MainActor.run {
                            if self.selectedSessionID == sessionID {
                                self.recorderStatusText = update.label
                            }
                            self.applyProcessingProgressLocally(sessionID: sessionID, update: update)
                        }
                        if update.label.lowercased().contains("draft transcript ready") || update.phase == .diarizing {
                            await self.loadProcessingTranscriptPreviewIfAvailable(sessionID: sessionID)
                        }
                    }
                )

                await MainActor.run {
                    if self.selectedSessionID == sessionID {
                        self.activeTranscript = transcript
                        self.exportMessage = nil
                    }
                }
                _ = await self.exportMarkdownAutomaticallyIfNeeded(sessionID: sessionID, transcript: transcript)
                await self.dependencies.metrics.log(
                    name: "processing_succeeded",
                    sessionId: sessionID,
                    attributes: [
                        "segments": "\(transcript.segments.count)",
                        "audio_retained": deleteAudioAfterTranscription ? "false" : "true"
                    ]
                )
                await self.reloadSessions(selectMostRecentIfNeeded: false)
                await MainActor.run {
                    if self.selectedSessionID == sessionID {
                        self.startWaveformLoading(for: self.selectedSession)
                    }
                }
            } catch is CancellationError {
                let isCurrentTask = await MainActor.run {
                    self.currentProcessingTaskTokens[sessionID] == taskToken
                }
                guard isCurrentTask else { return }
                await self.reloadSessions(selectMostRecentIfNeeded: false)
            } catch {
                let isCurrentTask = await MainActor.run {
                    self.currentProcessingTaskTokens[sessionID] == taskToken
                }
                guard isCurrentTask else { return }
                await MainActor.run {
                    self.presentError(error, defaultTitle: "Processing failed")
                }
                await self.dependencies.metrics.log(
                    name: "processing_failed",
                    sessionId: sessionID,
                    attributes: ["error": error.localizedDescription]
                )
                await self.reloadSessions(selectMostRecentIfNeeded: false)
                await MainActor.run {
                    if self.selectedSessionID == sessionID {
                        self.startWaveformLoading(for: self.selectedSession)
                    }
                }
            }

            await MainActor.run {
                guard self.currentProcessingTaskTokens[sessionID] == taskToken else { return }
                self.currentProcessingTasks[sessionID] = nil
                self.currentProcessingTaskTokens[sessionID] = nil
            }
        }
    }

    func loadTranscriptForSelectedSession() async {
        guard let session = selectedSession else {
            activeTranscript = nil
            return
        }
        let requestedSessionID = session.id
        do {
            let transcript = try await dependencies.store.loadTranscript(sessionId: requestedSessionID)
            guard selectedSessionID == requestedSessionID else { return }
            activeTranscript = transcript?.sessionId == requestedSessionID ? transcript : nil
        } catch {
            guard selectedSessionID == requestedSessionID else { return }
            activeTranscript = nil
            presentError(error, defaultTitle: "Could not load transcript")
        }
    }

    func loadProcessingTranscriptPreviewIfAvailable(sessionID: UUID) async {
        guard selectedSessionID == sessionID else { return }
        guard let session = selectedSession, session.id == sessionID, session.status == .processing else { return }
        do {
            if let transcript = try await dependencies.store.loadTranscript(sessionId: sessionID),
               transcript.sessionId == sessionID,
               selectedSessionID == sessionID {
                activeTranscript = transcript
            }
        } catch {
            // Draft transcript is optional during processing; ignore missing/partial writes here.
        }
    }

    func recoverInterruptedSessions() async {
        do {
            for session in try await dependencies.store.loadSessions() {
                guard session.id != recordingSession?.id, currentProcessingTasks[session.id] == nil else { continue }
                switch session.status {
                case .processing, .recording:
                    await markInterrupted(session, message: "Lorre closed before this session finished.")
                case .error:
                    await checkRecoveryAudio(session)
                default:
                    break
                }
            }
        } catch {
            presentError(error, defaultTitle: "Could not check interrupted sessions")
        }
    }

    func checkRecoveryAudio(_ session: SessionManifest) async {
        let directory = await dependencies.store.sessionDirectoryURL(for: session.id)
        if RecordingRecovery.hasSource(for: session, in: directory) {
            missingRecoveryAudio.remove(session.id)
        } else {
            missingRecoveryAudio.insert(session.id)
        }
    }

    func markInterrupted(_ session: SessionManifest, message: String) async {
        await checkRecoveryAudio(session)
        let guidance = missingRecoveryAudio.contains(session.id)
            ? "Inspect the session folder for partial recordings."
            : "Use Retry Processing to recover the recording."
        do {
            _ = try await dependencies.store.updateSession(id: session.id) {
                $0.status = .error
                $0.lastErrorMessage = "\(message) \(guidance)"
                $0.processing.progressLabel = "Interrupted"
                $0.updatedAt = Date()
            }
        } catch {
            presentError(error, defaultTitle: "Could not save recovery status")
        }
    }

    func applyProcessingProgressLocally(sessionID: UUID, update: ProcessingUpdate) {
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        let now = Date()
        let previous = processingProgressSnapshots[sessionID] ?? session.processing
        processingProgressSnapshots[sessionID] = ProcessingSummary(
            queuedAt: previous.queuedAt ?? now,
            startedAt: previous.startedAt ?? now,
            completedAt: nil,
            progressPhase: update.phase,
            progressLabel: update.label,
            progressFraction: update.fraction ?? previous.progressFraction
        )
    }

    func markSessionProcessingLocally(sessionID: UUID) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        let now = Date()
        var session = sessions[index]
        let previous = processingProgressSnapshots[sessionID] ?? session.processing
        let summary = ProcessingSummary(
            queuedAt: previous.queuedAt ?? now,
            startedAt: previous.startedAt,
            completedAt: nil,
            progressPhase: .preparing,
            progressLabel: "Queued",
            progressFraction: 0
        )
        session.status = .processing
        session.lastErrorMessage = nil
        session.processing = summary
        session.updatedAt = now
        sessions[index] = session
        processingProgressSnapshots[sessionID] = summary
        if selectedSessionID == sessionID {
            activeTranscript = nil
        }
    }

    func restoreModelPreparationStateFromSettings() async {
        do {
            let settings = try await dependencies.settings.load()
            let restoredRecordingSource = settings.selectedRecordingSource
            let restoredLiveSupported = await dependencies.recorder.supportsLiveTranscription(for: restoredRecordingSource)
            let restoredLiveEnabled = settings.isLiveTranscriptionEnabled && restoredLiveSupported
            let restoredVocabularyBoosting = settings.vocabularyBoosting
            let restoredBatchTranscription = settings.batchTranscription.normalized
            let restoredLivePreset = settings.liveTranscriptionPreset
            let restoredModelRegistry = (try? settings.modelRegistryConfiguration.validatedForModelDownloads())
                ?? ModelRegistryConfiguration()
            let restoredDiarizationEngine = settings.diarizationEngine
            let restoredAutomaticMarkdownExport = settings.automaticMarkdownExport
            let restoredCallWatcher = settings.callWatcher
            let restoredGlobalDictation = settings.globalDictation
            FluidAudioRuntimeConfiguration.apply(modelRegistry: restoredModelRegistry)
            await dependencies.diarization.setDiarizationEngine(restoredDiarizationEngine)
            await dependencies.transcription.setBatchTranscriptionConfiguration(restoredBatchTranscription)
            await dependencies.recorder.setLiveTranscriptionPreset(restoredLivePreset)
            await dependencies.recorder.setLiveTranscriptionEnabled(restoredLiveEnabled)
            await dependencies.transcription.setVocabularyBoostingConfiguration(restoredVocabularyBoosting)
            await MainActor.run {
                self.modelRegistryCustomBaseURL = restoredModelRegistry.normalizedBaseURL ?? ""
                self.selectedRecordingSource = restoredRecordingSource
                self.isLiveTranscriptionSupported = restoredLiveSupported
                self.isSpeakerDiarizationEnabled = settings.isSpeakerDiarizationEnabled
                self.diarizationEngine = restoredDiarizationEngine
                self.diarizationExpectedSpeakerCountHint = settings.diarizationExpectedSpeakerCountHint.normalized()
                self.isDiarizationDebugExportEnabled = settings.isDiarizationDebugExportEnabled
                self.isVocabularyBoostingEnabled = restoredVocabularyBoosting.isEnabled
                self.customVocabularySimpleFormatTerms = restoredVocabularyBoosting.simpleFormatTerms
                self.batchTranscriptionConfiguration = restoredBatchTranscription
                self.liveTranscriptionPreset = restoredLivePreset
                self.isLiveTranscriptionEnabled = restoredLiveEnabled
                self.isDeleteAudioAfterTranscriptionEnabled = settings.isDeleteAudioAfterTranscriptionEnabled
                self.isEchoCancellationEnabled = settings.isEchoCancellationEnabled
                self.isTranscriptConfidenceVisible = settings.isTranscriptConfidenceVisible
                self.automaticMarkdownExportConfiguration = restoredAutomaticMarkdownExport
                self.automaticMarkdownExportFileNameTemplate = restoredAutomaticMarkdownExport.fileNameTemplate
                self.callWatcherConfiguration = restoredCallWatcher
                self.callWatcherStatusLine = restoredCallWatcher.isEnabled ? "Listening for calls…" : "Off"
                self.globalDictationConfiguration = restoredGlobalDictation
                if let snapshot = settings.modelPreparation {
                    self.applyModelPreparationReadyState(snapshot: snapshot)
                }
                let restoredViewFilters = Set(
                    settings.sidebarExpandedViewFilterIDs.compactMap(ShelfFilter.init(rawValue:))
                )
                self.expandedViewFilters = restoredViewFilters.isEmpty ? [.all] : restoredViewFilters

                let restoredFolderIDs = Set(settings.sidebarExpandedFolderIDs)
                self.expandedFolderIDs = restoredFolderIDs.isEmpty
                    ? [Self.unfiledFolderSelectionID]
                    : restoredFolderIDs
            }
        } catch {
            await dependencies.metrics.log(
                name: "settings_load_failed",
                attributes: ["error": error.localizedDescription]
            )
        }
    }

    func applyModelPreparationReadyState(snapshot: ModelPreparationSnapshot) {
        modelPreparationState = .ready
        modelPreparationStatusLine = "Models ready"
        modelPreparationDetailLine = formattedModelPreparationDetail(snapshot)
        modelPreparationProgress = 1.0
        modelPreparationLastPreparedAt = snapshot.preparedAt
    }

    func makeModelPreparationSnapshot(preparedAt: Date) -> ModelPreparationSnapshot {
        ModelPreparationSnapshot(
            preparedAt: preparedAt,
            runtimeStatusSummary: dependencies.fluidAudioStatus,
            componentVersionsSummary: dependencies.modelPreparationComponentsSummary
        )
    }

    func formattedModelPreparationDetail(_ snapshot: ModelPreparationSnapshot) -> String {
        let timestamp = snapshot.preparedAt.formatted(date: .abbreviated, time: .shortened)
        return "Last prepared \(timestamp) • \(snapshot.componentVersionsSummary)"
    }
}
