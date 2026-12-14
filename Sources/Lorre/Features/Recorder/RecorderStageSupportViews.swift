import SwiftUI

struct ProcessingPipelineView: View {
    var viewModel: AppViewModel
    let session: SessionManifest

    var body: some View {
        let processing = viewModel.processingSummary(for: session)
        VStack(alignment: .leading, spacing: DS.Space.x4) {
            StageHeaderCard(
                title: session.displayTitle,
                statusLine: processing.progressLabel ?? "Processing",
                rail: .progress(processing.progressFraction ?? 0.1),
                trailingActions: {
                    HStack(spacing: DS.Space.x2) {
                        ForEach(viewModel.sessionActions(for: .processingStage, session: session)) { actionState in
                            Button(actionState.action.title) {
                                viewModel.performSessionAction(actionState.action, for: session.id)
                            }
                            .buttonStyle(SecondaryControlButtonStyle())
                            .disabled(!actionState.isEnabled)
                        }
                    }
                }
            )

            VStack(alignment: .leading, spacing: DS.Space.x3) {
                CapsLabel(text: "Processing Pipeline")
                Text(processing.progressPhase?.label ?? "Processing")
                    .font(DS.FontStyle.panelTitle)
                    .foregroundStyle(DS.ColorToken.fgPrimary)
                Text(processing.progressLabel ?? "Working on transcript…")
                    .font(DS.FontStyle.body)
                    .foregroundStyle(DS.ColorToken.fgSecondary)

                IndexRailView(mode: .progress(processing.progressFraction ?? 0.1), height: 10)
                    .frame(maxWidth: .infinity)

                HStack(spacing: DS.Space.x4) {
                    pipelineMetadata(label: "STATUS", value: session.status.label)
                    pipelineMetadata(label: "PHASE", value: processing.progressPhase?.rawValue.uppercased() ?? "WAITING")
                    pipelineMetadata(label: "PIPELINE", value: viewModel.runtimeCapabilities.pipelineLabel.uppercased())
                }

                Text("Processing stays in the main work stage so the user keeps context while the transcript is prepared.")
                    .font(DS.FontStyle.helper)
                    .foregroundStyle(DS.ColorToken.fgSecondary)
            }
            .padding(DS.Space.x4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dsPanelSurface(cornerRadius: DS.Radius.lg)

            SpeakerRecognitionQuickAccessView(
                viewModel: viewModel,
                scopeNote: "This changes future processing runs. The current session keeps the settings it started with."
            )

            if let transcript = viewModel.activeTranscript, transcript.sessionId == session.id {
                VStack(alignment: .leading, spacing: DS.Space.x2) {
                    HStack(spacing: DS.Space.x2) {
                        CapsLabel(text: "Transcript Preview")
                        Text("Draft transcript while diarization runs (showing first \(min(4, transcript.segments.count)) segments)")
                            .font(DS.FontStyle.helper)
                            .foregroundStyle(DS.ColorToken.fgSecondary)
                    }

                    ForEach(Array(transcript.segments.prefix(4))) { segment in
                        HStack(alignment: .top, spacing: DS.Space.x2) {
                            Text(Formatters.timestamp(ms: segment.startMs))
                                .font(DS.FontStyle.mono)
                                .foregroundStyle(DS.ColorToken.fgSecondary)
                                .frame(width: 54, alignment: .leading)
                            Text(segment.text)
                                .font(DS.FontStyle.body)
                                .foregroundStyle(DS.ColorToken.fgPrimary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .lineLimit(2)
                        }
                        .padding(.vertical, DS.Space.x1)
                    }
                }
                .padding(DS.Space.x4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .dsPanelSurface(cornerRadius: DS.Radius.lg)
            }

            Spacer(minLength: 0)
        }
    }

    private func pipelineMetadata(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.x1) {
            CapsLabel(text: label)
            Text(value)
                .font(DS.FontStyle.mono)
                .foregroundStyle(DS.ColorToken.fgPrimary)
        }
    }
}

struct StageHeaderCard<TrailingActions: View>: View {
    let title: String
    let statusLine: String
    let rail: IndexRailMode
    @ViewBuilder var trailingActions: () -> TrailingActions

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.x4) {
            VStack(alignment: .leading, spacing: DS.Space.x2) {
                Text(title)
                    .font(DS.FontStyle.appTitle)
                    .foregroundStyle(DS.ColorToken.fgPrimary)
                    .lineLimit(2)

                Text(statusLine)
                    .font(DS.FontStyle.stageStatus)
                    .foregroundStyle(DS.ColorToken.fgSecondary)

                IndexRailView(mode: rail, height: railHeight)
                    .frame(width: 220)
            }

            Spacer()

            trailingActions()
        }
        .padding(DS.Space.x4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsPanelSurface(cornerRadius: DS.Radius.lg)
    }

    private var railHeight: CGFloat {
        switch rail {
        case .live:
            return 10
        default:
            return 8
        }
    }
}

/// The recording meter on its own, so its 20 Hz updates re-render only this
/// view and not the card around it.
struct LiveMeterRailView: View {
    var viewModel: AppViewModel
    var height: CGFloat

    var body: some View {
        IndexRailView(mode: .live(viewModel.liveMeterSamples), height: height)
    }
}
