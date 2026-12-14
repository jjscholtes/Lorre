import SwiftUI

struct ModelSettingsAdvancedSectionView: View {
    @Bindable var viewModel: AppViewModel
    @Binding var activeTooltipRowID: String?
    @Binding var vocabularyDraft: String

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.x3) {
            diarizationEngineRow
            asrModeRow
            liveEngineRow

            ModelSettingsToggleRow(
                id: "echo-cancellation",
                label: "Echo Cancellation",
                tooltip: "Beta: uses FluidAudio LocalVQE with system audio as far-end reference to suppress speaker bleed on Microphone + system audio recordings.",
                isOn: viewModel.isEchoCancellationEnabled,
                setValue: viewModel.setEchoCancellationEnabled,
                activeTooltipRowID: $activeTooltipRowID
            ) {
                Text(
                    viewModel.isEchoCancellationEnabled
                        ? "Suppresses far-end speaker echo on mixed recordings with LocalVQE (Beta)."
                        : "Off by default. Enable when recording calls without headphones."
                )
                .font(DS.FontStyle.helper)
                .foregroundStyle(DS.ColorToken.fgSecondary)
                .lineLimit(2)
            }

            ModelSettingsToggleRow(
                id: "show-confidence",
                label: "Show Confidence",
                tooltip: "Shows how sure Lorre is about each transcript line. Helpful when checking for mistakes.",
                isOn: viewModel.isTranscriptConfidenceVisible,
                setValue: viewModel.setTranscriptConfidenceVisible,
                activeTooltipRowID: $activeTooltipRowID
            ) {
                Text(
                    viewModel.isTranscriptConfidenceVisible
                        ? "Shows confidence under each transcript line."
                        : "Off by default for a cleaner transcript view."
                )
                .font(DS.FontStyle.helper)
                .foregroundStyle(DS.ColorToken.fgSecondary)
                .lineLimit(2)
            }

            ModelSettingsToggleRow(
                id: "diar-debug-json",
                label: "Diar Debug JSON",
                tooltip: "Saves an extra debug file if speaker labels look wrong. Most people can leave this off.",
                isOn: viewModel.isDiarizationDebugExportEnabled,
                setValue: viewModel.setDiarizationDebugExportEnabled,
                activeTooltipRowID: $activeTooltipRowID
            ) {
                Text(
                    viewModel.isDiarizationDebugExportEnabled
                        ? "Saves an extra debug file in each session folder."
                        : "Usually not needed unless you are troubleshooting."
                )
                .font(DS.FontStyle.helper)
                .foregroundStyle(DS.ColorToken.fgSecondary)
                .lineLimit(3)
            }

            ModelSettingsToggleRow(
                id: "vocab-boosting",
                label: "Vocab Boosting",
                tooltip: "Helps Lorre better recognize names and special words from your list below when the runtime supports it.",
                isOn: viewModel.isVocabularyBoostingAvailable && viewModel.isVocabularyBoostingEnabled,
                isDisabled: !viewModel.isVocabularyBoostingAvailable,
                setValue: viewModel.setVocabularyBoostingEnabled,
                activeTooltipRowID: $activeTooltipRowID
            ) {
                Text(viewModel.vocabularyBoostingSupportSummary)
                    .font(DS.FontStyle.helper)
                    .foregroundStyle(DS.ColorToken.fgSecondary)
                    .lineLimit(3)
            }

            vocabularyTermsEditor
            modelRegistryConfigurationPanel
        }
    }

    private var diarizationEngineRow: some View {
        HStack(alignment: .top, spacing: DS.Space.x2) {
            ModelSettingsLabelCell(
                id: "diar-engine",
                label: "Diar Engine",
                tooltip: "Choose which local diarization model Lorre uses for speaker assignment on new processing runs.",
                activeTooltipRowID: $activeTooltipRowID
            )

            Menu {
                ForEach(DiarizationEngine.allCases, id: \.self) { engine in
                    Button {
                        viewModel.setDiarizationEngine(engine)
                    } label: {
                        HStack {
                            Text(engine.detailLabel)
                            if engine == viewModel.diarizationEngine {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: DS.Space.x1_5) {
                    Text(viewModel.diarizationEngine.detailLabel)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                }
            }
            .buttonStyle(SecondaryControlButtonStyle())
            .frame(width: ModelSettingsRowLayout.toggleColumnWidth, alignment: .leading)

            VStack(alignment: .leading, spacing: 3) {
                Text(viewModel.diarizationEngine.settingsSummary)
                    .font(DS.FontStyle.helper)
                    .foregroundStyle(DS.ColorToken.fgSecondary)
                    .lineLimit(2)
                Text("Current: \(viewModel.diarizationEngine.shortLabel)")
                    .font(DS.FontStyle.mono)
                    .foregroundStyle(DS.ColorToken.fgTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, DS.Space.x1)
        .zIndex(activeTooltipRowID == "diar-engine" ? 100 : 0)
    }

    private var asrModeRow: some View {
        HStack(alignment: .top, spacing: DS.Space.x2) {
            ModelSettingsLabelCell(
                id: "asr-engine",
                label: "ASR Mode",
                tooltip: "Choose the local batch transcription path used for new processing runs.",
                activeTooltipRowID: $activeTooltipRowID
            )

            Menu {
                ForEach(
                    BatchTranscriptionConfiguration.availableModes(
                        forLanguageCode: viewModel.batchTranscriptionConfiguration.languageCode
                    ),
                    id: \.self
                ) { mode in
                    Button {
                        viewModel.setBatchTranscriptionMode(mode)
                    } label: {
                        HStack {
                            Text(mode.label)
                            if mode == viewModel.batchTranscriptionConfiguration.mode {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: DS.Space.x1_5) {
                    Text(viewModel.batchTranscriptionConfiguration.mode.label)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                }
            }
            .buttonStyle(SecondaryControlButtonStyle())
            .frame(width: ModelSettingsRowLayout.toggleColumnWidth, alignment: .leading)

            VStack(alignment: .leading, spacing: 3) {
                Text(viewModel.batchTranscriptionConfiguration.mode.settingsSummary)
                    .font(DS.FontStyle.helper)
                    .foregroundStyle(DS.ColorToken.fgSecondary)
                    .lineLimit(2)
                HStack(spacing: DS.Space.x1_5) {
                    Menu {
                        ForEach(BatchTranscriptionConfiguration.supportedLanguageCodes, id: \.self) { code in
                            Button {
                                viewModel.setBatchTranscriptionLanguageCode(code)
                            } label: {
                                HStack {
                                    Text(code.uppercased())
                                    if code == viewModel.batchTranscriptionConfiguration.languageCode {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        Text("Language: \(viewModel.batchTranscriptionConfiguration.languageCode.uppercased())")
                            .font(DS.FontStyle.mono)
                    }
                    .buttonStyle(SecondaryControlButtonStyle())

                    if viewModel.batchTranscriptionConfiguration.mode == .parakeetV3WithCohereQualityPass {
                        Menu {
                            ForEach(CohereTranscriptMode.allCases, id: \.self) { style in
                                Button {
                                    viewModel.setCohereTranscriptMode(style)
                                } label: {
                                    HStack {
                                        Text(style.label)
                                        if style == viewModel.batchTranscriptionConfiguration.cohereTranscriptMode {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            Text("Cohere: \(viewModel.batchTranscriptionConfiguration.cohereTranscriptMode.label)")
                                .font(DS.FontStyle.mono)
                        }
                        .buttonStyle(SecondaryControlButtonStyle())
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, DS.Space.x1)
        .zIndex(activeTooltipRowID == "asr-engine" ? 100 : 0)
    }

    private var liveEngineRow: some View {
        let isLiveEngineLocked = viewModel.isLiveEngineSelectionLocked

        return HStack(alignment: .top, spacing: DS.Space.x2) {
            ModelSettingsLabelCell(
                id: "live-preset",
                label: "Live Engine",
                tooltip: "Choose the streaming ASR model and latency/quality balance for the recorder preview.",
                activeTooltipRowID: $activeTooltipRowID
            )

            Menu {
                ForEach(LiveTranscriptionPreset.allCases, id: \.self) { preset in
                    Button {
                        viewModel.setLiveTranscriptionPreset(preset)
                    } label: {
                        HStack {
                            Text(preset.label)
                            if preset == viewModel.liveTranscriptionPreset {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: DS.Space.x1_5) {
                    Text(viewModel.liveTranscriptionPreset.label)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                }
            }
            .buttonStyle(SecondaryControlButtonStyle())
            .disabled(isLiveEngineLocked)
            .help(isLiveEngineLocked ? "Finish or cancel the active recording to change the live engine." : "")
            .frame(width: ModelSettingsRowLayout.toggleColumnWidth, alignment: .leading)

            VStack(alignment: .leading, spacing: 3) {
                Text(viewModel.liveTranscriptionPreset.settingsSummary)
                    .font(DS.FontStyle.helper)
                    .foregroundStyle(DS.ColorToken.fgSecondary)
                    .lineLimit(2)

                if isLiveEngineLocked {
                    Text("Finish or cancel the active recording to change the live engine.")
                        .font(DS.FontStyle.helper)
                        .foregroundStyle(DS.ColorToken.fgTertiary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, DS.Space.x1)
        .zIndex(activeTooltipRowID == "live-preset" ? 100 : 0)
    }

    private var vocabularyTermsEditor: some View {
        VStack(alignment: .leading, spacing: DS.Space.x2) {
            HStack(spacing: DS.Space.x2) {
                ModelSettingsLabelCell(
                    id: "vocab-terms",
                    label: "Vocab Terms",
                    tooltip: "Add words you want Lorre to recognize better. Use one line per word. You can add common alternatives after a colon.",
                    activeTooltipRowID: $activeTooltipRowID
                )

                Spacer()
                Text("\(vocabularyDraftLineCount) lines")
                    .font(DS.FontStyle.mono)
                    .foregroundStyle(DS.ColorToken.fgTertiary)
            }

            TextEditor(text: $vocabularyDraft)
                .font(DS.FontStyle.mono)
                .foregroundStyle(DS.ColorToken.fgPrimary)
                .scrollContentBackground(.hidden)
                .padding(DS.Space.x1)
                .frame(minHeight: 78, maxHeight: 92)
                .background(DS.ColorToken.fieldBg)
                .overlay(
                    RoundedRectangle(cornerRadius: DS.Radius.sm)
                        .stroke(DS.ColorToken.fieldBorder, lineWidth: 1)
                )

            HStack(spacing: DS.Space.x2) {
                Button(viewModel.isVocabularyBoostingAvailable ? "Save Terms" : "Save Terms for Later") {
                    viewModel.customVocabularySimpleFormatTerms = vocabularyDraft
                    viewModel.saveCustomVocabularyTerms()
                }
                .buttonStyle(SecondaryControlButtonStyle())

                Text(
                    viewModel.isVocabularyBoostingAvailable
                        ? "One per line. Aliases format: Canonical: alias1, alias2"
                        : "You can still curate the list now. It stays stored until the new SDK vocabulary path is wired back in."
                )
                .font(DS.FontStyle.helper)
                .foregroundStyle(DS.ColorToken.fgSecondary)
                .lineLimit(2)
            }
        }
        .padding(.top, DS.Space.x1)
        .zIndex(activeTooltipRowID == "vocab-terms" ? 100 : 0)
    }

    private var modelRegistryConfigurationPanel: some View {
        VStack(alignment: .leading, spacing: DS.Space.x2) {
            HStack(spacing: DS.Space.x2) {
                CapsLabel(text: "Model Registry")
                Spacer()
                Text(viewModel.isCustomModelRegistryConfigured ? "CUSTOM" : "DEFAULT")
                    .font(DS.FontStyle.control)
                    .foregroundStyle(DS.ColorToken.fgSecondary)
            }

            TextField("https://huggingface.co", text: $viewModel.modelRegistryCustomBaseURL)
                .textFieldStyle(.plain)
                .font(DS.FontStyle.body)
                .foregroundStyle(DS.ColorToken.fgPrimary)
                .padding(.horizontal, DS.Space.x2)
                .padding(.vertical, DS.Space.x2)
                .background(DS.ColorToken.fieldBg)
                .overlay(
                    RoundedRectangle(cornerRadius: DS.Radius.sm)
                        .stroke(DS.ColorToken.fieldBorder, lineWidth: 1)
                )

            HStack(spacing: DS.Space.x2) {
                Button("Save Registry") {
                    viewModel.saveModelRegistryConfiguration()
                }
                .buttonStyle(SecondaryControlButtonStyle())

                Button("Use Default") {
                    viewModel.resetModelRegistryConfiguration()
                }
                .buttonStyle(SecondaryControlButtonStyle())
                .disabled(!viewModel.isCustomModelRegistryConfigured)
            }

            Text("Set a mirror or private registry base URL before downloading models. Leave blank to use the default Hugging Face registry.")
                .font(DS.FontStyle.helper)
                .foregroundStyle(DS.ColorToken.fgSecondary)
                .fixedSize(horizontal: false, vertical: true)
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
        .zIndex(activeTooltipRowID == "model-registry" ? 100 : 0)
    }

    private var vocabularyDraftLineCount: Int {
        VocabularyBoostingConfiguration(simpleFormatTerms: vocabularyDraft)
            .simpleFormatEntries
            .count
    }
}
