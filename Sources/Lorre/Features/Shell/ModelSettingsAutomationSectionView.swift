import SwiftUI

struct ModelSettingsAutomationSectionView: View {
    @Bindable var viewModel: AppViewModel
    @Binding var activeTooltipRowID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.x3) {
            ModelSettingsToggleRow(
                id: "auto-md-export",
                label: "Auto MD Export",
                tooltip: "Writes a Markdown copy to your selected folder after each transcript finishes.",
                isOn: viewModel.isAutomaticMarkdownExportEnabled,
                isDisabled: !viewModel.hasAutomaticMarkdownExportFolder,
                setValue: viewModel.setAutomaticMarkdownExportEnabled,
                activeTooltipRowID: $activeTooltipRowID
            ) {
                VStack(alignment: .leading, spacing: DS.Space.x1_5) {
                    Text(viewModel.automaticMarkdownExportSummary)
                        .font(DS.FontStyle.helper)
                        .foregroundStyle(DS.ColorToken.fgSecondary)
                        .lineLimit(2)

                    HStack(spacing: DS.Space.x2) {
                        Button("Choose Folder") {
                            viewModel.chooseAutomaticMarkdownExportFolder()
                        }
                        .buttonStyle(SecondaryControlButtonStyle())

                        Button("Clear") {
                            viewModel.clearAutomaticMarkdownExportFolder()
                        }
                        .buttonStyle(SecondaryControlButtonStyle())
                        .disabled(!viewModel.hasAutomaticMarkdownExportFolder)
                    }

                    Text(viewModel.automaticMarkdownExportFolderPath ?? "No folder selected")
                        .font(DS.FontStyle.mono)
                        .foregroundStyle(DS.ColorToken.fgTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    TextField(
                        AutomaticMarkdownExportConfiguration.defaultFileNameTemplate,
                        text: $viewModel.automaticMarkdownExportFileNameTemplate
                    )
                    .textFieldStyle(.plain)
                    .font(DS.FontStyle.mono)
                    .foregroundStyle(DS.ColorToken.fgPrimary)
                    .padding(.horizontal, DS.Space.x2)
                    .padding(.vertical, DS.Space.x2)
                    .background(DS.ColorToken.fieldBg)
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.Radius.sm)
                            .stroke(DS.ColorToken.fieldBorder, lineWidth: 1)
                    )

                    HStack(spacing: DS.Space.x2) {
                        Button("Save Template") {
                            viewModel.saveAutomaticMarkdownExportFileNameTemplate()
                        }
                        .buttonStyle(SecondaryControlButtonStyle())

                        Button("Reset") {
                            viewModel.resetAutomaticMarkdownExportFileNameTemplate()
                        }
                        .buttonStyle(SecondaryControlButtonStyle())

                        Text("Preview: \(viewModel.automaticMarkdownExportFileNamePreview)")
                            .font(DS.FontStyle.mono)
                            .foregroundStyle(DS.ColorToken.fgTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Text(viewModel.automaticMarkdownExportTemplateSummary)
                        .font(DS.FontStyle.helper)
                        .foregroundStyle(DS.ColorToken.fgSecondary)
                        .lineLimit(2)
                }
            }

            ModelSettingsToggleRow(
                id: "call-watcher",
                label: "Call Watcher",
                tooltip: "Watches local macOS app and window signals while Lorre is open, then asks before starting a recording.",
                isOn: viewModel.isCallWatcherEnabled,
                setValue: viewModel.setCallWatcherEnabled,
                activeTooltipRowID: $activeTooltipRowID
            ) {
                VStack(alignment: .leading, spacing: DS.Space.x1_5) {
                    Text(viewModel.callWatcherSummary)
                        .font(DS.FontStyle.helper)
                        .foregroundStyle(DS.ColorToken.fgSecondary)
                        .lineLimit(3)

                    Menu {
                        ForEach(RecordingSource.allCases) { source in
                            Button {
                                viewModel.setCallWatcherDefaultRecordingSource(source)
                            } label: {
                                HStack {
                                    Text(source.label)
                                    if source == viewModel.callWatcherConfiguration.defaultRecordingSource {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: DS.Space.x1) {
                            Text(viewModel.callWatcherDefaultSourceLabel)
                                .lineLimit(1)
                                .minimumScaleFactor(0.72)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .buttonStyle(SecondaryControlButtonStyle())
                    .frame(width: 210)

                    Text("Lorre only asks. It does not record until you choose Opnemen.")
                        .font(DS.FontStyle.helper)
                        .foregroundStyle(DS.ColorToken.fgTertiary)
                        .lineLimit(2)
                }
            }

            ModelSettingsToggleRow(
                id: "global-dictation",
                label: "Global Dictation",
                tooltip: "Lets Lorre record a short microphone snippet from another app and insert the transcribed text into the focused text field.",
                isOn: viewModel.isGlobalDictationEnabled,
                setValue: viewModel.setGlobalDictationEnabled,
                activeTooltipRowID: $activeTooltipRowID
            ) {
                VStack(alignment: .leading, spacing: DS.Space.x1_5) {
                    Text(viewModel.globalDictationSummary)
                        .font(DS.FontStyle.helper)
                        .foregroundStyle(DS.ColorToken.fgSecondary)
                        .lineLimit(3)

                    HStack(spacing: DS.Space.x2) {
                        Menu {
                            ForEach(viewModel.globalDictationShortcutChoices) { shortcut in
                                Button(shortcut.label) {
                                    viewModel.setGlobalDictationShortcut(shortcut)
                                }
                            }
                        } label: {
                            HStack(spacing: DS.Space.x1) {
                                Text(viewModel.globalDictationShortcutLabel)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.72)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            .frame(maxWidth: .infinity, alignment: .center)
                        }
                        .buttonStyle(SecondaryControlButtonStyle())
                        .frame(width: 160)

                        Button(viewModel.globalDictationPhase == .listening ? "Stop Dictation" : "Start Now") {
                            if viewModel.globalDictationPhase == .listening {
                                viewModel.stopGlobalDictationTapped()
                            } else {
                                viewModel.startGlobalDictationTapped()
                            }
                        }
                        .buttonStyle(SecondaryControlButtonStyle())
                        .disabled(
                            !viewModel.isGlobalDictationEnabled ||
                                (viewModel.globalDictationPhase.isBusy && viewModel.globalDictationPhase != .listening)
                        )
                        .lineLimit(1)
                        .frame(width: 96)
                    }

                    Button {
                        viewModel.openGlobalDictationAccessibilitySettings()
                    } label: {
                        HStack(spacing: DS.Space.x1_5) {
                            Image(systemName: "accessibility")
                                .font(.system(size: 12, weight: .semibold))
                            Text("Accessibility")
                                .lineLimit(1)
                        }
                        .frame(width: 244, alignment: .center)
                    }
                    .buttonStyle(SecondaryControlButtonStyle())
                    .help("Open macOS Accessibility permissions")

                    Text("Requires Microphone and Accessibility. If permission loops after rebuilding, remove and re-add the current app.")
                        .font(DS.FontStyle.helper)
                        .foregroundStyle(DS.ColorToken.fgTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineLimit(3)
                }
            }
        }
    }
}
