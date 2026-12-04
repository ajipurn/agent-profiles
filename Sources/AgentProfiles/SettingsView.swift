import SwiftUI
import ServiceManagement
import AgentUI
import CodexProfilesUI
import ProvidersCore
import UsageHistoryCore

/// A pane of the Settings window. Stored (and named in
/// `agentprofiles://open/<pane>`) by its raw value: "general", "menubar",
/// "notifications", "claude", "codex", a provider's ID ("gemini"), "history"
/// or "about".
enum SettingsPane: Hashable, Identifiable, RawRepresentable {
    case general, menuBar, notifications, claude, codex, history, about
    /// A provider beyond Claude and Codex, by ID.
    case provider(String)

    static let storageKey = "settingsPane"

    init?(rawValue: String) {
        switch rawValue {
        case "general": self = .general
        case "menubar": self = .menuBar
        case "notifications": self = .notifications
        case "claude": self = .claude
        case "codex": self = .codex
        case "history": self = .history
        case "about": self = .about
        // Up to 1.4 every other provider shared one "More Providers" pane.
        case "providers":
            guard let first = ProviderRegistry.all.first else { return nil }
            self = .provider(first.id)
        default:
            guard ProviderRegistry.all.contains(where: { $0.id == rawValue }) else { return nil }
            self = .provider(rawValue)
        }
    }

    var rawValue: String {
        switch self {
        case .general: "general"
        case .menuBar: "menubar"
        case .notifications: "notifications"
        case .claude: "claude"
        case .codex: "codex"
        case .history: "history"
        case .about: "about"
        case .provider(let id): id
        }
    }

    var id: String { rawValue }

    /// Panes that are not about one provider: their title, icon and tint.
    fileprivate var plain: (title: String, icon: PhosphorIcon.Name, tint: Color)? {
        switch self {
        case .general: ("General", .gearSix, .gray)
        case .menuBar: ("Menu Bar", .browser, Color(white: 0.22))
        case .notifications: ("Notifications", .bell, .red)
        case .history: ("History", .chartLineUp, .indigo)
        case .about: ("About", .info, .gray)
        case .claude, .codex, .provider: nil
        }
    }
}

