import Foundation
import SwiftUI
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#endif

extension AppViewModel {
    func acceptCallPromptTapped() {
        guard let candidate = callPromptCandidate else { return }
        guard claimCallPromptAction(for: candidate) else { return }
        callWatcherStatusLine = "Recording from call prompt"
        startRecording(source: candidate.recommendedRecordingSource, startReason: "call_prompt")
        Task { [dependencies] in
            await dependencies.metrics.log(
                name: "call_prompt_accepted",
                attributes: [
                    "app": candidate.appDisplayName,
                    "confidence": "\(candidate.confidenceScore)",
                    "source": candidate.recommendedRecordingSource.rawValue
                ]
            )
        }
    }

    func dismissCallPromptTapped() {
        guard let candidate = callPromptCandidate else { return }
        guard claimCallPromptAction(for: candidate) else { return }
        callWatcherStatusLine = callWatcherConfiguration.isEnabled ? "Dismissed. Listening for a new call." : "Off"
        Task { [dependencies, cooldownSeconds = callWatcherConfiguration.cooldownSeconds] in
            await dependencies.callWatcher.suppressPrompt(for: candidate, cooldownSeconds: cooldownSeconds)
            await dependencies.metrics.log(
                name: "call_prompt_dismissed",
                attributes: [
                    "app": candidate.appDisplayName,
                    "confidence": "\(candidate.confidenceScore)"
                ]
            )
        }
    }

    func disableCallWatcherFromPromptTapped() {
        if let candidate = callPromptCandidate {
            _ = claimCallPromptAction(for: candidate)
        }
        callPromptCandidate = nil
        setCallWatcherEnabled(false)
    }

