import Foundation
import SwiftUI
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#endif

extension AppViewModel {
    var activeQuickProfile: SettingsQuickProfile? {
        if selectedRecordingSource == .microphoneAndSystemAudio,
           batchTranscriptionConfiguration.mode == .parakeetUltra,
           batchTranscriptionConfiguration.languageCode == "nl",
           liveTranscriptionPreset == .dutchUnified,
           isSpeakerDiarizationEnabled,
           diarizationEngine == .offlineVbx,
           isEchoCancellationEnabled,
           callWatcherConfiguration.isEnabled,
           !isDeleteAudioAfterTranscriptionEnabled {
            return .teamsCallNL
        }
        if selectedRecordingSource == .microphoneAndSystemAudio,
           batchTranscriptionConfiguration.mode == .parakeetUltra,
           batchTranscriptionConfiguration.languageCode == "en",
           liveTranscriptionPreset == .balanced,
           isSpeakerDiarizationEnabled,
           diarizationEngine == .offlineVbx,
           isEchoCancellationEnabled,
           callWatcherConfiguration.isEnabled,
           !isDeleteAudioAfterTranscriptionEnabled {
            return .teamsCallEN
        }
        if selectedRecordingSource == .microphone,
           batchTranscriptionConfiguration.mode == .parakeetUltra,
           batchTranscriptionConfiguration.languageCode == "nl",
           liveTranscriptionPreset == .dutchUnified,
           isSpeakerDiarizationEnabled,
           diarizationEngine == .offlineVbx,
           !isEchoCancellationEnabled,
           !isDeleteAudioAfterTranscriptionEnabled {
            return .dutchConversation
        }
        if selectedRecordingSource == .microphone,
           batchTranscriptionConfiguration.mode == .parakeetUltra,
           batchTranscriptionConfiguration.languageCode == "en",
           liveTranscriptionPreset == .balanced,
           isSpeakerDiarizationEnabled,
           diarizationEngine == .offlineVbx,
           !isEchoCancellationEnabled,
           !isDeleteAudioAfterTranscriptionEnabled {
            return .englishInterview
        }
        if selectedRecordingSource == .microphone,
           batchTranscriptionConfiguration.mode == .parakeetV3,
           !isSpeakerDiarizationEnabled,
           globalDictationConfiguration.isEnabled,
           !isDeleteAudioAfterTranscriptionEnabled {
            return .quickDictation
        }
        if batchTranscriptionConfiguration.mode == .parakeetV3,
           !isSpeakerDiarizationEnabled,
           isDeleteAudioAfterTranscriptionEnabled {
            return .privacyLight
        }
        return nil
    }

