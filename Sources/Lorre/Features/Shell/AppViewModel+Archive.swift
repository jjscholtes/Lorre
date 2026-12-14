import Foundation
import SwiftUI
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#endif

extension AppViewModel {
    func sessionActions(
        for surface: SessionActionSurface,
        session: SessionManifest,
        transcript: TranscriptDocument? = nil
    ) -> [SessionActionState] {
        let actions: [SessionAction]
        switch surface {
        case .shelfContextMenu:
            switch session.status {
            case .error:
                actions = [.revealFiles, .retryProcessing, .rename, .moveToFolder, .delete]
            case .ready:
                actions = [.revealFiles, .retranscribe, .rename, .moveToFolder, .delete]
            default:
                actions = [.revealFiles, .rename, .moveToFolder, .delete]
            }
        case .transcriptHeader:
            switch session.status {
            case .error:
                actions = [.moveToFolder, .revealFiles, .retryProcessing, .rename, .delete, .exportTranscript]
            case .ready:
                actions = [.moveToFolder, .revealFiles, .retranscribe, .rename, .delete, .exportTranscript]
            default:
                actions = [.moveToFolder, .revealFiles, .rename, .delete, .exportTranscript]
            }
        case .processingStage:
            actions = [.revealFiles]
        case .errorState:
            actions = [.retryProcessing, .revealFiles, .delete]
        }
        return actions.map { sessionActionState($0, for: session, transcript: transcript) }
    }

    func sessionActionState(
        _ action: SessionAction,
        for session: SessionManifest,
        transcript: TranscriptDocument? = nil
    ) -> SessionActionState {
        let exists = sessions.contains(where: { $0.id == session.id })
        guard exists else {
            return SessionActionState(action: action, isEnabled: false, disabledReason: "Session is no longer available.")
        }

        switch action {
        case .moveToFolder, .revealFiles, .rename, .delete:
            return SessionActionState(action: action, isEnabled: true, disabledReason: nil)
        case .retryProcessing:
            guard session.status == .error else {
                return SessionActionState(action: action, isEnabled: false, disabledReason: "Only failed sessions can be retried.")
            }
            guard session.hasRetainedAudio else {
                return SessionActionState(action: action, isEnabled: false, disabledReason: "Source audio was deleted for this session.")
            }
            if missingRecoveryAudio.contains(session.id) {
                return SessionActionState(action: action, isEnabled: false, disabledReason: "Source audio is missing. Inspect the session files.")
            }
            return SessionActionState(action: action, isEnabled: true, disabledReason: nil)
        case .retranscribe:
            guard session.status == .ready else {
                return SessionActionState(action: action, isEnabled: false, disabledReason: "Only finished sessions can be re-transcribed.")
            }
            guard session.hasRetainedAudio else {
                return SessionActionState(action: action, isEnabled: false, disabledReason: "Source audio was deleted for this session.")
            }
            guard currentProcessingTasks[session.id] == nil else {
                return SessionActionState(action: action, isEnabled: false, disabledReason: "This session is already being processed.")
            }
            return SessionActionState(action: action, isEnabled: true, disabledReason: nil)
        case .exportTranscript:
            guard session.status == .ready else {
                return SessionActionState(action: action, isEnabled: false, disabledReason: "Export is available after processing completes.")
            }
            guard transcript != nil else {
                return SessionActionState(action: action, isEnabled: false, disabledReason: "No transcript is loaded for export.")
            }
            return SessionActionState(action: action, isEnabled: true, disabledReason: nil)
        }
    }

    func canPerformSessionAction(
        _ action: SessionAction,
        for session: SessionManifest,
        transcript: TranscriptDocument? = nil
    ) -> Bool {
        sessionActionState(action, for: session, transcript: transcript).isEnabled
    }

    func performSessionAction(_ action: SessionAction, for sessionID: UUID) {
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        let state = sessionActionState(action, for: session, transcript: activeTranscript)
        guard state.isEnabled else { return }

        switch action {
        case .revealFiles:
            revealFiles(for: sessionID)
        case .retryProcessing:
            retryProcessing(sessionID)
        case .retranscribe:
            retranscribe(sessionID)
        case .delete:
            deleteSession(sessionID)
        case .exportTranscript:
            if selectedSessionID != sessionID {
                selectSession(session)
                return
            }
            exportSelectedSessionWithDefaultShortcut()
        case .moveToFolder, .rename:
            break
        }
    }

