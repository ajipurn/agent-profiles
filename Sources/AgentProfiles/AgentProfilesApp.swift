import SwiftUI
import AgentLocalization
import AppKit
import Observation
import UserNotifications
import AgentUI
import ClaudeProfilesCore
import CodexProfilesCore
import CodexProfilesUI
import UsageHistoryCore
import ProvidersCore

@main
struct AgentProfilesApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        // All real UI is AppKit-owned: the status item, its menu and the
        // Settings window.
        Settings { EmptyView() }
    }
}

// MARK: - App delegate

/// Owns the status item and its menu (CodexBar-style) for every provider:
/// Claude (Desktop and CLI profiles, from Claude Profiles), Codex (from
/// Codex Profiles) and the others turned on in Settings. The icon follows the
/// provider picked in Settings or the panel, the frontmost provider app, or
/// the one with least left, as Settings → Menu Bar says.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    /// `--demo`: sample accounts in throwaway directories. Nothing touches the
    /// real Claude or Codex setup, so it is safe to run next to the old apps.
    let isDemo = CommandLine.arguments.contains("--demo")

    // Created once launching is known to be safe (see LegacyAppGuard):
    // AppState's init already works on the profile folders.
    private(set) var state: AppState!
    private(set) var codex: AppModel!
    private var updates: UpdateController!
    private var cost: CostModel!
    private var extras: ExtraProvidersModel!
    private var antigravity: AntigravityAccountsModel!
    private var status: StatusModel!
    private var history: UsageHistory!
    private var claudeDemoHome: URL?

    private var statusItem: NSStatusItem!
    private var panel: StatusPanelController!
    private var settingsWindow: NSWindow?
    private var cancellables: [Any] = []
    private var wasCompletingLogin = false
    /// A Codex switch started here (menu, hotkey, URL, notification), reported
    /// by notification once it finishes.
    private var pendingCodexSwitch: String?
    private let alerts = AlertCenter()
    /// Provider ID of the last Claude, Codex or turned-on provider's app
    /// (Antigravity) brought to the front; other apps leave it alone so the
    /// icon doesn't flip back and forth.
    private var activeApp: String?
    /// Picking a provider (menu tab or Settings) overrides the detected app
    /// until the next provider app activation.
    private var lastPickedProvider: String?

    /// What the status item and the panel's opening tab show (a provider ID):
    /// the app in front, else the one with least left, else the one picked.
    private var displayedID: String {
        if Preferences.followActiveApp, let activeApp, canDisplay(activeApp) { return activeApp }
        if Preferences.followTightest, let tightest = tightestID { return tightest }
        if let picked = Preferences.menuBarProviderID, canDisplay(picked) { return picked }
        return MenuBarProvider.claude.rawValue
    }

    /// Claude and Codex always; any other provider while it is turned on.
    private func canDisplay(_ id: String) -> Bool {
        MenuBarProvider(rawValue: id) != nil || extras.isEnabled(id)
    }

    /// The turned-on provider beyond Claude and Codex the icon shows, if any.
    private var displayedExtra: (any UsageProvider)? {
        let id = displayedID
        return extras.active.first { $0.id == id }
    }

    /// The provider whose desktop app has this bundle ID.
    private func providerID(forBundleID bundleID: String?) -> String? {
        MenuBarProvider(frontmostBundleID: bundleID)?.rawValue ?? extras.activeProvider(forBundleID: bundleID)?.id
    }

    /// Of Claude, Codex and the turned-on providers, the one with least left
    /// in either of its two main windows. Claude wins a tie, then Codex.
    private var tightestID: String? {
        func lowest(_ values: Double?...) -> Double? { values.compactMap { $0 }.min() }
        var candidates: [(id: String, left: Double?)] = [
            (MenuBarProvider.claude.rawValue, lowest(state.cardModel.sessionRemaining, state.cardModel.weeklyRemaining)),
            (MenuBarProvider.codex.rawValue, lowest(codex.cardModel.sessionRemaining, codex.cardModel.weeklyRemaining)),
        ]
        for provider in extras.active {
            let (first, second) = extras.primaryRemaining(provider.id)
            candidates.append((provider.id, lowest(first, second)))
        }
        return candidates.compactMap { candidate in candidate.left.map { (candidate.id, $0) } }
            .min { $0.1 < $1.1 }?.0
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        guard isDemo || LegacyAppGuard.clearToLaunch() else {
            NSApp.terminate(nil)
            return
        }

        if isDemo {
            let home = ClaudeDemo.makeHome()
            claudeDemoHome = home
            state = AppState(home: home, demo: true)
        } else {
            state = AppState()
        }
        codex = AppModel(demo: isDemo)
        history = UsageHistory(home: claudeDemoHome ?? FileManager.default.homeDirectoryForCurrentUser)
        if isDemo {
            // Made-up weeks for the sample accounts; the preview's own fixed
            // numbers are not recorded on top of them.
            let samples = HistoryDemo.samples(claude: state.profiles, codex: codex.profiles.map(\.id))
            let history = history!
            Task { try? await history.replace(with: samples) }
        } else {
            state.history = history
        }
        updates = UpdateController(enabled: !isDemo) { [weak self] in
            self?.canRelaunchForUpdate ?? false
        }
        codex.updater = updates
        if Preferences.menuBarProviderID == nil {
            // First run: follow whichever provider is actually in use.
            Preferences.menuBarProviderID = (state.mode == .ready || codex.live?.file == nil
                ? MenuBarProvider.claude : .codex).rawValue
        }

        state.openWindowHandler = { [weak self] in self?.showSettings(.claude) }
        // Same bundle guard as Notifier: the notification center throws
        // without a real .app bundle (`swift run`).
        if Bundle.main.bundleIdentifier != nil, Bundle.main.bundleURL.pathExtension == "app" {
            UNUserNotificationCenter.current().delegate = self
        }
        HotKeys.install { [weak self] group, index in
            guard let self else { return }
            switch group {
            case .claude:
                guard self.state.canSwitchDesktop, index < self.state.allProfiles.count else { return }
                let name = self.state.allProfiles[index]
                if name != self.state.activeProfile { self.state.switchTo(name) }
            case .codex:
                let ids = self.codex.hotkeyAccountIDs
                guard index < ids.count else { return }
                self.switchCodex(ids[index])
            case .panel:
                if let button = self.statusItem.button { self.panel.toggle(from: button) }
            }
        }

        // Start the first log scan now so the panel opens with numbers.
        cost = CostModel(home: claudeDemoHome ?? FileManager.default.homeDirectoryForCurrentUser)
        cost.refresh()
        extras = ExtraProvidersModel(demo: isDemo)
        antigravity = AntigravityAccountsModel(demo: isDemo)
        antigravity.isActive = { [weak self] in self?.extras.isEnabled(AntigravityAccountsModel.providerID) == true }
        antigravity.signInChanged = { [weak self] in self?.extras.refresh(force: true) }
        antigravity.refresh()
        status = StatusModel(demo: isDemo)
        watchStatusPages()
        panel = StatusPanelController(
            claude: state, codex: codex, cost: cost, extras: extras, antigravity: antigravity, status: status,
            defaultTab: { [weak self] in self?.displayedID ?? MenuBarProvider.claude.rawValue },
            pickTab: { [weak self] id in
                // Also overrides the detected app, even if the preference
                // already matched.
                self?.activeApp = nil
                Preferences.menuBarProviderID = id
                self?.updateStatusItem()
            },
            openSettings: { [weak self] pane in self?.showSettings(pane) },
            switchCodex: { [weak self] id in self?.switchCodex(id) })
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "dev.aji.AgentProfiles.status"
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePanel)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem.button?.imagePosition = .imageLeading
        lastPickedProvider = Preferences.menuBarProviderID
        activeApp = providerID(forBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        updateStatusItem()

        cancellables.append(state.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                // Async so the @Published values have actually been written.
                DispatchQueue.main.async {
                    self?.updateStatusItem()
                    self?.evaluateAlerts()
                }
            })
        cancellables.append(NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                HotKeys.setPanelShortcut(Preferences.panelHotKey)
                if Preferences.menuBarProviderID != self.lastPickedProvider {
                    self.lastPickedProvider = Preferences.menuBarProviderID
                    self.activeApp = nil
                }
                self.updateStatusItem()
            }
        })
        cancellables.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = app?.bundleIdentifier
            Task { @MainActor in
                guard let self, let id = self.providerID(forBundleID: bundleID), self.activeApp != id else { return }
                self.activeApp = id
                self.updateStatusItem()
            }
        })
        observeCodex()
        cancellables.append(extras.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.watchStatusPages()
                    self?.updateStatusItem()
                    self?.evaluateAlerts()
                }
            })

        if isDemo, !CommandLine.arguments.contains("--no-settings") { showSettings(.general) }
        #if DEBUG
        // Screenshot aids: `--settings <pane>` opens a Settings pane,
        // `--open-menu` opens the menu right after launch.
        if let flag = CommandLine.arguments.firstIndex(of: "--settings"),
           CommandLine.arguments.indices.contains(flag + 1),
           let pane = SettingsPane(rawValue: CommandLine.arguments[flag + 1]) {
            showSettings(pane)
        }
        if CommandLine.arguments.contains("--open-menu") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.statusItem.button?.performClick(nil)
            }
        }
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) {
        codex?.prepareForTermination()
        if let claudeDemoHome { try? FileManager.default.removeItem(at: claudeDemoHome) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, state != nil { showSettings(nil) }
        return true
    }

    /// Sparkle may only relaunch while no account operation is in flight.
    private var canRelaunchForUpdate: Bool {
        !state.isSwitching && !codex.isBusy && !codex.pendingNewLogin
            && !antigravity.isBusy && !antigravity.awaitingSignIn
    }

    /// The Codex model is @Observable, so there is no objectWillChange to
    /// subscribe to: track what the app reacts to and re-arm after each change.
    private func observeCodex() {
        withObservationTracking {
            _ = codex.cardModel
            _ = codex.profileUsage
            _ = codex.isBusy
            _ = codex.pendingNewLogin
            _ = codex.isCompletingLogin
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // A finished Terminal sign-in needs a name, asked for in Settings.
                if self.codex.isCompletingLogin, !self.wasCompletingLogin { self.showSettings(.codex) }
                self.wasCompletingLogin = self.codex.isCompletingLogin
                self.reportCodexSwitch()
                self.evaluateAlerts()
                self.recordCodexHistory()
                self.updateStatusItem()
                self.observeCodex()
            }
        }
    }

    /// Every Codex usage fetch, kept for Settings → History.
    private func recordCodexHistory() {
        guard !isDemo else { return }
        let samples = codex.profileUsage.compactMap { id, load in load.usage.map { UsageSample.codex(id, $0) } }
        let history = history!
        Task { await history.record(samples) }
    }

    // MARK: Codex switching and alerts

    /// Every Codex switch the app starts goes through here, so its outcome
    /// can be reported: the menu is closed by then and Settings may be too.
    private func switchCodex(_ accountID: String) {
        guard accountID != codex.activeAccountID, codex.canSwitch else { return }
        pendingCodexSwitch = accountID
        codex.switchTo(accountID: accountID)
    }

    private func reportCodexSwitch() {
        guard let pending = pendingCodexSwitch, !codex.isBusy else { return }
        pendingCodexSwitch = nil
        let name = codex.accountName(pending) ?? L10n.tr("the account")
        if codex.activeAccountID == pending {
            Notifier.post(L10n.tr("Codex: switched to %@", name),
                          codex.restartsChatGPT ? "" : L10n.tr("Restart ChatGPT to use it there."))
        } else if let error = codex.lastError {
            Notifier.post(L10n.tr("Codex switch failed"), error)
        }
    }

    /// Claude's and Codex's status pages, plus those of enabled extras.
    private func watchStatusPages() {
        var pages = ["claude": StatusModel.claudePage, "codex": StatusModel.codexPage]
        pages.merge(extras.statusPages) { first, _ in first }
        status.watch(pages)
    }

    /// Usage notifications for the active Claude profile and Codex account,
    /// and every enabled extra provider; and one when a sign-in stops working.
    private func evaluateAlerts() {
        for provider in extras.active {
            alerts.signIn(provider: provider.name, expired: extras.states[provider.id]?.isUnauthorized == true)
            let card = extras.cardModel(provider)
            guard !card.isStale else { continue }
            // Notifications have no group headings: name the group in the title.
            let limits = card.limits.map { limit in
                var limit = limit
                limit.title = limit.fullTitle
                limit.group = nil
                return limit
            }
            alerts.evaluate(provider: provider.name, account: card.account ?? provider.name, limits: limits)
        }
        alerts.signIn(provider: "Codex", expired: codex.liveUsage.error == AppModel.signInAgainMessage)
        if state.mode == .ready {
            let card = state.cardModel
            alerts.evaluate(provider: "Claude", account: card.account, limits: card.limits,
                            alternatives: state.menuAccounts, switchKey: "switchTo")
        }
        let card = codex.cardModel
        if !card.isStale {
            alerts.evaluate(provider: "Codex", account: card.account, limits: card.limits,
                            alternatives: codex.menuAccounts, switchKey: "switchCodex")
        }
    }

    // MARK: URL scheme

    /// Scripting hook (Raycast, Alfred, shell):
    /// - `agentprofiles://claude/<name>` switches Claude Desktop,
    /// - `agentprofiles://claude-cli/<name>` the Claude Code profile
    ///   (`Default` = the plain ~/.claude account),
    /// - `agentprofiles://codex/<name>` Codex (name, label or email),
    /// - `agentprofiles://antigravity/<email>` Antigravity,
    /// - `agentprofiles://open[/<pane>]` opens Settings.
    /// Claude Profiles' `claudeprofiles://switch|switch-cli|open` still work.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard state != nil else { return }
        for url in urls {
            let name = url.pathComponents.count > 1 ? url.pathComponents[1] : nil
            let route: String?
            switch (url.scheme, url.host) {
            case ("agentprofiles", let host): route = host
            case ("claudeprofiles", "switch"): route = "claude"
            case ("claudeprofiles", "switch-cli"): route = "claude-cli"
            case ("claudeprofiles", "open"): route = "open"
            default: route = nil
            }
            switch route {
            case "open":
                showSettings(name.flatMap(SettingsPane.init) ?? (url.scheme == "claudeprofiles" ? .claude : .general))
            case "claude":
                guard let name, state.allProfiles.contains(name) else {
                    Notifier.post(L10n.tr("Unknown profile"), L10n.tr("No Claude profile named “%@”.", name ?? "?"))
                    continue
                }
                if name != state.activeProfile { state.switchTo(name) }
            case "claude-cli":
                guard let name else { continue }
                if name == CLIProfileManager.desktopChoice {
                    state.followDesktopInCLI()
                } else if name == "Default" {
                    state.switchCLI(nil)
                } else if state.allProfiles.contains(name) {
                    state.switchCLI(name)
                } else {
                    Notifier.post(L10n.tr("Unknown profile"), L10n.tr("No Claude profile named “%@”.", name))
                }
            case "codex":
                guard let name, let id = codex.accountID(matching: name) else {
                    Notifier.post(L10n.tr("Unknown account"), L10n.tr("No Codex account named “%@”.", name ?? "?"))
                    continue
                }
                switchCodex(id)
            case "antigravity":
                guard let name, let id = antigravity.accountID(matching: name) else {
                    Notifier.post(L10n.tr("Unknown account"), L10n.tr("No saved Antigravity account “%@”.", name ?? "?"))
                    continue
                }
                antigravity.switchTo(id)
            default:
                break
            }
        }
    }

    // MARK: Status item

    @objc private func togglePanel() {
        guard let button = statusItem.button else { return }
        if let event = NSApp.currentEvent,
           event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showQuickMenu()
            return
        }
        panel.toggle(from: button)
    }

    /// Right-click (or Control-click): the few things that must always work,
    /// even if the panel doesn't.
    private func showQuickMenu() {
        if panel.isShown {
            panel.close()
            // Let the panel actually leave the screen before the menu's
            // tracking loop takes over.
            DispatchQueue.main.async { [weak self] in self?.showQuickMenu() }
            return
        }
        let menu = NSMenu()
        menu.userInterfaceLayoutDirection = L10n.isRightToLeft ? .rightToLeft : .leftToRight
        menu.addItem(QuickMenuItem(L10n.tr("Settings…"), key: ",") { [weak self] in self?.showSettings(.general) })
        menu.addItem(QuickMenuItem(L10n.tr("Check for Updates…")) { [weak self] in self?.updates.checkForUpdates() })
        menu.addItem(.separator())
        menu.addItem(QuickMenuItem(L10n.tr("Quit Agent Profiles"), key: "q") { NSApp.terminate(nil) })
        // Attached only for this click, so a left click keeps opening the panel.
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    /// Two-bar template icon (session over weekly) for the provider picked in
    /// Settings, plus the session percentage unless turned off.
    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        button.toolTip = statusTooltip()
        if state.isSwitching || (codex.isBusy && !codex.pendingNewLogin) {
            button.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath",
                                   accessibilityDescription: L10n.tr("Switching"))
            button.title = ""
            button.toolTip = L10n.tr("Switching accounts…")
            return
        }
        let card: UsageCardModel
        let session: Double?, weekly: Double?
        if let extra = displayedExtra {
            card = extras.cardModel(extra)
            (session, weekly) = extras.primaryRemaining(extra.id)
        } else {
            card = displayedID == MenuBarProvider.codex.rawValue ? codex.cardModel : state.cardModel
            (session, weekly) = (card.sessionRemaining, card.weeklyRemaining)
        }
        if card.noLimit {
            // Nothing to run out of: full meters, and "∞" for the percentage.
            button.image = UsageIcon.image(session: 100, weekly: 100, dimmed: false)
            if Preferences.showPercent {
                button.attributedTitle = NSAttributedString(
                    string: UsageFormat.noLimitSymbol,
                    attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)])
            } else {
                button.title = ""
            }
            return
        }
        button.image = UsageIcon.image(session: session, weekly: weekly,
                                       dimmed: card.isStale || (session == nil && weekly == nil))
        if Preferences.showPercent, let value = Preferences.menuBarMetric.value(session: session, weekly: weekly) {
            button.attributedTitle = NSAttributedString(
                string: UsageFormat.compact(value, showsUsed: UsageDisplay.showsUsed),
                attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)])
        } else {
            button.title = ""
        }
    }

    private func statusTooltip() -> String {
        var lines = ["Agent Profiles"]
        if state.mode == .ready, let active = state.activeProfile {
            if let provider = state.thirdPartyProviders[active] {
                lines.append(L10n.tr("Claude: %@ — no limit on %@", active, provider.name))
            } else if let usage = state.usage[active] {
                lines.append("Claude: \(active)\n\(usage.tooltip)")
            } else {
                lines.append(L10n.tr("Claude: %@ — no usage data yet", active))
            }
        } else {
            lines.append(L10n.tr("Claude: not set up"))
        }
        if codex.live?.file != nil {
            var line = "Codex: \(codex.currentTitle)"
            if let remaining = codex.cardModel.sessionRemaining {
                line += L10n.tr(" — %@ of session left", UsageFormat.percent(remaining))
            }
            lines.append(line)
        } else {
            lines.append(L10n.tr("Codex: not signed in"))
        }
        if let extra = displayedExtra, let windows = extras.states[extra.id]?.snapshot?.primaryWindows, !windows.isEmpty {
            let parts = windows.map { L10n.tr("%@ of %@ left", UsageFormat.percent($0.remainingPercent), L10n.tr($0.title)) }
            lines.append("\(extra.name): " + parts.joined(separator: ", "))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Settings window

    /// Opens Settings, optionally on a given pane. The Dock icon shows only
    /// while the window is open; the app is otherwise a menu bar accessory.
    private func showSettings(_ pane: SettingsPane?) {
        if let pane { UserDefaults.standard.set(pane.rawValue, forKey: SettingsPane.storageKey) }
        if settingsWindow == nil {
            let host = NSHostingController(rootView: SettingsView(claude: state, codex: codex, providers: extras,
                                                                  antigravity: antigravity, updates: updates, history: history)
                .environment(\.locale, L10n.locale)
                .environment(\.layoutDirection, L10n.isRightToLeft ? .rightToLeft : .leftToRight))
            let window = NSWindow(contentViewController: host)
            window.title = L10n.tr("Agent Profiles Settings")
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.toolbarStyle = .unified
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setContentSize(NSSize(width: 760, height: 580))
            window.center()
            window.setFrameAutosaveName("AgentProfilesSettings")
            settingsWindow = window
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// Closing Settings drops the Dock icon — back to a pure menu bar app.
    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}

// MARK: Notification clicks

extension AppDelegate: UNUserNotificationCenterDelegate {
    /// The low-limit alerts carry their suggested account in userInfo;
    /// clicking the notification switches straight to it.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let userInfo = response.notification.request.content.userInfo
        let target = userInfo["switchTo"] as? String
        let codexTarget = userInfo["switchCodex"] as? String
        let link = (userInfo["openURL"] as? String).flatMap(URL.init(string:))
        Task { @MainActor [weak self] in
            if let target, let self { self.state.switchTo(target) }
            if let codexTarget, let self { self.switchCodex(codexTarget) }
            if let link { NSWorkspace.shared.open(link) }
        }
        completionHandler()
    }

    /// Menu bar apps count as "foreground", which would silently swallow
    /// banners — show them anyway.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner])
    }
}

/// A menu item that runs a closure.
private final class QuickMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, key: String = "", handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { handler() }
}
