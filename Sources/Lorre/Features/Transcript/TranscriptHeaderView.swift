import SwiftUI

struct TranscriptHeaderView: View {
    var viewModel: AppViewModel
    let session: SessionManifest
    let transcript: TranscriptDocument?
    @State private var isShowingRenameAlert = false
    @State private var isShowingDeleteConfirmation = false
    @State private var isShowingRetranscribeConfirmation = false
    @State private var isShowingNotesSheet = false
    @State private var renameDraft = ""
    @State private var notesDraft = ""
    @State private var scrubberDraftSeconds: Double?
    @State private var resumePlaybackAfterScrub = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.x3) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: DS.Space.x4) {
                    headerSummary
                    Spacer(minLength: DS.Space.x2)
                    actionBarWide
                }

                VStack(alignment: .leading, spacing: DS.Space.x3) {
                    headerSummary
                    actionBarCompact
                }
            }

            if viewModel.canControlPlayback {
                playbackPanel
            }

            if let exportMessage = viewModel.exportMessage {
                HStack(spacing: DS.Space.x2) {
                    CapsLabel(text: "Export")
                    Text(exportMessage)
                        .font(DS.FontStyle.helper)
                        .foregroundStyle(DS.ColorToken.fgSecondary)
                }
            }
        }
        .padding(DS.Space.x4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsPanelSurface(cornerRadius: DS.Radius.lg)
        .background(
            TranscriptKeyboardShortcutMonitor { action in
                handleKeyboardShortcut(action)
            }
        )
        .onAppear {
            syncNotesDraftFromSession()
        }
        .onChange(of: session.id) { _, _ in
            syncNotesDraftFromSession()
        }
        .onChange(of: session.notes) { _, _ in
            if !isShowingNotesSheet {
                syncNotesDraftFromSession()
            }
        }
        .alert("Rename Recording", isPresented: $isShowingRenameAlert) {
            TextField("Recording name", text: $renameDraft)
            Button("Save") {
                viewModel.renameSelectedSession(to: renameDraft)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Choose a clearer session name for the transcript and exports.")
        }
        .confirmationDialog(
            "Re-transcribe this session?",
            isPresented: $isShowingRetranscribeConfirmation,
            titleVisibility: .visible
        ) {
            Button("Re-transcribe with \(viewModel.batchTranscriptionConfiguration.mode.label)") {
                viewModel.performSessionAction(.retranscribe, for: session.id)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Lorre replaces the transcript with a new run using the current model settings. The current version, including your edits, is kept in the session's transcript history.")
        }
        .confirmationDialog("Delete this session?", isPresented: $isShowingDeleteConfirmation, titleVisibility: .visible) {
            Button("Delete Session", role: .destructive) {
                viewModel.performSessionAction(.delete, for: session.id)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the session audio, transcript, and local exports from Lorre storage.")
        }
        .sheet(isPresented: $isShowingNotesSheet) {
            SessionNotesSheet(
                title: session.displayTitle,
                notes: $notesDraft,
                hasSavedNotes: !session.normalizedNotes.isEmpty,
                onSave: {
                    viewModel.saveSelectedSessionNotes(notesDraft)
                },
                onClear: {
                    notesDraft = ""
                    viewModel.saveSelectedSessionNotes("")
                }
            )
        }
    }

    private var headerSummary: some View {
        VStack(alignment: .leading, spacing: DS.Space.x2) {
            Text(session.displayTitle)
                .font(DS.FontStyle.appTitle)
                .foregroundStyle(DS.ColorToken.fgPrimary)

            Text(
                Formatters.sessionMetadata(
                    date: session.recordedAt ?? session.createdAt,
                    durationSeconds: session.durationSeconds
                )
            )
            .font(DS.FontStyle.mono)
            .foregroundStyle(DS.ColorToken.fgSecondary)

            HStack(spacing: DS.Space.x2) {
                CapsLabel(text: "Folder")
                Button {
                    viewModel.openFolderForSelectedSession()
                } label: {
                    HStack(spacing: DS.Space.x1) {
                        Image(systemName: "folder")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(DS.ColorToken.fgSecondary)
                        Text(viewModel.folderName(for: session.folderId))
                            .font(DS.FontStyle.helper)
                            .foregroundStyle(DS.ColorToken.fgSecondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, DS.Space.x2)
                    .padding(.vertical, DS.Space.x1)
                    .dsPanelSurface(alt: true, cornerRadius: DS.Radius.sm)
                }
                .buttonStyle(.plain)
                .help("Show this folder in the session shelf")
            }

            if let audioDeletedAt = session.audioDeletedAt {
                HStack(alignment: .top, spacing: DS.Space.x2) {
                    CapsLabel(text: "Privacy")
                    Text("Source audio deleted on \(audioDeletedAt.formatted(date: .abbreviated, time: .shortened)). Playback and waveform review are unavailable for this session.")
                        .font(DS.FontStyle.helper)
                        .foregroundStyle(DS.ColorToken.fgSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let transcript {
                IndexRailView(
                    mode: .speakerSummary(viewModel.speakerSummaryBins(for: transcript)),
                    height: 8
                )
            } else {
                IndexRailView(mode: .idleTicks, height: 8)
            }
        }
    }

    private var playbackPanel: some View {
        VStack(alignment: .leading, spacing: DS.Space.x2) {
            HStack(spacing: DS.Space.x2) {
                CapsLabel(text: "Transport")
                Text(scrubberTimeLine)
                    .font(DS.FontStyle.mono)
                    .foregroundStyle(DS.ColorToken.fgSecondary)
                if viewModel.isAudioPlaying {
                    CapsLabel(text: "Playing")
                }
                if viewModel.isPlaybackWaveformLoading {
                    Text("Analyzing waveform…")
                        .font(DS.FontStyle.helper)
                        .foregroundStyle(DS.ColorToken.fgSecondary)
                }
                Spacer(minLength: 0)
                noteIconControl
            }

            VStack(alignment: .leading, spacing: DS.Space.x2) {
                if viewModel.playbackWaveformBins.isEmpty {
                    IndexRailView(mode: .progress(viewModel.playbackProgressFraction), height: 8)
                        .frame(maxWidth: .infinity)
                } else {
                    WaveformStripView(
                        bins: viewModel.playbackWaveformBins,
                        progress: viewModel.playbackProgressFraction
                    )
                    .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30)
                }

                Slider(
                    value: Binding(
                        get: {
                            scrubberDraftSeconds ?? viewModel.playbackCurrentSeconds
                        },
                        set: { scrubberDraftSeconds = $0 }
                    ),
                    in: 0...max(viewModel.playbackDurationSeconds, 0.001),
                    onEditingChanged: handleScrubberEditingChanged
                )
                .tint(DS.ColorToken.fgPrimary)

                playbackTransportStrip
            }
            .padding(DS.Space.x2)
            .dsPanelSurface(alt: true, cornerRadius: DS.Radius.sm)
        }
    }

    private var actionBarWide: some View {
        HStack(spacing: DS.Space.x2) {
            moveToFolderControl
            revealFilesControl
            if shouldShowRetryControl {
                retryProcessingControl
            }
            if shouldShowRetranscribeControl {
                reclusterSpeakersControl
                retranscribeControl
            }
            renameControl
            deleteControl
            if !viewModel.canControlPlayback {
                noteIconControl
            }
            exportControl
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var actionBarCompact: some View {
        VStack(alignment: .leading, spacing: DS.Space.x2) {
            HStack(spacing: DS.Space.x2) {
                moveToFolderControl
                if !viewModel.canControlPlayback {
                    noteIconControl
                }
                exportControl
            }
            HStack(spacing: DS.Space.x2) {
                revealFilesControl
                if shouldShowRetryControl {
                    retryProcessingControl
                }
                if shouldShowRetranscribeControl {
                    retranscribeControl
                }
                renameControl
                deleteControl
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var playbackTransportStrip: some View {
        VStack(alignment: .leading, spacing: DS.Space.x1_5) {
            HStack(spacing: DS.Space.x2) {
                HStack(spacing: DS.Space.x1) {
                    transportJumpButton(label: "-5", systemImage: "gobackward.5") {
                        viewModel.seekSelectedSessionPlaybackBy(deltaSeconds: -5)
                    }
                    playPauseControl
                    stopControl
                    transportJumpButton(label: "+5", systemImage: "goforward.5") {
                        viewModel.seekSelectedSessionPlaybackBy(deltaSeconds: 5)
                    }
                }
                .padding(DS.Space.x1)
                .dsPanelSurface(alt: true, cornerRadius: DS.Radius.sm)

                playbackSpeedControl
            }
        }
    }

    @ViewBuilder
    private func transportJumpButton(
        label: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
                Text(label)
            }
            .frame(minWidth: 44)
        }
        .buttonStyle(SecondaryControlButtonStyle())
        .disabled(!viewModel.canControlPlayback)
    }

    private var playPauseControl: some View {
        Button {
            viewModel.toggleSelectedSessionPlayback()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: viewModel.isAudioPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 10, weight: .semibold))
                Text(viewModel.isAudioPlaying ? "Pause" : "Play")
            }
            .frame(minWidth: 62)
        }
        .buttonStyle(PrimaryControlButtonStyle())
        .disabled(!viewModel.canControlPlayback)
    }

    private var stopControl: some View {
        Button {
            viewModel.stopSelectedSessionPlayback()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 9, weight: .semibold))
                Text("Stop")
            }
            .frame(minWidth: 56)
        }
        .buttonStyle(SecondaryControlButtonStyle())
        .disabled(!viewModel.canControlPlayback || (!viewModel.isAudioPlaying && viewModel.playbackCurrentSeconds <= 0))
    }

    private var playbackSpeedControl: some View {
        Menu {
            Button("0.75x") { viewModel.setPlaybackRate(0.75) }
            Button("1.0x") { viewModel.setPlaybackRate(1.0) }
            Button("1.25x") { viewModel.setPlaybackRate(1.25) }
            Button("1.5x") { viewModel.setPlaybackRate(1.5) }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "speedometer")
                    .font(.system(size: 10, weight: .semibold))
                Text(viewModel.playbackRateLabel)
            }
            .frame(minWidth: 68)
        }
        .buttonStyle(SecondaryControlButtonStyle())
        .disabled(!viewModel.canControlPlayback)
    }

    private var moveToFolderControl: some View {
        Menu {
            Button("Unfiled") {
                viewModel.moveSelectedSessionToFolder(nil)
            }
            Divider()
            ForEach(viewModel.folders) { folder in
                Button(folder.name) {
                    viewModel.moveSelectedSessionToFolder(folder.id)
                }
            }
        } label: {
            Text("Move to Folder")
        }
        .buttonStyle(SecondaryControlButtonStyle())
        .disabled(!actionState(.moveToFolder).isEnabled)
    }

    private var revealFilesControl: some View {
        Button("Reveal Files") {
            viewModel.performSessionAction(.revealFiles, for: session.id)
        }
        .buttonStyle(SecondaryControlButtonStyle())
        .disabled(!actionState(.revealFiles).isEnabled)
    }

    private var retryProcessingControl: some View {
        Button(SessionAction.retryProcessing.title) {
            viewModel.performSessionAction(.retryProcessing, for: session.id)
        }
        .buttonStyle(SecondaryControlButtonStyle())
        .disabled(!actionState(.retryProcessing).isEnabled)
    }

    private var reclusterSpeakersControl: some View {
        Menu {
            ForEach(DiarizationSpeakerCountHint.tuningPresets, id: \.self) { hint in
                Button(hint.detailLabel) {
                    viewModel.reclusterSpeakers(session.id, expectedSpeakers: hint)
                }
            }
        } label: {
            Image(systemName: "person.2.wave.2")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 20, height: 18)
        }
        .buttonStyle(SecondaryControlButtonStyle())
        .help("Re-cluster speakers without re-transcribing")
    }

    private var retranscribeControl: some View {
        let state = actionState(.retranscribe)
        return Button(SessionAction.retranscribe.title) {
            isShowingRetranscribeConfirmation = true
        }
        .buttonStyle(SecondaryControlButtonStyle())
        .disabled(!state.isEnabled)
        .help(state.disabledReason ?? "Process this session again with the current model settings.")
    }

    private var noteIconControl: some View {
        Button {
            syncNotesDraftFromSession()
            isShowingNotesSheet = true
        } label: {
            HStack(spacing: 5) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DS.ColorToken.fgPrimary)
                        .frame(width: 15, height: 15)

                    if !session.normalizedNotes.isEmpty {
                        Circle()
                            .fill(DS.ColorToken.black)
                            .frame(width: 5, height: 5)
                            .offset(x: 3, y: -3)
                    }
                }

                Text("Note")
                    .font(DS.FontStyle.control)
                    .foregroundStyle(DS.ColorToken.fgPrimary)
            }
            .padding(.horizontal, DS.Space.x2)
            .padding(.vertical, DS.Space.x1)
            .dsPanelSurface(alt: true, cornerRadius: DS.Radius.sm)
        }
        .buttonStyle(.plain)
        .help(session.normalizedNotes.isEmpty ? "Add session note" : "Edit session note")
    }

    private var renameControl: some View {
        Button("Rename") {
            renameDraft = session.displayTitle
            isShowingRenameAlert = true
        }
        .buttonStyle(SecondaryControlButtonStyle())
        .disabled(!actionState(.rename).isEnabled)
    }

    private var deleteControl: some View {
        Button("Delete") {
            isShowingDeleteConfirmation = true
        }
        .buttonStyle(SecondaryControlButtonStyle())
        .disabled(!actionState(.delete).isEnabled)
    }

    private var exportControl: some View {
        Menu {
            Button("Markdown…") {
                viewModel.exportSelectedSession(format: .markdown)
            }
            Button("Plain Text…") {
                viewModel.exportSelectedSession(format: .plainText)
            }
            Button("JSON…") {
                viewModel.exportSelectedSession(format: .json)
            }
        } label: {
            Text("Export")
        }
        .buttonStyle(PrimaryControlButtonStyle())
        .disabled(!actionState(.exportTranscript).isEnabled)
    }

    private var shouldShowRetranscribeControl: Bool {
        viewModel.sessionActions(for: .transcriptHeader, session: session, transcript: transcript)
            .contains(where: { $0.action == .retranscribe })
    }

    private var shouldShowRetryControl: Bool {
        viewModel.sessionActions(for: .transcriptHeader, session: session, transcript: transcript)
            .contains(where: { $0.action == .retryProcessing })
    }

    private func actionState(_ action: SessionAction) -> SessionActionState {
        viewModel.sessionActionState(action, for: session, transcript: transcript)
    }

    private var scrubberTimeLine: String {
        if let scrubberDraftSeconds {
            return "\(Formatters.duration(scrubberDraftSeconds)) / \(Formatters.duration(viewModel.playbackDurationSeconds))"
        }
        return viewModel.playbackTimeLine
    }

    private func handleScrubberEditingChanged(_ isEditing: Bool) {
        if isEditing {
            resumePlaybackAfterScrub = viewModel.isAudioPlaying
            if viewModel.isAudioPlaying {
                viewModel.pauseSelectedSessionPlayback()
            }
            return
        }

        let target = scrubberDraftSeconds ?? viewModel.playbackCurrentSeconds
        scrubberDraftSeconds = nil
        viewModel.seekSelectedSessionPlayback(toSeconds: target, autoplay: resumePlaybackAfterScrub)
        resumePlaybackAfterScrub = false
    }

    private func handleKeyboardShortcut(_ action: TranscriptKeyboardAction) {
        guard !isShowingRenameAlert, !isShowingDeleteConfirmation, !isShowingRetranscribeConfirmation, !isShowingNotesSheet else { return }
        switch action {
        case .togglePlayPause:
            viewModel.toggleSelectedSessionPlayback()
        case .pause:
            viewModel.pauseSelectedSessionPlayback()
        case .seekBackward:
            viewModel.seekSelectedSessionPlaybackBy(deltaSeconds: -5)
        case .seekForward:
            viewModel.seekSelectedSessionPlaybackBy(deltaSeconds: 5)
        case .export:
            viewModel.exportSelectedSessionWithDefaultShortcut()
        case .deleteSession:
            isShowingDeleteConfirmation = true
        }
    }

    private func syncNotesDraftFromSession() {
        notesDraft = session.notes ?? ""
    }
}
