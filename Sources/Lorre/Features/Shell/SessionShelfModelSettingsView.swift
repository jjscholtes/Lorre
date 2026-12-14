import SwiftUI

struct ModelStatusCompactPanelView: View {
    @Bindable var viewModel: AppViewModel
    @Binding var isShowingSettings: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.x2) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.x2) {
                CapsLabel(text: "Models")
                Spacer()
                statusBadge
                Button {
                    isShowingSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(SecondaryControlButtonStyle())
                .help("Model and app settings")
            }

            Text(viewModel.modelPreparationStatusLine)
                .font(DS.FontStyle.bodyStrong)
                .foregroundStyle(DS.ColorToken.fgPrimary)
                .lineLimit(1)

            HStack(spacing: DS.Space.x2) {
                Text("Diar \(viewModel.isSpeakerDiarizationEnabled ? "On" : "Off")")
                    .font(DS.FontStyle.mono)
                    .foregroundStyle(DS.ColorToken.fgSecondary)
                if viewModel.isSpeakerDiarizationEnabled {
                    Text("Eng \(viewModel.diarizationEngine.shortLabel)")
                        .font(DS.FontStyle.mono)
                        .foregroundStyle(DS.ColorToken.fgSecondary)
                    Text("Spk \(viewModel.diarizationExpectedSpeakerCountHint.shortLabel)")
                        .font(DS.FontStyle.mono)
                        .foregroundStyle(DS.ColorToken.fgSecondary)
                }
                Text("Live \(viewModel.isLiveTranscriptionEnabled ? "On" : "Off")")
                    .font(DS.FontStyle.mono)
                    .foregroundStyle(DS.ColorToken.fgSecondary)
                Spacer(minLength: 0)
            }
            .lineLimit(1)

            if hasAppFlags {
                HStack(spacing: DS.Space.x2) {
                    if viewModel.isEchoCancellationEnabled {
                        Text("AEC")
                    }
                    if viewModel.isDiarizationDebugExportEnabled {
                        Text("DiarDbg")
                    }
                    if viewModel.isTranscriptConfidenceVisible {
                        Text("Conf On")
                    }
                    if viewModel.isVocabularyBoostingEffectivelyEnabled {
                        Text("Vocab On")
                    }
                    if viewModel.isAutomaticMarkdownExportEnabled {
                        Text("Auto MD")
                    }
                    if viewModel.isGlobalDictationEnabled {
                        Text("Dictation")
                    }
                    if viewModel.isCustomModelRegistryConfigured {
                        Text("Mirror")
                    }
                    Spacer(minLength: 0)
                }
                .font(DS.FontStyle.mono)
                .foregroundStyle(DS.ColorToken.fgTertiary)
                .lineLimit(1)
            }

            IndexRailView(mode: railMode, height: 7)
        }
        .padding(DS.Space.x3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsPanelSurface(alt: true, cornerRadius: DS.Radius.md)
        .popover(isPresented: $isShowingSettings, arrowEdge: .leading) {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.x3) {
                    HStack {
                        Text("Model & App Settings")
                            .font(DS.FontStyle.panelTitle)
                            .foregroundStyle(DS.ColorToken.fgPrimary)
                        Spacer()
                        Button("Done") {
                            isShowingSettings = false
                        }
                        .buttonStyle(SecondaryControlButtonStyle())
                    }

                    ModelStatusPanelView(viewModel: viewModel)
                }
                .padding(DS.Space.x3)
            }
            .frame(width: 600, height: 660)
            .background(DS.ColorToken.bgApp)
        }
    }

    private var railMode: IndexRailMode {
        if let progress = viewModel.modelPreparationProgress,
           viewModel.modelPreparationState == .preparing || viewModel.modelPreparationState == .ready {
            return .progress(progress)
        }
        return .idleTicks
    }

    private var hasAppFlags: Bool {
        viewModel.isEchoCancellationEnabled
            || viewModel.isDiarizationDebugExportEnabled
            || viewModel.isTranscriptConfidenceVisible
            || viewModel.isVocabularyBoostingEffectivelyEnabled
            || viewModel.isAutomaticMarkdownExportEnabled
            || viewModel.isGlobalDictationEnabled
            || viewModel.isCustomModelRegistryConfigured
    }

    private var statusBadge: some View {
        let label: String
        switch viewModel.modelPreparationState {
        case .unknown, .idle:
            label = "IDLE"
        case .preparing:
            label = "PREP"
        case .ready:
            label = "READY"
        case .error:
            label = "ERROR"
        }

        return HStack(spacing: 6) {
            Circle()
                .fill(statusDotColor)
                .frame(width: 6, height: 6)
            Text(label)
                .font(DS.FontStyle.control)
                .tracking(0.35)
                .foregroundStyle(DS.ColorToken.fgSecondary)
        }
        .padding(.horizontal, DS.Space.x3)
        .padding(.vertical, DS.Space.x2)
        .frame(minHeight: 32)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                .fill(DS.ColorToken.bgPanelAlt)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                .stroke(DS.ColorToken.borderStrong, lineWidth: 1)
        )
    }

    private var statusDotColor: Color {
        switch viewModel.modelPreparationState {
        case .ready:
            return DS.ColorToken.statusReady
        case .preparing:
            return DS.ColorToken.statusPreparing
        case .error:
            return DS.ColorToken.statusError
        case .idle, .unknown:
            return DS.ColorToken.statusIdle
        }
    }
}

