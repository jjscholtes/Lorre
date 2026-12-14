import Foundation
import SwiftUI
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#endif

extension AppViewModel {
    func toggleSelectedSessionPlayback() {
        guard canControlPlayback else { return }
        guard let session = selectedSession else { return }

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.preparePlaybackIfNeeded(for: session)
                if self.dependencies.playback.isPlaying {
                    self.dependencies.playback.pause()
                    self.refreshPlaybackState()
                    self.stopPlaybackMonitor()
                    await self.dependencies.metrics.log(name: "playback_paused", sessionId: session.id)
                } else {
                    try self.dependencies.playback.play()
                    self.refreshPlaybackState()
                    self.startPlaybackMonitor(sessionID: session.id)
                    await self.dependencies.metrics.log(name: "playback_started", sessionId: session.id)
                }
            } catch is CancellationError {
                return
            } catch {
                self.presentError(error, defaultTitle: "Playback unavailable")
                await self.dependencies.metrics.log(
                    name: "playback_toggle_failed",
                    sessionId: session.id,
                    attributes: ["error": error.localizedDescription]
                )
            }
        }
    }

    func stopSelectedSessionPlayback() {
        guard selectedSession != nil else { return }
        dependencies.playback.stop()
        stopPlaybackMonitor()
        refreshPlaybackState()
    }

    func pauseSelectedSessionPlayback() {
        guard selectedSession != nil else { return }
        dependencies.playback.pause()
        stopPlaybackMonitor()
        refreshPlaybackState()
    }

    func seekSelectedSessionPlayback(to startMs: Int, autoplay: Bool = true) {
        guard canControlPlayback else { return }
        guard let session = selectedSession else { return }

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.preparePlaybackIfNeeded(for: session)
                guard self.selectedSessionID == session.id else { return }
                self.dependencies.playback.seek(to: Double(startMs) / 1000)
                self.refreshPlaybackState()
                if autoplay {
                    try self.dependencies.playback.play()
                    self.refreshPlaybackState()
                    self.startPlaybackMonitor(sessionID: session.id)
                }
                await self.dependencies.metrics.log(
                    name: "playback_seek",
                    sessionId: session.id,
                    attributes: ["start_ms": "\(startMs)", "autoplay": autoplay ? "true" : "false"]
                )
            } catch is CancellationError {
                return
            } catch {
                self.presentError(error, defaultTitle: "Playback unavailable")
            }
        }
    }

    func seekSelectedSessionPlayback(toSeconds seconds: Double, autoplay: Bool = true) {
        let clampedMs = Int(max(0, (seconds * 1000).rounded()))
        seekSelectedSessionPlayback(to: clampedMs, autoplay: autoplay)
    }

    func seekSelectedSessionPlaybackBy(deltaSeconds: Double) {
        guard canControlPlayback else { return }
        guard let session = selectedSession else { return }
        let wasPlaying = isAudioPlaying

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.preparePlaybackIfNeeded(for: session)
                self.dependencies.playback.seek(to: self.dependencies.playback.currentTimeSeconds + deltaSeconds)
                self.refreshPlaybackState()
                if wasPlaying {
                    try self.dependencies.playback.play()
                    self.refreshPlaybackState()
                    self.startPlaybackMonitor(sessionID: session.id)
                }
            } catch is CancellationError {
                return
            } catch {
                self.presentError(error, defaultTitle: "Playback unavailable")
            }
        }
    }

    func setPlaybackRate(_ rate: Double) {
        let normalized = min(max(rate, 0.75), 1.5)
        dependencies.playback.setPlaybackRate(normalized)
        refreshPlaybackState()

        if let session = selectedSession {
            Task { [dependencies] in
                await dependencies.metrics.log(
                    name: "playback_rate_changed",
                    sessionId: session.id,
                    attributes: ["rate": String(format: "%.2f", normalized)]
                )
            }
        }
    }

    func isPlaybackSegmentActive(_ segmentID: UUID) -> Bool {
        activePlaybackSegmentID == segmentID
    }

    func preparePlaybackIfNeeded(for session: SessionManifest) async throws {
        guard session.hasRetainedAudio else {
            throw LorreError.playbackFailed("This session deleted its source audio after transcription for privacy.")
        }
        let sessionDirectory = await dependencies.store.sessionDirectoryURL(for: session.id)
        guard selectedSessionID == session.id else { throw CancellationError() }
        let audioURL = try SafeSessionFileResolver.fileURL(named: session.audioFileName, in: sessionDirectory)
        guard FileManager.default.fileExists(atPath: audioURL.path(percentEncoded: false)) else {
            throw LorreError.playbackFailed("Audio file is missing for this session.")
        }

        if dependencies.playback.preparedURL != audioURL {
            dependencies.playback.stop()
            try dependencies.playback.prepare(url: audioURL)
        }
        refreshPlaybackState()
    }

    /// Runs every 120 ms during playback. Only assign what changed: every
    /// assignment notifies the views that read the property, and the transcript
    /// list reads `activePlaybackSegmentID`.
    func refreshPlaybackState() {
        let playback = dependencies.playback
        if isAudioPlaying != playback.isPlaying { isAudioPlaying = playback.isPlaying }
        if playbackCurrentSeconds != playback.currentTimeSeconds { playbackCurrentSeconds = playback.currentTimeSeconds }
        if playbackDurationSeconds != playback.durationSeconds { playbackDurationSeconds = playback.durationSeconds }
        if playbackRate != playback.playbackRate { playbackRate = playback.playbackRate }
        updateActivePlaybackSegment()
    }

    func updateActivePlaybackSegment() {
        let activeID: UUID?
        if let transcript = activeTranscript {
            let currentMs = Int((playbackCurrentSeconds * 1000).rounded())
            activeID = transcript.segments.first { segment in
                currentMs >= segment.startMs && currentMs < max(segment.startMs + 1, segment.endMs)
            }?.id
        } else {
            activeID = nil
        }
        if activePlaybackSegmentID != activeID {
            activePlaybackSegmentID = activeID
        }
    }

    func startPlaybackMonitor(sessionID: UUID) {
        stopPlaybackMonitor()
        playbackMonitorTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await MainActor.run {
                    guard self.selectedSessionID == sessionID else {
                        self.stopPlaybackMonitor()
                        return
                    }
                    self.refreshPlaybackState()
                    if !self.isAudioPlaying {
                        self.stopPlaybackMonitor()
                    }
                }
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
    }

    func stopPlaybackMonitor() {
        playbackMonitorTask?.cancel()
        playbackMonitorTask = nil
    }

    func handlePlaybackFinished() {
        stopPlaybackMonitor()
        dependencies.playback.stop()
        refreshPlaybackState()
    }

    func stopPlaybackAndResetState() {
        dependencies.playback.stop()
        stopPlaybackMonitor()
        isAudioPlaying = false
        playbackCurrentSeconds = 0
        playbackDurationSeconds = 0
        playbackRate = dependencies.playback.playbackRate
        activePlaybackSegmentID = nil
        if selectedSessionID == nil {
            waveformLoadTask?.cancel()
            waveformLoadTask = nil
            isPlaybackWaveformLoading = false
            playbackWaveformBins = []
        }
    }

    func startWaveformLoading(for session: SessionManifest?) {
        waveformLoadTask?.cancel()
        waveformLoadTask = nil
        isPlaybackWaveformLoading = false

        guard let session else {
            playbackWaveformBins = []
            return
        }

        guard session.hasRetainedAudio else {
            waveformCache.removeValue(forKey: session.id)
            playbackWaveformBins = []
            return
        }

        if let cached = waveformCache[session.id] {
            playbackWaveformBins = cached
            return
        }

        guard session.status == .ready || session.status == .error else {
            playbackWaveformBins = []
            return
        }

        playbackWaveformBins = []
        isPlaybackWaveformLoading = true

        waveformLoadTask = Task { [weak self] in
            guard let self else { return }
            let sessionDirectory = await self.dependencies.store.sessionDirectoryURL(for: session.id)
            let audioURL: URL
            do {
                audioURL = try SafeSessionFileResolver.fileURL(named: session.audioFileName, in: sessionDirectory)
            } catch {
                await MainActor.run {
                    guard self.selectedSessionID == session.id else { return }
                    self.isPlaybackWaveformLoading = false
                    self.playbackWaveformBins = []
                }
                return
            }
            guard FileManager.default.fileExists(atPath: audioURL.path(percentEncoded: false)) else {
                await MainActor.run {
                    guard self.selectedSessionID == session.id else { return }
                    self.isPlaybackWaveformLoading = false
                    self.playbackWaveformBins = []
                }
                return
            }

            let bins = await Task.detached(priority: .utility) {
                (try? AudioWaveformExtractor.makeBins(from: audioURL, binCount: 96)) ?? []
            }.value

            await MainActor.run {
                guard self.selectedSessionID == session.id else { return }
                self.isPlaybackWaveformLoading = false
                self.playbackWaveformBins = bins
                if !bins.isEmpty {
                    self.waveformCache[session.id] = bins
                }
            }
        }
    }
}
