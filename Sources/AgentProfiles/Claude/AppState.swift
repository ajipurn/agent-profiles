import AgentLocalization
import AppKit
import Combine
import ClaudeProfilesCore
import UsageHistoryCore

@MainActor
final class AppState: ObservableObject {
    enum Mode { case needsSetup, ready }

    let manager: ProfileManager
    let cli: CLIProfileManager
    let claude: ClaudeAppController
    /// Live usage asked with Claude's own sign-in; nil in preview mode.
    private let liveUsage: ClaudeLiveUsage?

    @Published var profiles: [String] = []
    @Published var activeProfile: String?
    @Published var mode: Mode = .ready
    @Published var brokenLink = false
    @Published var sharedHistoryEnabled = false
    @Published var isSwitching = false
    @Published var allProfiles: [String] = []   // one list: every name, Desktop and/or CLI
    @Published var cliCreated: Set<String> = [] // names that have a CLI config dir
    @Published var thirdPartyProfiles: Set<String> = [] // Desktop profiles with their own provider setup
    /// Desktop profiles Claude runs on a provider for: billed per use, so
    /// they have no limits, no usage to ask for and nothing for History.
    @Published var thirdPartyProviders: [String: ThirdPartyProvider] = [:]
    @Published var activeCLIProfile: String?    // nil = default ~/.claude
    @Published var cliFollowsDesktop = false
    @Published var cliSetUp = false
    @Published var cliDefaultHidden = false
    @Published var usage: [String: ProfileUsage] = [:] // per Desktop profile
    @Published var usageScanRunning = false
    @Published var lastUsageScan: Date?

    var claudeAppFound: Bool { claude.appURL != nil || claude.isInert }

    /// The panel's refresh button and the status-item menu both live outside
    /// any SwiftUI scene, so opening the main window goes through this hook
    /// (set by the app delegate) instead of @Environment(\.openWindow).
    var openWindowHandler: (() -> Void)?
    /// Where each usage scan leaves its readings, for Settings → History.
    var history: UsageHistory?