    func setCallWatcherEnabled(_ isEnabled: Bool) {
        guard callWatcherConfiguration.isEnabled != isEnabled else { return }
        let previous = callWatcherConfiguration
        let updated = CallWatcherConfiguration(
            isEnabled: isEnabled,
            defaultRecordingSource: previous.defaultRecordingSource,
            cooldownSeconds: previous.cooldownSeconds
        )
        callWatcherConfiguration = updated
        if let candidate = callPromptCandidate {
            removeCallPromptNotification(fingerprint: candidate.fingerprint)
        }
        callPromptCandidate = nil
        startCallWatcherIfNeeded()
        if isEnabled {
            requestCallPromptNotificationAuthorization()
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.dependencies.settings.setCallWatcherEnabled(isEnabled)
                await self.dependencies.metrics.log(
                    name: "call_watcher_enabled_changed",
                    attributes: ["enabled": isEnabled ? "true" : "false"]
                )
                await MainActor.run {
                    self.banner = AppBanner(
                        kind: .info,
                        title: "Call Watcher \(isEnabled ? "enabled" : "disabled")",
                        message: isEnabled
                            ? "Lorre will ask before recording when it sees likely call activity."
                            : "Lorre will only record when you start manually."
                    )
                }
            } catch {
                await MainActor.run {
                    self.callWatcherConfiguration = previous
                    self.startCallWatcherIfNeeded()
                    self.presentError(error, defaultTitle: "Could not save Call Watcher setting")
                }
            }
        }
    }

    func setCallWatcherDefaultRecordingSource(_ source: RecordingSource) {
        guard callWatcherConfiguration.defaultRecordingSource != source else { return }
        let previous = callWatcherConfiguration
        let updated = CallWatcherConfiguration(
            isEnabled: previous.isEnabled,
            defaultRecordingSource: source,
            cooldownSeconds: previous.cooldownSeconds
        )
        callWatcherConfiguration = updated
        if updated.isEnabled {
            startCallWatcherIfNeeded()
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.dependencies.settings.setCallWatcherDefaultRecordingSource(source)
                await self.dependencies.metrics.log(
                    name: "call_watcher_default_source_changed",
                    attributes: ["source": source.rawValue]
                )
            } catch {
                await MainActor.run {
                    self.callWatcherConfiguration = previous
                    self.startCallWatcherIfNeeded()
                    self.presentError(error, defaultTitle: "Could not save Call Watcher source")
                }
            }
        }
    }

    func startCallWatcherIfNeeded() {
        callWatcherTask?.cancel()
        callWatcherTask = nil
        callPromptCandidate = nil
        callPromptCandidatesByFingerprint.removeAll()
        handledCallPromptActionFingerprints.removeAll()

        guard callWatcherConfiguration.isEnabled else {
            callWatcherStatusLine = "Off"
            return
        }

        let configuration = callWatcherConfiguration
        callWatcherStatusLine = "Listening for calls…"
        callWatcherTask = Task { [weak self] in
            guard let self else { return }
            let stream = await self.dependencies.callWatcher.makeDetectionStream(configuration: configuration)
            for await event in stream {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.handleCallDetectionEvent(event)
                }
            }
        }
    }

    func startCallPromptNotificationActions() {
        guard callPromptNotificationTask == nil else { return }
        callPromptNotificationTask = Task { [weak self] in
            guard let self else { return }
            let stream = await self.dependencies.callPromptNotifications.makeActionStream()
            for await action in stream {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.handleCallPromptNotificationAction(action)
                }
            }
        }
    }

    func handleCallDetectionEvent(_ event: CallDetectionEvent) {
        switch event {
        case let .candidateDetected(candidate):
            guard callWatcherConfiguration.isEnabled else { return }
            guard !isStartingRecording, !isRecording, !isStoppingRecording, !isGlobalDictationBusy else {
                callWatcherStatusLine = "Call-like activity detected. Recorder is busy."
                return
            }
            guard callPromptCandidatesByFingerprint[candidate.fingerprint] == nil,
                  !handledCallPromptActionFingerprints.contains(candidate.fingerprint)
            else {
                return
            }

            callPromptCandidatesByFingerprint[candidate.fingerprint] = candidate
            callPromptCandidate = candidate
            callWatcherStatusLine = "Call-like activity detected in \(candidate.appDisplayName)"
            Task { [weak self, dependencies] in
                let didShowNotification = await dependencies.callPromptNotifications.showCallPrompt(for: candidate)
                if !didShowNotification {
                    await MainActor.run {
                        guard let self,
                              self.callPromptCandidate?.fingerprint == candidate.fingerprint,
                              self.callWatcherConfiguration.isEnabled
                        else {
                            return
                        }
                        self.callWatcherStatusLine = "Call detected in \(candidate.appDisplayName). Notifications unavailable; showing the prompt in Lorre."
                        self.banner = AppBanner(
                            kind: .info,
                            title: "Call detected",
                            message: "Notification permission is unavailable, so the recording prompt is shown in Lorre."
                        )
                        self.requestUserAttentionForCallPromptFallback()
                    }
                    await dependencies.metrics.log(
                        name: "call_prompt_notification_unavailable",
                        attributes: [
                            "app": candidate.appDisplayName,
                            "confidence": "\(candidate.confidenceScore)"
                        ]
                    )
                }
                await dependencies.metrics.log(
                    name: "call_prompt_shown",
                    attributes: [
                        "app": candidate.appDisplayName,
                        "confidence": "\(candidate.confidenceScore)",
                        "source": candidate.recommendedRecordingSource.rawValue,
                        "surface": "in_app",
                        "notification": didShowNotification ? "true" : "false"
                    ]
                )
            }

        case let .candidateEnded(fingerprint):
            removeCallPromptNotification(fingerprint: fingerprint)
            callPromptCandidatesByFingerprint[fingerprint] = nil
            handledCallPromptActionFingerprints.remove(fingerprint)
            if callPromptCandidate?.fingerprint == fingerprint {
                callPromptCandidate = nil
            }
            callWatcherStatusLine = callWatcherConfiguration.isEnabled ? "Listening for calls…" : "Off"
        }
    }

    func callPromptCandidate(for fingerprint: String) -> CallDetectionCandidate? {
        if callPromptCandidate?.fingerprint == fingerprint {
            return callPromptCandidate
        }
        return callPromptCandidatesByFingerprint[fingerprint]
    }

    func claimCallPromptAction(for candidate: CallDetectionCandidate) -> Bool {
        guard !handledCallPromptActionFingerprints.contains(candidate.fingerprint) else {
            return false
        }
        handledCallPromptActionFingerprints.insert(candidate.fingerprint)
        callPromptCandidatesByFingerprint[candidate.fingerprint] = nil
        if callPromptCandidate?.fingerprint == candidate.fingerprint {
            callPromptCandidate = nil
        }
        removeCallPromptNotification(fingerprint: candidate.fingerprint)
        return true
    }

    func requestUserAttentionForCallPromptFallback() {
        #if canImport(AppKit)
        NSApplication.shared.requestUserAttention(.informationalRequest)
        #endif
    }

    func handleCallPromptNotificationAction(_ action: CallPromptNotificationAction) {
        switch action {
        case let .accept(fingerprint):
            guard let candidate = callPromptCandidate(for: fingerprint),
                  claimCallPromptAction(for: candidate)
            else {
                return
            }
            callWatcherStatusLine = "Recording from call prompt"
            startRecording(source: candidate.recommendedRecordingSource, startReason: "call_prompt")
            Task { [dependencies] in
                await dependencies.metrics.log(
                    name: "call_prompt_accepted",
                    attributes: [
                        "app": candidate.appDisplayName,
                        "confidence": "\(candidate.confidenceScore)",
                        "source": candidate.recommendedRecordingSource.rawValue
                    ]
                )
            }
        case let .dismiss(fingerprint):
            guard let candidate = callPromptCandidate(for: fingerprint),
                  claimCallPromptAction(for: candidate)
            else {
                return
            }
            callWatcherStatusLine = callWatcherConfiguration.isEnabled ? "Dismissed. Listening for a new call." : "Off"
            Task { [dependencies, cooldownSeconds = callWatcherConfiguration.cooldownSeconds] in
                await dependencies.callWatcher.suppressPrompt(for: candidate, cooldownSeconds: cooldownSeconds)
                await dependencies.metrics.log(
                    name: "call_prompt_dismissed",
                    attributes: [
                        "app": candidate.appDisplayName,
                        "confidence": "\(candidate.confidenceScore)"
                    ]
                )
            }
        case let .disable(fingerprint):
            guard let candidate = callPromptCandidate(for: fingerprint) else { return }
            _ = claimCallPromptAction(for: candidate)
            disableCallWatcherFromPromptTapped()
        }
    }

    func requestCallPromptNotificationAuthorization() {
        Task { [weak self, dependencies] in
            let granted = await dependencies.callPromptNotifications.requestAuthorizationIfNeeded()
            guard !granted else { return }
            await dependencies.metrics.log(name: "call_prompt_notification_permission_blocked")
            await MainActor.run {
                guard let self,
                      self.callWatcherConfiguration.isEnabled,
                      self.callPromptCandidate == nil
                else {
                    return
                }
                self.callWatcherStatusLine = "Listening for calls; notification permission is blocked."
                self.banner = AppBanner(
                    kind: .info,
                    title: "Notification permission blocked",
                    message: "Call Watcher will still show prompts inside Lorre, but macOS notifications are unavailable."
                )
            }
        }
    }

    func removeCallPromptNotification(fingerprint: String) {
        Task { [dependencies] in
            await dependencies.callPromptNotifications.removeCallPrompt(fingerprint: fingerprint)
        }
    }
}
