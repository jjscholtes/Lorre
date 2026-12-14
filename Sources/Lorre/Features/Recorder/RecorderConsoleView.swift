import SwiftUI

struct RecorderConsoleView: View {
    var viewModel: AppViewModel
    @State private var isShowingCancelRecordingConfirmation = false
    @State private var isShowingKnownSpeakerLibrary = false

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: DS.Space.x4) {
                if viewModel.isRecording || viewModel.isStoppingRecording {
                    recordingConsole
                } else {
                    setupConsole
                }

                Spacer(minLength: 0)
            }
            .frame(maxWidth: 940, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .confirmationDialog(
            "Cancel this recording?",
            isPresented: $isShowingCancelRecordingConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete In-Progress Session", role: .destructive) {
                viewModel.cancelRecordingTapped()
            }
            Button("Keep Recording", role: .cancel) {}
        } message: {
            Text("This will stop recording immediately. The in-progress session and audio will be deleted.")
        }
    }

    private var recordingConsole: some View {
        VStack(alignment: .leading, spacing: DS.Space.x4) {
            HStack(alignment: .center, spacing: DS.Space.x4) {
                VStack(alignment: .leading, spacing: DS.Space.x1) {
                    CapsLabel(text: "Record")
                    Text(viewModel.isStoppingRecording ? "Stopping…" : "Recording \(viewModel.selectedRecordingSource.label)")
                        .font(DS.FontStyle.panelTitle)
                        .foregroundStyle(DS.ColorToken.fgPrimary)
                }

                Spacer()

                Text(Formatters.duration(viewModel.recordingElapsedSeconds))
                    .font(DS.FontStyle.timer)
                    .foregroundStyle(DS.ColorToken.fgPrimary)
            }

            Text("Audio capture is stored locally. Stop to create a session and begin transcript processing.")
                .font(DS.FontStyle.body)
                .foregroundStyle(DS.ColorToken.fgSecondary)

            if viewModel.isDeleteAudioAfterTranscriptionEnabled {
                Text("Privacy mode is on. After the transcript is saved, Lorre will delete the source audio and keep the transcript and exports.")
                    .font(DS.FontStyle.helper)
                    .foregroundStyle(DS.ColorToken.fgSecondary)
            }

            LiveMeterRailView(viewModel: viewModel, height: 24)
                .frame(maxWidth: .infinity)
                .padding(.vertical, DS.Space.x2)

            if viewModel.isLiveTranscriptionSupported && viewModel.isLiveTranscriptionEnabled {
                LiveTranscriptPreviewCard(viewModel: viewModel)
            }

            HStack(spacing: DS.Space.x2) {
                Button("Stop Recording") {
                    viewModel.stopRecordingTapped()
                }
                .buttonStyle(PrimaryControlButtonStyle())
                .disabled(viewModel.isStoppingRecording)

                Button("Cancel Recording") {
                    isShowingCancelRecordingConfirmation = true
                }
                .buttonStyle(SecondaryControlButtonStyle())
                .disabled(viewModel.isStoppingRecording)
            }
        }
        .padding(DS.Space.x4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsPanelSurface(cornerRadius: DS.Radius.lg)
    }

    private var setupConsole: some View {
        VStack(alignment: .leading, spacing: DS.Space.x4) {
            RecorderSetupHeaderView()
            RecorderSectionDivider()
            RecorderSourceQuickAccessView(viewModel: viewModel)
            RecorderLivePreviewQuickAccessView(viewModel: viewModel)
            RecorderInsetPanel {
                VStack(alignment: .leading, spacing: DS.Space.x3) {
                    RecorderPrivacyQuickAccessView(viewModel: viewModel)
                    RecorderSectionDivider()
                    RecorderProcessingProfileView(
                        viewModel: viewModel,
                        isShowingKnownSpeakerLibrary: $isShowingKnownSpeakerLibrary
                    )
                }
            }

            RecorderStartDockView(viewModel: viewModel) {
                viewModel.startRecordingTapped()
            }
        }
        .padding(DS.Space.x4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsPanelSurface(cornerRadius: DS.Radius.lg)
    }
}

struct RecorderSetupHeaderView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.x3) {
            titleBlock

            IndexRailView(mode: .idleTicks, height: 8)
                .frame(maxWidth: .infinity)
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: DS.Space.x1_5) {
            CapsLabel(text: "Recorder")
            Text("Arm the capture, then start.")
                .font(DS.FontStyle.panelTitle)
                .foregroundStyle(DS.ColorToken.fgPrimary)
        }
    }
}

struct RecorderInsetPanel<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(DS.Space.x3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dsPanelSurface(alt: true, cornerRadius: DS.Radius.md)
    }
}

struct RecorderSectionDivider: View {
    var body: some View {
        Rectangle()
            .fill(DS.ColorToken.borderSoft)
            .frame(height: 1)
    }
}

