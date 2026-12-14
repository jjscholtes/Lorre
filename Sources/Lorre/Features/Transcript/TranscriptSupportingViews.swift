import SwiftUI

struct SessionNotesSheet: View {
    let title: String
    @Binding var notes: String
    let hasSavedNotes: Bool
    let onSave: () -> Void
    let onClear: () -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isNotesFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.x3) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.x2) {
                VStack(alignment: .leading, spacing: DS.Space.x1) {
                    CapsLabel(text: "Session Note")
                    Text(title)
                        .font(DS.FontStyle.bodyStrong)
                        .foregroundStyle(DS.ColorToken.fgPrimary)
                        .lineLimit(1)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(SecondaryControlButtonStyle())
            }

            Text("Private note for this session. Stored locally with the recording metadata.")
                .font(DS.FontStyle.helper)
                .foregroundStyle(DS.ColorToken.fgSecondary)

            TextEditor(text: $notes)
                .font(DS.FontStyle.body)
                .foregroundStyle(DS.ColorToken.fgPrimary)
                .scrollContentBackground(.hidden)
                .focused($isNotesFocused)
                .padding(DS.Space.x2)
                .frame(minHeight: 180)
                .background(DS.ColorToken.fieldBg)
                .overlay(
                    RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                        .stroke(isNotesFocused ? DS.ColorToken.borderStrong : DS.ColorToken.borderSoft, lineWidth: 1)
                )
                .dsPanelSurface(alt: true, cornerRadius: DS.Radius.sm)

            HStack(spacing: DS.Space.x2) {
                Button("Save Note") {
                    onSave()
                    dismiss()
                }
                    .buttonStyle(PrimaryControlButtonStyle())

                Button("Clear Note") { onClear() }
                    .buttonStyle(SecondaryControlButtonStyle())
                    .disabled((notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) && !hasSavedNotes)

                Spacer()
            }
        }
        .padding(DS.Space.x4)
        .frame(minWidth: 520, minHeight: 320)
        .background(DS.ColorToken.bgApp)
    }
}

struct WaveformStripView: View {
    let bins: [Double]
    let progress: Double

    var body: some View {
        GeometryReader { proxy in
            let count = max(1, bins.count)
            let gap: CGFloat = 1
            let totalGap = gap * CGFloat(max(0, count - 1))
            let barWidth = max(1, (proxy.size.width - totalGap) / CGFloat(count))

            HStack(alignment: .center, spacing: gap) {
                ForEach(Array(bins.enumerated()), id: \.offset) { index, rawValue in
                    let value = min(max(rawValue, 0.05), 1.0)
                    let barHeight = max(3, proxy.size.height * CGFloat(value))
                    let isPlayed = Double(index + 1) / Double(count) <= progress

                    RoundedRectangle(cornerRadius: min(2, barWidth / 2), style: .continuous)
                        .fill(isPlayed ? DS.ColorToken.fgPrimary : DS.ColorToken.borderStrong)
                        .frame(width: barWidth, height: barHeight)
                        .frame(maxHeight: .infinity, alignment: .center)
                        .opacity(isPlayed ? 1.0 : 0.85)
                }
            }
            .padding(.horizontal, 1)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                    .fill(DS.ColorToken.bgPanelAlt)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                    .stroke(DS.ColorToken.borderSoft, lineWidth: 1)
            )
        }
    }
}

struct TranscriptErrorStateView: View {
    var viewModel: AppViewModel
    let session: SessionManifest
    @State private var isShowingDeleteConfirmation = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.x3) {
            CapsLabel(text: "Error")
            Text("Transcript could not be prepared")
                .font(DS.FontStyle.panelTitle)
                .foregroundStyle(DS.ColorToken.fgPrimary)
            Text(session.lastErrorMessage ?? "Unknown processing error.")
                .font(DS.FontStyle.body)
                .foregroundStyle(DS.ColorToken.fgSecondary)
            IndexRailView(mode: .progress(0), height: 8)
            HStack(spacing: DS.Space.x2) {
                ForEach(viewModel.sessionActions(for: .errorState, session: session)) { actionState in
                    errorActionButton(actionState)
                }
            }
        }
        .padding(DS.Space.x4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsPanelSurface(cornerRadius: DS.Radius.lg)
        .confirmationDialog("Delete this session?", isPresented: $isShowingDeleteConfirmation, titleVisibility: .visible) {
            Button("Delete Session", role: .destructive) {
                viewModel.performSessionAction(.delete, for: session.id)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the session audio, transcript, and local exports from Lorre storage.")
        }
    }

    @ViewBuilder
    private func errorActionButton(_ actionState: SessionActionState) -> some View {
        if actionState.action == .retryProcessing {
            Button(actionState.action.title) {
                handle(actionState.action)
            }
            .buttonStyle(PrimaryControlButtonStyle())
            .disabled(!actionState.isEnabled)
        } else {
            Button(actionState.action.title) {
                handle(actionState.action)
            }
            .buttonStyle(SecondaryControlButtonStyle())
            .disabled(!actionState.isEnabled)
        }
    }

    private func handle(_ action: SessionAction) {
        if action == .delete {
            isShowingDeleteConfirmation = true
            return
        }
        viewModel.performSessionAction(action, for: session.id)
    }
}
