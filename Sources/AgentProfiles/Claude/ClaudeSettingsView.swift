import SwiftUI
import AgentLocalization
import AgentUI
import ClaudeProfilesCore

/// Settings → Claude: profiles and what Claude Profiles' panel and window
/// used to offer (Desktop and CLI switching, rename, delete, order, shared
/// session history, CLI setup).
struct ClaudeSettingsView: View {
    @ObservedObject var state: AppState

    var body: some View {
        Form {
            Section {} header: {
                let card = state.cardModel
                ProviderHero(.claude, subtitle: headerSubtitle,
                             limits: card.noLimit ? [] : card.limits,
                             note: state.mode == .ready ? card.placeholder : nil,
                             footnote: state.mode == .ready ? card.subtitle : nil,
                             refresh: state.mode == .ready ? { state.refreshUsage(force: true) } : nil)
                    .padding(.bottom, 6)
                    // Line up with the boxes below; a header is inset.
                    .padding(.horizontal, -10)
            }
            if !state.claudeAppFound {
                Section {
                    Label(L10n.tr("Claude.app not found in /Applications or ~/Applications."),
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            if state.brokenLink {
                Section {
                    Label(L10n.tr("The Claude folder link is broken. Switching to any profile repairs it."),
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
            if state.mode == .needsSetup {
                setup
            }
            if state.mode == .ready || !state.allProfiles.isEmpty {
                profiles
            }
            if !state.profiles.isEmpty {
                history
            }
            cli
        }
        .formStyle(.grouped)
        .disabled(state.isSwitching)
        .onAppear { state.refresh() }
    }

    /// "3 profiles · Desktop: Work · Claude Code: Personal".
    private var headerSubtitle: String {
        guard state.mode == .ready else { return L10n.tr("Not set up yet") }
        let count = state.allProfiles.count
        var parts = [count == 1 ? L10n.tr("1 profile") : L10n.tr("%d profiles", count)]
        if let active = state.activeProfile { parts.append(L10n.tr("Desktop: %@", active)) }
        if state.cliSetUp { parts.append(L10n.tr("Claude Code: %@", state.cliFollowsDesktop
            ? L10n.tr("Same as Claude Desktop") : state.activeCLIProfile ?? L10n.tr("Default"))) }
        return parts.joined(separator: " · ")
    }

    private var setup: some View {
        Section(L10n.tr("Get Started")) {
            Text(L10n.tr("Setting up creates your first Desktop profile and saves your current Claude login, if any. Claude restarts once."))
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(L10n.tr("Set Up Profiles…")) { state.setUpProfiles() }
                    .disabled(!state.claudeAppFound)
            }
        }
    }

    private var profiles: some View {
        Section {
            if state.allProfiles.isEmpty {
                Text(L10n.tr("No saved Claude profiles."))
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(state.allProfiles.enumerated()), id: \.element) { index, name in
                row(name, index: index)
            }
        } header: {
            Text(L10n.tr("Profiles"))
        } footer: {
            HStack {
                Text(L10n.tr("Switching the Desktop profile restarts Claude. ⌘⌥1…9 switches from anywhere."))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L10n.tr("Show in Finder")) { state.revealProfilesFolder() }
                Button(L10n.tr("New Profile…")) { state.newProfile() }
            }
        }
    }

    private func row(_ name: String, index: Int) -> some View {
        let desktop = name == state.activeProfile
        let cli = state.cliSetUp && (state.cliFollowsDesktop ? desktop : name == state.activeCLIProfile)
        return HStack(spacing: 10) {
            Initials(text: String(name.prefix(2)).uppercased(), tint: ProviderStyle.claude.accent)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(name)
                        .fontWeight(desktop ? .semibold : .regular)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if desktop { tag(L10n.tr("Desktop")) }
                    if cli { tag("CLI") }
                    if state.thirdPartyProfiles.contains(name) { tag(L10n.tr("Third-party")) }
                }
                Text(usageLine(name))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !desktop {
                Button(L10n.tr("Switch")) { state.switchTo(name) }
                    .disabled(!state.canSwitchDesktop)
                    .help(L10n.tr("Use this profile in Claude Desktop (Claude restarts)"))
            }
            Menu {
                if state.cliSetUp, !state.cliFollowsDesktop, !cli {
                    Button(L10n.tr("Use for Claude Code (CLI)")) { state.switchCLI(name) }
                }
                Button(L10n.tr("Rename…")) { state.renameProfile(name) }
                if state.thirdPartyProfiles.contains(name) {
                    Button(L10n.tr("Remove Third-Party Setup…")) { state.removeThirdPartySetup(name) }
                        .help(L10n.tr("Start this profile with its claude.ai sign-in again"))
                }
                Divider()
                Button(L10n.tr("Move Up")) { move(index, by: -1) }
                    .disabled(index == 0)
                Button(L10n.tr("Move Down")) { move(index, by: 1) }
                    .disabled(index == state.allProfiles.count - 1)
                Divider()
                Button(L10n.tr("Delete…"), role: .destructive) { state.deleteProfile(name) }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    private var history: some View {
        Section {
            Toggle(L10n.tr("Share session history across profiles"), isOn: Binding(
                get: { state.sharedHistoryEnabled },
                set: { $0 ? state.enableSharedHistory() : state.disableSharedHistory() }))
            HStack {
                Text(L10n.tr("Undo sharing per account from the backup made when it was turned on."))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L10n.tr("Restore from Backup…")) { state.restoreSharedHistory() }
            }
        } header: {
            Text(L10n.tr("Session History"))
        } footer: {
            Text(L10n.tr("Every profile sees one combined sidebar. A timestamped backup is saved in your home folder first."))
                .foregroundStyle(.secondary)
        }
    }

    private var cli: some View {
        Section {
            if state.cliSetUp {
                Picker(L10n.tr("Claude Code uses"), selection: Binding(
                    get: { state.cliFollowsDesktop ? CLIProfileManager.desktopChoice : state.activeCLIProfile ?? "" },
                    set: { choice in
                        if choice == CLIProfileManager.desktopChoice {
                            state.followDesktopInCLI()
                        } else {
                            state.switchCLI(choice.isEmpty ? nil : choice)
                        }
                    })) {
                    Text(L10n.tr("Same as Claude Desktop")).tag(CLIProfileManager.desktopChoice)
                    Text(L10n.tr("Default (~/.claude)")).tag("")
                    ForEach(state.allProfiles, id: \.self) { Text($0).tag($0) }
                }
                if !state.cliFollowsDesktop {
                    Toggle(L10n.tr("Show Default in the menu"), isOn: Binding(
                        get: { !state.cliDefaultHidden },
                        set: { state.setDefaultRowHidden(!$0) }))
                }
                HStack {
                    Spacer()
                    Button(L10n.tr("Terminal Setup…")) { state.showCLIPathHelp() }
                }
            } else {
                Text(L10n.tr("Use the same profiles for `claude` in the terminal. Each profile logs in once there too."))
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button(L10n.tr("Set Up CLI Profiles…")) { state.setUpCLIProfiles() }
                }
            }
        } header: {
            Text("Claude Code (CLI)")
        } footer: {
            if state.cliSetUp {
                Text(state.cliFollowsDesktop
                    ? L10n.tr("Switching accounts in Claude Desktop switches `claude` too, with the same memory, settings and sessions. An account new to the terminal signs in once: run `claude`, then `/login`. The VS Code extension and tools that run `~/.local/bin/claude` directly follow too.")
                    : L10n.tr("Applies to `claude` commands started from now on; running sessions keep their account."))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func tag(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(ProviderStyle.claude.accent)
    }

    private func usageLine(_ name: String) -> String {
        guard let usage = state.usage[name] else {
            return state.profiles.contains(name) ? L10n.tr("No usage data yet") : L10n.tr("Not used in Claude Desktop yet")
        }
        var parts: [String] = []
        if let five = usage.fiveHour { parts.append(L10n.tr("Session %d%%", five.remainingPercent)) }
        if let week = usage.sevenDay { parts.append(L10n.tr("Weekly %d%%", week.remainingPercent)) }
        parts.append(UsageFormat.updatedText(usage.asOf).lowercased())
        return parts.joined(separator: " · ")
    }

    private func move(_ index: Int, by offset: Int) {
        let target = index + offset
        guard state.allProfiles.indices.contains(target) else { return }
        state.allProfiles.swapAt(index, target)
        state.saveProfileOrder()
    }
}
