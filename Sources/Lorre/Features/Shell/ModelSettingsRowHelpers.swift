import SwiftUI

enum ModelSettingsRowLayout {
    static let labelTextColumnWidth: CGFloat = 132
    static let tooltipColumnWidth: CGFloat = 16
    static let labelColumnWidth: CGFloat = labelTextColumnWidth + tooltipColumnWidth + DS.Space.x1_5
    static let toggleColumnWidth: CGFloat = 110
}

struct ModelSettingsLabelCell: View {
    let id: String
    let label: String
    let tooltip: String
    @Binding var activeTooltipRowID: String?

    var body: some View {
        HStack(spacing: DS.Space.x1_5) {
            CapsLabel(text: label)
                .lineLimit(1)
                .frame(width: ModelSettingsRowLayout.labelTextColumnWidth, alignment: .leading)
            SettingsInfoTooltipIcon(message: tooltip) { isHovering in
                if isHovering {
                    activeTooltipRowID = id
                } else if activeTooltipRowID == id {
                    activeTooltipRowID = nil
                }
            }
            .frame(width: ModelSettingsRowLayout.tooltipColumnWidth, alignment: .center)
        }
        .frame(width: ModelSettingsRowLayout.labelColumnWidth, alignment: .leading)
    }
}

struct ModelSettingsToggleRow<Description: View>: View {
    let id: String
    let label: String
    let tooltip: String
    let isOn: Bool
    var isDisabled: Bool = false
    let setValue: (Bool) -> Void
    @Binding var activeTooltipRowID: String?
    @ViewBuilder let description: () -> Description

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.x2) {
            ModelSettingsLabelCell(
                id: id,
                label: label,
                tooltip: tooltip,
                activeTooltipRowID: $activeTooltipRowID
            )

            InlineBooleanSettingControl(
                isOn: isOn,
                isDisabled: isDisabled,
                setValue: setValue
            )
            .frame(width: ModelSettingsRowLayout.toggleColumnWidth, alignment: .leading)

            description()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, DS.Space.x1)
        .zIndex(activeTooltipRowID == id ? 100 : 0)
    }
}

struct InlineBooleanSettingControl: View {
    let isOn: Bool
    var isDisabled: Bool = false
    let setValue: (Bool) -> Void

    var body: some View {
        HStack(spacing: 2) {
            segment(title: "Off", selected: !isOn) { setValue(false) }
            segment(title: "On", selected: isOn) { setValue(true) }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                .fill(DS.ColorToken.bgPanelAlt)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                .stroke(DS.ColorToken.borderSoft, lineWidth: 1)
        )
        .opacity(isDisabled ? 0.55 : 1)
        .disabled(isDisabled)
    }

    private func segment(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(DS.FontStyle.control)
                .foregroundStyle(selected ? DS.ColorToken.white : DS.ColorToken.fgPrimary)
                .frame(minWidth: 38)
                .padding(.horizontal, DS.Space.x2)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: max(6, DS.Radius.sm - 2), style: .continuous)
                        .fill(selected ? DS.ColorToken.black : .clear)
                )
        }
        .buttonStyle(.plain)
    }
}

struct SettingsInfoTooltipIcon: View {
    let message: String
    var onHoverChanged: ((Bool) -> Void)? = nil
    @State private var isShowingTooltip = false

    var body: some View {
        Image(systemName: "questionmark.circle")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(DS.ColorToken.fgTertiary)
            .frame(width: 16, height: 16, alignment: .center)
            .contentShape(Rectangle())
            .accessibilityLabel("More info")
            .accessibilityHint(message)
            #if os(macOS)
            .onHover { isHovering in
                isShowingTooltip = isHovering
                onHoverChanged?(isHovering)
            }
            #endif
            .popover(isPresented: $isShowingTooltip, arrowEdge: .bottom) {
                tooltipBubble
                    .padding(DS.Space.x2)
                    .frame(width: 300, alignment: .leading)
                    .background(DS.ColorToken.bgPanel)
            }
            .zIndex(isShowingTooltip ? 100 : 0)
    }

    private var tooltipBubble: some View {
        Text(message)
            .font(DS.FontStyle.helper)
            .foregroundStyle(DS.ColorToken.fgPrimary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DS.Space.x2)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                    .fill(DS.ColorToken.bgPanelAlt)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                    .stroke(DS.ColorToken.borderStrong, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.08), radius: 8, x: 0, y: 4)
    }
}

struct ModelSettingsAnyButtonStyle: ButtonStyle {
    private let makeBodyClosure: (Configuration) -> AnyView

    init<S: ButtonStyle>(_ style: S) {
        self.makeBodyClosure = { configuration in
            AnyView(style.makeBody(configuration: configuration))
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        makeBodyClosure(configuration)
    }
}