    func applyQuickProfile(_ profile: SettingsQuickProfile) {
        let concurrency = batchTranscriptionConfiguration.parallelChunkConcurrency
        let cohereMode = batchTranscriptionConfiguration.cohereTranscriptMode
        let canChangeSource = !isRecording && !isStartingRecording && !isStoppingRecording

        let nextSource: RecordingSource?
        let nextBatch: BatchTranscriptionConfiguration
        let nextLivePreset: LiveTranscriptionPreset?
        let nextDiarizationEnabled: Bool
        let nextDiarizationEngine: DiarizationEngine
        let nextEchoCancellation: Bool
        let nextDeleteAudio: Bool
        let nextCallWatcher: CallWatcherConfiguration?
        let nextGlobalDictation: GlobalDictationConfiguration?

        switch profile {
        case .teamsCallNL:
            nextSource = canChangeSource ? .microphoneAndSystemAudio : nil
            nextBatch = BatchTranscriptionConfiguration(
                mode: .parakeetUltra,
                languageCode: "nl",
                parallelChunkConcurrency: concurrency,
                cohereTranscriptMode: cohereMode
            )
            nextLivePreset = isLiveEngineSelectionLocked ? nil : .dutchUnified
            nextDiarizationEnabled = true
            nextDiarizationEngine = .offlineVbx
            nextEchoCancellation = true
            nextDeleteAudio = false
            nextCallWatcher = CallWatcherConfiguration(
                isEnabled: true,
                defaultRecordingSource: .microphoneAndSystemAudio,
                cooldownSeconds: callWatcherConfiguration.cooldownSeconds
            )
            nextGlobalDictation = nil
        case .teamsCallEN:
            nextSource = canChangeSource ? .microphoneAndSystemAudio : nil
            nextBatch = BatchTranscriptionConfiguration(
                mode: .parakeetUltra,
                languageCode: "en",
                parallelChunkConcurrency: concurrency,
                cohereTranscriptMode: cohereMode
            )
            nextLivePreset = isLiveEngineSelectionLocked ? nil : .balanced
            nextDiarizationEnabled = true
            nextDiarizationEngine = .offlineVbx
            nextEchoCancellation = true
            nextDeleteAudio = false
            nextCallWatcher = CallWatcherConfiguration(
                isEnabled: true,
                defaultRecordingSource: .microphoneAndSystemAudio,
                cooldownSeconds: callWatcherConfiguration.cooldownSeconds
            )
            nextGlobalDictation = nil
        case .dutchConversation:
            nextSource = canChangeSource ? .microphone : nil
            nextBatch = BatchTranscriptionConfiguration(
                mode: .parakeetUltra,
                languageCode: "nl",
                parallelChunkConcurrency: concurrency,
                cohereTranscriptMode: cohereMode
            )
            nextLivePreset = isLiveEngineSelectionLocked ? nil : .dutchUnified
            nextDiarizationEnabled = true
            nextDiarizationEngine = .offlineVbx
            nextEchoCancellation = false
            nextDeleteAudio = false
            nextCallWatcher = nil
            nextGlobalDictation = nil
        case .englishInterview:
            nextSource = canChangeSource ? .microphone : nil
            nextBatch = BatchTranscriptionConfiguration(
                mode: .parakeetUltra,
                languageCode: "en",
                parallelChunkConcurrency: concurrency,
                cohereTranscriptMode: cohereMode
            )
            nextLivePreset = isLiveEngineSelectionLocked ? nil : .balanced
            nextDiarizationEnabled = true
            nextDiarizationEngine = .offlineVbx
            nextEchoCancellation = false
            nextDeleteAudio = false
            nextCallWatcher = nil
            nextGlobalDictation = nil
        case .quickDictation:
            nextSource = canChangeSource ? .microphone : nil
            nextBatch = BatchTranscriptionConfiguration(
                mode: .parakeetV3,
                languageCode: batchTranscriptionConfiguration.languageCode,
                parallelChunkConcurrency: concurrency,
                cohereTranscriptMode: cohereMode
            )
            nextLivePreset = nil
            nextDiarizationEnabled = false
            nextDiarizationEngine = diarizationEngine
            nextEchoCancellation = false
            nextDeleteAudio = false
            nextCallWatcher = nil
            nextGlobalDictation = GlobalDictationConfiguration(
                isEnabled: true,
                shortcut: globalDictationConfiguration.shortcut
            )
        case .privacyLight:
            nextSource = nil
            nextBatch = BatchTranscriptionConfiguration(
                mode: .parakeetV3,
                languageCode: batchTranscriptionConfiguration.languageCode,
                parallelChunkConcurrency: concurrency,
                cohereTranscriptMode: cohereMode
            )
            nextLivePreset = nil
            nextDiarizationEnabled = false
            nextDiarizationEngine = diarizationEngine
            nextEchoCancellation = false
            nextDeleteAudio = true
            nextCallWatcher = nil
            nextGlobalDictation = nil
        }

        if let nextSource {
            selectedRecordingSource = nextSource
        }
        batchTranscriptionConfiguration = nextBatch
        if let nextLivePreset {
            liveTranscriptionPreset = nextLivePreset
        }
        isSpeakerDiarizationEnabled = nextDiarizationEnabled
        diarizationEngine = nextDiarizationEngine
        isEchoCancellationEnabled = nextEchoCancellation
        isDeleteAudioAfterTranscriptionEnabled = nextDeleteAudio
        if let nextCallWatcher {
            callWatcherConfiguration = nextCallWatcher
            callWatcherStatusLine = "Listening for calls…"
        }
        if let nextGlobalDictation {
            globalDictationConfiguration = nextGlobalDictation
            globalDictationStatusLine = "Ready • \(nextGlobalDictation.shortcut.label)"
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                if let nextSource {
                    _ = try await self.dependencies.settings.setSelectedRecordingSource(nextSource)
                    await self.refreshLiveTranscriptionSupport(for: nextSource)
                }
                _ = try await self.dependencies.settings.setBatchTranscriptionConfiguration(nextBatch)
                if let nextLivePreset {
                    _ = try await self.dependencies.settings.setLiveTranscriptionPreset(nextLivePreset)
                    await self.dependencies.recorder.setLiveTranscriptionPreset(nextLivePreset)
                }
                _ = try await self.dependencies.settings.setSpeakerDiarizationEnabled(nextDiarizationEnabled)
                _ = try await self.dependencies.settings.setDiarizationEngine(nextDiarizationEngine)
                _ = try await self.dependencies.settings.setEchoCancellationEnabled(nextEchoCancellation)
                _ = try await self.dependencies.settings.setDeleteAudioAfterTranscriptionEnabled(nextDeleteAudio)
                if let nextCallWatcher {
                    _ = try await self.dependencies.settings.saveCallWatcherConfiguration(nextCallWatcher)
                    await MainActor.run {
                        self.startCallWatcherIfNeeded()
                        self.requestCallPromptNotificationAuthorization()
                    }
                }
                if let nextGlobalDictation {
                    _ = try await self.dependencies.settings.saveGlobalDictationConfiguration(nextGlobalDictation)
                    await MainActor.run {
                        self.registerGlobalDictationHotKeyIfNeeded()
                    }
                }
                await self.pushProcessingConfigurationIfIdle()
                await self.dependencies.metrics.log(
                    name: "settings_quick_profile_applied",
                    attributes: ["profile": profile.rawValue]
                )
                await MainActor.run {
                    self.banner = AppBanner(
                        kind: .info,
                        title: "Profiel actief: \(profile.label)",
                        message: profile.summary
                    )
                }
            } catch {
                await MainActor.run {
                    self.presentError(error, defaultTitle: "Could not apply quick profile")
                }
            }
        }
    }

    func setSpeakerDiarizationEnabled(_ isEnabled: Bool) {
        guard isSpeakerDiarizationEnabled != isEnabled else { return }
        isSpeakerDiarizationEnabled = isEnabled

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.dependencies.settings.setSpeakerDiarizationEnabled(isEnabled)
                await self.dependencies.metrics.log(
                    name: "diarization_setting_changed",
                    attributes: ["enabled": isEnabled ? "true" : "false"]
                )
                await MainActor.run {
                    self.banner = AppBanner(
                        kind: .info,
                        title: "Speaker diarization \(isEnabled ? "enabled" : "disabled")",
                        message: isEnabled
                            ? "New processing runs will assign speaker IDs automatically when available."
                            : "New processing runs will skip speaker diarization for faster transcription."
                    )
                }
            } catch {
                await MainActor.run {
                    self.isSpeakerDiarizationEnabled.toggle()
                    self.presentError(error, defaultTitle: "Could not save processing option")
                }
            }
        }
    }

    func setDiarizationExpectedSpeakerCountHint(_ hint: DiarizationSpeakerCountHint) {
        let normalized = hint.normalized()
        guard diarizationExpectedSpeakerCountHint != normalized else { return }
        let previous = diarizationExpectedSpeakerCountHint
        diarizationExpectedSpeakerCountHint = normalized

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.dependencies.settings.setDiarizationExpectedSpeakerCountHint(normalized)
                await self.dependencies.metrics.log(
                    name: "diarization_expected_speakers_changed",
                    attributes: ["hint": normalized.detailLabel]
                )
                await MainActor.run {
                    self.banner = AppBanner(
                        kind: .info,
                        title: "Expected speakers set to \(normalized.detailLabel)",
                        message: "New processing runs will use this speaker-count hint for diarization clustering."
                    )
                }
            } catch {
                await MainActor.run {
                    self.diarizationExpectedSpeakerCountHint = previous
                    self.presentError(error, defaultTitle: "Could not save diarization speaker hint")
                }
            }
        }
    }

    func setDiarizationEngine(_ engine: DiarizationEngine) {
        guard diarizationEngine != engine else { return }
        let previous = diarizationEngine
        diarizationEngine = engine

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.dependencies.settings.setDiarizationEngine(engine)
                await self.pushProcessingConfigurationIfIdle()
                await self.dependencies.metrics.log(
                    name: "diarization_engine_changed",
                    attributes: ["engine": engine.rawValue]
                )
                await MainActor.run {
                    self.banner = AppBanner(
                        kind: .info,
                        title: "Diarization engine set to \(engine.detailLabel)",
                        message: engine.settingsSummary
                    )
                }
            } catch {
                await MainActor.run {
                    self.diarizationEngine = previous
                    self.presentError(error, defaultTitle: "Could not save diarization engine")
                }
            }
        }
    }

    func setDiarizationDebugExportEnabled(_ isEnabled: Bool) {
        guard isDiarizationDebugExportEnabled != isEnabled else { return }
        let previous = isDiarizationDebugExportEnabled
        isDiarizationDebugExportEnabled = isEnabled

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.dependencies.settings.setDiarizationDebugExportEnabled(isEnabled)
                await self.dependencies.metrics.log(
                    name: "diarization_debug_export_changed",
                    attributes: ["enabled": isEnabled ? "true" : "false"]
                )
                await MainActor.run {
                    self.banner = AppBanner(
                        kind: .info,
                        title: "Diarization debug export \(isEnabled ? "enabled" : "disabled")",
                        message: isEnabled
                            ? "New processing runs will save diarization-debug.json in each session folder."
                            : "Processing runs will no longer write diarization debug sidecar files."
                    )
                }
            } catch {
                await MainActor.run {
                    self.isDiarizationDebugExportEnabled = previous
                    self.presentError(error, defaultTitle: "Could not save debug export option")
                }
            }
        }
    }

    func setVocabularyBoostingEnabled(_ isEnabled: Bool) {
        guard isVocabularyBoostingAvailable else {
            banner = AppBanner(
                kind: .info,
                title: "Vocabulary boosting unavailable",
                message: "This build cannot apply vocabulary terms during batch transcription. Your saved term list is preserved."
            )
            return
        }
        guard isVocabularyBoostingEnabled != isEnabled else { return }
        let previous = isVocabularyBoostingEnabled
        isVocabularyBoostingEnabled = isEnabled

        Task { [weak self] in
            guard let self else { return }
            do {
                let configuration = await MainActor.run { self.currentVocabularyBoostingConfiguration() }
                _ = try await self.dependencies.settings.saveVocabularyBoosting(configuration)
                await self.pushProcessingConfigurationIfIdle()
                await self.dependencies.metrics.log(
                    name: "vocabulary_boosting_setting_changed",
                    attributes: ["enabled": isEnabled ? "true" : "false"]
                )
                await MainActor.run {
                    self.banner = AppBanner(
                        kind: .info,
                        title: "Vocabulary boosting \(isEnabled ? "enabled" : "disabled")",
                        message: isEnabled
                            ? "Batch post-pass transcription will apply your curated vocabulary list when terms are provided."
                            : "Batch post-pass transcription will run without vocabulary biasing."
                    )
                }
            } catch {
                await MainActor.run {
                    self.isVocabularyBoostingEnabled = previous
                    self.presentError(error, defaultTitle: "Could not save ASR option")
                }
            }
        }
    }

    func saveCustomVocabularyTerms() {
        Task { [weak self] in
            guard let self else { return }
            do {
                let configuration = await MainActor.run { self.currentVocabularyBoostingConfiguration() }
                let lineCount = await MainActor.run { self.customVocabularyTermLineCount }
                _ = try await self.dependencies.settings.saveVocabularyBoosting(configuration)
                await self.pushProcessingConfigurationIfIdle()
                await self.dependencies.metrics.log(
                    name: "vocabulary_terms_saved",
                    attributes: [
                        "enabled": configuration.isEnabled ? "true" : "false",
                        "lines": "\(lineCount)"
                    ]
                )
                await MainActor.run {
                    self.banner = AppBanner(
                        kind: self.isVocabularyBoostingAvailable ? .success : .info,
                        title: self.isVocabularyBoostingAvailable ? "Vocabulary saved" : "Vocabulary saved for later",
                        message: self.isVocabularyBoostingAvailable
                            ? (
                                lineCount == 0
                                    ? "No custom terms configured. Batch transcription will use base Parakeet decoding unless you add terms."
                                    : "Saved \(lineCount) vocabulary entr\(lineCount == 1 ? "y" : "ies"). Use `term: alias1, alias2` for common variants."
                            )
                            : "Saved \(lineCount) term entr\(lineCount == 1 ? "y" : "ies"), but this build cannot apply them during transcription."
                    )
                }
            } catch {
                await MainActor.run {
                    self.presentError(error, defaultTitle: "Could not save vocabulary terms")
                }
            }
        }
    }

    func setBatchTranscriptionMode(_ mode: BatchTranscriptionMode) {
        let updated = BatchTranscriptionConfiguration(
            mode: mode,
            languageCode: batchTranscriptionConfiguration.languageCode,
            parallelChunkConcurrency: batchTranscriptionConfiguration.parallelChunkConcurrency,
            cohereTranscriptMode: batchTranscriptionConfiguration.cohereTranscriptMode
        )
        guard updated != batchTranscriptionConfiguration else { return }
        let previous = batchTranscriptionConfiguration
        batchTranscriptionConfiguration = updated

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.dependencies.settings.setBatchTranscriptionConfiguration(updated)
                await self.pushProcessingConfigurationIfIdle()
                await self.dependencies.metrics.log(
                    name: "batch_transcription_mode_changed",
                    attributes: ["mode": updated.mode.rawValue]
                )
                await MainActor.run {
                    guard self.batchTranscriptionConfiguration == updated else { return }
                    self.banner = AppBanner(
                        kind: .info,
                        title: "Transcription mode updated",
                        message: updated.mode.settingsSummary
                    )
                }
            } catch {
                await MainActor.run {
                    self.batchTranscriptionConfiguration = previous
                    self.presentError(error, defaultTitle: "Could not save ASR mode")
                }
            }
        }
    }

    func setBatchTranscriptionLanguageCode(_ languageCode: String) {
        let updated = BatchTranscriptionConfiguration(
            mode: batchTranscriptionConfiguration.mode,
            languageCode: languageCode,
            parallelChunkConcurrency: batchTranscriptionConfiguration.parallelChunkConcurrency,
            cohereTranscriptMode: batchTranscriptionConfiguration.cohereTranscriptMode
        )
        guard updated != batchTranscriptionConfiguration else { return }
        let previous = batchTranscriptionConfiguration
        let fellBackFromEnglishOnlyMode = previous.mode.isEnglishOnly && updated.mode != previous.mode
        batchTranscriptionConfiguration = updated

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.dependencies.settings.setBatchTranscriptionConfiguration(updated)
                await self.pushProcessingConfigurationIfIdle()
                if fellBackFromEnglishOnlyMode {
                    await MainActor.run {
                        self.banner = AppBanner(
                            kind: .info,
                            title: "Switched to Parakeet v3",
                            message: "Parakeet v2 is English-only, so \(updated.languageCode.uppercased()) uses the multilingual v3 model."
                        )
                    }
                }
            } catch {
                await MainActor.run {
                    self.batchTranscriptionConfiguration = previous
                    self.presentError(error, defaultTitle: "Could not save ASR language")
                }
            }
        }
    }

    func setCohereTranscriptMode(_ cohereMode: CohereTranscriptMode) {
        let updated = BatchTranscriptionConfiguration(
            mode: batchTranscriptionConfiguration.mode,
            languageCode: batchTranscriptionConfiguration.languageCode,
            parallelChunkConcurrency: batchTranscriptionConfiguration.parallelChunkConcurrency,
            cohereTranscriptMode: cohereMode
        )
        guard updated != batchTranscriptionConfiguration else { return }
        let previous = batchTranscriptionConfiguration
        batchTranscriptionConfiguration = updated

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.dependencies.settings.setBatchTranscriptionConfiguration(updated)
                await self.pushProcessingConfigurationIfIdle()
                await self.dependencies.metrics.log(
                    name: "cohere_transcript_mode_changed",
                    attributes: ["mode": updated.cohereTranscriptMode.rawValue]
                )
                await MainActor.run {
                    self.banner = AppBanner(
                        kind: .info,
                        title: "Cohere transcript style updated",
                        message: updated.cohereTranscriptMode.summary
                    )
                }
            } catch {
                await MainActor.run {
                    self.batchTranscriptionConfiguration = previous
                    self.presentError(error, defaultTitle: "Could not save Cohere transcript style")
                }
            }
        }
    }

    func setLiveTranscriptionPreset(_ preset: LiveTranscriptionPreset) {
        guard !isLiveEngineSelectionLocked else {
            banner = AppBanner(
                kind: .info,
                title: "Live engine locked",
                message: "Finish or cancel the active recording before changing the live engine."
            )
            return
        }
        guard liveTranscriptionPreset != preset else { return }
        let previous = liveTranscriptionPreset
        liveTranscriptionPreset = preset

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.dependencies.settings.setLiveTranscriptionPreset(preset)
                await self.dependencies.recorder.setLiveTranscriptionPreset(preset)
                await self.dependencies.metrics.log(
                    name: "live_transcription_preset_changed",
                    attributes: ["preset": preset.rawValue]
                )
                await MainActor.run {
                    self.banner = AppBanner(
                        kind: .info,
                        title: "Live preview preset updated",
                        message: preset.settingsSummary
                    )
                }
            } catch {
                await self.dependencies.recorder.setLiveTranscriptionPreset(previous)
                await MainActor.run {
                    self.liveTranscriptionPreset = previous
                    self.presentError(error, defaultTitle: "Could not save live preview preset")
                }
            }
        }
    }

    func setLiveTranscriptionEnabled(_ isEnabled: Bool) {
        guard isLiveTranscriptionSupported else {
            banner = AppBanner(
                kind: .info,
                title: "Live transcript unavailable",
                message: "This build cannot run live transcription. Post-processing transcription remains available."
            )
            return
        }
        guard isLiveTranscriptionEnabled != isEnabled else { return }

        let previous = isLiveTranscriptionEnabled
        isLiveTranscriptionEnabled = isEnabled
        if !isEnabled {
            liveTranscriptPreview = nil
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.dependencies.settings.setLiveTranscriptionEnabled(isEnabled)
                await self.dependencies.recorder.setLiveTranscriptionEnabled(isEnabled)
                await self.dependencies.metrics.log(
                    name: "live_transcript_setting_changed",
                    attributes: ["enabled": isEnabled ? "true" : "false"]
                )
                await MainActor.run {
                    self.banner = AppBanner(
                        kind: .info,
                        title: "Live transcript \(isEnabled ? "enabled" : "disabled")",
                        message: isEnabled
                            ? "New recordings can show a live preview while recording. After stop, Lorre runs the selected final transcript pass."
                            : "Recordings will skip live transcript preview and process after stop as before."
                    )
                }
            } catch {
                await self.dependencies.recorder.setLiveTranscriptionEnabled(previous)
                await MainActor.run {
                    self.isLiveTranscriptionEnabled = previous
                    self.presentError(error, defaultTitle: "Could not save recording option")
                }
            }
        }
    }

    func setDeleteAudioAfterTranscriptionEnabled(_ isEnabled: Bool) {
        guard isDeleteAudioAfterTranscriptionEnabled != isEnabled else { return }

        let previous = isDeleteAudioAfterTranscriptionEnabled
        isDeleteAudioAfterTranscriptionEnabled = isEnabled

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.dependencies.settings.setDeleteAudioAfterTranscriptionEnabled(isEnabled)
                await self.dependencies.metrics.log(
                    name: "delete_audio_after_transcription_changed",
                    attributes: ["enabled": isEnabled ? "true" : "false"]
                )
                await MainActor.run {
                    self.banner = AppBanner(
                        kind: .info,
                        title: isEnabled ? "Privacy mode enabled" : "Privacy mode disabled",
                        message: isEnabled
                            ? "After the transcript finishes saving, Lorre will delete the source audio and keep only the transcript and exports."
                            : "Lorre will keep the recorded audio after transcription so playback and waveform review stay available."
                    )
                }
            } catch {
                await MainActor.run {
                    self.isDeleteAudioAfterTranscriptionEnabled = previous
                    self.presentError(error, defaultTitle: "Could not save recording option")
                }
            }
        }
    }

    func setRecordingSource(_ source: RecordingSource) {
        guard !isStartingRecording, !isRecording, !isStoppingRecording, !isGlobalDictationBusy else { return }
        guard selectedRecordingSource != source else { return }

        let previousSource = selectedRecordingSource
        let previousSupport = isLiveTranscriptionSupported
        selectedRecordingSource = source

        recordingSourceChangeTask?.cancel()
        recordingSourceChangeTask = Task { [weak self] in
            guard let self else { return }
            let supported = await self.dependencies.recorder.supportsLiveTranscription(for: source)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.selectedRecordingSource == source else { return }
                self.isLiveTranscriptionSupported = supported
                if !supported {
                    self.liveTranscriptPreview = nil
                }
            }

            do {
                _ = try await self.dependencies.settings.setSelectedRecordingSource(source)
                guard !Task.isCancelled else { return }
                await self.dependencies.metrics.log(
                    name: "recording_source_changed",
                    attributes: ["source": source.rawValue]
                )
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run {
                    guard self.selectedRecordingSource == source else { return }
                    self.selectedRecordingSource = previousSource
                    self.isLiveTranscriptionSupported = previousSupport
                    self.presentError(error, defaultTitle: "Could not save recording option")
                }
            }
        }
    }

    func setEchoCancellationEnabled(_ isEnabled: Bool) {
        guard isEchoCancellationEnabled != isEnabled else { return }
        let previous = isEchoCancellationEnabled
        isEchoCancellationEnabled = isEnabled

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.dependencies.settings.setEchoCancellationEnabled(isEnabled)
                await self.dependencies.metrics.log(
                    name: "echo_cancellation_toggled",
                    attributes: ["enabled": isEnabled ? "true" : "false"]
                )
                await MainActor.run {
                    self.banner = AppBanner(
                        kind: .info,
                        title: isEnabled ? "Echo cancellation enabled (Beta)" : "Echo cancellation disabled",
                        message: isEnabled
                            ? "Mixed mic + system audio recordings will suppress far-end speaker echo with LocalVQE before transcription."
                            : "Mixed recordings will use the direct mic + system audio mix."
                    )
                }
            } catch {
                await MainActor.run {
                    self.isEchoCancellationEnabled = previous
                    self.presentError(error, defaultTitle: "Could not save echo cancellation setting")
                }
            }
        }
    }

    func setTranscriptConfidenceVisible(_ isVisible: Bool) {
        guard isTranscriptConfidenceVisible != isVisible else { return }
        let previous = isTranscriptConfidenceVisible
        isTranscriptConfidenceVisible = isVisible

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.dependencies.settings.setTranscriptConfidenceVisible(isVisible)
                await self.dependencies.metrics.log(
                    name: "transcript_confidence_visibility_changed",
                    attributes: ["visible": isVisible ? "true" : "false"]
                )
            } catch {
                await MainActor.run {
                    self.isTranscriptConfidenceVisible = previous
                    self.presentError(error, defaultTitle: "Could not save transcript option")
                }
            }
        }
    }

    func setAutomaticMarkdownExportEnabled(_ isEnabled: Bool) {
        guard automaticMarkdownExportConfiguration.isEnabled != isEnabled else { return }
        guard !isEnabled || automaticMarkdownExportConfiguration.hasFolder else {
            banner = AppBanner(
                kind: .info,
                title: "Choose export folder",
                message: "Select a folder before turning on automatic Markdown export."
            )
            return
        }

        let previous = automaticMarkdownExportConfiguration
        automaticMarkdownExportConfiguration = AutomaticMarkdownExportConfiguration(
            isEnabled: isEnabled,
            folderPath: previous.folderPath,
            fileNameTemplate: previous.fileNameTemplate
        )

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.dependencies.settings.setAutomaticMarkdownExportEnabled(isEnabled)
                await self.dependencies.metrics.log(
                    name: "automatic_markdown_export_changed",
                    attributes: ["enabled": isEnabled ? "true" : "false"]
                )
                await MainActor.run {
                    self.banner = AppBanner(
                        kind: .info,
                        title: "Automatic Markdown export \(isEnabled ? "enabled" : "disabled")",
                        message: isEnabled
                            ? "New transcripts will export to \(self.automaticMarkdownExportFolderLabel)."
                            : "New transcripts will stay in Lorre until you export them manually."
                    )
                }
            } catch {
                await MainActor.run {
                    self.automaticMarkdownExportConfiguration = previous
                    self.presentError(error, defaultTitle: "Could not save export setting")
                }
            }
        }
    }

    func chooseAutomaticMarkdownExportFolder() {
        guard let folderURL = chooseAutomaticMarkdownExportFolderURL() else { return }
        setAutomaticMarkdownExportFolder(folderURL)
    }

    func clearAutomaticMarkdownExportFolder() {
        setAutomaticMarkdownExportFolder(nil)
    }

    func setAutomaticMarkdownExportFolder(_ folderURL: URL?) {
        let previous = automaticMarkdownExportConfiguration
        let updated = AutomaticMarkdownExportConfiguration(
            isEnabled: folderURL != nil,
            folderPath: folderURL?.path(percentEncoded: false),
            fileNameTemplate: previous.fileNameTemplate
        )
        guard updated != previous else { return }
        automaticMarkdownExportConfiguration = updated

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.dependencies.settings.setAutomaticMarkdownExportFolderURL(folderURL)
                await self.dependencies.metrics.log(
                    name: "automatic_markdown_export_folder_changed",
                    attributes: [
                        "configured": folderURL == nil ? "false" : "true"
                    ]
                )
                await MainActor.run {
                    self.banner = AppBanner(
                        kind: .info,
                        title: folderURL == nil ? "Automatic export folder cleared" : "Automatic export folder set",
                        message: folderURL == nil
                            ? "Automatic Markdown export is off until you choose another folder."
                            : "New transcripts will export Markdown to \(self.automaticMarkdownExportFolderLabel)."
                    )
                }
            } catch {
                await MainActor.run {
                    self.automaticMarkdownExportConfiguration = previous
                    self.presentError(error, defaultTitle: "Could not save export folder")
                }
            }
        }
    }

    func saveAutomaticMarkdownExportFileNameTemplate() {
        let previous = automaticMarkdownExportConfiguration
        let normalizedTemplate = AutomaticMarkdownExportConfiguration.normalizedFileNameTemplate(
            automaticMarkdownExportFileNameTemplate
        )
        let updated = AutomaticMarkdownExportConfiguration(
            isEnabled: previous.isEnabled,
            folderPath: previous.folderPath,
            fileNameTemplate: normalizedTemplate
        )
        guard updated != previous || automaticMarkdownExportFileNameTemplate != normalizedTemplate else { return }

        automaticMarkdownExportConfiguration = updated
        automaticMarkdownExportFileNameTemplate = normalizedTemplate

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.dependencies.settings.setAutomaticMarkdownExportFileNameTemplate(normalizedTemplate)
                await self.dependencies.metrics.log(
                    name: "automatic_markdown_export_template_changed"
                )
                await MainActor.run {
                    self.banner = AppBanner(
                        kind: .info,
                        title: "Export filename template saved",
                        message: "Preview: \(self.automaticMarkdownExportFileNamePreview)"
                    )
                }
            } catch {
                await MainActor.run {
                    self.automaticMarkdownExportConfiguration = previous
                    self.automaticMarkdownExportFileNameTemplate = previous.fileNameTemplate
                    self.presentError(error, defaultTitle: "Could not save filename template")
                }
            }
        }
    }

    func resetAutomaticMarkdownExportFileNameTemplate() {
        automaticMarkdownExportFileNameTemplate = AutomaticMarkdownExportConfiguration.defaultFileNameTemplate
        saveAutomaticMarkdownExportFileNameTemplate()
    }

    func saveModelRegistryConfiguration() {
        let previous = modelRegistryCustomBaseURL
        let configuration: ModelRegistryConfiguration
        do {
            configuration = try validatedModelRegistryConfiguration()
        } catch {
            presentError(error, defaultTitle: "Invalid model registry")
            return
        }
        modelRegistryCustomBaseURL = configuration.normalizedBaseURL ?? ""
        applyCurrentRuntimeConfiguration()

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.dependencies.settings.setModelRegistryConfiguration(configuration)
                await self.dependencies.metrics.log(
                    name: "model_registry_configuration_saved",
                    attributes: ["configured": configuration.normalizedBaseURL == nil ? "false" : "true"]
                )
                await MainActor.run {
                    self.banner = AppBanner(
                        kind: .success,
                        title: configuration.isDefault ? "Model registry reset" : "Model registry updated",
                        message: configuration.isDefault
                            ? "Lorre will use the default Hugging Face registry."
                            : "Lorre will download models from \(configuration.summaryLabel)."
                    )
                }
            } catch {
                await MainActor.run {
                    self.modelRegistryCustomBaseURL = previous
                    self.applyCurrentRuntimeConfiguration()
                    self.presentError(error, defaultTitle: "Could not save model registry")
                }
            }
        }
    }

    func resetModelRegistryConfiguration() {
        modelRegistryCustomBaseURL = ""
        saveModelRegistryConfiguration()
    }

    func currentVocabularyBoostingConfiguration() -> VocabularyBoostingConfiguration {
        VocabularyBoostingConfiguration(
            isEnabled: isVocabularyBoostingEnabled,
            simpleFormatTerms: customVocabularySimpleFormatTerms
        )
    }

    func currentModelRegistryConfiguration() -> ModelRegistryConfiguration {
        ModelRegistryConfiguration(customBaseURL: modelRegistryCustomBaseURL)
    }

    func validatedModelRegistryConfiguration() throws -> ModelRegistryConfiguration {
        let configuration = currentModelRegistryConfiguration()
        return try configuration.validatedForModelDownloads()
    }

    func applyCurrentRuntimeConfiguration() {
        let configuration = (try? currentModelRegistryConfiguration().validatedForModelDownloads())
            ?? ModelRegistryConfiguration()
        FluidAudioRuntimeConfiguration.apply(modelRegistry: configuration)
    }

    /// Pushes the processing settings to the shared services. Called when a job
    /// starts, so each job runs with the settings it started with.
    func pushProcessingConfigurationToServices() async {
        let batch = batchTranscriptionConfiguration
        let vocabulary = currentVocabularyBoostingConfiguration()
        let engine = diarizationEngine
        await dependencies.transcription.setBatchTranscriptionConfiguration(batch)
        await dependencies.transcription.setVocabularyBoostingConfiguration(vocabulary)
        await dependencies.diarization.setDiarizationEngine(engine)
        await pushKnownSpeakersToServices()
    }

    /// Applies a settings change right away only when no job is running. A running
    /// job keeps its settings; the next job picks the change up when it starts.
    func pushProcessingConfigurationIfIdle() async {
        guard activeProcessingJobCount == 0 else { return }
        await pushProcessingConfigurationToServices()
    }

    var supportsAdvancedFluidAudioFeatures: Bool {
        runtimeCapabilities.supportsSpeakerEnrollment
    }

    var isVocabularyBoostingAvailable: Bool {
        runtimeCapabilities.supportsVocabularyBoosting
    }

    var isVocabularyBoostingEffectivelyEnabled: Bool {
        isVocabularyBoostingAvailable && isVocabularyBoostingEnabled
    }

    var vocabularyBoostingSupportSummary: String {
        if isVocabularyBoostingAvailable {
            return isVocabularyBoostingEnabled
                ? "Uses your custom word list to improve recognition."
                : "Leave off unless you need better recognition for names or special terms."
        }

        return "Stored for later, but inactive in this build."
    }
}
