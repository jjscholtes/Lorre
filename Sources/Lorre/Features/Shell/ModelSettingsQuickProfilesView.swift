import SwiftUI

struct ModelSettingsQuickProfilesView: View {
    @Bindable var viewModel: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.x2) {
            HStack(alignment: .firstTextBaseline) {
                CapsLabel(text: "Quick Profiles")
                Spacer()
                if let active = viewModel.activeQuickProfile {
                    Text(active.label)
                        .font(DS.FontStyle.mono)
                        .foregroundStyle(DS.ColorToken.fgSecondary)
                } else {
                    Text("Custom")
                        .font(DS.FontStyle.mono)
                        .foregroundStyle(DS.ColorToken.fgTertiary)
                }
            }

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: DS.Space.x1_5),
                    GridItem(.flexible(), spacing: DS.Space.x1_5)
                ],
                spacing: DS.Space.x1_5
            ) {
                ForEach(SettingsQuickProfile.allCases) { profile in
                    let isSelected = viewModel.activeQuickProfile == profile
                    Button {
                        viewModel.applyQuickProfile(profile)
                    } label: {
                        HStack(spacing: DS.Space.x1) {
                            Image(systemName: profile.systemImage)
                                .font(.system(size: 11, weight: .semibold))
                            Text(profile.label)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(
                        isSelected
                            ? ModelSettingsAnyButtonStyle(PrimaryControlButtonStyle())
                            : ModelSettingsAnyButtonStyle(SecondaryControlButtonStyle())
                    )
                    .help(profile.summary)
                }
            }

            Text(
                viewModel.activeQuickProfile?.summary
                    ?? "Custom configuration active. Pick a profile above or fine-tune under Advanced."
            )
            .font(DS.FontStyle.helper)
            .foregroundStyle(DS.ColorToken.fgSecondary)
            .lineLimit(2)
        }
        .padding(DS.Space.x2)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                .fill(DS.ColorToken.bgPanel)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                .stroke(DS.ColorToken.borderSoft, lineWidth: 1)
        )
    }
}