struct ModelStatusPanelView: View {
    @Bindable var viewModel: AppViewModel
    @State private var activeTooltipRowID: String?
    @State private var vocabularyDraft = ""
    @State private var isAdvancedExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.x3) {
            HStack(alignment: .firstTextBaseline) {
                CapsLabel(text: "Speech & Models")
                Spacer()
                statusBadge
            }

            ModelSettingsQuickProfilesView(viewModel: viewModel)

            modelReadinessSummary

            IndexRailView(mode: railMode, height: 7)

            HStack(spacing: DS.Space.x2) {
                Button(action: viewModel.prepareModelsTapped) {
                    Text(buttonLabel)
                }
                .buttonStyle(
                    buttonIsPrimary
                        ? ModelSettingsAnyButtonStyle(PrimaryControlButtonStyle())
                        : ModelSettingsAnyButtonStyle(SecondaryControlButtonStyle())
                )
                .disabled(viewModel.modelPreparationState == .preparing)

                if viewModel.modelPreparationState == .preparing {
                    Text("Local download / warmup")
                        .font(DS.FontStyle.mono)
                        .foregroundStyle(DS.ColorToken.fgSecondary)
                }
            }

            Divider()
                .overlay(DS.ColorToken.borderSoft)

            ModelSettingsAutomationSectionView(
                viewModel: viewModel,
                activeTooltipRowID: $activeTooltipRowID
            )

            Divider()
                .overlay(DS.ColorToken.borderSoft)

            VStack(alignment: .leading, spacing: DS.Space.x2) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        isAdvancedExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: DS.Space.x2) {
                        Image(systemName: isAdvancedExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(DS.ColorToken.fgSecondary)
                            .frame(width: 12, alignment: .center)
                        CapsLabel(text: "Advanced")
                        Spacer()
                        Text("\(viewModel.batchTranscriptionConfiguration.mode.label) • \(viewModel.batchTranscriptionConfiguration.languageCode.uppercased()) • \(viewModel.diarizationEngine.shortLabel)")
                            .font(DS.FontStyle.mono)
                            .foregroundStyle(DS.ColorToken.fgTertiary)
                            .lineLimit(1)
                    }
                    .padding(.vertical, DS.Space.x1_5)
                    .padding(.horizontal, DS.Space.x2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                            .fill(DS.ColorToken.bgPanel)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                            .stroke(DS.ColorToken.borderSoft, lineWidth: 1)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isAdvancedExpanded {
                    ModelSettingsAdvancedSectionView(
                        viewModel: viewModel,
                        activeTooltipRowID: $activeTooltipRowID,
                        vocabularyDraft: $vocabularyDraft
                    )
                    .padding(.top, DS.Space.x1)
                }
            }
        }
        .padding(DS.Space.x3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsPanelSurface(alt: true, cornerRadius: DS.Radius.md)
        .onAppear {
            vocabularyDraft = viewModel.customVocabularySimpleFormatTerms
        }
        .onChange(of: viewModel.customVocabularySimpleFormatTerms) { _, newValue in
            if vocabularyDraft != newValue {
                vocabularyDraft = newValue
            }
        }
    }

    private var railMode: IndexRailMode {
        if let progress = viewModel.modelPreparationProgress,
           viewModel.modelPreparationState == .preparing || viewModel.modelPreparationState == .ready {
            return .progress(progress)
        }
        return .idleTicks
    }

    private var modelReadinessSummary: some View {
        VStack(alignment: .leading, spacing: DS.Space.x2) {
            Text(modelSummaryTitle)
                .font(DS.FontStyle.bodyStrong)
                .foregroundStyle(DS.ColorToken.fgPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Text(modelSummarySubtitle)
                .font(DS.FontStyle.helper)
                .foregroundStyle(DS.ColorToken.fgSecondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: DS.Space.x1_5) {
                modelInfoRow(label: "Last prepared", value: modelLastPreparedText)
                modelInfoRow(label: "Includes", value: modelCapabilitiesText)
                modelInfoRow(label: "Processing", value: viewModel.runtimeCapabilities.processingModeDescription)
                modelInfoRow(label: "Registry", value: viewModel.modelRegistrySummaryLabel)
            }
        }
        .padding(DS.Space.x2)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                .fill(DS.ColorToken.bgPanelAlt)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                .stroke(DS.ColorToken.borderSoft, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func modelInfoRow(label: String, value: String) -> some View {
        HStack(alignment: .top, spacing: DS.Space.x2) {
            Text(label)
                .font(DS.FontStyle.helper)
                .foregroundStyle(DS.ColorToken.fgSecondary)
                .frame(width: 92, alignment: .leading)

            Text(value)
                .font(DS.FontStyle.helper)
                .foregroundStyle(DS.ColorToken.fgPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var modelSummaryTitle: String {
        switch viewModel.modelPreparationState {
        case .ready:
            return "Lorre is ready to transcribe on this Mac."
        case .preparing:
            return "Lorre is preparing the speech tools."
        case .error:
            return "Model setup needs attention."
        case .idle, .unknown:
            return "Models are not prepared yet."
        }
    }

    private var modelSummarySubtitle: String {
        switch viewModel.modelPreparationState {
        case .ready:
            return "You can record and transcribe locally. Audio stays on this device during processing."
        case .preparing:
            return "This may download and warm up models once, so future recordings start faster."
        case .error:
            return "Lorre could not finish model setup. You can try preparing the models again below."
        case .idle, .unknown:
            return "Prepare models once to speed up transcription and speaker recognition on this Mac."
        }
    }

    private var modelLastPreparedText: String {
        guard case .ready = viewModel.modelPreparationState else {
            return "Not prepared yet"
        }
        if let preparedAt = viewModel.modelPreparationLastPreparedAt {
            return preparedAt.formatted(date: .abbreviated, time: .shortened)
        }
        return "Ready"
    }

    private var modelCapabilitiesText: String {
        let labels = viewModel.runtimeCapabilities.featureLabels
        if labels.isEmpty {
            return "Speech transcription"
        }
        return labels.joined(separator: " • ")
    }

    private var statusBadge: some View {
        let label: String
        switch viewModel.modelPreparationState {
        case .unknown, .idle:
            label = "IDLE"
        case .preparing:
            label = "PREPARING"
        case .ready:
            label = "READY"
        case .error:
            label = "ERROR"
        }

        return HStack(spacing: 6) {
            Circle()
                .fill(statusDotColor)
                .frame(width: 6, height: 6)
            Text(label)
                .font(DS.FontStyle.control)
                .tracking(0.35)
                .foregroundStyle(DS.ColorToken.fgSecondary)
        }
        .padding(.horizontal, DS.Space.x3)
        .padding(.vertical, DS.Space.x2)
        .frame(minHeight: 32)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                .fill(DS.ColorToken.bgPanelAlt)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                .stroke(DS.ColorToken.borderStrong, lineWidth: 1)
        )
    }

    private var statusDotColor: Color {
        switch viewModel.modelPreparationState {
        case .ready:
            return DS.ColorToken.statusReady
        case .preparing:
            return DS.ColorToken.statusPreparing
        case .error:
            return DS.ColorToken.statusError
        case .idle, .unknown:
            return DS.ColorToken.statusIdle
        }
    }

    private var buttonLabel: String {
        switch viewModel.modelPreparationState {
        case .ready:
            return "Re-prepare Models"
        case .preparing:
            return "Preparing…"
        default:
            return "Prepare Models"
        }
    }

    private var buttonIsPrimary: Bool {
        switch viewModel.modelPreparationState {
        case .idle, .unknown, .error:
            return true
        case .preparing, .ready:
            return false
        }
    }
}
