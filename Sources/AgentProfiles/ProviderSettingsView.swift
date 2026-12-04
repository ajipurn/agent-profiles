import SwiftUI
import AgentUI
import ProvidersCore

/// Settings → a provider beyond Claude and Codex: turn it on or off, see
/// whether its sign-in is found and what it reports, and for Antigravity
/// manage the saved accounts.
struct ProviderSettingsView: View {
    let provider: any UsageProvider
    @ObservedObject var providers: ExtraProvidersModel
    @ObservedObject var antigravity: AntigravityAccountsModel
    @AppStorage(UsageDisplay.hidePersonalKey) private var hidePersonal = false

    private var style: ProviderStyle { ExtraProvidersModel.style(provider) }
    private var isEnabled: Bool { providers.isEnabled(provider.id) }
    private var isSignedIn: Bool { providers.isSignedIn(provider) }
    private var state: ExtraProvidersModel.State? { providers.states[provider.id] }
    private var isAntigravity: Bool { provider.id == AntigravityAccountsModel.providerID }

    private var enabled: Binding<Bool> {
        Binding(get: { providers.isEnabled(provider.id) }, set: { providers.setEnabled(provider.id, $0) })
    }

    private var limits: [UsageLimit] {
        state?.snapshot.map(ExtraProvidersModel.limits) ?? []
    }

