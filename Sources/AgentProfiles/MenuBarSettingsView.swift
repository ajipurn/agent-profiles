import SwiftUI
import AgentLocalization
import AgentUI

/// Settings → Menu Bar: which provider the icon shows, when it switches by
/// itself, and what the icon and its percentage show.
struct MenuBarSettingsView: View {
    @ObservedObject var providers: ExtraProvidersModel
    @AppStorage(Preferences.menuBarProviderKey) private var picked = MenuBarProvider.claude.rawValue
    @AppStorage(Preferences.showPercentKey) private var showPercent = true
    @AppStorage(Preferences.followActiveAppKey) private var followActiveApp = true
    @AppStorage(Preferences.followTightestKey) private var followTightest = false
    @AppStorage(Preferences.menuBarMetricKey) private var metric: MenuBarMetric = .session
    @AppStorage(Preferences.panelHotKeyKey) private var panelHotKey = true
    @AppStorage(UsageDisplay.showsUsedKey) private var showsUsed = false

    /// Claude, Codex and every provider that is turned on.
    private var choices: [ProviderStyle] {
        [.claude, .codex] + providers.active.map(ExtraProvidersModel.style)
    }

    /// A provider turned off since it was picked shows Claude, as the icon does.
    private var selected: String {
        choices.contains { $0.id == picked } ? picked : MenuBarProvider.claude.rawValue
    }

    var body: some View {
        Form {
            Section {
                MenuBarPreview(showPercent: showPercent, metric: metric, showsUsed: showsUsed)
            }
            Section {
                ProviderChoiceGrid(choices: choices, selected: selected) { picked = $0 }
            } header: {
                Text(L10n.tr("Show usage for"))
            } footer: {
                if providers.active.isEmpty {
                    Text(L10n.tr("Turn on another provider under Providers in the sidebar to show it here."))
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                Toggle(isOn: $followActiveApp) {
                    Text(L10n.tr("Follow the active app"))
                    Text(L10n.tr("Bringing Claude, Codex or a turned-on provider's app (such as Antigravity) to the front switches the icon to it. Other apps, terminals included, keep the last one."))
                }
                Toggle(isOn: $followTightest) {
                    Text(L10n.tr("Follow whichever has less left"))
                    Text(L10n.tr("Shows the provider closest to running out instead of the one picked above. Following the active app comes first."))
                }
            } header: {
                Text(L10n.tr("Switch Automatically"))
            }
            Section {
                Toggle(L10n.tr("Show percentage next to the icon"), isOn: $showPercent)
                Picker(L10n.tr("Percentage shows"), selection: $metric) {
                    ForEach(MenuBarMetric.allCases) { Text($0.title).tag($0) }
                }
                .disabled(!showPercent)
            } header: {
                Text(L10n.tr("Icon"))
            }
            Section {
                Toggle(isOn: $panelHotKey) {
                    Text(L10n.tr("Open the panel with ⌘⌥0"))
                    Text(L10n.tr("⌘⌥1…9 switches Claude profiles and ⌃⌥1…9 Codex accounts from anywhere."))
                }
            } header: {
                Text(L10n.tr("Keyboard"))
            }
        }
        .formStyle(.grouped)
    }
}

/// The menu bar icon drawn large with what each bar means, next to how it
/// looks in the menu bar with the current settings.
private struct MenuBarPreview: View {
    let showPercent: Bool
    let metric: MenuBarMetric
    let showsUsed: Bool

    private let session = 72.0
    private let weekly = 41.0

    var body: some View {
        let icon = UsageIcon.image(session: session, weekly: weekly, dimmed: false)
        HStack(spacing: 14) {
            Image(nsImage: icon)
                .resizable()
                .renderingMode(.template)
                .interpolation(.high)
                .frame(width: 54, height: 54)
                .foregroundStyle(.primary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                legend(L10n.tr("Top bar"), L10n.tr("session window"))
                legend(L10n.tr("Bottom bar"), L10n.tr("weekly window"))
            }
            Spacer(minLength: 12)
            VStack(spacing: 5) {
                HStack(spacing: 4) {
                    Image(nsImage: icon)
                        .renderingMode(.template)
                    if showPercent, let value = metric.value(session: session, weekly: weekly) {
                        Text(UsageFormat.compact(value, showsUsed: showsUsed))
                            .monospacedDigit()
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.08)))
                Text(L10n.tr("Preview"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
        .padding(.vertical, 6)
    }

    private func legend(_ title: String, _ meaning: String) -> some View {
        HStack(spacing: 6) {
            Capsule()
                .fill(Color.secondary.opacity(0.5))
                .frame(width: 14, height: 1.5)
            Text(title).fontWeight(.medium)
            Text(meaning).foregroundStyle(.secondary)
        }
        .font(.callout)
    }
}

/// Providers as tiles, one selected: scales past the two a segmented
/// control had room for.
private struct ProviderChoiceGrid: View {
    let choices: [ProviderStyle]
    let selected: String
    let select: (String) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 8)], spacing: 8) {
            ForEach(choices) { style in
                tile(style, isSelected: style.id == selected)
            }
        }
        .padding(.vertical, 4)
    }

    private func tile(_ style: ProviderStyle, isSelected: Bool) -> some View {
        Button {
            select(style.id)
        } label: {
            HStack(spacing: 8) {
                ProviderBadge(style, size: 22)
                Text(style.name)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04)))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.1),
                                  lineWidth: isSelected ? 1.5 : 0.5))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
