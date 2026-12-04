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

    var body: some View {
        Form {
            Section {
                ProviderSettingsHeader(style, subtitle: subtitle) {
                    Toggle("Show \(provider.name)", isOn: enabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }
            if isEnabled {
                UsageSection(provider: provider, state: state) { providers.refresh(provider.id) }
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

    private var subtitle: String {
        guard isSignedIn else { return "Not signed in on this Mac" }
        guard isEnabled else { return "Off · signed in on this Mac" }
        if let snapshot = state?.snapshot {
            let parts = [snapshot.account.map { UsageFormat.personal($0, hide: hidePersonal) }, snapshot.plan]
                .compactMap { $0 }
            return parts.isEmpty ? "Signed in" : parts.joined(separator: " · ")
        }
        return state?.error == nil ? "Loading usage…" : "Signed in"
    }

    private var offSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text("Turn on \(provider.name) to see its limits in the panel and the menu bar, and to be notified before it runs out.")
                    .fixedSize(horizontal: false, vertical: true)
                if !isSignedIn {
                    Label("Sign in with \(provider.name)'s own app or CLI on this Mac first.",
                          systemImage: "person.crop.circle.badge.exclamationmark")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Spacer()
                    Button("Turn On \(provider.name)") { providers.setEnabled(provider.id, true) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var privacyNote: String {
        let base = "Turned on, Agent Profiles reads the sign-in \(provider.name)'s own app or CLI keeps on this Mac and asks \(provider.name) for your usage every five minutes. It never changes that sign-in"
        return base + (isAntigravity ? ", except when you switch or add accounts." : "; sign in or out in \(provider.name)'s own tool.")
    }
}

/// What a turned-on provider last reported: each limit with its bar and
/// reset, then any detail lines.
private struct UsageSection: View {
    let provider: any UsageProvider
    let state: ExtraProvidersModel.State?
    let refresh: () -> Void
    @AppStorage(UsageDisplay.showsUsedKey) private var showsUsed = false
    @AppStorage(UsageDisplay.resetClockKey) private var resetAsClock = false

    var body: some View {
        Section {
            if let error = state?.error {
                Label(error, systemImage: state?.isUnauthorized == true
                      ? "person.crop.circle.badge.exclamationmark" : "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let snapshot = state?.snapshot {
                let limits = ExtraProvidersModel.limits(snapshot)
                if limits.isEmpty, snapshot.details.isEmpty {
                    Text("No usage limits reported.")
                        .foregroundStyle(.secondary)
                }
                ForEach(limits) { limit in
                    row(limit)
                }
                ForEach(Array(snapshot.details.enumerated()), id: \.offset) { _, detail in
                    LabeledContent(detail.title, value: detail.value)
                }
            } else if state?.error == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading usage…").foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Usage")
        } footer: {
            HStack {
                Text(UsageFormat.updatedText(state?.snapshot?.fetchedAt))
                    .foregroundStyle(.secondary)
                Spacer()
                if state?.isLoading == true {
                    ProgressView().controlSize(.small)
                }
                Button("Refresh", action: refresh)
                    .disabled(state?.isLoading == true)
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
            UsageBar(remaining: limit.remaining, tint: ProviderStyle.usageTint)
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