/// The Settings window, as in System Settings: app-wide panes, then one pane
/// per provider (each with whether it is on and working), then History and
/// About.
struct SettingsView: View {
    @ObservedObject var claude: AppState
    let codex: AppModel // @Observable: reading it in `body` keeps it live
    @ObservedObject var providers: ExtraProvidersModel
    let antigravity: AntigravityAccountsModel
    let updates: UpdateController
    let history: UsageHistory
    @AppStorage(SettingsPane.storageKey) private var pane: SettingsPane = .general
    @AppStorage(UsageDisplay.showsUsedKey) private var showsUsed = false

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<SettingsPane?>(get: { pane }, set: { if let new = $0 { pane = new } })) {
                Section {
                    sidebarRow(.general)
                    sidebarRow(.menuBar)
                    sidebarRow(.notifications)
                }
                Section("Providers") {
                    sidebarRow(.claude)
                    sidebarRow(.codex)
                    ForEach(providers.providers, id: \.id) { provider in
                        sidebarRow(.provider(provider.id))
                    }
                }
                Section {
                    sidebarRow(.history)
                    sidebarRow(.about)
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 200, max: 240)
        } detail: {
            detail
                .background(OverlayScrollers())
                .id(pane)
                .navigationTitle(title(pane))
        }
        .frame(minWidth: 740, minHeight: 540)
    }

    @ViewBuilder
    private var detail: some View {
        switch pane {
        case .general: GeneralSettingsView(updates: updates)
        case .menuBar: MenuBarSettingsView(providers: providers)
        case .notifications: NotificationSettingsView()
        case .claude: ClaudeSettingsView(state: claude)
        case .codex: CodexSettingsView(model: codex)
        case .provider(let id):
            if let provider = providers.providers.first(where: { $0.id == id }) {
                ProviderSettingsView(provider: provider, providers: providers, antigravity: antigravity)
            }
        case .history: HistoryView(history: history, accounts: historyAccounts)
        case .about: AboutView(updates: updates, providers: providers)
        }
    }

    // MARK: Sidebar

    private enum RowState: Equatable {
        case normal
        /// A provider that is turned off: dimmed, marked "Off".
        case off
        /// Something to look at; the reason is the tooltip.
        case attention(String)
        /// A provider's limit closest to running out, as a small ring.
        case meter(UsageLimit)
        /// Billed per use: nothing to run out of.
        case noLimit
    }

    private func sidebarRow(_ item: SettingsPane) -> some View {
        let state = rowState(item)
        return Label {
            HStack(spacing: 4) {
                Text(title(item))
                    .lineLimit(1)
                Spacer(minLength: 4)
                switch state {
                case .normal:
                    EmptyView()
                case .off:
                    Text("Off")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .attention(let reason):
                    Image(systemName: "exclamationmark.circle.fill")
                        .symbolRenderingMode(.multicolor)
                        .foregroundStyle(.orange)
                        .help(reason)
                        .accessibilityLabel(reason)
                case .meter(let limit):
                    HStack(spacing: 5) {
                        Text(UsageFormat.compact(limit.remaining, showsUsed: showsUsed))
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        UsageRing(limit, lineWidth: 2.5, showsLabel: false, tint: pane == item ? .white : nil)
                            .frame(width: 14, height: 14)
                    }
                    .help("\(limit.fullTitle): \(UsageFormat.share(limit, showsUsed: showsUsed))")
                case .noLimit:
                    Text(UsageFormat.noLimitSymbol)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .help(UsageFormat.noLimit)
                }
            }
        } icon: {
            icon(item, off: state == .off)
        }
        .tag(item)
    }

    /// As System Settings draws its sidebar: a white glyph (Phosphor, bold) on
    /// a tile of the pane's color, every tile the same size. Providers get their mark on
    /// their brand color; one that is off goes gray and faint.
    @ViewBuilder
    private func icon(_ item: SettingsPane, off: Bool) -> some View {
        if let plain = item.plain {
            SidebarTile(plain.tint) {
                PhosphorIcon(plain.icon, size: 14)
            }
        } else if let style = style(item) {
            SidebarTile(off ? .gray : Self.tileTint(style)) {
                ProviderLogo(style, size: 13)
            }
            .opacity(off ? 0.6 : 1)
        }
    }

    /// Grok's brand gray would read as turned off, so its tile is near-black.
    private static func tileTint(_ style: ProviderStyle) -> Color {
        style.id == "grok" ? Color(white: 0.16) : style.accent
    }

    private func style(_ item: SettingsPane) -> ProviderStyle? {
        switch item {
        case .claude: .claude
        case .codex: .codex
        case .provider(let id): providers.providers.first { $0.id == id }.map(ExtraProvidersModel.style)
        default: nil
        }
    }

    private func title(_ item: SettingsPane) -> String {
        item.plain?.title ?? style(item)?.name ?? item.rawValue
    }

    private func rowState(_ item: SettingsPane) -> RowState {
        switch item {
        case .claude:
            if claude.brokenLink { return .attention("The Claude folder link is broken") }
            let card = claude.cardModel
            if card.noLimit { return .noLimit }
            return Self.meter(card.isStale ? [] : card.limits)
        case .codex:
            if codex.liveUsage.error == AppModel.signInAgainMessage { return .attention("Codex needs you to sign in again") }
            let card = codex.cardModel
            return Self.meter(card.isStale ? [] : card.limits)
        case .provider(let id):
            guard providers.isEnabled(id) else { return .off }
            let state = providers.states[id]
            if state?.isUnauthorized == true { return .attention("Sign in again in its own app or CLI") }
            if let error = state?.error, state?.snapshot == nil { return .attention(error) }
            return Self.meter(state?.snapshot.map(ExtraProvidersModel.limits) ?? [])
        default:
            return .normal
        }
    }

    /// The limit with least left, if any has a number.
    private static func meter(_ limits: [UsageLimit]) -> RowState {
        limits.filter { $0.remaining != nil }.min { $0.remaining! < $1.remaining! }.map(RowState.meter) ?? .normal
    }

    // MARK: History

    /// Accounts in the order the menus list them: Claude profiles as arranged
    /// in Settings, Codex accounts in hotkey order.
    private func historyAccounts(_ provider: UsageSample.Provider) -> [HistoryAccount] {
        switch provider {
        case .claude:
            claude.manager.ordered(claude.profiles).map { HistoryAccount(id: $0, name: $0) }
        case .codex:
            codex.hotkeyAccountIDs.map { HistoryAccount(id: $0, name: codex.accountName($0) ?? "Codex account") }
        }
    }
}