    var body: some View {
        Form {
            Section {} header: {
                ProviderHero(style, subtitle: subtitle, limits: isEnabled ? limits : [], note: heroNote,
                             footnote: isEnabled ? UsageFormat.updatedText(state?.snapshot?.fetchedAt) : nil,
                             refresh: isEnabled ? { providers.refresh(provider.id) } : nil) {
                    if isEnabled {
                        Toggle("Show \(provider.name)", isOn: enabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .help("Turn \(provider.name) off")
                    } else {
                        Button("Turn On") { providers.setEnabled(provider.id, true) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                    }
                }
                .padding(.bottom, 6)
                // Line up with the boxes below; a header is inset.
                .padding(.horizontal, -10)
            }
            if isEnabled {
                if let error = state?.error {
                    Section {
                        Label(error, systemImage: state?.isUnauthorized == true
                              ? "person.crop.circle.badge.exclamationmark" : "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                MoreUsageSection(limits: Array(limits.dropFirst(3)), details: state?.snapshot?.details ?? [])
                if isAntigravity {
                    AntigravityAccountsSection(model: antigravity, tint: style.accent)
                }
            } else {
                offSection
            }
            Section {
                LabeledContent("Sign-in on this Mac") {
                    Label(isSignedIn ? "Found" : "Not found",
                          systemImage: isSignedIn ? "checkmark.circle.fill" : "xmark.circle")
                        .foregroundStyle(isSignedIn ? Color.green : Color.secondary)
                }
                if provider.dashboardURL != nil || provider.statusPageURL != nil {
                    HStack {
                        Spacer()
                        if let url = provider.statusPageURL {
                            Button("Status Page") { NSWorkspace.shared.open(url) }
                        }
                        if let url = provider.dashboardURL {
                            Button("Open Dashboard") { NSWorkspace.shared.open(url) }
                        }
                    }
                }
            } header: {
                Text("Connection")
            } footer: {
                Text(privacyNote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    /// What the hero says when it has no rings to show.
    private var heroNote: String? {
        guard isEnabled else { return "Off. Turn it on to see its limits here, in the panel and in the menu bar." }
        if let snapshot = state?.snapshot {
            return ExtraProvidersModel.limits(snapshot).isEmpty && snapshot.details.isEmpty ? "No usage limits reported." : nil
        }
        return state?.error == nil ? "Loading usage…" : "No usage to show yet."
    }

    private var subtitle: String {
        guard isSignedIn else { return "Not signed in on this Mac" }
        guard isEnabled else { return "Signed in on this Mac" }
        if let snapshot = state?.snapshot {
            let parts = [snapshot.account.map { UsageFormat.personal($0, hide: hidePersonal) }, snapshot.plan]
                .compactMap { $0 }
            return parts.isEmpty ? "Signed in" : parts.joined(separator: " · ")
        }
        return "Signed in"
    }

    @ViewBuilder
    private var offSection: some View {
        if !isSignedIn {
            Section {
                Label("Sign in with \(provider.name)'s own app or CLI on this Mac first.",
                      systemImage: "person.crop.circle.badge.exclamationmark")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var privacyNote: String {
        let base = "Turned on, Agent Profiles reads the sign-in \(provider.name)'s own app or CLI keeps on this Mac and asks \(provider.name) for your usage every five minutes. It never changes that sign-in"
        return base + (isAntigravity ? ", except when you switch or add accounts." : "; sign in or out in \(provider.name)'s own tool.")
    }
}

/// Limits beyond the three the hero shows, with their bars and resets, then
/// any detail lines (credits, spend).
private struct MoreUsageSection: View {
    let limits: [UsageLimit]
    let details: [ProviderDetail]
    @AppStorage(UsageDisplay.showsUsedKey) private var showsUsed = false
    @AppStorage(UsageDisplay.resetClockKey) private var resetAsClock = false

    var body: some View {
        if !limits.isEmpty || !details.isEmpty {
            Section {
                ForEach(limits) { limit in
                    row(limit)
                }
                ForEach(Array(details.enumerated()), id: \.offset) { _, detail in
                    LabeledContent(detail.title, value: detail.value)
                }
            } header: {
                Text(limits.isEmpty ? "Details" : "More Limits")
            }
        }
    }

    private func row(_ limit: UsageLimit) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(limit.fullTitle)
                Spacer()
                Text(UsageFormat.share(limit, showsUsed: showsUsed))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            UsageBar(remaining: limit.remaining, tint: UsageTint.color(limit.pace().verdict))
            if let reset = UsageFormat.resetText(limit.resetsAt, clock: resetAsClock) {
                Text(reset)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Antigravity's saved Google accounts: switch, add, forget.
struct AntigravityAccountsSection: View {
    @ObservedObject var model: AntigravityAccountsModel
    let tint: Color
    @AppStorage(UsageDisplay.hidePersonalKey) private var hidePersonal = false

    var body: some View {
        Section {
            if model.accounts.isEmpty {
                Text("No saved accounts yet. Save the one signed in now to switch between accounts later.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(model.accounts) { account in
                let inUse = account.id == model.liveAccount?.id
                HStack(spacing: 10) {
                    Initials(text: String(account.email.prefix(1)).uppercased(), tint: tint)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(UsageFormat.personal(account.email, hide: hidePersonal))
                                .fontWeight(inUse ? .semibold : .regular)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if inUse {
                                Text("In use")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if let error = model.errors[account.id] {
                            Text(error).font(.caption).foregroundStyle(.orange).lineLimit(2)
                        }
                    }
                    Spacer()
                    if !inUse {
                        Button("Switch") { model.switchTo(account.id.uuidString) }
                            .disabled(!model.canSwitch)
                        Button {
                            model.remove(account.id)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Forget this account")
                        .disabled(!model.canSwitch)
                    }
                }
            }
            HStack {
                if model.awaitingSignIn {
                    ProgressView().controlSize(.small)
                    Text("Sign in to Antigravity with the account to add…").foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { model.cancelAdd() }
                } else {
                    if model.isBusy { ProgressView().controlSize(.small) }
                    Spacer()
                    Button(model.accounts.isEmpty ? "Save This Account and Add Another…" : "Add Account…") { model.add() }
                        .disabled(!model.canSwitch)
                }
            }
        } header: {
            Text("Accounts")
        } footer: {
            Text("Switching quits Antigravity, swaps its sign-in and opens it again; `agy` follows too. Add Account saves the account signed in now, then opens Antigravity signed out so you can sign in with another Google account. Saved sign-ins stay in your login Keychain.")
                .foregroundStyle(.secondary)
        }
        .task { model.refresh() }
    }
}