    /// `home` and `demo` exist for preview mode: a throwaway home directory
    /// and a Claude controller that never quits or relaunches the real app.
    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, demo: Bool = false) {
        manager = ProfileManager(home: home)
        cli = CLIProfileManager(home: home)
        claude = ClaudeAppController(inert: demo)
        liveUsage = demo ? nil : ClaudeLiveUsage()
        refresh()
        // The usage scan is async, so the menu bar's first frame used to
        // flash the no-data fallback icon. Reading just the active profile's
        // cache here (a handful of small files) keeps launch on the gauge.
        if let active = activeProfile, thirdPartyProviders[active] == nil, let u = manager.usage(profile: active) {
            usage[active] = u
        }
        // Scripts in _cli/bin were written by whichever app version ran setup;
        // rewriting them at launch keeps older installs current (idempotent).
        if cli.isSetUp { try? cli.installShim() }
        // A new account's session dirs join the combined list only when the merge
        // re-runs, and that is only safe while Claude is not running. Besides the
        // switch flow, catch the two other moments Claude is known to be down:
        // whenever it terminates, and at our own launch.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor [weak self] in
                guard let self, let app,
                      app.bundleIdentifier == self.claude.bundleID,
                      !self.isSwitching else { return }
                self.relinkSharedHistoryIfEnabled()
                self.refresh()
            }
        }
        if !claude.isRunning { relinkSharedHistoryIfEnabled() }
        // The menu bar shows the active account's remaining 5-hour limit;
        // Claude refreshes its cached numbers as it runs, so poll them.
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshUsage()
                self?.checkLiveOrg()
            }
        }
    }

    func refresh() {
        // Symlink-only, so safe even while Claude runs — inactive accounts that
        // logged in earlier are ready for their next switch. The active one is
        // left to checkLiveOrg: its dir joins the pile only through a relink.
        _ = try? manager.prelinkKnownAccounts()
        profiles = manager.profiles()
        activeProfile = manager.activeProfile()
        thirdPartyProfiles = Set(profiles.filter(manager.hasThirdPartySetup(profile:)))
        thirdPartyProviders = Self.providers(of: profiles, manager)
        sharedHistoryEnabled = manager.sharedHistoryEnabled
        // One list for both worlds. A profile is "tagged" for a context once its
        // dir exists there; dirs are created on first use. The *login* can never
        // carry over — Desktop and CLI have separate auth — so each context
        // still asks to log in once.
        cliCreated = Set(cli.profiles())
        allProfiles = manager.ordered(Array(cliCreated.union(profiles)))
        // A profile's account is only known once it has signed in.
        try? manager.followInCLI()
        cliFollowsDesktop = cli.followsDesktop
        activeCLIProfile = cli.activeProfile()
        cliSetUp = cli.isSetUp
        cliDefaultHidden = cli.defaultHidden
        let state = manager.claudeDirState()
        if case .symlink(_, false) = state { brokenLink = true } else { brokenLink = false }
        switch state {
        case .realDirectory:
            mode = .needsSetup
        case .missing:
            mode = allProfiles.isEmpty ? .needsSetup : .ready
        default:
            mode = .ready
        }
        if adoptExistingLogin() { return } // refreshed again inside
        checkLiveOrg()
        refreshUsage()
        watchActiveProfileCache()
    }

    private var triedAutoSetup = false

    /// Claude's own folder still holds a login (profiles never set up): make
    /// it the first profile on its own, but only while Claude is quit, so
    /// nothing has to restart. With Claude running, Set Up Profiles… stays
    /// the way in. Tried once per launch.
    private func adoptExistingLogin() -> Bool {
        guard mode == .needsSetup, !triedAutoSetup, !isSwitching, !claude.isInert,
              manager.automaticSetupAllowed,
              claude.appURL != nil, !claude.isRunning,
              manager.claudeDirState() == .realDirectory
        else { return false }
        triedAutoSetup = true
        var name = "main"
        var suffix = 2
        while manager.profiles().contains(name) {
            name = "main-\(suffix)"
            suffix += 1
        }
        do {
            try manager.migrate(name: name)
        } catch {
            Notifier.post(L10n.tr("Setup failed"), error.localizedDescription)
            return false
        }
        Notifier.post(L10n.tr("Claude profiles set up"), L10n.tr("Your current Claude login is saved as “%@”.", name))
        refresh()
        return true
    }

    // MARK: - Cache watcher

    private var cacheWatcher: DispatchSourceFileSystemObject?
    private var watchedCachePath: String?
    private var watchDebounce: DispatchWorkItem?

    /// Kicks a usage rescan whenever Claude writes into the active profile's
    /// HTTP cache directory, so the menu bar tracks in near-realtime instead
    /// of waiting out the 60-second poll (which stays as the fallback — file
    /// rewrites that don't touch the directory entry go unseen here).
    private func watchActiveProfileCache() {
        let path = activeProfile.map {
            manager.profilesDir.appendingPathComponent($0)
                .appendingPathComponent("Cache/Cache_Data").path
        }
        guard path != watchedCachePath else { return }
        cacheWatcher?.cancel()
        cacheWatcher = nil
        watchedCachePath = path
        guard let path else { return }
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else {
            watchedCachePath = nil // dir not there yet (never logged in) — retry next refresh
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            // Chromium writes entries in bursts; scan once things settle.
            self.watchDebounce?.cancel()
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in self?.refreshUsage() }
            }
            self.watchDebounce = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        cacheWatcher = source
    }

    nonisolated static func providers(of names: [String], _ manager: ProfileManager) -> [String: ThirdPartyProvider] {
        var out: [String: ThirdPartyProvider] = [:]
        for name in names {
            if let provider = manager.thirdPartyProvider(profile: name) { out[name] = provider }
        }
        return out
    }

    /// Scans every profile's cache off the main thread and asks for live
    /// numbers where Claude's sign-in allows; the newer reading wins. Profiles
    /// on a provider have none. Runs are coalesced. `force` (the Refresh
    /// button) asks again right away.
    func refreshUsage(force: Bool = false) {
        guard !usageScanRunning else { return }
        usageScanRunning = true
        let names = profiles
        let manager = manager
        let liveUsage = liveUsage
        Task.detached(priority: .utility) {
            // A provider set up or dropped in Claude shows within a scan.
            let providers = Self.providers(of: names, manager)
            // One task per profile: the scans and asks are independent.
            let map = await withTaskGroup(of: (String, ProfileUsage?).self) { group in
                for name in names where providers[name] == nil {
                    group.addTask {
                        let cached = manager.usage(profile: name)
                        let live = await liveUsage?.usage(profile: name, login: manager.desktopLogin(profile: name),
                                                          force: force)
                        guard let live else { return (name, cached) }
                        guard let cached else { return (name, live) }
                        return (name, live.asOf >= cached.asOf ? live : cached)
                    }
                }
                var out: [String: ProfileUsage] = [:]
                for await (name, usage) in group {
                    if let usage { out[name] = usage }
                }
                return out
            }
            await MainActor.run {
                self.thirdPartyProviders = providers
                self.usage = map
                self.usageScanRunning = false
                self.lastUsageScan = Date()
                if let history = self.history {
                    let samples = map.map { UsageSample.claude($0.key, $0.value) }
                    Task { await history.record(samples) }
                }
            }
        }
    }

    // MARK: - Actions

    func setUpProfiles() {
        guard let name = promptForProfileName(
            title: L10n.tr("Set up profiles"),
            message: L10n.tr("Name for the currently logged-in Claude account."),
            defaultValue: "main"
        ) else { return }
        run {
            guard await self.claude.quit() else { return self.abortQuitFailed() }
            do {
                try self.manager.migrate(name: name)
                self.claude.relaunch()
                Notifier.post(L10n.tr("Profiles enabled"), L10n.tr("Current account saved as “%@”.", name))
            } catch {
                Notifier.post(L10n.tr("Setup failed"), error.localizedDescription)
            }
        }
    }

    func switchTo(_ name: String) {
        guard !isSwitching else { return }
        // Asked while Claude still runs: Cancel then changes nothing.
        var claim: ThirdPartyOwnerChoice?
        if manager.hasUnclaimedThirdParty {
            guard let choice = askThirdPartyOwner() else { return }
            claim = choice
        }
        run {
            guard await self.claude.quit() else { return self.abortQuitFailed() }
            do {
                if let claim { try self.claimThirdParty(claim) }
                if !self.manager.profiles().contains(name) {
                    try self.manager.createProfile(name: name) // CLI-only name used for Desktop — dir on demand
                }
                try self.manager.switchTo(name: name)
                Notifier.post(L10n.tr("Switched to %@", name))
            } catch {
                Notifier.post(L10n.tr("Switch failed"), error.localizedDescription)
            }
            // After the switch, so the merge hands the master to the new active
            // profile (its <account>/<org> becomes the real pile, not a symlink).
            self.relinkSharedHistoryIfEnabled()
            self.claude.relaunch()
            // A profile that has never logged in can't be prelinked yet (its
            // account/org ids don't exist until Claude writes them at login) —
            // watch for the ids so the combined sidebar needs no detour.
            if self.sharedHistoryEnabled, !self.manager.hasAccountIDs(profile: name) {
                self.watchForFirstLogin(of: name)
            }
        }
    }

    // MARK: - Third-party provider setups

    enum ThirdPartyOwnerChoice { case profile(String), setAside }

    /// Claude keeps a third-party setup (Foundry, Bedrock, Vertex, a gateway) in
    /// its own folder, which older versions shared with every profile. Nothing
    /// records which profile it was made in, so ask rather than guess. Nil on Cancel.
    private func askThirdPartyOwner() -> ThirdPartyOwnerChoice? {
        let candidates = manager.ordered(profiles.filter { !manager.hasThirdPartySetup(profile: $0) })
        let alert = NSAlert()
        alert.messageText = L10n.tr("Which profile is the third-party setup for?")
        alert.informativeText = L10n.tr("Claude has a third-party provider setup (such as Microsoft Foundry) from before Agent Profiles kept it per profile, so every profile has been starting on it. The profile you choose keeps it; the others start with their claude.ai sign-in. Set Aside keeps it out of every profile (it is saved in Claude-Profiles/_third-party/_set-aside).")
        var popup: NSPopUpButton?
        if !candidates.isEmpty {
            let menu = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 240, height: 26), pullsDown: false)
            menu.addItems(withTitles: candidates)
            if let active = activeProfile, candidates.contains(active) { menu.selectItem(withTitle: active) }
            alert.accessoryView = menu
            alert.addButton(withTitle: L10n.tr("Keep in This Profile"))
            popup = menu
        }
        alert.addButton(withTitle: L10n.tr("Set Aside"))
        alert.addButton(withTitle: L10n.tr("Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        let buttons: [NSApplication.ModalResponse] = [.alertFirstButtonReturn, .alertSecondButtonReturn, .alertThirdButtonReturn]
        guard let index = buttons.firstIndex(of: response) else { return nil }
        switch (popup, index) {
        case (let popup?, 0): return popup.titleOfSelectedItem.map { .profile($0) } ?? .setAside
        case (nil, 0), (_?, 1): return .setAside
        default: return nil
        }
    }

    /// Needs Claude quit.
    private func claimThirdParty(_ choice: ThirdPartyOwnerChoice) throws {
        switch choice {
        case .profile(let name):
            try manager.claimThirdParty(for: name)
            Notifier.post(L10n.tr("Third-party setup kept in “%@”", name), L10n.tr("Other profiles start with their claude.ai sign-in."))
        case .setAside:
            let saved = try manager.claimThirdParty(for: nil)
            Notifier.post(L10n.tr("Third-party setup set aside"), saved.map { L10n.tr("Saved in %@", $0.path) } ?? "")
        }
    }

    /// Puts a profile back on its claude.ai sign-in: its third-party setup is
    /// set aside (kept, not deleted). Claude restarts when the profile is active.
    func removeThirdPartySetup(_ name: String) {
        guard !isSwitching else { return }
        let active = manager.activeProfile() == name
        let alert = NSAlert()
        alert.messageText = L10n.tr("Remove the third-party setup from “%@”?", name)
        alert.informativeText = [
            L10n.tr("“%@” will start Claude with its claude.ai sign-in again. The setup is moved to Claude-Profiles/_third-party/_set-aside, not deleted.", name),
            sharedHistoryEnabled ? L10n.tr("Its sessions stay in the shared history.") : L10n.tr("Its sessions go with it."),
            active ? L10n.tr("Claude restarts.") : ""
        ].filter { !$0.isEmpty }.joined(separator: " ")
        alert.addButton(withTitle: L10n.tr("Remove"))
        alert.addButton(withTitle: L10n.tr("Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        run {
            let wasRunning = self.claude.isRunning
            if active, wasRunning {
                guard await self.claude.quit() else { return self.abortQuitFailed() }
            }
            do {
                let saved = try self.manager.removeThirdPartySetup(of: name)
                Notifier.post(L10n.tr("“%@” uses its claude.ai sign-in", name), saved.map { L10n.tr("Setup saved in %@", $0.path) } ?? "")
            } catch {
                Notifier.post(L10n.tr("Remove failed"), error.localizedDescription)
            }
            if active {
                self.relinkSharedHistoryIfEnabled() // the profile's own account is live again
                if wasRunning { self.claude.relaunch() }
            }
        }
    }

    // MARK: - First-login watcher

    private var loginWatcher: Task<Void, Never>?

    /// Polls the active profile until Claude writes its login ids, then links
    /// its org dir into the shared tree and offers the one restart Claude
    /// needs to load the combined sidebar. Ends on switch-away or after ~15 min.
    private func watchForFirstLogin(of name: String) {
        loginWatcher?.cancel()
        loginWatcher = Task { [weak self] in
            for _ in 0..<300 {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                guard let self, self.manager.activeProfile() == name else { return }
                guard self.manager.hasAccountIDs(profile: name) else { continue }
                self.checkLiveOrg(firstLogin: true)
                return
            }
        }
    }

    // MARK: - Live org check

    /// Last live-org problem already raised ("profile:state"), so polling
    /// prompts once per occurrence instead of every minute.
    private var liveOrgPrompted: String?

    /// Claude picks the org it runs under itself, and from 4.23118 it refuses to
    /// save sessions into a symlinked session dir. A relink while Claude is quit
    /// puts the master in the org Claude last used; if Claude then runs under
    /// another one, every new session is silently dropped until a restart relinks.
    private func checkLiveOrg(firstLogin: Bool = false) {
        guard sharedHistoryEnabled, claude.isRunning, !isSwitching, let name = activeProfile else {
            liveOrgPrompted = nil
            return
        }
        let state = manager.liveOrgState()
        guard state == .linked || state == .detached else { liveOrgPrompted = nil; return }
        let key = "\(name):\(state)"
        guard liveOrgPrompted != key else { return }
        liveOrgPrompted = key
        // Alerts go out on the next turn: refresh() also runs inside init.
        if state == .linked {
            Task { @MainActor [weak self] in self?.offerSaveFixRestart(name) }
        } else if firstLogin {
            Task { @MainActor [weak self] in self?.offerHistoryRestart(name) }
        } else {
            Notifier.post(L10n.tr("Session history linked"),
                          L10n.tr("Quit and reopen Claude once to see the combined list."))
        }
    }

    private func offerSaveFixRestart(_ name: String) {
        let alert = NSAlert()
        alert.messageText = L10n.tr("Claude can’t save new sessions")
        alert.informativeText = L10n.tr("“%@” is running under an organization whose session folder is still a link to the shared history, and Claude refuses to save there. Restart Claude to move the shared history into it. Sessions started since Claude switched organization were not saved; their transcripts stay in ~/.claude/projects (claude --resume).", name)
        alert.addButton(withTitle: L10n.tr("Restart Claude"))
        alert.addButton(withTitle: L10n.tr("Later"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else {
            Notifier.post(L10n.tr("New sessions are not being saved"),
                          L10n.tr("Quit and reopen Claude to fix it."))
            return
        }
        restartClaudeRelinking()
    }

    /// Quit, relink (handing the master to the org Claude now uses), relaunch.
    /// The quit observer skips relinking while isSwitching, so do it here.
    private func restartClaudeRelinking() {
        run {
            guard await self.claude.quit() else { return self.abortQuitFailed() }
            self.relinkSharedHistoryIfEnabled()
            self.claude.relaunch()
        }
    }

    private func offerHistoryRestart(_ name: String) {
        let alert = NSAlert()
        alert.messageText = L10n.tr("Load the shared history?")
        alert.informativeText = L10n.tr("“%@” just logged in. Claude loads its sidebar at startup, so one quick restart is needed to show the combined session list.", name)
        alert.addButton(withTitle: L10n.tr("Restart Claude"))
        alert.addButton(withTitle: L10n.tr("Later"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else {
            Notifier.post(L10n.tr("Session history linked"),
                          L10n.tr("Quit and reopen Claude whenever you like to see the combined list."))
            return
        }
        restartClaudeRelinking()
    }

    /// Creating a profile is just a folder — it never touches the running session.
    /// The login happens on the first switch to it.
    func newProfile() {
        guard let name = promptForProfileName(
            title: L10n.tr("New profile"),
            message: L10n.tr("Name for the new account profile."),
            defaultValue: "",
            existing: allProfiles
        ) else { return }
        do {
            try manager.createProfile(name: name)
            try? manager.saveOrder(manager.savedOrder().filter { $0 != name } + [name])
            Notifier.post(L10n.tr("Profile “%@” created", name),
                          L10n.tr("Use it for Desktop or CLI whenever you're ready — each logs in once, then never again."))
        } catch {
            Notifier.post(L10n.tr("Could not create profile"), error.localizedDescription)
        }
        refresh()
    }

    /// Persist the current list order after a drag-reorder. The drop delegate
    /// already reordered `allProfiles` live; this writes it to disk.
    func saveProfileOrder() {
        try? manager.saveOrder(allProfiles)
    }

    /// Renames a profile everywhere it exists, so the row never splits in two.
    /// The CLI side cannot survive a rename (its path is the Keychain identity),
    /// so the user is warned that it will be logged out.
    func renameProfile(_ name: String) {
        guard let newName = promptForProfileName(
            title: L10n.tr("Rename profile"),
            message: L10n.tr("New name for “%@”.", name),
            defaultValue: name,
            existing: allProfiles,
            allowing: name
        ), newName != name else { return }
        let hasDesktop = profiles.contains(name)
        let hasCLI = cliCreated.contains(name)
        if hasCLI {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L10n.tr("Rename logs the CLI side out")
            alert.informativeText = L10n.tr("Claude Code ties this profile's terminal login to its folder path. After renaming, the next `claude` run asks you to log in once again.")
                + (hasDesktop ? " " + L10n.tr("The Desktop login is kept.") : "")
            alert.addButton(withTitle: L10n.tr("Rename"))
            alert.addButton(withTitle: L10n.tr("Cancel"))
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        let renameCLI = { @MainActor in
            guard hasCLI else { return }
            do { try self.cli.renameProfile(name, to: newName) }
            catch { Notifier.post(L10n.tr("CLI rename failed"), error.localizedDescription) }
        }
        if hasDesktop, manager.activeProfile() == name {
            // Active Desktop profile: the symlink must be repointed, so Claude has to quit.
            run {
                guard await self.claude.quit() else { return self.abortQuitFailed() }
                do {
                    try self.manager.renameProfile(name, to: newName)
                    renameCLI()
                    try? self.manager.saveOrder(self.manager.savedOrder().map { $0 == name ? newName : $0 })
                    Notifier.post(L10n.tr("Renamed to “%@”", newName))
                } catch {
                    Notifier.post(L10n.tr("Rename failed"), error.localizedDescription)
                }
                self.claude.relaunch()
            }
        } else {
            do {
                if hasDesktop { try manager.renameProfile(name, to: newName) }
                renameCLI()
                try? manager.saveOrder(manager.savedOrder().map { $0 == name ? newName : $0 })
                Notifier.post(L10n.tr("Renamed to “%@”", newName))
            } catch {
                Notifier.post(L10n.tr("Rename failed"), error.localizedDescription)
            }
            refresh()
        }
    }

    /// Deletes the profile everywhere it exists — Desktop (= logout) and CLI data.
    func deleteProfile(_ name: String) {
        guard !isSwitching else { return }
        let hasDesktop = profiles.contains(name)
        let hasCLI = cliCreated.contains(name)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.tr("Delete profile “%@”?", name)
        var info = L10n.tr("This logs the account out by deleting its data. You would need to log in again next time.")
        if hasDesktop {
            if manager.activeProfile() == name {
                info += " " + L10n.tr("Claude will be closed before deletion and stay closed afterwards.")
            }
            info += " " + (sharedHistoryEnabled
                ? L10n.tr("The shared session history is kept.")
                : L10n.tr("Its session history is deleted with it."))
        }
        if hasCLI {
            info += " " + L10n.tr("Its CLI login token stays in your Keychain until you remove it yourself (Keychain Access).")
        }
        alert.informativeText = info
        alert.addButton(withTitle: L10n.tr("Delete"))
        alert.addButton(withTitle: L10n.tr("Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        run {
            if hasDesktop, self.manager.activeProfile() == name, self.claude.isRunning {
                guard await self.claude.quit() else { return self.abortQuitFailed() }
            }
            do {
                if hasDesktop { try self.manager.deleteProfile(name: name) }
                if hasCLI { try self.cli.deleteProfile(name: name) }
                try? self.manager.saveOrder(self.manager.savedOrder().filter { $0 != name })
                Notifier.post(L10n.tr("Profile “%@” deleted", name))
            } catch {
                Notifier.post(L10n.tr("Delete failed"), error.localizedDescription)
            }
        }
    }

    func enableSharedHistory() {
        let alert = NSAlert()
        alert.messageText = L10n.tr("Share session history across profiles?")
        alert.informativeText = L10n.tr("This merges all profiles' session history into one shared list. A timestamped backup is created in your home folder first.")
        alert.addButton(withTitle: L10n.tr("Merge & Share"))
        alert.addButton(withTitle: L10n.tr("Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        // refresh() on cancel snaps the Settings toggle back to reality.
        guard alert.runModal() == .alertFirstButtonReturn else { refresh(); return }
        run {
            guard await self.claude.quit() else { return self.abortQuitFailed() }
            do {
                let backup = try self.manager.enableSharedHistory(promoteActive: true)
                self.claude.relaunch()
                Notifier.post(L10n.tr("Shared history enabled"),
                              backup.map { L10n.tr("Backup: %@", $0.path) } ?? L10n.tr("Was already enabled."))
            } catch {
                self.claude.relaunch()
                Notifier.post(L10n.tr("Sharing failed"), error.localizedDescription)
            }
        }
    }

    /// The reverse of sharing: every profile keeps a copy of the combined
    /// history, new sessions stay per-profile. Needs Claude down, like enable.
    func disableSharedHistory() {
        let alert = NSAlert()
        alert.messageText = L10n.tr("Stop sharing session history?")
        alert.informativeText = L10n.tr("Every profile keeps its own copy of the combined history — nothing is lost, but the copies grow independently from now on. Claude will restart.")
        alert.addButton(withTitle: L10n.tr("Stop Sharing"))
        alert.addButton(withTitle: L10n.tr("Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { refresh(); return }
        run {
            guard await self.claude.quit() else { return self.abortQuitFailed() }
            do {
                try self.manager.disableSharedHistory()
                self.claude.relaunch()
                Notifier.post(L10n.tr("Shared history disabled"), L10n.tr("Each profile now has its own copy."))
            } catch {
                self.claude.relaunch()
                Notifier.post(L10n.tr("Disabling failed"), error.localizedDescription)
            }
        }
    }

    /// True per-account rollback: pick a `claude-session-backup-*` folder and reset every
    /// profile to its own pre-enable sessions. The shared pile is archived, not deleted.
    /// Needs Claude down, like enable/disable.
    func restoreSharedHistory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = manager.home
        panel.prompt = L10n.tr("Restore")
        panel.message = L10n.tr("Pick a claude-session-backup-… folder (created when you turned sharing on).")
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let dir = panel.url else { return }

        let alert = NSAlert()
        alert.messageText = L10n.tr("Restore per-account history from this backup?")
        alert.informativeText = L10n.tr("Every profile is reset to its own sessions from “%@”. Your current session list is archived to your home folder first — nothing is deleted. Sessions created while sharing was on can't be traced to an account, so they are archived, not restored. Claude will restart.", dir.lastPathComponent)
        alert.addButton(withTitle: L10n.tr("Restore"))
        alert.addButton(withTitle: L10n.tr("Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        run {
            guard await self.claude.quit() else { return self.abortQuitFailed() }
            do {
                let result = try self.manager.restoreFromBackup(dir)
                self.claude.relaunch()
                var body = result.sharedArchive.map { L10n.tr("Shared pile archived to %@.", $0.lastPathComponent) }
                    ?? L10n.tr("Each profile restored to its own sessions.")
                if !result.renamed.isEmpty {
                    body += " " + L10n.tr("Renamed profiles matched by account: %@.", result.renamed.sorted { $0.key < $1.key }.map { "\($0.value) → \($0.key)" }.joined(separator: ", "))
                }
                Notifier.post(L10n.tr("History restored"), body)
            } catch {
                self.claude.relaunch()
                Notifier.post(L10n.tr("Restore failed"), error.localizedDescription)
            }
        }
    }

    /// Toggle in Settings — no alert: a labeled toggle explains itself,
    /// and it is UI-only (nothing is deleted either way).
    func setDefaultRowHidden(_ hidden: Bool) {
        do { try cli.setDefaultHidden(hidden) }
        catch { Notifier.post(L10n.tr("Could not update"), error.localizedDescription) }
        refresh()
    }

    func revealProfilesFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([manager.profilesDir])
    }

    // MARK: - CLI profiles

    /// Instant: no quit, no relaunch. Applies to `claude` commands started
    /// from now on — running terminal sessions keep their account.
    func switchCLI(_ name: String?) {
        do {
            var firstTime = false
            if let name, !cliCreated.contains(name) {
                try cli.createProfile(name: name) // mirrored Desktop name — dir on demand
                firstTime = true
            }
            try cli.setActive(name)
            Notifier.post(L10n.tr("CLI: %@ selected", name ?? L10n.tr("Default")),
                          firstTime
                          ? L10n.tr("Run claude in a new terminal — it asks you to log in once.")
                          : L10n.tr("Applies to claude commands you start from now on."))
        } catch {
            Notifier.post(L10n.tr("CLI switch failed"), error.localizedDescription)
        }
        refresh()
    }

    func followDesktopInCLI() {
        do {
            try manager.startCLIFollowing()
            Notifier.post(L10n.tr("CLI follows Claude Desktop"),
                          L10n.tr("Applies to claude commands you start from now on."))
        } catch {
            Notifier.post(L10n.tr("CLI switch failed"), error.localizedDescription)
        }
        refresh()
    }

    func setUpCLIProfiles() {
        do {
            // A first setup follows Claude Desktop; an earlier choice stands.
            let first = !cli.isSetUp && cli.profiles().isEmpty
            try cli.installShim()
            if first, manager.activeProfile() != nil { try manager.startCLIFollowing() }
        } catch {
            Notifier.post(L10n.tr("CLI setup failed"), error.localizedDescription)
            return
        }
        refresh()
        showCLIPathHelp(firstTime: true)
    }

    /// Hiding is UI-only: the ~/.claude account keeps working as the fallback,
    /// nothing is deleted, and the row can come back from the ? dialog.
    func hideDefaultRow() {
        let alert = NSAlert()
        alert.messageText = L10n.tr("Hide the Default profile?")
        alert.informativeText = [
            L10n.tr("Default is your original ~/.claude account — the one claude used before profiles, with all its settings and plugins. Hiding only removes this row; nothing is deleted."),
            activeCLIProfile == nil ? L10n.tr("Terminal commands keep using it until you pick another profile.") : "",
            L10n.tr("Bring it back anytime via the ? button.")
        ].filter { !$0.isEmpty }.joined(separator: " ")
        alert.addButton(withTitle: L10n.tr("Hide"))
        alert.addButton(withTitle: L10n.tr("Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do { try cli.setDefaultHidden(true) }
        catch { Notifier.post(L10n.tr("Could not hide Default"), error.localizedDescription) }
        refresh()
    }

    /// The shim only takes effect once its bin dir is on PATH — one manual
    /// ~/.zshrc line. Editing the user's shell config is not this app's place.
    func showCLIPathHelp(firstTime: Bool = false) {
        let alert = NSAlert()
        alert.messageText = firstTime ? L10n.tr("One last step") : L10n.tr("CLI profiles — terminal setup")
        alert.informativeText = L10n.tr("Add this line to the end of ~/.zshrc, then open a new terminal:\n\n%@\n\nAfter that, every `claude` command uses whichever profile is selected here. Your own aliases and CLAUDE_CONFIG_DIR always take priority.", CLIProfileManager.pathLine)
        alert.addButton(withTitle: L10n.tr("Copy Line"))
        alert.addButton(withTitle: L10n.tr("Done"))
        if cliDefaultHidden {
            alert.addButton(withTitle: L10n.tr("Show Default Row"))
        }
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(CLIProfileManager.pathLine, forType: .string)
        case .alertThirdButtonReturn:
            try? cli.setDefaultHidden(false)
            refresh()
        default:
            break
        }
    }

    // MARK: - Helpers

    private func run(_ body: @escaping () async -> Void) {
        guard !isSwitching else { return }
        isSwitching = true
        Task {
            await body()
            self.isSwitching = false
            self.refresh()
        }
    }

    /// Accounts that log in after shared history was enabled create fresh
    /// <account>/<org> dirs inside the shared trees. Re-running the idempotent
    /// merge links them to the master — only safe while Claude is quit, which
    /// is why this runs during switches and not on a timer.
    private func relinkSharedHistoryIfEnabled() {
        guard manager.sharedHistoryEnabled else { return }
        // promoteActive: hand the master pile to whoever is live now, so Claude
        // reads/writes a real directory instead of a symlink it could shadow.
        do { try manager.enableSharedHistory(promoteActive: true) }
        catch { Notifier.post(L10n.tr("Session re-link failed"), error.localizedDescription) }
    }

    private func abortQuitFailed() {
        Notifier.post(L10n.tr("Aborted"), L10n.tr("Claude did not quit in time; nothing was changed."))
    }

    /// nil on cancel, empty/invalid name, or collision — caller does nothing (no partial state).
    /// `allowing` exempts one name from the collision check (rename to itself).
    private func promptForProfileName(title: String, message: String, defaultValue: String,
                                      existing: [String]? = nil, allowing: String? = nil) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = defaultValue
        field.baseWritingDirection = .leftToRight
        field.alignment = .left
        field.placeholderString = L10n.tr("letters, digits, - and _")
        alert.accessoryView = field
        alert.addButton(withTitle: L10n.tr("OK"))
        alert.addButton(withTitle: L10n.tr("Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn,
              let name = ProfileManager.sanitize(field.stringValue) else { return nil }
        guard !(existing ?? profiles).contains(name) || name == allowing else {
            Notifier.post(L10n.tr("Profile “%@” already exists", name))
            return nil
        }
        return name
    }
}
