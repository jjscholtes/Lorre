import Foundation
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif
import UniformTypeIdentifiers

/// `@Observable` instead of `ObservableObject`: a view now re-renders only when a
/// property it actually reads changes. With `@Published`, every change (the
/// recording meter alone fires 20 times a second) invalidated every view that
/// held the view model, including the sidebar and the whole transcript.
@MainActor
@Observable
final class AppViewModel {
    static let unfiledFolderSelectionID = "__UNFILED__"
    var sessions: [SessionManifest] = [] {
        didSet {
            rebuildDerivedSessionStateIfNeeded()
            refreshTranscriptSearch()
        }
    }
    var folders: [SessionFolder] = [] {
        didSet { rebuildDerivedSessionStateIfNeeded() }
    }
    var transcriptSearchHits: [TranscriptSearchHit] = []
    var searchScrollTarget: TranscriptSearchHit?
    let transcriptSearchIndex = TranscriptSearchIndex()
    @ObservationIgnored var transcriptSearchTask: Task<Void, Never>?
    var searchQuery: String = "" {
        didSet {
            guard searchQuery != oldValue else { return }
            transcriptSearchHits = []
            rebuildDerivedSessionStateIfNeeded()
            refreshTranscriptSearch()
        }
    }
    var selectedFilter: ShelfFilter = .all {
        didSet { rebuildDerivedSessionStateIfNeeded() }
    }
    var selectedFolderID: String? {
        didSet { rebuildDerivedSessionStateIfNeeded() }
    }
    var selectedSessionID: UUID?
    var expandedViewFilters: Set<ShelfFilter> = [.all]
    var expandedFolderIDs: Set<String> = [AppViewModel.unfiledFolderSelectionID]
    var activeTranscript: TranscriptDocument?
    var isLoading = true
    var isRecording = false {
        didSet { updateSystemActivity() }
    }
    var isStartingRecording = false
    var isStoppingRecording = false
    var recordingElapsedSeconds: Double = 0
    var liveMeterSamples: [Double] = Array(repeating: 0.08, count: 28)
    var recorderStatusText: String = "Ready to record"
    var banner: AppBanner?
    var exportMessage: String?
    var isAudioPlaying = false
    var playbackCurrentSeconds: Double = 0
    var playbackDurationSeconds: Double = 0
    var playbackRate: Double = 1.0
    var playbackWaveformBins: [Double] = []
    var isPlaybackWaveformLoading = false
    var activePlaybackSegmentID: UUID?
    var fluidAudioStatus: String
    var runtimeCapabilities: RuntimeCapabilities
    var modelPreparationState: ModelPreparationState = .unknown
    var modelPreparationStatusLine: String = "Models not prepared yet"
    var modelPreparationDetailLine: String = "Models may download on first transcription."
    var modelPreparationProgress: Double?
    var modelPreparationLastPreparedAt: Date?
    var modelRegistryCustomBaseURL: String = ""
    var isSpeakerDiarizationEnabled: Bool = true
    var diarizationEngine: DiarizationEngine = .offlineVbx
    var diarizationExpectedSpeakerCountHint: DiarizationSpeakerCountHint = .auto
    var isDiarizationDebugExportEnabled: Bool = false
    var isVocabularyBoostingEnabled: Bool = false
    var customVocabularySimpleFormatTerms: String = ""
    var batchTranscriptionConfiguration = BatchTranscriptionConfiguration()
    var liveTranscriptionPreset: LiveTranscriptionPreset = .balanced
    var selectedRecordingSource: RecordingSource = .microphone
    var isLiveTranscriptionSupported: Bool = false
    var isLiveTranscriptionEnabled: Bool = false
    var isDeleteAudioAfterTranscriptionEnabled: Bool = false
    var isEchoCancellationEnabled: Bool = false
    var isTranscriptConfidenceVisible: Bool = false
    var automaticMarkdownExportConfiguration = AutomaticMarkdownExportConfiguration()
    var automaticMarkdownExportFileNameTemplate = AutomaticMarkdownExportConfiguration.defaultFileNameTemplate
    var callWatcherConfiguration = CallWatcherConfiguration()
    var callWatcherStatusLine: String = "Off"
    var callPromptCandidate: CallDetectionCandidate?
    var globalDictationConfiguration = GlobalDictationConfiguration()
    var globalDictationPhase: GlobalDictationPhase = .idle
    var globalDictationElapsedSeconds: Double = 0
    var globalDictationMeterSamples: [Double] = Array(repeating: 0.08, count: 28)
    var globalDictationTranscriptText: String = ""
    var globalDictationTargetLabel: String?
    var globalDictationStatusLine: String = "Ready"
    var globalDictationFailureCode: String?
    var liveTranscriptPreview: LiveTranscriptPreview?
    var knownSpeakers: [KnownSpeaker] = []
    var knownSpeakerDraftName: String = ""
    var knownSpeakerLibraryStatusLine: String = "No known speakers enrolled yet."
    var knownSpeakerOperationDescription: String?
    var isKnownSpeakerOperationInFlight = false
    var processingProgressSnapshots: [UUID: ProcessingSummary] = [:]
    let dependencies: AppDependencies
    @ObservationIgnored var started = false
    @ObservationIgnored var recordingClockTask: Task<Void, Never>?
    @ObservationIgnored var liveMeterTask: Task<Void, Never>?
    @ObservationIgnored var callWatcherTask: Task<Void, Never>?
    @ObservationIgnored var callPromptNotificationTask: Task<Void, Never>?
    @ObservationIgnored var globalDictationClockTask: Task<Void, Never>?
    @ObservationIgnored var globalDictationMeterTask: Task<Void, Never>?
    @ObservationIgnored var playbackMonitorTask: Task<Void, Never>?
    @ObservationIgnored var waveformLoadTask: Task<Void, Never>?
    @ObservationIgnored var recordingSourceChangeTask: Task<Void, Never>?
    var currentRecordingStartedAt: Date?
    var recordingSession: SessionManifest?
    var missingRecoveryAudio: Set<UUID> = []
    var activeRecordingSource: RecordingSource?
    var currentGlobalDictationStartedAt: Date?
    var currentGlobalDictationTarget: GlobalTextInsertionTarget?
    var callPromptCandidatesByFingerprint: [String: CallDetectionCandidate] = [:]
    var handledCallPromptActionFingerprints: Set<String> = []
    @ObservationIgnored var currentProcessingTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored var currentProcessingTaskTokens: [UUID: UUID] = [:]
    let transcriptPersistenceQueue = TranscriptPersistenceQueue()
    let processingGate = ProcessingGate()
    var activeProcessingJobCount = 0 {
        didSet { updateSystemActivity() }
    }
    let systemActivity = SystemActivityGuard()
    @ObservationIgnored var systemSleepObserver: NSObjectProtocol?
    @ObservationIgnored var transcriptPersistenceVersions: [UUID: Int] = [:]
    var cachedFilteredSessions: [SessionManifest] = []
    var cachedViewBrowserSessions: [ShelfFilter: [SessionManifest]] = [:]
    var cachedFolderBrowserSessions: [String: [SessionManifest]] = [:]
    var cachedAllFolderBrowserSessions: [SessionManifest] = []
    var cachedViewCounts: [ShelfFilter: Int] = [:]
    @ObservationIgnored var sidebarExpansionSaveTask: Task<Void, Never>?
    @ObservationIgnored var waveformCache: [UUID: [Double]] = [:]
    var isBatchingDerivedSessionState = false
    init(dependencies: AppDependencies) {
        self.dependencies = dependencies
        self.fluidAudioStatus = dependencies.fluidAudioStatus
        self.runtimeCapabilities = dependencies.runtimeCapabilities
        self.playbackRate = dependencies.playback.playbackRate
        self.modelPreparationState = .idle
        if dependencies.runtimeCapabilities.usesMockPipeline {
            self.modelPreparationStatusLine = "Mock processing pipeline active"
            self.modelPreparationDetailLine = "Model preparation completes instantly in mock mode."
        }
    }
    deinit {
        transcriptSearchTask?.cancel()
        recordingClockTask?.cancel()
        liveMeterTask?.cancel()
        callWatcherTask?.cancel()
        callPromptNotificationTask?.cancel()
        globalDictationClockTask?.cancel()
        globalDictationMeterTask?.cancel()
        playbackMonitorTask?.cancel()
        waveformLoadTask?.cancel()
        recordingSourceChangeTask?.cancel()
        sidebarExpansionSaveTask?.cancel()
        currentProcessingTasks.values.forEach { $0.cancel() }
    }
    func start() async {
        guard !started else { return }
        started = true
        await recoverInterruptedSessions()
        dependencies.playback.onPlaybackFinished = { [weak self] in
            Task { @MainActor in
                self?.handlePlaybackFinished()
            }
        }
        await refreshLiveTranscriptionSupport(for: selectedRecordingSource)
        await restoreModelPreparationStateFromSettings()
        registerGlobalDictationHotKeyIfNeeded()
        observeSystemSleep()
        startCallPromptNotificationActions()
        startCallWatcherIfNeeded()
        if callWatcherConfiguration.isEnabled {
            requestCallPromptNotificationAuthorization()
        }
        await reloadKnownSpeakers()
        await reloadFolders()
        await reloadSessions(selectMostRecentIfNeeded: true)
        isLoading = false
        await dependencies.metrics.log(name: "app_opened", attributes: ["fluid_audio": fluidAudioStatus])
    }
    var filteredSessions: [SessionManifest] { cachedFilteredSessions }
    /// What is lost if Lorre quits now, or nil when quitting is safe.
    var terminationWarning: TerminationWarning? {
        if hasActiveRecording {
            return .recording
        }
        if activeProcessingJobCount > 0 || !currentProcessingTasks.isEmpty {
            return .processing
        }
        return nil
    }
    /// Stops an active recording the normal way so its audio is saved, then
    /// returns. Gives up after `timeout` so quitting never hangs.
    func stopRecordingForTermination(timeout: Duration = .seconds(10)) async {
        if isRecording, !isStoppingRecording {
            stopRecordingTapped()
        }
        let deadline = ContinuousClock.now + timeout
        while hasActiveRecording, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
    func updateSystemActivity() {
        systemActivity.update(isRecording: isRecording, isProcessing: activeProcessingJobCount > 0)
    }
    func observeSystemSleep() {
        #if canImport(AppKit)
        guard systemSleepObserver == nil else { return }
        systemSleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleSystemWillSleep()
            }
        }
        #endif
    }
    /// Closing the lid suspends the audio engine anyway. Stopping first saves the
    /// recording cleanly instead of leaving a capture in an unknown state on wake.
    func handleSystemWillSleep() {
        guard isRecording, !isStoppingRecording else { return }
        stopRecordingTapped()
        banner = AppBanner(
            kind: .info,
            title: "Recording stopped for sleep",
            message: "Your Mac went to sleep, so Lorre stopped and saved the recording."
        )
        Task { [dependencies] in
            await dependencies.metrics.log(name: "record_stopped_for_sleep")
        }
    }
    var modelRegistrySummaryLabel: String {
        currentModelRegistryConfiguration().summaryLabel
    }
    var isCustomModelRegistryConfigured: Bool {
        !currentModelRegistryConfiguration().isDefault
    }
    var isAutomaticMarkdownExportEnabled: Bool {
        automaticMarkdownExportConfiguration.isEnabled
    }
    var hasAutomaticMarkdownExportFolder: Bool {
        automaticMarkdownExportConfiguration.hasFolder
    }
    var automaticMarkdownExportFolderLabel: String {
        automaticMarkdownExportConfiguration.folderDisplayName
    }
    var automaticMarkdownExportFolderPath: String? {
        automaticMarkdownExportConfiguration.folderPath
    }
    var automaticMarkdownExportSummary: String {
        if automaticMarkdownExportConfiguration.isEnabled {
            return "Writes a Markdown copy after each transcript finishes."
        }
        if automaticMarkdownExportConfiguration.hasFolder {
            return "Folder selected. Turn on automatic Markdown export to use it."
        }
        return "Choose a folder to enable automatic Markdown export."
    }
    var automaticMarkdownExportFileNamePreview: String {
        if let session = selectedSession, let transcript = activeTranscript {
            return AutomaticExportFileNameBuilder.fileName(
                session: session,
                transcript: transcript,
                template: automaticMarkdownExportFileNameTemplate
            )
        }
        return AutomaticExportFileNameBuilder.previewFileName(
            template: automaticMarkdownExportFileNameTemplate
        )
    }
    var automaticMarkdownExportTemplateSummary: String {
        "Tokens: {date}, {time}, {datetime}, {smart_title}, {keywords}, {session_title}, {speaker_count}, {language}."
    }
    var isCallWatcherEnabled: Bool {
        callWatcherConfiguration.isEnabled
    }
    var callWatcherDefaultSourceLabel: String {
        callWatcherConfiguration.defaultRecordingSource.label
    }
    var callWatcherSummary: String {
        if callWatcherConfiguration.isEnabled {
            return callWatcherStatusLine
        }
        return "Off. Enable it to get a prompt when Lorre sees likely call activity."
    }
    var callPromptDetail: String {
        guard let candidate = callPromptCandidate else { return "" }
        return "Likely call in \(candidate.appDisplayName). Start \(candidate.recommendedRecordingSource.label.lowercased()) recording?"
    }
    var isGlobalDictationEnabled: Bool {
        globalDictationConfiguration.isEnabled
    }
    var globalDictationShortcutChoices: [GlobalDictationShortcutChoice] {
        [.optionShiftD, .optionShiftSpace, .commandOptionShiftD]
    }
    var globalDictationShortcutLabel: String {
        globalDictationConfiguration.shortcut.label
    }
    var globalDictationSummary: String {
        if globalDictationConfiguration.isEnabled {
            return "Press \(globalDictationShortcutLabel) in another app to dictate into the focused text field."
        }
        return "Off. Enable it to dictate short snippets into other macOS apps."
    }
    var isGlobalDictationBusy: Bool {
        globalDictationPhase.isBusy
    }
    var isGlobalDictationOverlayVisible: Bool {
        globalDictationPhase != .idle
    }
    var globalDictationTitle: String {
        switch globalDictationPhase {
        case .idle:
            return "Global Dictation"
        case .listening:
            return "Listening"
        case .transcribing:
            return "Transcribing"
        case .inserting:
            return "Inserting text"
        case .inserted:
            return "Text inserted"
        case .failed:
            return "Dictation needs attention"
        }
    }
    var globalDictationDetail: String {
        switch globalDictationPhase {
        case .idle:
            return globalDictationSummary
        case .listening:
            return "Dictating for \(globalDictationTargetLabel ?? "focused app"). Press \(globalDictationShortcutLabel) again or choose Stop to insert."
        case .transcribing:
            return globalDictationStatusLine
        case .inserting:
            return "Sending text to \(globalDictationTargetLabel ?? "focused app")."
        case .inserted:
            return "Inserted into \(globalDictationTargetLabel ?? "the focused text field")."
        case .failed:
            if globalDictationTranscriptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return globalDictationStatusLine
            }
            return "\(globalDictationStatusLine) The dictated text is still available to copy."
        }
    }
    var customVocabularyTermLineCount: Int {
        VocabularyBoostingConfiguration(simpleFormatTerms: customVocabularySimpleFormatTerms)
            .simpleFormatEntries
            .count
    }
    var selectedSession: SessionManifest? {
        guard let selectedSessionID else { return nil }
        return sessions.first(where: { $0.id == selectedSessionID })
    }
    var hasActiveRecording: Bool {
        isRecording || isStoppingRecording
    }
    var isLiveEngineSelectionLocked: Bool {
        isStartingRecording || isRecording || isStoppingRecording || isGlobalDictationBusy
    }
    var isBrowsingArchivedSessionWhileRecording: Bool {
        hasActiveRecording && selectedSession != nil
    }
    var workStageRoute: WorkStageRoute {
        Self.makeWorkStageRoute(selectedSession: selectedSession)
    }
    var recorderShelfActionLabel: String {
        if hasActiveRecording {
            return selectedSession == nil ? "Recorder Open" : "Open Recorder"
        }
        if isStartingRecording {
            return "Starting…"
        }
        return "New Recording"
    }
    var activeRecordingHeadline: String {
        if isStoppingRecording {
            return "Finalizing active recording"
        }
        return "Active recording"
    }
    var activeRecordingDetail: String {
        if isStoppingRecording {
            return "Lorre is closing the capture and preparing a new session."
        }
        if selectedSession != nil {
            return "Capture stays live while you review archived recordings or export finished transcripts."
        }
        return "Capture is live. You can open older recordings without stopping."
    }
    var activeRecordingSourceBadge: String {
        (activeRecordingSource ?? selectedRecordingSource).shortLabel.uppercased()
    }
    var hasReadyTranscriptStage: Bool {
        if let session = selectedSession {
            return session.status == .ready || session.status == .error
        }
        return false
    }
    var visibleStageTitle: String {
        if hasActiveRecording && selectedSession == nil { return "Recorder" }
        if let session = selectedSession { return session.displayTitle }
        return "Recorder"
    }
    var visibleStageStatusLine: String {
        if isStartingRecording {
            return "Starting capture…"
        }
        if isRecording {
            return "Recording live • audio is stored locally"
        }
        if isStoppingRecording {
            return "Stopping capture and preparing session…"
        }
        if let session = selectedSession {
            if session.status == .processing {
                return processingSummary(for: session).progressLabel ?? "Processing"
            }
            if session.status == .error {
                return session.lastErrorMessage ?? "Processing failed"
            }
            if session.status == .ready {
                if !session.hasRetainedAudio {
                    return "Transcript ready • source audio deleted for privacy"
                }
                return activeTranscript?.segments.isEmpty == false
                    ? "Transcript ready for review"
                    : "Session ready"
            }
            return session.status.label
        }
        return recorderStatusText
    }
    var canControlPlayback: Bool {
        guard !isStartingRecording, !isRecording, !isStoppingRecording else { return false }
        guard let session = selectedSession else { return false }
        guard session.hasRetainedAudio else { return false }
        return session.status == .ready || session.status == .error
    }
    var playbackProgressFraction: Double {
        guard playbackDurationSeconds > 0 else { return 0 }
        return min(max(playbackCurrentSeconds / playbackDurationSeconds, 0), 1)
    }
    var playbackTimeLine: String {
        let current = Formatters.duration(playbackCurrentSeconds)
        let total = Formatters.duration(playbackDurationSeconds)
        return "\(current) / \(total)"
    }
    var playbackRateLabel: String {
        switch playbackRate {
        case 0.75:
            return "0.75x"
        case 1.25:
            return "1.25x"
        case 1.5:
            return "1.5x"
        default:
            return "1.0x"
        }
    }
    static func makeWorkStageRoute(selectedSession: SessionManifest?) -> WorkStageRoute {
        guard let session = selectedSession else { return .recorder }
        if session.status == .processing {
            return .processing(session.id)
        }
        return .transcript(session.id)
    }
    static func makeCuePlaybackPresentation(
        hasRetainedAudio: Bool,
        canControlPlayback: Bool,
        hasActiveRecording: Bool
    ) -> CuePlaybackPresentation {
        if !hasRetainedAudio {
            return CuePlaybackPresentation(
                statusLabel: "Playback unavailable",
                description: "Privacy Mode deleted the source audio for this session, so cue playback is unavailable.",
                iconName: "lock.fill"
            )
        }
        if hasActiveRecording {
            return CuePlaybackPresentation(
                statusLabel: "Playback paused during recording",
                description: "Stop the active recording before cueing or playing archived audio from this session.",
                iconName: "record.circle.fill"
            )
        }
        if !canControlPlayback {
            return CuePlaybackPresentation(
                statusLabel: "Cue Playback",
                description: "Cue playback becomes available once the session is ready.",
                iconName: "clock.fill"
            )
        }
        return CuePlaybackPresentation(
            statusLabel: "Cue Playback",
            description: "Click a fragment or timestamp to play from that point.",
            iconName: "play.fill"
        )
    }
    func clearBanner() {
        banner = nil
    }
    func presentError(_ error: Error, defaultTitle: String) {
        let mapped = UserFacingErrorMapper.map(error, defaultTitle: defaultTitle)
        banner = AppBanner(kind: .error, title: mapped.title, message: mapped.message)
    }
    func rebuildDerivedSessionState() {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let allSessions = sessions

        cachedViewCounts = [
            .all: allSessions.count,
            .processing: allSessions.filter { $0.status == .processing }.count,
            .ready: allSessions.filter { $0.status == .ready }.count,
            .errors: allSessions.filter { $0.status == .error }.count
        ]

        let searchMatched: [SessionManifest]
        if query.isEmpty {
            searchMatched = allSessions
        } else {
            let contentMatches = Set(transcriptSearchHits.map(\.sessionID))
            searchMatched = allSessions.filter { session in
                let haystack = [
                    session.displayTitle,
                    session.status.label,
                    session.normalizedNotes,
                    folderName(for: session.folderId),
                    session.lastErrorMessage ?? ""
                ].joined(separator: " ").lowercased()
                return haystack.contains(query) || contentMatches.contains(session.id)
            }
        }

        cachedAllFolderBrowserSessions = searchMatched
        var folderBuckets: [String: [SessionManifest]] = [:]
        for session in searchMatched {
            let key = session.folderId ?? Self.unfiledFolderSelectionID
            folderBuckets[key, default: []].append(session)
        }
        cachedFolderBrowserSessions = folderBuckets

        cachedViewBrowserSessions = [
            .all: searchMatched,
            .processing: searchMatched.filter { $0.status == .processing },
            .ready: searchMatched.filter { $0.status == .ready },
            .errors: searchMatched.filter { $0.status == .error }
        ]

        let filteredByView = cachedViewBrowserSessions[selectedFilter] ?? []
        if let selectedFolderID {
            if selectedFolderID == Self.unfiledFolderSelectionID {
                cachedFilteredSessions = filteredByView.filter { $0.folderId == nil }
            } else {
                cachedFilteredSessions = filteredByView.filter { $0.folderId == selectedFolderID }
            }
        } else {
            cachedFilteredSessions = filteredByView
        }
    }
    func rebuildDerivedSessionStateIfNeeded() {
        guard !isBatchingDerivedSessionState else { return }
        rebuildDerivedSessionState()
    }
}
