import Foundation
import SwiftUI
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#endif

extension AppViewModel {
    func setGlobalDictationEnabled(_ isEnabled: Bool) {
        guard globalDictationConfiguration.isEnabled != isEnabled else { return }
        let previous = globalDictationConfiguration
        var updated = previous
        updated.isEnabled = isEnabled

        globalDictationConfiguration = updated
        do {
            try applyGlobalDictationHotKeyRegistration(for: updated)
        } catch {
            globalDictationConfiguration = previous
            registerGlobalDictationHotKeyIfNeeded()
            presentError(error, defaultTitle: "Could not enable global dictation")
            return
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.dependencies.settings.setGlobalDictationEnabled(isEnabled)
                await self.dependencies.metrics.log(
                    name: "global_dictation_setting_changed",
                    attributes: ["enabled": isEnabled ? "true" : "false"]
                )
                await MainActor.run {
                    self.banner = AppBanner(
                        kind: .info,
                        title: "Global dictation \(isEnabled ? "enabled" : "disabled")",
                        message: isEnabled
                            ? "Press \(self.globalDictationShortcutLabel) from another app to dictate into the focused text field."
                            : "The global shortcut is no longer active."
                    )
                }
            } catch {
                await MainActor.run {
                    self.globalDictationConfiguration = previous
                    self.registerGlobalDictationHotKeyIfNeeded()
                    self.presentError(error, defaultTitle: "Could not save global dictation setting")
                }
            }
        }
    }

    func setGlobalDictationShortcut(_ shortcut: GlobalDictationShortcutChoice) {
        guard globalDictationConfiguration.shortcut != shortcut else { return }
        let previous = globalDictationConfiguration
        var updated = previous
        updated.shortcut = shortcut

        globalDictationConfiguration = updated
        do {
            try applyGlobalDictationHotKeyRegistration(for: updated)
        } catch {
            globalDictationConfiguration = previous
            registerGlobalDictationHotKeyIfNeeded()
            presentError(error, defaultTitle: "Could not set global dictation shortcut")
            return
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.dependencies.settings.setGlobalDictationShortcut(shortcut)
                await self.dependencies.metrics.log(
                    name: "global_dictation_shortcut_changed",
                    attributes: ["shortcut": shortcut.rawValue]
                )
                await MainActor.run {
                    self.banner = AppBanner(
                        kind: .info,
                        title: "Global dictation shortcut updated",
                        message: "Use \(shortcut.label) to start or stop dictation."
                    )
                }
            } catch {
                await MainActor.run {
                    self.globalDictationConfiguration = previous
                    self.registerGlobalDictationHotKeyIfNeeded()
                    self.presentError(error, defaultTitle: "Could not save global dictation shortcut")
                }
            }
        }
    }

    func startGlobalDictationTapped() {
        startGlobalDictation()
    }

    func stopGlobalDictationTapped() {
        stopGlobalDictationAndInsert()
    }

    func cancelGlobalDictationTapped() {
        guard globalDictationPhase == .listening else { return }
        globalDictationPhase = .failed
        globalDictationFailureCode = "cancelled"
        globalDictationStatusLine = "Cancelling dictation…"
        stopGlobalDictationTimers()

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.dependencies.recorder.cancelRecording()
                await self.dependencies.metrics.log(name: "global_dictation_cancelled")
                await MainActor.run {
                    self.resetGlobalDictationState()
                    self.banner = AppBanner(
                        kind: .info,
                        title: "Dictation cancelled",
                        message: "No text was inserted."
                    )
                }
            } catch {
                await MainActor.run {
                    self.globalDictationPhase = .failed
                    self.globalDictationFailureCode = "cancel_failed"
                    self.globalDictationStatusLine = error.localizedDescription
                    self.presentError(error, defaultTitle: "Could not cancel dictation")
                }
                await self.dependencies.metrics.log(
                    name: "global_dictation_cancel_failed",
                    attributes: ["error": error.localizedDescription]
                )
            }
        }
    }

    func dismissGlobalDictationOverlay() {
        guard !globalDictationPhase.isBusy else { return }
        resetGlobalDictationState()
    }

    func copyGlobalDictationTranscriptToClipboard() {
        let text = globalDictationTranscriptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        dependencies.globalTextInsertion.copyToClipboard(text)
        banner = AppBanner(
            kind: .success,
            title: "Dictation copied",
            message: "The dictated text is on the clipboard."
        )
        Task { [dependencies] in
            await dependencies.metrics.log(name: "global_dictation_fallback_copied")
        }
    }

    func openGlobalDictationAccessibilitySettings() {
        #if canImport(AppKit)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        #endif
        banner = AppBanner(
            kind: .info,
            title: "Accessibility settings",
            message: "Enable Lorre under Privacy & Security > Accessibility. If it is already enabled but still blocked, remove Lorre and add this Lorre.app again."
        )
    }

    func startGlobalDictation() {
        guard globalDictationConfiguration.isEnabled else {
            banner = AppBanner(
                kind: .info,
                title: "Global dictation is off",
                message: "Enable Global Dictation in settings before using the shortcut."
            )
            return
        }
        guard !isStartingRecording, !isRecording, !isStoppingRecording, !isGlobalDictationBusy else {
            banner = AppBanner(
                kind: .info,
                title: "Dictation unavailable",
                message: "Finish the active recording or dictation before starting another capture."
            )
            return
        }

        let preparation = dependencies.globalTextInsertion.prepareTarget(promptForPermission: true)
        guard case let .ready(target) = preparation else {
            let code = preparation.failureCode ?? "unknown"
            globalDictationPhase = .failed
            globalDictationFailureCode = code
            globalDictationElapsedSeconds = 0
            globalDictationTranscriptText = ""
            globalDictationTargetLabel = code == "missing_accessibility_permission" ? "Accessibility" : "Target"
            globalDictationStatusLine = preparation.userFacingMessage
            banner = AppBanner(
                kind: .error,
                title: "Cannot start global dictation",
                message: preparation.userFacingMessage
            )
            Task { [dependencies] in
                await dependencies.metrics.log(
                    name: "global_dictation_permission_or_target_blocked",
                    attributes: ["reason": code]
                )
            }
            return
        }

        stopPlaybackAndResetState()
        banner = nil
        exportMessage = nil
        currentGlobalDictationTarget = target
        currentGlobalDictationStartedAt = Date()
        globalDictationElapsedSeconds = 0
        globalDictationTranscriptText = ""
        globalDictationTargetLabel = target.displayName
        globalDictationStatusLine = "Listening for speech"
        globalDictationFailureCode = nil
        globalDictationMeterSamples = Array(repeating: 0.08, count: 28)
        globalDictationPhase = .listening

        Task { [weak self] in
            guard let self else { return }
            do {
                await MainActor.run {
                    self.applyCurrentRuntimeConfiguration()
                }
                await self.dependencies.recorder.setLiveTranscriptionEnabled(false)
                try await self.dependencies.recorder.startRecording(
                    RecordingRequest(source: .microphone, liveTranscriptionEnabled: false)
                )
                await self.dependencies.metrics.log(
                    name: "global_dictation_started",
                    attributes: [
                        "target_app": target.appName,
                        "target_bundle": target.bundleIdentifier ?? "unknown"
                    ]
                )
                await MainActor.run {
                    self.startGlobalDictationTimers()
                }
            } catch {
                await MainActor.run {
                    self.stopGlobalDictationTimers()
                    self.globalDictationPhase = .failed
                    self.globalDictationFailureCode = "start_failed"
                    self.globalDictationStatusLine = error.localizedDescription
                    self.currentGlobalDictationStartedAt = nil
                    self.currentGlobalDictationTarget = nil
                    self.presentError(error, defaultTitle: "Could not start global dictation")
                }
                await self.dependencies.metrics.log(
                    name: "global_dictation_start_failed",
                    attributes: ["error": error.localizedDescription]
                )
            }
        }
    }

    func stopGlobalDictationAndInsert() {
        guard globalDictationPhase == .listening,
              let target = currentGlobalDictationTarget else {
            return
        }

        globalDictationPhase = .transcribing
        globalDictationStatusLine = "Stopping capture…"
        stopGlobalDictationTimers()

        Task { [weak self] in
            guard let self else { return }
            let temporaryDirectory = FileManager.default.temporaryDirectory
                .appendingPathComponent("LorreGlobalDictation-\(UUID().uuidString)", isDirectory: true)
            defer {
                try? FileManager.default.removeItem(at: temporaryDirectory)
            }

            do {
                let fileLayout = await self.dependencies.recorder.recordingFileLayout(for: .microphone)
                let capture = try await self.dependencies.recorder.stopRecording(
                    in: temporaryDirectory,
                    fileLayout: fileLayout
                )
                let audioURL = temporaryDirectory.appendingPathComponent(fileLayout.audioFileName)

                await MainActor.run {
                    self.globalDictationStatusLine = "Preparing local speech model…"
                }
                try await self.dependencies.transcription.ensureModelsReady { [weak self] update in
                    guard let self else { return }
                    await MainActor.run {
                        self.globalDictationStatusLine = update.label
                    }
                }

                await MainActor.run {
                    self.globalDictationStatusLine = "Transcribing dictated text…"
                }
                let result = try await self.dependencies.transcription.transcribe(
                    url: audioURL,
                    sessionTitle: "Global Dictation",
                    source: .microphone
                )
                let text = GlobalDictationTextFormatter.insertionText(from: result)
                guard !text.isEmpty else {
                    throw LorreError.processingFailed("No speech was transcribed. Try again closer to the microphone.")
                }

                await MainActor.run {
                    self.globalDictationTranscriptText = text
                    self.globalDictationPhase = .inserting
                    self.globalDictationStatusLine = "Inserting text…"
                }

                let insertionTarget = target
                await MainActor.run {
                    self.globalDictationTargetLabel = insertionTarget.displayName
                    self.globalDictationStatusLine = "Inserting text into \(insertionTarget.displayName)…"
                }
                let insertion = await self.dependencies.globalTextInsertion.insert(text, into: insertionTarget)
                await MainActor.run {
                    switch insertion {
                    case .inserted:
                        self.globalDictationPhase = .inserted
                        self.globalDictationFailureCode = nil
                        self.globalDictationStatusLine = "Inserted \(text.count) characters."
                        self.banner = AppBanner(
                            kind: .success,
                            title: "Dictation inserted",
                            message: "Text was inserted into \(insertionTarget.displayName)."
                        )
                    case let .failed(code, message):
                        self.globalDictationPhase = .failed
                        self.globalDictationFailureCode = code
                        self.globalDictationStatusLine = message
                        self.banner = AppBanner(
                            kind: .error,
                            title: "Dictation insertion failed",
                            message: "\(message) Use Copy in the dictation overlay to keep the text."
                        )
                        Task { [dependencies] in
                            await dependencies.metrics.log(
                                name: "global_dictation_insertion_failed",
                                attributes: ["reason": code]
                            )
                        }
                    }
                }

                if case .inserted = insertion {
                    await self.dependencies.metrics.log(
                        name: "global_dictation_inserted",
                        attributes: [
                            "target_app": insertionTarget.appName,
                            "duration_seconds": String(format: "%.2f", capture.durationSeconds),
                            "characters": "\(text.count)"
                        ]
                    )
                }
            } catch {
                await MainActor.run {
                    self.globalDictationPhase = .failed
                    self.globalDictationFailureCode = "transcription_failed"
                    self.globalDictationStatusLine = error.localizedDescription
                    self.presentError(error, defaultTitle: "Global dictation failed")
                }
                await self.dependencies.metrics.log(
                    name: "global_dictation_failed",
                    attributes: ["error": error.localizedDescription]
                )
            }

            await MainActor.run {
                self.currentGlobalDictationStartedAt = nil
                self.currentGlobalDictationTarget = nil
            }
        }
    }

    func globalDictationHotKeyPressed() {
        if globalDictationPhase == .listening {
            stopGlobalDictationAndInsert()
            return
        }
        guard !globalDictationPhase.isBusy else { return }
        if globalDictationPhase == .inserted || globalDictationPhase == .failed {
            resetGlobalDictationState()
        }
        startGlobalDictation()
    }

    func applyGlobalDictationHotKeyRegistration(for configuration: GlobalDictationConfiguration) throws {
        dependencies.globalDictationHotKey.unregister()
        guard configuration.isEnabled else { return }
        try dependencies.globalDictationHotKey.register(shortcut: configuration.shortcut) { [weak self] in
            self?.globalDictationHotKeyPressed()
        }
    }

    func registerGlobalDictationHotKeyIfNeeded() {
        do {
            try applyGlobalDictationHotKeyRegistration(for: globalDictationConfiguration)
        } catch {
            globalDictationConfiguration.isEnabled = false
            presentError(error, defaultTitle: "Global dictation shortcut unavailable")
            Task { [dependencies] in
                await dependencies.metrics.log(
                    name: "global_dictation_hotkey_registration_failed",
                    attributes: ["error": error.localizedDescription]
                )
            }
        }
    }

    func startGlobalDictationTimers() {
        stopGlobalDictationTimers()

        globalDictationClockTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await MainActor.run {
                    if let started = self.currentGlobalDictationStartedAt {
                        let roundedSeconds = Double(Int(Date().timeIntervalSince(started)))
                        if self.globalDictationElapsedSeconds != roundedSeconds {
                            self.globalDictationElapsedSeconds = roundedSeconds
                        }
                    }
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }

        globalDictationMeterTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let next = await self.dependencies.recorder.currentMeterLevel()
                await MainActor.run {
                    var samples = self.globalDictationMeterSamples
                    samples.append(next)
                    if samples.count > 28 {
                        samples.removeFirst(samples.count - 28)
                    }
                    self.globalDictationMeterSamples = samples
                }
                try? await Task.sleep(for: .milliseconds(85))
            }
        }
    }

    func stopGlobalDictationTimers() {
        globalDictationClockTask?.cancel()
        globalDictationClockTask = nil
        globalDictationMeterTask?.cancel()
        globalDictationMeterTask = nil
    }

    func resetGlobalDictationState() {
        stopGlobalDictationTimers()
        globalDictationPhase = .idle
        globalDictationElapsedSeconds = 0
        globalDictationMeterSamples = Array(repeating: 0.08, count: 28)
        globalDictationTranscriptText = ""
        globalDictationTargetLabel = nil
        globalDictationStatusLine = "Ready"
        globalDictationFailureCode = nil
        currentGlobalDictationStartedAt = nil
        currentGlobalDictationTarget = nil
    }
}