/// A sidebar icon: a white glyph on a rounded tile with a soft vertical
/// gradient, a light top edge and a hairline shadow.
private struct SidebarTile<Glyph: View>: View {
    let tint: Color
    let glyph: Glyph

    init(_ tint: Color, @ViewBuilder glyph: () -> Glyph) {
        self.tint = tint
        self.glyph = glyph()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5.5, style: .continuous)
        glyph
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.18), radius: 0.5, y: 0.5)
            .frame(width: 22, height: 22)
            .background {
                shape.fill(tint.gradient)
                shape.fill(LinearGradient(colors: [.white.opacity(0.16), .clear, .black.opacity(0.06)],
                                          startPoint: .top, endPoint: .bottom))
            }
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.3), .white.opacity(0.04)],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: 0.5)
            }
            .compositingGroup()
            .shadow(color: .black.opacity(0.14), radius: 0.6, y: 0.5)
    }
}

/// Settings → General: how the panel shows numbers, startup and updates.
/// The menu bar icon has its own pane.
struct GeneralSettingsView: View {
    @ObservedObject var updates: UpdateController
    @AppStorage(Preferences.showCostKey) private var showCost = true
    @AppStorage(UsageDisplay.showsUsedKey) private var showsUsed = false
    @AppStorage(UsageDisplay.resetClockKey) private var resetAsClock = false
    @AppStorage(UsageDisplay.hidePersonalKey) private var hidePersonal = false
    @AppStorage(UsageDisplay.sortByHeadroomKey) private var sortByHeadroom = true
    @AppStorage(StatusModel.enabledKey) private var statusChecks = true
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $showCost) {
                    Text("Show estimated cost")
                    Text("Priced from the local Claude Code and Codex logs on this Mac.")
                }
                Toggle(isOn: $showsUsed) {
                    Text("Show used instead of left")
                    Text("Percentages and bars count up as a limit fills.")
                }
                Toggle(isOn: $resetAsClock) {
                    Text("Show resets as clock times")
                    Text("“Resets 3:40 PM” instead of “Resets in 2h 5m”.")
                }
                Toggle("Sort accounts by what they have left", isOn: $sortByHeadroom)
                Toggle(isOn: $hidePersonal) {
                    Text("Hide email addresses")
                    Text("Helps when sharing your screen.")
                }
                Toggle(isOn: $statusChecks) {
                    Text("Show provider status incidents")
                    Text("From each provider's public status page.")
                }
            } header: {
                Text("Panel")
            } footer: {
                Text("Clicking a percentage or a reset time in the panel flips it too.")
                    .foregroundStyle(.secondary)
            }
            Section("Startup") {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        do {
                            if on { try SMAppService.mainApp.register() }
                            else { try SMAppService.mainApp.unregister() }
                        } catch {
                            NSLog("[Agent Profiles] Launch at login failed: %@", error.localizedDescription)
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
            }
            Section {
                Toggle("Check for updates automatically", isOn: Binding(
                    get: { updates.automaticallyChecks }, set: { updates.setAutomaticChecks($0) }))
                    .disabled(!updates.isAvailable)
                Toggle("Download and install updates automatically", isOn: Binding(
                    get: { updates.automaticallyInstalls }, set: { updates.setAutomaticInstallation($0) }))
                    .disabled(!updates.isAvailable || !updates.automaticallyChecks)
                HStack {
                    if let reason = updates.unavailableReason {
                        Text(reason).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Check for Updates…") { updates.checkForUpdates() }
                        .disabled(!updates.canCheckForUpdates)
                }
            } header: {
                Text("Updates")
            }
            Section {
                HStack {
                    Spacer()
                    Button("Quit Agent Profiles") { NSApp.terminate(nil) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct AboutView: View {
    @ObservedObject var updates: UpdateController
    @ObservedObject var providers: ExtraProvidersModel

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }

    private var styles: [ProviderStyle] {
        [.claude, .codex] + providers.providers.map(ExtraProvidersModel.style)
    }

    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            Text("Agent Profiles")
                .font(.title2.weight(.semibold))
            Text("Version \(version)")
                .foregroundStyle(.secondary)
            Text("Switch Claude, Codex and Antigravity accounts and keep an eye on every AI tool's usage limits.")
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
                .padding(.top, 4)
            HStack(spacing: 6) {
                ForEach(styles) { style in
                    ProviderBadge(style, size: 24)
                        .help(style.name)
                }
            }
            .padding(.top, 4)
            Button("Check for Updates…") { updates.checkForUpdates() }
                .disabled(!updates.canCheckForUpdates)
                .padding(.top, 6)
            Spacer().frame(height: 10)
            Text("Inspired by OpenUsage by Robin Ebers and CodexBar by Peter Steinberger.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text("Not affiliated with Anthropic, OpenAI or any other provider shown.")
                .font(.footnote)
                .foregroundStyle(.tertiary)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct NotificationSettingsView: View {
    @AppStorage(UsageAlertSettings.thresholdsKey) private var thresholds = true
    @AppStorage(UsageAlertSettings.warningKey) private var warningLeft = 25.0
    @AppStorage(UsageAlertSettings.criticalKey) private var criticalLeft = 10.0
    @AppStorage(UsageAlertSettings.willRunOutKey) private var willRunOut = true
    @AppStorage(UsageAlertSettings.resetsKey) private var resets = true
    @AppStorage(UsageAlertSettings.useItOrLoseItKey) private var useItOrLoseIt = false

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $thresholds) {
                    Text("Low usage")
                    Text("Once per window, at the deepest level it has reached.")
                }
                LabeledContent("Warn at") {
                    HStack {
                        Slider(value: $warningLeft, in: 15...60, step: 5)
                            .frame(width: 180)
                        Text("\(Int(warningLeft))% left").monospacedDigit().frame(width: 64, alignment: .trailing)
                    }
                }
                .disabled(!thresholds)
                LabeledContent("Critical at") {
                    HStack {
                        Slider(value: $criticalLeft, in: 5...25, step: 5)
                            .frame(width: 180)
                        Text("\(Int(criticalLeft))% left").monospacedDigit().frame(width: 64, alignment: .trailing)
                    }
                }
                .disabled(!thresholds)
            } header: {
                Text("Limits")
            } footer: {
                Text("Alerts cover Claude, Codex and every provider that is turned on. A critical Claude or Codex alert suggests the account with the most left; clicking the notification switches to it.")
                    .foregroundStyle(.secondary)
            }
            .onChange(of: warningLeft) { _, value in if criticalLeft >= value { criticalLeft = max(5, value - 5) } }
            .onChange(of: criticalLeft) { _, value in if warningLeft <= value { warningLeft = min(60, value + 5) } }
            Section {
                Toggle(isOn: $willRunOut) {
                    Text("Will run out before it resets")
                    Text("Judged from the burn rate so far in the window.")
                }
                Toggle("A used-up limit has reset", isOn: $resets)
                Toggle(isOn: $useItOrLoseIt) {
                    Text("Weekly limit resets soon with most of it unused")
                    Text("A day before the reset, when more than half is left.")
                }
            } header: {
                Text("Pace")
            }
        }
        .formStyle(.grouped)
    }
}
