import AgentLocalization
import SwiftUI
import AgentUI
import CodexProfilesCore

/// Settings → Codex: saved accounts and what Codex Profiles' panel used to
/// offer (rename, favorites, remove, sign-in, options).
public struct CodexSettingsView: View {
    @Bindable var model: AppModel
    @State private var confirmingRemoval: Profile?
    @FocusState private var nameFocused: Bool

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        Form {
            Section {} header: {
                let card = model.cardModel
                ProviderHero(.codex, subtitle: headerSubtitle, limits: card.limits, note: card.placeholder,
                             footnote: card.subtitle,
                             refresh: model.live?.file == nil ? nil : { model.refreshUsage(force: true) })
                    .padding(.bottom, 6)
                    // Line up with the boxes below; a header is inset.
                    .padding(.horizontal, -10)
            }
            if model.needsSave, model.editor == nil {
                Section {
                    HStack {
                        Text(L10n.tr("This sign-in isn't saved as an account yet."))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(L10n.tr("Save Current Account…")) { model.beginSave() }
                    }
                }
            }
            feedback
            if let editor = model.editor {
                nameEditor(editor)
            }
            if model.awaitingLogin {
                Section {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(L10n.tr("Finish signing in in Terminal."))
                        Spacer()
                        Button(L10n.tr("Cancel Sign-in")) { model.cancelLogin() }
                    }
                }
            }
            accounts
            Section(L10n.tr("Options")) {
                Toggle(L10n.tr("Restart ChatGPT after switching"), isOn: setting(\.restartChatGPT))
                Toggle(L10n.tr("Refresh usage automatically"), isOn: setting(\.autoRefresh))
                Toggle(L10n.tr("Hide email addresses"), isOn: setting(\.hideEmails))
                Picker(L10n.tr("Sort accounts by"), selection: setting(\.sortOrder)) {
                    ForEach(ProfileSortOrder.allCases, id: \.self) { Text(L10n.tr($0.title)).tag($0) }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            L10n.tr("Remove %@?", confirmingRemoval.map(model.displayName(for:)) ?? L10n.tr("this account")),
            isPresented: Binding(get: { confirmingRemoval != nil }, set: { if !$0 { confirmingRemoval = nil } }),
            presenting: confirmingRemoval
        ) { profile in
            Button(L10n.tr("Remove"), role: .destructive) { model.delete(profile) }
        } message: { _ in
            Text(L10n.tr("Its saved login is deleted. If it is the active account, Codex stays signed in and it is not saved again automatically."))
        }
        .onAppear { model.refresh() }
    }

    /// "Signed in as Work · Plus", or "Not signed in".
    private var headerSubtitle: String {
        guard model.live?.identity != nil else { return model.currentTitle }
        let plan = model.currentSubtitle
        return L10n.tr("Signed in as %@", model.currentTitle) + (plan.isEmpty ? "" : " · \(plan)")
    }

    @ViewBuilder
    private var feedback: some View {
        if let error = model.error {
            Section {
                HStack(alignment: .firstTextBaseline) {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Spacer()
                    Button(L10n.tr("Dismiss")) { model.dismissError() }
                }
            }
        } else if let status = model.status {
            Section {
                HStack {
                    if model.isBusy { ProgressView().controlSize(.small) }
                    Text(status)
                }
            }
        }
    }

    private func nameEditor(_ editor: AppModel.EditorMode) -> some View {
        Section(editorTitle(editor)) {
            TextField(L10n.tr("Account name"), text: $model.draftName)
                .focused($nameFocused)
                .onSubmit { model.commitEditor() }
            HStack {
                Spacer()
                Button(L10n.tr("Cancel")) { model.cancelEditor() }
                Button(L10n.tr("Save")) { model.commitEditor() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isBusy)
            }
        }
        .onAppear { nameFocused = true }
    }

    private func editorTitle(_ editor: AppModel.EditorMode) -> String {
        switch editor {
        case .save: L10n.tr("Save the current account")
        case .add: L10n.tr("Name the new account")
        case .rename: L10n.tr("Rename account")
        }
    }

    private var accounts: some View {
        Section {
            if model.profiles.count > 5 {
                TextField(L10n.tr("Search accounts"), text: $model.searchText)
            }
            if model.profiles.isEmpty {
                Text(L10n.tr("No saved accounts yet."))
                    .foregroundStyle(.secondary)
            }
            ForEach(model.visibleProfiles) { profile in
                row(profile)
            }
        } header: {
            Text(L10n.tr("Accounts"))
        } footer: {
            HStack {
                Text(L10n.tr("⌃⌥1…9 switches from anywhere: favorites first, then by name."))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L10n.tr("Add Account…")) { model.beginAdd() }
                    .disabled(model.isBusy || model.pendingNewLogin)
            }
        }
    }

    private func row(_ profile: Profile) -> some View {
        let active = profile.id == model.live?.matchingProfileID
        let favorite = model.settings.favoriteProfileIDs.contains(profile.id)
        return HStack(spacing: 10) {
            Initials(text: profile.identity?.initials ?? String(profile.displayName.prefix(1)).uppercased(),
                     tint: ProviderStyle.codex.accent)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(model.displayName(for: profile))
                        .fontWeight(active ? .semibold : .regular)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if active {
                        Text(L10n.tr("Active"))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(ProviderStyle.codex.accent)
                    }
                }
                Text(detail(profile))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                model.toggleFavorite(profile)
            } label: {
                Image(systemName: favorite ? "star.fill" : "star")
                    .foregroundStyle(favorite ? Color.yellow : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help(favorite ? L10n.tr("Remove from favorites") : L10n.tr("Add to favorites"))
            if !active {
                Button(L10n.tr("Switch")) { model.switchTo(profile) }
                    .disabled(!model.canSwitch)
            }
            Menu {
                Button(L10n.tr("Rename…")) { model.beginRename(profile) }
                Button(L10n.tr("Remove…"), role: .destructive) { confirmingRemoval = profile }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(model.isBusy || model.pendingNewLogin)
        }
    }

    private func detail(_ profile: Profile) -> String {
        var parts: [String] = []
        if let subtitle = profile.identity?.subtitle, !subtitle.isEmpty { parts.append(subtitle) }
        if let usage = model.profileUsage[profile.id]?.usage {
            parts.append(usage.windows.map { "\(UsageFormat.windowLabel($0.label)) \($0.remainingDisplay)%" }.joined(separator: " · "))
        } else if model.profileUsage[profile.id]?.error != nil {
            parts.append(L10n.tr("Usage unavailable"))
        }
        return parts.isEmpty ? "–" : parts.joined(separator: " · ")
    }

    private func setting<Value>(_ keyPath: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        Binding(
            get: { model.settings[keyPath: keyPath] },
            set: { value in
                model.settings[keyPath: keyPath] = value
                model.updateSettings()
            })
    }
}
