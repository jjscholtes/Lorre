import SwiftUI

struct LiveTranscriptPreviewCard: View {
    var viewModel: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.x2) {
            HStack(spacing: DS.Space.x2) {
                CapsLabel(text: "Live Preview")
                if let preview = viewModel.liveTranscriptPreview, preview.isFinalizing {
                    Text("FINALIZING")
                        .font(DS.FontStyle.control)
                        .foregroundStyle(DS.ColorToken.fgSecondary)
                } else {
                    Text("BETA")
                        .font(DS.FontStyle.control)
                        .foregroundStyle(DS.ColorToken.fgSecondary)
                }
            }

            if let preview = viewModel.liveTranscriptPreview, let error = preview.errorMessage {
                Text(error)
                    .font(DS.FontStyle.helper)
                    .foregroundStyle(DS.ColorToken.fgSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let preview = viewModel.liveTranscriptPreview, preview.hasContent || preview.hasSpeakerHint {
                if preview.hasSpeakerHint {
                    HStack(spacing: DS.Space.x2) {
                        Image(systemName: "person.wave.2")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(DS.ColorToken.fgSecondary)
                        Text(preview.activeSpeakerDisplayName ?? "Known speaker")
                            .font(DS.FontStyle.bodyStrong)
                            .foregroundStyle(DS.ColorToken.fgPrimary)
                        if let confidence = preview.activeSpeakerConfidence {
                            Text("\(Int((confidence * 100).rounded()))%")
                                .font(DS.FontStyle.mono)
                                .foregroundStyle(DS.ColorToken.fgTertiary)
                        }
                    }
                }

                if !preview.confirmedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(preview.confirmedText)
                        .font(DS.FontStyle.body)
                        .foregroundStyle(DS.ColorToken.fgPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !preview.partialText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(preview.partialText)
                        .font(DS.FontStyle.body)
                        .foregroundStyle(DS.ColorToken.fgSecondary)
                        .italic()
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Listening for speech… partial transcript will appear here while recording.")
                    .font(DS.FontStyle.helper)
                    .foregroundStyle(DS.ColorToken.fgSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("Live preview is best for quick feedback. The final post-pass uses the selected batch ASR mode for the saved transcript.")
                .font(DS.FontStyle.helper)
                .foregroundStyle(DS.ColorToken.fgTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(DS.Space.x3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsPanelSurface(alt: true, cornerRadius: DS.Radius.md)
    }
}

struct RecorderLivePreviewQuickAccessView: View {
    var viewModel: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.x2) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: DS.Space.x2) {
                    titleRow
                    toggleControl
                }

                VStack(alignment: .leading, spacing: DS.Space.x2) {
                    titleRow
                    toggleControl
                }
            }

            Text(statusDescription)
                .font(DS.FontStyle.helper)
                .foregroundStyle(DS.ColorToken.fgSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if isLockedDuringCapture {
                Text("You can change this before you start recording, or after you stop.")
                    .font(DS.FontStyle.helper)
                    .foregroundStyle(DS.ColorToken.fgTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(DS.Space.x3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsPanelSurface(alt: true, cornerRadius: DS.Radius.md)
    }

    private var titleRow: some View {
        HStack(spacing: DS.Space.x2) {
            CapsLabel(text: "Live Preview")
            Text(viewModel.isLiveTranscriptionEnabled ? "ON" : "OFF")
                .font(DS.FontStyle.control)
                .foregroundStyle(DS.ColorToken.fgSecondary)
        }
    }

    private var toggleControl: some View {
        Toggle(
            "Enable live transcript preview while recording",
            isOn: Binding(
                get: { viewModel.isLiveTranscriptionEnabled },
                set: { viewModel.setLiveTranscriptionEnabled($0) }
            )
        )
        .labelsHidden()
        .accessibilityLabel("Enable live transcript preview while recording")
        .toggleStyle(.switch)
        .tint(DS.ColorToken.fgPrimary)
        .disabled(isToggleDisabled)
        .help(toggleHelpText)
    }

    private var isLockedDuringCapture: Bool {
        viewModel.isStartingRecording || viewModel.isRecording || viewModel.isStoppingRecording
    }

    private var isToggleDisabled: Bool {
        !viewModel.isLiveTranscriptionSupported || isLockedDuringCapture
    }

    private var toggleHelpText: String {
        if !viewModel.isLiveTranscriptionSupported {
            return "Live preview is unavailable in this build"
        }
        if isLockedDuringCapture {
            return "Finish or cancel the current recording to change live preview"
        }
        return "Show a live transcript preview while recording"
    }

    private var statusDescription: String {
        if !viewModel.isLiveTranscriptionSupported {
            return "Live Preview is not available in this build. Your recording will still be transcribed after you stop."
        }
        if viewModel.isLiveTranscriptionEnabled {
            return "Uses \(viewModel.liveTranscriptionPreset.label) during recording. The final transcript uses the selected batch ASR mode."
        }
        return "Live Preview is off. Lorre will transcribe the audio after you stop."
    }
}

struct RecorderPrivacyQuickAccessView: View {
    var viewModel: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.x2) {
            titleRow

            Text(statusDescription)
                .font(DS.FontStyle.helper)
                .foregroundStyle(DS.ColorToken.fgSecondary)
                .fixedSize(horizontal: false, vertical: true)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Space.x2) {
                    privacyOption(
                        title: "Keep Audio",
                        detail: "Playback and waveform review stay available after transcription.",
                        isSelected: !viewModel.isDeleteAudioAfterTranscriptionEnabled
                    ) {
                        viewModel.setDeleteAudioAfterTranscriptionEnabled(false)
                    }

                    privacyOption(
                        title: "Delete After Transcript",
                        detail: "Lorre removes the source audio and keeps the transcript and exports.",
                        isSelected: viewModel.isDeleteAudioAfterTranscriptionEnabled
                    ) {
                        viewModel.setDeleteAudioAfterTranscriptionEnabled(true)
                    }
                }

                VStack(spacing: DS.Space.x2) {
                    privacyOption(
                        title: "Keep Audio",
                        detail: "Playback and waveform review stay available after transcription.",
                        isSelected: !viewModel.isDeleteAudioAfterTranscriptionEnabled
                    ) {
                        viewModel.setDeleteAudioAfterTranscriptionEnabled(false)
                    }

                    privacyOption(
                        title: "Delete After Transcript",
                        detail: "Lorre removes the source audio and keeps the transcript and exports.",
                        isSelected: viewModel.isDeleteAudioAfterTranscriptionEnabled
                    ) {
                        viewModel.setDeleteAudioAfterTranscriptionEnabled(true)
                    }
                }
            }

            if isLockedDuringCapture {
                Text("Finish or cancel the current recording to change this privacy setting.")
                    .font(DS.FontStyle.helper)
                    .foregroundStyle(DS.ColorToken.fgTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var titleRow: some View {
        HStack(spacing: DS.Space.x2) {
            CapsLabel(text: "Retention")
            Text(viewModel.isDeleteAudioAfterTranscriptionEnabled ? "DELETE AFTER TRANSCRIPT" : "KEEP AUDIO")
                .font(DS.FontStyle.control)
                .foregroundStyle(DS.ColorToken.fgSecondary)
        }
    }

    private var isLockedDuringCapture: Bool {
        viewModel.isStartingRecording || viewModel.isRecording || viewModel.isStoppingRecording
    }

    private func privacyOption(
        title: String,
        detail: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: DS.Space.x1_5) {
                    Text(title)
                        .font(DS.FontStyle.control)
                        .foregroundStyle(isSelected ? DS.ColorToken.white : DS.ColorToken.fgPrimary)
                        .lineLimit(1)
                    Spacer()
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(DS.ColorToken.white)
                    }
                }

                Text(detail)
                    .font(DS.FontStyle.helper)
                    .foregroundStyle(isSelected ? DS.ColorToken.white.opacity(0.82) : DS.ColorToken.fgSecondary)
                    .lineLimit(2)
            }
            .padding(.horizontal, DS.Space.x2_5)
            .padding(.vertical, DS.Space.x2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                    .fill(isSelected ? DS.ColorToken.black : .clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                    .stroke(
                        isSelected ? DS.ColorToken.white.opacity(0.12) : DS.ColorToken.borderSoft,
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(.plain)
        .disabled(isLockedDuringCapture)
    }

    private var statusDescription: String {
        if viewModel.isDeleteAudioAfterTranscriptionEnabled {
            return "Transcript and exports only."
        }
        return "Audio stays available for playback and waveform review."
    }
}

struct RecorderProcessingProfileView: View {
    var viewModel: AppViewModel
    @Binding var isShowingKnownSpeakerLibrary: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.x2) {
            HStack(spacing: DS.Space.x2) {
                CapsLabel(text: "Processing Profile")
                Text(profileStateLabel)
                    .font(DS.FontStyle.control)
                    .foregroundStyle(DS.ColorToken.fgSecondary)
            }

            Text(profileDescription)
                .font(DS.FontStyle.helper)
                .foregroundStyle(DS.ColorToken.fgSecondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: DS.Space.x2) {
                processingRow(
                    title: "Speaker recognition",
                    detail: speakerRecognitionDetail,
                    control: {
                        HStack(spacing: DS.Space.x2) {
                            Toggle(
                                "Enable automatic speaker labeling",
                                isOn: Binding(
                                    get: { viewModel.isSpeakerDiarizationEnabled },
                                    set: { viewModel.setSpeakerDiarizationEnabled($0) }
                                )
                            )
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .tint(DS.ColorToken.fgPrimary)
                            .disabled(isLockedDuringCapture)

                            expectedSpeakersMenu
                        }
                    }
                )

            }

            if viewModel.isSpeakerDiarizationEnabled {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isShowingKnownSpeakerLibrary.toggle()
                    }
                } label: {
                    HStack(spacing: DS.Space.x2) {
                        CapsLabel(text: "Speaker Library")
                        Text("\(viewModel.knownSpeakers.count) enrolled")
                            .font(DS.FontStyle.mono)
                            .foregroundStyle(DS.ColorToken.fgSecondary)
                        Spacer()
                        Text(isShowingKnownSpeakerLibrary ? "Hide" : "Manage")
                            .font(DS.FontStyle.control)
                            .foregroundStyle(DS.ColorToken.fgSecondary)
                        Image(systemName: isShowingKnownSpeakerLibrary ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(DS.ColorToken.fgSecondary)
                    }
                    .padding(.horizontal, DS.Space.x3)
                    .padding(.vertical, DS.Space.x1_5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                            .fill(DS.ColorToken.bgPanelAlt)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                            .stroke(DS.ColorToken.borderSoft, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .disabled(isLockedDuringCapture)

                if isShowingKnownSpeakerLibrary {
                    KnownSpeakerLibraryQuickAccessView(viewModel: viewModel)
                }
            }
        }
    }

    private var isLockedDuringCapture: Bool {
        viewModel.isStartingRecording || viewModel.isRecording || viewModel.isStoppingRecording
    }

    private func processingRow<Control: View>(
        title: String,
        detail: String,
        @ViewBuilder control: () -> Control
    ) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: DS.Space.x3) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(DS.FontStyle.control)
                        .foregroundStyle(DS.ColorToken.fgPrimary)
                    Text(detail)
                        .font(DS.FontStyle.helper)
                        .foregroundStyle(DS.ColorToken.fgSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: DS.Space.x2)
                control()
            }

            VStack(alignment: .leading, spacing: DS.Space.x2) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(DS.FontStyle.control)
                        .foregroundStyle(DS.ColorToken.fgPrimary)
                    Text(detail)
                        .font(DS.FontStyle.helper)
                        .foregroundStyle(DS.ColorToken.fgSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                control()
            }
        }
        .padding(.horizontal, DS.Space.x2_5)
        .padding(.vertical, DS.Space.x2)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                .fill(.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                .stroke(DS.ColorToken.borderSoft, lineWidth: 1)
        )
    }

    private var expectedSpeakersMenu: some View {
        Menu {
            ForEach(DiarizationSpeakerCountHint.tuningPresets, id: \.self) { hint in
                Button {
                    viewModel.setDiarizationExpectedSpeakerCountHint(hint)
                } label: {
                    if viewModel.diarizationExpectedSpeakerCountHint.normalized() == hint.normalized() {
                        Label(hint.detailLabel, systemImage: "checkmark")
                    } else {
                        Text(hint.detailLabel)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(viewModel.diarizationExpectedSpeakerCountHint.detailLabel)
                    .font(DS.FontStyle.control)
                    .foregroundStyle(DS.ColorToken.fgPrimary)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(DS.ColorToken.fgSecondary)
            }
            .padding(.horizontal, DS.Space.x2)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                    .fill(DS.ColorToken.bgPanelAlt)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                    .stroke(DS.ColorToken.borderSoft, lineWidth: 1)
            )
        }
        .disabled(!viewModel.isSpeakerDiarizationEnabled || isLockedDuringCapture)
    }

    private var profileStateLabel: String {
        if viewModel.isSpeakerDiarizationEnabled && viewModel.isLiveTranscriptionEnabled {
            return "FULL PROFILE"
        }
        if viewModel.isSpeakerDiarizationEnabled || viewModel.isLiveTranscriptionEnabled {
            return "MIXED PROFILE"
        }
        return "POST-PASS ONLY"
    }

    private var profileDescription: String {
        let speaker = viewModel.isSpeakerDiarizationEnabled
            ? "Lorre will label speakers during the final transcript pass."
            : "Speakers stay manual unless you reprocess later."
        let live: String
        if !viewModel.isLiveTranscriptionSupported {
            live = "Live preview is unavailable in this build."
        } else if viewModel.isLiveTranscriptionEnabled {
            live = "A live preview appears while recording."
        } else {
            live = "No live preview during capture."
        }
        return "\(speaker) \(live)"
    }

    private var speakerRecognitionDetail: String {
        if viewModel.isSpeakerDiarizationEnabled {
            return "Expected speakers: \(viewModel.diarizationExpectedSpeakerCountHint.detailLabel). Enrolled voices help relabel diarization clusters."
        }
        return "Turn this on if you want Lorre to assign speaker labels automatically after capture."
    }

}
