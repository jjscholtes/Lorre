import Foundation
import SwiftUI
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#endif

extension AppViewModel {
    func exportSelectedSession(format: ExportFormat) {
        guard let session = selectedSession else { return }
        guard let transcript = activeTranscript, transcript.sessionId == session.id else {
            banner = AppBanner(kind: .error, title: "No transcript yet", message: "Wait until processing completes before exporting.")
            return
        }
        guard session.status == .ready else { return }
        guard let destinationURL = chooseExportDestinationURL(session: session, format: format) else {
            Task { [dependencies] in
                await dependencies.metrics.log(name: "export_cancelled", sessionId: session.id, attributes: ["format": format.rawValue])
            }
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                let exportedURL = try await self.dependencies.exporter.export(
                    session: session,
                    transcript: transcript,
                    format: format,
                    destinationURL: destinationURL
                )

                let updated = try await self.dependencies.store.updateSession(id: session.id) { session in
                    session.exports.append(
                        ExportRecord(format: format, fileName: exportedURL.lastPathComponent)
                    )
                    session.updatedAt = Date()
                    session.dirtyFlags = .clean
                }
                await self.reloadSessions(selectMostRecentIfNeeded: false)
                self.selectedSessionID = updated.id
                self.exportMessage = "Exported \(format.label) to \(exportedURL.lastPathComponent)"
                self.banner = AppBanner(kind: .success, title: "Export complete", message: exportedURL.path(percentEncoded: false))
                await self.dependencies.metrics.log(
                    name: "export_succeeded",
                    sessionId: updated.id,
                    attributes: ["format": format.rawValue, "file": exportedURL.lastPathComponent]
                )
            } catch {
                self.presentError(error, defaultTitle: "Export failed")
                await self.dependencies.metrics.log(
                    name: "export_failed",
                    sessionId: session.id,
                    attributes: ["format": format.rawValue, "error": error.localizedDescription]
                )
            }
        }
    }

    func exportSelectedSessionWithDefaultShortcut() {
        exportSelectedSession(format: .markdown)
    }

    func updateSegmentText(sessionID: UUID, segmentID: UUID, text: String) {
        guard var transcript = activeTranscript, transcript.sessionId == sessionID else { return }
        guard let index = transcript.segments.firstIndex(where: { $0.id == segmentID }) else { return }
        guard transcript.segments[index].text != text else { return }
        transcript.segments[index].text = text
        transcript.segments[index].isEdited = true
        transcript.segments[index].lastEditedAt = Date()
        transcript.updatedAt = Date()
        activeTranscript = transcript
        markSessionDirty(sessionID: sessionID, transcriptEdited: true)
        persistTranscript(transcript, sessionID: sessionID)
    }

    func assignSpeaker(sessionID: UUID, segmentID: UUID, speakerID: String) {
        guard var transcript = activeTranscript, transcript.sessionId == sessionID else { return }
        guard let index = transcript.segments.firstIndex(where: { $0.id == segmentID }) else { return }
        transcript.segments[index].speakerId = speakerID
        transcript.segments[index].sourceSpeakerId = speakerID
        transcript.segments[index].isEdited = true
        transcript.segments[index].lastEditedAt = Date()
        transcript.updatedAt = Date()
        activeTranscript = transcript
        markSessionDirty(sessionID: sessionID, transcriptEdited: true, speakerEdited: true)
        persistTranscript(transcript, sessionID: sessionID)
    }

    func renameSpeaker(sessionID: UUID, speakerID: String, to newName: String) {
        guard var transcript = activeTranscript, transcript.sessionId == sessionID else { return }
        let normalized = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = transcript.speakers.firstIndex(where: { $0.id == speakerID }) else { return }
        transcript.speakers[index].displayName = normalized.isEmpty ? transcript.speakers[index].safeDisplayName : normalized
        transcript.speakers[index].isUserRenamed = true
        transcript.updatedAt = Date()
        activeTranscript = transcript
        markSessionDirty(sessionID: sessionID, speakerEdited: true)
        persistTranscript(transcript, sessionID: sessionID)
    }

    func importKnownSpeaker() {
        guard let sourceURL = chooseKnownSpeakerSampleURL(title: "Choose Speaker Enrollment Clip") else {
            return
        }
        let fallbackName = sourceURL.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        let selectedName = normalizedKnownSpeakerName(
            from: knownSpeakerDraftName,
            fallback: fallbackName.isEmpty ? "Known Speaker" : fallbackName
        )
        enrollKnownSpeaker(
            displayName: selectedName,
            sourceURL: sourceURL,
            replacing: nil
        )
    }

    func reenrollKnownSpeaker(_ speakerID: String) {
        guard let speaker = knownSpeakers.first(where: { $0.id == speakerID }) else { return }
        guard let sourceURL = chooseKnownSpeakerSampleURL(
            title: "Choose Updated Enrollment Clip for \(speaker.safeDisplayName)"
        ) else {
            return
        }
        enrollKnownSpeaker(
            displayName: speaker.safeDisplayName,
            sourceURL: sourceURL,
            replacing: speaker
        )
    }

    func deleteKnownSpeaker(_ speakerID: String) {
        guard let speaker = knownSpeakers.first(where: { $0.id == speakerID }) else { return }
        isKnownSpeakerOperationInFlight = true
        knownSpeakerOperationDescription = "Removing \(speaker.safeDisplayName)…"

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.dependencies.knownSpeakerStore.deleteSpeaker(id: speakerID)
                await self.reloadKnownSpeakers()
                await self.dependencies.metrics.log(
                    name: "known_speaker_deleted",
                    attributes: ["speaker_id": speakerID]
                )
                await MainActor.run {
                    self.banner = AppBanner(
                        kind: .success,
                        title: "Speaker removed",
                        message: "\(speaker.safeDisplayName) will no longer be used for automatic labeling."
                    )
                    self.isKnownSpeakerOperationInFlight = false
                    self.knownSpeakerOperationDescription = nil
                }
            } catch {
                await MainActor.run {
                    self.isKnownSpeakerOperationInFlight = false
                    self.knownSpeakerOperationDescription = nil
                    self.presentError(error, defaultTitle: "Could not remove speaker")
                }
            }
        }
    }

    func speakerSummaryBins(for transcript: TranscriptDocument?) -> [IndexRailSpeakerBin] {
        guard let transcript else { return [] }
        let counts = Dictionary(grouping: transcript.segments, by: { $0.speakerId ?? "UNK" })
            .mapValues(\.count)
        return transcript.speakers.compactMap { speaker in
            guard let count = counts[speaker.id], count > 0 else { return nil }
            return IndexRailSpeakerBin(id: speaker.id, variant: speaker.styleVariant, weight: Double(count))
        }
    }

    func persistTranscript(_ transcript: TranscriptDocument, sessionID: UUID) {
        let version = (transcriptPersistenceVersions[sessionID] ?? 0) + 1
        transcriptPersistenceVersions[sessionID] = version
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.transcriptPersistenceQueue.save(transcript, using: self.dependencies.store)
                guard self.transcriptPersistenceVersions[sessionID] == version else {
                    return
                }
                await self.transcriptSearchIndex.invalidate(sessionID)
                if self.sessions.contains(where: { $0.id == sessionID }) {
                    let updated = try await self.dependencies.store.updateSession(id: sessionID) { session in
                        session.dirtyFlags.transcriptEdited = false
                        session.dirtyFlags.speakerEdited = false
                        session.transcriptFileName = "transcript.json"
                        session.updatedAt = Date()
                    }
                    if let index = self.sessions.firstIndex(where: { $0.id == updated.id }) {
                        self.sessions[index] = updated
                    }
                }
            } catch {
                await MainActor.run {
                    self.presentError(error, defaultTitle: "Save failed")
                }
            }
        }
    }

    func exportMarkdownAutomaticallyIfNeeded(
        sessionID: UUID,
        transcript: TranscriptDocument
    ) async -> URL? {
        let configuration = automaticMarkdownExportConfiguration
        guard configuration.isEnabled, let folderURL = configuration.folderURL else {
            return nil
        }

        do {
            guard let session = try await dependencies.store.loadSession(id: sessionID) else {
                throw LorreError.sessionNotFound
            }

            let suggestedFileName = dependencies.exporter.suggestedFileName(session: session, format: .markdown)
            let automaticFileName = AutomaticExportFileNameBuilder.fileName(
                session: session,
                transcript: transcript,
                template: configuration.fileNameTemplate
            )
            let destinationURL = uniqueExportDestinationURL(
                in: folderURL,
                suggestedFileName: automaticFileName.isEmpty ? suggestedFileName : automaticFileName
            )
            let exportedURL = try await dependencies.exporter.export(
                session: session,
                transcript: transcript,
                format: .markdown,
                destinationURL: destinationURL
            )

            _ = try await dependencies.store.updateSession(id: sessionID) { session in
                session.exports.append(
                    ExportRecord(format: .markdown, fileName: exportedURL.lastPathComponent)
                )
                session.updatedAt = Date()
            }

            exportMessage = "Auto-exported Markdown to \(exportedURL.lastPathComponent)"
            banner = AppBanner(
                kind: .success,
                title: "Markdown exported",
                message: exportedURL.path(percentEncoded: false)
            )
            await dependencies.metrics.log(
                name: "automatic_markdown_export_succeeded",
                sessionId: sessionID,
                attributes: ["file": exportedURL.lastPathComponent]
            )
            return exportedURL
        } catch {
            banner = AppBanner(
                kind: .error,
                title: "Automatic export failed",
                message: "Transcript saved, but Lorre could not write Markdown to \(configuration.folderDisplayName). \(error.localizedDescription)"
            )
            await dependencies.metrics.log(
                name: "automatic_markdown_export_failed",
                sessionId: sessionID,
                attributes: ["error": error.localizedDescription]
            )
            return nil
        }
    }

    func uniqueExportDestinationURL(in folderURL: URL, suggestedFileName: String) -> URL {
        let candidate = folderURL.appendingPathComponent(suggestedFileName, isDirectory: false)
        let path = candidate.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else {
            return candidate
        }

        let baseName = candidate.deletingPathExtension().lastPathComponent
        let pathExtension = candidate.pathExtension
        for suffix in 2...999 {
            let fileName = pathExtension.isEmpty
                ? "\(baseName)-\(suffix)"
                : "\(baseName)-\(suffix).\(pathExtension)"
            let next = folderURL.appendingPathComponent(fileName, isDirectory: false)
            if !FileManager.default.fileExists(atPath: next.path(percentEncoded: false)) {
                return next
            }
        }
        return folderURL.appendingPathComponent(UUID().uuidString + ".md", isDirectory: false)
    }

    func chooseExportDestinationURL(session: SessionManifest, format: ExportFormat) -> URL? {
        #if canImport(AppKit)
        let savePanel = NSSavePanel()
        savePanel.canCreateDirectories = true
        savePanel.isExtensionHidden = false
        savePanel.nameFieldStringValue = dependencies.exporter.suggestedFileName(session: session, format: format)
        savePanel.allowedContentTypes = [utType(for: format)]
        let response = savePanel.runModal()
        guard response == .OK else { return nil }
        return savePanel.url
        #else
        return nil
        #endif
    }

    func chooseAutomaticMarkdownExportFolderURL() -> URL? {
        #if canImport(AppKit)
        let panel = NSOpenPanel()
        panel.title = "Choose Automatic Markdown Export Folder"
        panel.prompt = "Use Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        let response = panel.runModal()
        guard response == .OK else { return nil }
        return panel.url
        #else
        return nil
        #endif
    }

    func utType(for format: ExportFormat) -> UTType {
        switch format {
        case .markdown:
            return UTType(filenameExtension: "md") ?? .plainText
        case .plainText:
            return .plainText
        case .json:
            return .json
        }
    }

    func reloadKnownSpeakers() async {
        do {
            let speakers = try await dependencies.knownSpeakerStore.load()
            self.knownSpeakers = speakers
            self.knownSpeakerLibraryStatusLine = knownSpeakerLibrarySummary(for: speakers)
            await pushKnownSpeakersToServices()
        } catch {
            presentError(error, defaultTitle: "Could not load speaker library")
            self.knownSpeakers = []
            self.knownSpeakerLibraryStatusLine = knownSpeakerLibrarySummary(for: [])
            await pushKnownSpeakersToServices()
        }
    }

    func pushKnownSpeakersToServices() async {
        await dependencies.diarization.setKnownSpeakers(knownSpeakers)
        await dependencies.recorder.setKnownSpeakers(knownSpeakers)
    }

    func knownSpeakerLibrarySummary(for speakers: [KnownSpeaker]) -> String {
        guard !speakers.isEmpty else {
            return "No enrolled speakers yet. Add a short clean voice sample to relabel recurring speakers automatically."
        }

        let totalEnrollments = speakers.reduce(0) { $0 + $1.enrollmentCount }
        return "\(speakers.count) enrolled speaker\(speakers.count == 1 ? "" : "s") available for offline relabeling and live speaker hints (\(totalEnrollments) enrollment clip\(totalEnrollments == 1 ? "" : "s"))."
    }

    func normalizedKnownSpeakerName(from rawValue: String, fallback: String) -> String {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    func enrollKnownSpeaker(
        displayName: String,
        sourceURL: URL,
        replacing existingSpeaker: KnownSpeaker?
    ) {
        isKnownSpeakerOperationInFlight = true
        knownSpeakerOperationDescription = existingSpeaker == nil
            ? "Enrolling \(displayName)…"
            : "Updating \(displayName)…"
        applyCurrentRuntimeConfiguration()

        Task { [weak self] in
            guard let self else { return }
            let hasScopedAccess = sourceURL.startAccessingSecurityScopedResource()
            defer {
                if hasScopedAccess {
                    sourceURL.stopAccessingSecurityScopedResource()
                }
            }

            do {
                if self.supportsAdvancedFluidAudioFeatures {
                    try await self.dependencies.speakerEnrollment.ensureModelsReady { [weak self] update in
                        guard let self else { return }
                        await MainActor.run {
                            self.knownSpeakerOperationDescription = update.detail ?? update.label
                        }
                    }
                }

                let enrollment = try await self.dependencies.speakerEnrollment.makeEnrollment(from: sourceURL)
                if let existingSpeaker {
                    var updatedSpeaker = existingSpeaker
                    updatedSpeaker.displayName = displayName
                    updatedSpeaker.embedding = enrollment.embedding
                    updatedSpeaker.updatedAt = Date()
                    updatedSpeaker.enrollmentCount += 1
                    _ = try await self.dependencies.knownSpeakerStore.updateSpeaker(
                        updatedSpeaker,
                        replacingReferenceAudioAt: sourceURL,
                        enrollmentData: enrollment
                    )
                } else {
                    _ = try await self.dependencies.knownSpeakerStore.saveNewSpeaker(
                        displayName: displayName,
                        embedding: enrollment.embedding,
                        referenceAudioURL: sourceURL,
                        enrollmentData: enrollment
                    )
                }

                await self.reloadKnownSpeakers()
                await self.dependencies.metrics.log(
                    name: existingSpeaker == nil ? "known_speaker_enrolled" : "known_speaker_reenrolled",
                    attributes: ["speaker_name": displayName]
                )

                await MainActor.run {
                    self.knownSpeakerDraftName = existingSpeaker == nil ? "" : self.knownSpeakerDraftName
                    self.isKnownSpeakerOperationInFlight = false
                    self.knownSpeakerOperationDescription = nil
                    self.banner = AppBanner(
                        kind: .success,
                        title: existingSpeaker == nil ? "Speaker enrolled" : "Speaker updated",
                        message: "\(displayName) is now available for automatic speaker labeling."
                    )
                }
            } catch {
                await MainActor.run {
                    self.isKnownSpeakerOperationInFlight = false
                    self.knownSpeakerOperationDescription = nil
                    self.presentError(error, defaultTitle: existingSpeaker == nil ? "Could not enroll speaker" : "Could not update speaker")
                }
            }
        }
    }

    func chooseKnownSpeakerSampleURL(title: String) -> URL? {
        #if canImport(AppKit)
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = "Use Clip"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.audio]
        return panel.runModal() == .OK ? panel.url : nil
        #else
        return nil
        #endif
    }
}