struct RecorderStartDockView: View {
    var viewModel: AppViewModel
    let onStart: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.x3) {
            startButton

            if viewModel.selectedRecordingSource.includesSystemAudio {
                Text("Lorre will show the native picker after you press Start Recording so you can choose the app, window, or display audio.")
                    .font(DS.FontStyle.helper)
                    .foregroundStyle(DS.ColorToken.fgSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            IndexRailView(mode: .idleTicks, height: 8)
                .frame(maxWidth: .infinity)
        }
        .padding(DS.Space.x4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsPanelSurface(alt: true, cornerRadius: DS.Radius.lg)
    }

    private var startButton: some View {
        Button(action: onStart) {
            HStack(spacing: DS.Space.x2) {
                ZStack {
                    Circle()
                        .stroke(DS.ColorToken.white.opacity(0.34), lineWidth: 1)
                        .frame(width: 20, height: 20)

                    Circle()
                        .fill(DS.ColorToken.white)
                        .frame(width: 7, height: 7)
                }

                Text("Start Recording")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DS.ColorToken.white)

                Spacer(minLength: DS.Space.x2)

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DS.ColorToken.white.opacity(0.76))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(RecorderStartActionButtonStyle())
        .disabled(viewModel.isStartingRecording)
        .accessibilityHint("Starts \(viewModel.selectedRecordingSource.label.lowercased()) recording with the current privacy and processing profile")
    }
}

struct RecorderSummaryBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(DS.FontStyle.mono)
            .foregroundStyle(DS.ColorToken.fgSecondary)
            .padding(.horizontal, DS.Space.x2)
            .padding(.vertical, 5)
            .background(
                Capsule(style: .continuous)
                    .fill(DS.ColorToken.bgPanel)
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(DS.ColorToken.borderSoft, lineWidth: 1)
            )
    }
}

struct RecorderSourceQuickAccessView: View {
    var viewModel: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.x2) {
            HStack(spacing: DS.Space.x2) {
                CapsLabel(text: "Capture Mode")
                Text(viewModel.selectedRecordingSource.shortLabel.uppercased())
                    .font(DS.FontStyle.control)
                    .foregroundStyle(DS.ColorToken.fgSecondary)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Space.x2) {
                    ForEach(RecordingSource.allCases) { source in
                        Button(source.label) {
                            viewModel.setRecordingSource(source)
                        }
                        .buttonStyle(
                            RecorderSourceOptionButtonStyle(
                                isSelected: viewModel.selectedRecordingSource == source,
                                iconName: sourceIcon(for: source),
                                detail: sourceDetail(for: source)
                            )
                        )
                        .disabled(isLockedDuringCapture)
                    }
                }

                VStack(spacing: DS.Space.x2) {
                    ForEach(RecordingSource.allCases) { source in
                        Button(source.label) {
                            viewModel.setRecordingSource(source)
                        }
                        .buttonStyle(
                            RecorderSourceOptionButtonStyle(
                                isSelected: viewModel.selectedRecordingSource == source,
                                iconName: sourceIcon(for: source),
                                detail: sourceDetail(for: source)
                            )
                        )
                        .disabled(isLockedDuringCapture)
                    }
                }
            }

            if viewModel.selectedRecordingSource.includesSystemAudio {
                Text("After start, Lorre opens the native picker so you can choose the app, window, or display audio to capture.")
                    .font(DS.FontStyle.helper)
                    .foregroundStyle(DS.ColorToken.fgSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if isLockedDuringCapture {
                Text("Finish or cancel the current recording to change the source.")
                    .font(DS.FontStyle.helper)
                    .foregroundStyle(DS.ColorToken.fgTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var isLockedDuringCapture: Bool {
        viewModel.isStartingRecording || viewModel.isRecording || viewModel.isStoppingRecording
    }

    private func sourceDetail(for source: RecordingSource) -> String {
        switch source {
        case .microphone:
            return "Your voice only"
        case .systemAudio:
            return "Mac audio only"
        case .microphoneAndSystemAudio:
            return "Your voice + Mac audio"
        }
    }

    private func sourceIcon(for source: RecordingSource) -> String {
        switch source {
        case .microphone:
            return "mic.fill"
        case .systemAudio:
            return "speaker.wave.2.fill"
        case .microphoneAndSystemAudio:
            return "waveform.badge.mic"
        }
    }
}

struct RecorderSourceOptionButtonStyle: ButtonStyle {
    let isSelected: Bool
    let iconName: String
    let detail: String

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .center, spacing: DS.Space.x2) {
            iconBadge

            VStack(alignment: .leading, spacing: 2) {
                configuration.label
                    .font(DS.FontStyle.control)
                    .foregroundStyle(isSelected ? DS.ColorToken.white : DS.ColorToken.fgPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(1)

                Text(detail)
                    .font(DS.FontStyle.helper)
                    .foregroundStyle(isSelected ? DS.ColorToken.white.opacity(0.82) : DS.ColorToken.fgSecondary)
                    .lineLimit(1)
            }

            if isSelected {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DS.ColorToken.white)
            }
        }
        .padding(.horizontal, DS.Space.x2_5)
        .padding(.vertical, DS.Space.x2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                .fill(isSelected ? DS.ColorToken.black.opacity(configuration.isPressed ? 0.92 : 1) : .clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                .stroke(
                    isSelected ? DS.ColorToken.white.opacity(0.12) : DS.ColorToken.borderSoft,
                    lineWidth: 1
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
    }

    private var iconBadge: some View {
        ZStack {
            RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                .fill(isSelected ? DS.ColorToken.white.opacity(0.12) : .clear)
                .frame(width: 30, height: 30)

            RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                .stroke(isSelected ? DS.ColorToken.white.opacity(0.16) : DS.ColorToken.borderSoft, lineWidth: 1)
                .frame(width: 30, height: 30)

            Image(systemName: iconName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isSelected ? DS.ColorToken.white : DS.ColorToken.fgSecondary)
        }
    }
}

struct RecorderStartActionButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && isEnabled

        configuration.label
            .padding(.horizontal, DS.Space.x3)
            .padding(.vertical, DS.Space.x2)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                    .fill(
                        isEnabled
                            ? DS.ColorToken.black.opacity(pressed ? 0.92 : 1)
                            : DS.ColorToken.bgPanelAlt
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                    .stroke(
                        isEnabled
                            ? DS.ColorToken.white.opacity(0.08)
                            : DS.ColorToken.borderStrong,
                        lineWidth: 1
                    )
            )
            .opacity(isEnabled ? 1 : 0.95)
    }
}