    func count(for filter: ShelfFilter) -> Int {
        cachedViewCounts[filter] ?? 0
    }

    func countForFolder(_ folderID: String?) -> Int {
        sessionsForFolderBrowser(folderID).count
    }

    func folderName(for folderID: String?) -> String {
        guard let folderID else { return "Unfiled" }
        return folders.first(where: { $0.id == folderID })?.name ?? folderID
    }

    func sessionsForFolderBrowser(_ folderID: String?) -> [SessionManifest] {
        guard let folderID else { return cachedAllFolderBrowserSessions }
        return cachedFolderBrowserSessions[folderID] ?? []
    }

    func sessionsForViewBrowser(_ filter: ShelfFilter) -> [SessionManifest] {
        cachedViewBrowserSessions[filter] ?? []
    }

    func toggleSidebarViewExpansion(_ filter: ShelfFilter) {
        if expandedViewFilters.contains(filter) {
            expandedViewFilters.remove(filter)
        } else {
            expandedViewFilters.insert(filter)
        }
        persistSidebarExpansionState()
    }

    func toggleSidebarFolderExpansion(_ folderID: String) {
        if expandedFolderIDs.contains(folderID) {
            expandedFolderIDs.remove(folderID)
        } else {
            expandedFolderIDs.insert(folderID)
        }
        persistSidebarExpansionState()
    }

    func selectFolderFilter(_ folderID: String?) {
        // "Open folder" should feel deterministic: show the folder contents, not a stale
        // status/search-filtered view from a previous shelf state.
        isBatchingDerivedSessionState = true
        if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            searchQuery = ""
        }
        selectedFilter = .all
        selectedFolderID = folderID
        isBatchingDerivedSessionState = false
        rebuildDerivedSessionState()

        let sessionsInFolder = sessions.filter { session in
            if let folderID {
                if folderID == Self.unfiledFolderSelectionID {
                    return session.folderId == nil
                }
                return session.folderId == folderID
            }
            return true
        }

        if let current = selectedSession, sessionsInFolder.contains(where: { $0.id == current.id }) {
            return
        }
        // Folder selection should reveal the list, not force-open a recording.
        selectSession(nil)
    }

    func openFolderForSelectedSession() {
        guard let session = selectedSession else { return }
        let targetFolderID = session.folderId ?? Self.unfiledFolderSelectionID
        selectFolderFilter(targetFolderID)
        banner = nil
        exportMessage = nil

        Task { [dependencies] in
            await dependencies.metrics.log(
                name: "folder_opened_from_session",
                sessionId: session.id,
                attributes: ["folder_id": targetFolderID]
            )
        }
    }

    func moveSession(_ sessionID: UUID, to folderID: String?) {
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        guard session.folderId != folderID else { return }

        Task { [weak self] in
            guard let self else { return }
            do {
                let updatedSession = try await self.dependencies.store.updateSession(id: sessionID) { session in
                    session.folderId = folderID
                    session.updatedAt = Date()
                }
                await self.reloadSessions(selectMostRecentIfNeeded: false)
                await MainActor.run {
                    if self.selectedSessionID == updatedSession.id {
                        self.selectedSessionID = updatedSession.id
                    }
                    let label = self.folderName(for: folderID)
                    self.banner = AppBanner(kind: .success, title: "Moved to folder", message: "\(updatedSession.displayTitle) → \(label)")
                }
                await self.dependencies.metrics.log(
                    name: "session_moved_to_folder",
                    sessionId: updatedSession.id,
                    attributes: ["folder_id": folderID ?? "unfiled"]
                )
            } catch {
                await MainActor.run {
                    self.presentError(error, defaultTitle: "Move to folder failed")
                }
                await self.dependencies.metrics.log(
                    name: "session_move_to_folder_failed",
                    sessionId: session.id,
                    attributes: ["error": error.localizedDescription]
                )
            }
        }
    }

    func openSearchHit(_ hit: TranscriptSearchHit) {
        guard let session = sessions.first(where: { $0.id == hit.sessionID }) else { return }
        selectSession(session)
        searchScrollTarget = hit
        if canControlPlayback {
            seekSelectedSessionPlayback(to: hit.startMs, autoplay: false)
        }
    }

    func didScrollToSearchHit(_ hit: TranscriptSearchHit) {
        if searchScrollTarget == hit { searchScrollTarget = nil }
    }

    func refreshTranscriptSearch() {
        transcriptSearchTask?.cancel()
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        transcriptSearchTask = Task { [weak self, transcriptSearchIndex, sessions, dependencies] in
            let hits = await transcriptSearchIndex.search(query, sessions: sessions, store: dependencies.store)
            guard !Task.isCancelled, let self else { return }
            self.transcriptSearchHits = hits
            self.rebuildDerivedSessionStateIfNeeded()
        }
    }

    func selectSession(_ session: SessionManifest?) {
        searchScrollTarget = nil
        if session?.id != selectedSessionID { activeTranscript = nil }
        stopPlaybackAndResetState()
        liveTranscriptPreview = nil
        selectedSessionID = session?.id
        banner = nil
        exportMessage = nil
        startWaveformLoading(for: session)
        if let session {
            Task { [dependencies] in
                await dependencies.metrics.log(
                    name: "session_opened",
                    sessionId: session.id,
                    attributes: ["status": session.status.rawValue]
                )
            }
        }
        Task {
            await loadTranscriptForSelectedSession()
        }
    }

    func revealSelectedSessionFiles() {
        guard let sessionID = selectedSession?.id else { return }
        revealFiles(for: sessionID)
    }

    func deleteSelectedSessionConfirmed() {
        guard let sessionID = selectedSession?.id else { return }
        deleteSession(sessionID)
    }

    func createFolder(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        Task { [weak self] in
            guard let self else { return }
            do {
                let folder = try await self.dependencies.settings.createFolder(named: trimmed)
                await self.reloadFolders()
                await MainActor.run {
                    self.selectedFolderID = folder.id
                    self.expandedFolderIDs.insert(folder.id)
                    self.banner = AppBanner(kind: .success, title: "Folder created", message: folder.name)
                }
                self.persistSidebarExpansionState()
                await self.dependencies.metrics.log(name: "folder_created", attributes: ["folder_id": folder.id])
            } catch {
                await MainActor.run {
                    self.presentError(error, defaultTitle: "Could not create folder")
                }
                await self.dependencies.metrics.log(
                    name: "folder_create_failed",
                    attributes: ["error": error.localizedDescription]
                )
            }
        }
    }

    func renameFolder(_ folderID: String, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard folders.contains(where: { $0.id == folderID }) else { return }

        Task { [weak self] in
            guard let self else { return }
            do {
                let renamed = try await self.dependencies.settings.renameFolder(id: folderID, to: trimmed)
                await self.reloadFolders()
                await MainActor.run {
                    self.banner = AppBanner(kind: .success, title: "Folder renamed", message: renamed.name)
                }
                await self.dependencies.metrics.log(
                    name: "folder_renamed",
                    attributes: ["folder_id": folderID]
                )
            } catch {
                await MainActor.run {
                    self.presentError(error, defaultTitle: "Could not rename folder")
                }
            }
        }
    }

    func deleteFolder(_ folderID: String) {
        guard folders.contains(where: { $0.id == folderID }) else { return }

        Task { [weak self] in
            guard let self else { return }
            do {
                let affected = self.sessions.filter { $0.folderId == folderID }
                for session in affected {
                    _ = try await self.dependencies.store.updateSession(id: session.id) { session in
                        session.folderId = nil
                        session.updatedAt = Date()
                    }
                }

                try await self.dependencies.settings.deleteFolder(id: folderID)
                await self.reloadFolders()
                await self.reloadSessions(selectMostRecentIfNeeded: false)

                await MainActor.run {
                    if self.selectedFolderID == folderID {
                        self.selectedFolderID = nil
                    }
                    self.expandedFolderIDs.remove(folderID)
                    self.banner = AppBanner(
                        kind: .success,
                        title: "Folder deleted",
                        message: affected.isEmpty
                            ? "Folder removed."
                            : "\(affected.count) recording(s) moved to Unfiled."
                    )
                }
                self.persistSidebarExpansionState()

                await self.dependencies.metrics.log(
                    name: "folder_deleted",
                    attributes: ["folder_id": folderID, "moved_sessions": "\(affected.count)"]
                )
            } catch {
                await MainActor.run {
                    self.presentError(error, defaultTitle: "Could not delete folder")
                }
            }
        }
    }

    func moveSelectedSessionToFolder(_ folderID: String?) {
        guard let sessionID = selectedSession?.id else { return }
        moveSession(sessionID, to: folderID)
    }

    func renameSelectedSession(to newName: String) {
        guard let sessionID = selectedSession?.id else { return }
        renameSession(sessionID, to: newName)
    }

    func saveSelectedSessionNotes(_ notes: String) {
        guard let sessionID = selectedSession?.id else { return }
        saveSessionNotes(sessionID, notes: notes)
    }

    func renameSession(_ sessionID: UUID, to newName: String) {
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard session.title != trimmed else { return }

        Task { [weak self] in
            guard let self else { return }
            do {
                let updatedSession = try await self.dependencies.store.updateSession(id: sessionID) { session in
                    session.title = trimmed
                    session.updatedAt = Date()
                    session.dirtyFlags.titleEdited = true
                }
                await self.reloadSessions(selectMostRecentIfNeeded: false)
                await MainActor.run {
                    self.banner = AppBanner(kind: .success, title: "Session renamed", message: trimmed)
                }
                await self.dependencies.metrics.log(name: "session_renamed", sessionId: updatedSession.id)
            } catch {
                await MainActor.run {
                    self.presentError(error, defaultTitle: "Rename failed")
                }
            }
        }
    }

    func saveSessionNotes(_ sessionID: UUID, notes: String) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        let original = sessions[index]
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized: String? = trimmed.isEmpty ? nil : trimmed
        guard sessions[index].notes != normalized else { return }

        var updated = sessions[index]
        updated.notes = normalized
        updated.updatedAt = Date()
        sessions[index] = updated
        let updatedAt = updated.updatedAt

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.dependencies.store.updateSession(id: sessionID) { session in
                    session.notes = normalized
                    session.updatedAt = updatedAt
                }
                await self.dependencies.metrics.log(
                    name: "session_notes_saved",
                    sessionId: sessionID,
                    attributes: ["has_notes": normalized == nil ? "false" : "true"]
                )
                await MainActor.run {
                    self.banner = AppBanner(
                        kind: .success,
                        title: normalized == nil ? "Notes cleared" : "Notes saved",
                        message: normalized == nil
                            ? "Session notes were removed."
                            : "Session notes saved locally."
                    )
                }
            } catch {
                await MainActor.run {
                    if let restoreIndex = self.sessions.firstIndex(where: { $0.id == sessionID }) {
                        self.sessions[restoreIndex] = original
                    }
                    self.presentError(error, defaultTitle: "Could not save notes")
                }
                await self.reloadSessions(selectMostRecentIfNeeded: false)
            }
        }
    }

    func revealFiles(for sessionID: UUID) {
        guard sessions.contains(where: { $0.id == sessionID }) else { return }

        Task { [weak self] in
            guard let self else { return }
            let folderURL = await self.dependencies.store.sessionDirectoryURL(for: sessionID)
            let opened: Bool
            #if canImport(AppKit)
            opened = NSWorkspace.shared.open(folderURL)
            #else
            opened = false
            #endif

            if opened {
                await self.dependencies.metrics.log(name: "session_reveal_files", sessionId: sessionID)
            } else {
                await MainActor.run {
                    self.presentError(
                        LorreError.revealFilesFailed("Finder could not open \(folderURL.lastPathComponent)."),
                        defaultTitle: "Could not open Finder"
                    )
                }
            }
        }
    }

    func deleteSession(_ sessionID: UUID) {
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        let wasSelected = (selectedSessionID == sessionID)

        currentProcessingTasks[sessionID]?.cancel()
        currentProcessingTasks[sessionID] = nil
        currentProcessingTaskTokens[sessionID] = nil
        if wasSelected {
            stopPlaybackAndResetState()
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.dependencies.store.deleteSession(id: sessionID)
                await self.dependencies.metrics.log(name: "session_deleted", sessionId: sessionID)
                await self.reloadSessions(selectMostRecentIfNeeded: false)
                await MainActor.run {
                    if wasSelected {
                        self.selectedSessionID = nil
                        self.activeTranscript = nil
                        self.playbackWaveformBins = []
                    }
                    self.banner = AppBanner(kind: .success, title: "Session deleted", message: session.displayTitle)
                }
            } catch {
                await MainActor.run {
                    self.presentError(
                        LorreError.deleteSessionFailed(error.localizedDescription),
                        defaultTitle: "Delete failed"
                    )
                }
                await self.dependencies.metrics.log(
                    name: "session_delete_failed",
                    sessionId: sessionID,
                    attributes: ["error": error.localizedDescription]
                )
            }
        }
    }

    func reloadSessions(selectMostRecentIfNeeded: Bool) async {
        do {
            let loaded = try await dependencies.store.loadSessions()
            sessions = loaded.filter { $0.id != recordingSession?.id }
            let processingIDs = Set(loaded.filter { $0.status == .processing }.map(\.id))
            processingProgressSnapshots = processingProgressSnapshots.filter { processingIDs.contains($0.key) }

            if let selectedSessionID, !loaded.contains(where: { $0.id == selectedSessionID }) {
                self.selectedSessionID = nil
                activeTranscript = nil
            }

            if selectMostRecentIfNeeded, self.selectedSessionID == nil {
                self.selectedSessionID = loaded.first(where: { $0.status == .ready })?.id
                    ?? loaded.first(where: { $0.status == .processing })?.id
                    ?? loaded.first?.id
                await loadTranscriptForSelectedSession()
                self.startWaveformLoading(for: self.selectedSession)
            }
        } catch {
            presentError(error, defaultTitle: "Could not load sessions")
        }
    }

    func reloadFolders() async {
        do {
            folders = try await dependencies.settings.loadFolders()
            if let selectedFolderID,
               selectedFolderID != Self.unfiledFolderSelectionID,
               !folders.contains(where: { $0.id == selectedFolderID }) {
                self.selectedFolderID = nil
            }
        } catch {
            presentError(error, defaultTitle: "Could not load folders")
        }
    }

    func filterMatches(_ session: SessionManifest) -> Bool {
        switch selectedFilter {
        case .all:
            return true
        case .processing:
            return session.status == .processing
        case .ready:
            return session.status == .ready
        case .errors:
            return session.status == .error
        }
    }

    func folderMatches(_ session: SessionManifest) -> Bool {
        guard let selectedFolderID else { return true }
        if selectedFolderID == Self.unfiledFolderSelectionID {
            return session.folderId == nil
        }
        return session.folderId == selectedFolderID
    }

    func markSessionDirty(sessionID: UUID, transcriptEdited: Bool = false, speakerEdited: Bool = false) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        sessions[index].dirtyFlags.transcriptEdited = sessions[index].dirtyFlags.transcriptEdited || transcriptEdited
        sessions[index].dirtyFlags.speakerEdited = sessions[index].dirtyFlags.speakerEdited || speakerEdited
        sessions[index].updatedAt = Date()
    }

    func persistSidebarExpansionState() {
        let viewFilterIDs = expandedViewFilters.map(\.rawValue).sorted()
        let folderIDs = expandedFolderIDs.sorted()
        sidebarExpansionSaveTask?.cancel()
        sidebarExpansionSaveTask = Task { [dependencies] in
            do {
                _ = try await dependencies.settings.saveSidebarExpansion(
                    expandedViewFilterIDs: viewFilterIDs,
                    expandedFolderIDs: folderIDs
                )
            } catch {
                await dependencies.metrics.log(
                    name: "sidebar_expansion_save_failed",
                    attributes: ["error": error.localizedDescription]
                )
            }
        }
    }
}
