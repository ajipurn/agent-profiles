import AgentLocalization
import Foundation
import PlatformSupport

public enum ProfileError: LocalizedError, Equatable {
    case invalidName
    case profileExists(String)
    case profileNotFound(String)
    case refusedToClobber(String)
    case nothingToMigrate
    case invalidBackup(String)
    case unclaimedThirdParty

    public var errorDescription: String? {
        switch self {
        case .invalidName:
            return L10n.tr("Profile name must contain at least one of A–Z, 0–9, _ or -.")
        case .profileExists(let name):
            return L10n.tr("Profile “%@” already exists.", name)
        case .profileNotFound(let name):
            return L10n.tr("Profile “%@” does not exist.", name)
        case .refusedToClobber(let path):
            return L10n.tr("%@ exists and is not a symlink; refusing to touch it.", path)
        case .nothingToMigrate:
            return L10n.tr("The Claude directory is already managed; migration is not needed.")
        case .invalidBackup(let name):
            return L10n.tr("“%@” is not a session backup folder (no profile session trees inside).", name)
        case .unclaimedThirdParty:
            return L10n.tr("Claude has a third-party provider setup that no profile is known to own. Choose the profile it belongs to, or set it aside, first.")
        }
    }
}

public enum ClaudeDirState: Equatable {
    case missing
    case realDirectory
    case symlink(target: URL?, valid: Bool)
    case otherFile
}

/// All filesystem logic. No UI, no AppKit — fully testable against a fake home directory.
public final class ProfileManager: Sendable {
    public static let sessionTrees = ["claude-code-sessions", "local-agent-mode-sessions"]

    public let home: URL
    private var fm: FileManager { .default }

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home.standardizedFileURL
    }

    /// The folder Claude Desktop runs from, which becomes the link to the
    /// active profile. Claude Desktop for Windows (MSIX, late 2026) keeps it
    /// at `%LOCALAPPDATA%\Claude-Data\<package family, lowercased>` and
    /// accepts a link there; everywhere else it is `<appData>/Claude`.
    public var claudeDir: URL {
        if let root = claudeDataRoot { return root.appendingPathComponent(Self.dataFolderName(in: root)) }
        return legacyClaudeDir
    }

    /// Where profiles live. Beside Claude's data folder in `Claude-Data` on
    /// Windows: the package writes straight through to disk only inside
    /// `Claude-Data` (its manifest exempts it from file virtualization), so a
    /// profile anywhere else could get its writes diverted into the package.
    public var profilesDir: URL {
        claudeDataRoot?.appendingPathComponent("Claude-Profiles") ?? legacyProfilesDir
    }

    var legacyClaudeDir: URL { PlatformPaths.appData(home: home).appendingPathComponent("Claude") }
    var legacyProfilesDir: URL { PlatformPaths.appData(home: home).appendingPathComponent("Claude-Profiles") }

    /// `%LOCALAPPDATA%\Claude-Data` once Claude Desktop has made it; nil
    /// before that and off Windows.
    var claudeDataRoot: URL? {
        guard let local = PlatformPaths.localAppData(home: home) else { return nil }
        let root = local.appendingPathComponent("Claude-Data")
        return itemType(root) == .typeDirectory ? root : nil
    }

    /// Package families Claude Desktop has shipped under; Claude names its
    /// data folder after the family it runs as, lowercased.
    static let packageFamilies = ["claude_pzs8sxrjxfjjc", "anthropicpbc.claude_fnn82j28hfe8t"]

    /// The data folder's name in `root`: of the known families' folders there,
    /// the one that is already a profile link, else the one Claude wrote to
    /// last (a package that was renamed leaves its old folder behind), else any
    /// folder named like a family, else the main family's.
    static func dataFolderName(in root: URL) -> String {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).map { $0.lowercased() }
        let known = packageFamilies.filter(names.contains)
        guard var best = known.first else { return names.sorted().first(where: isFamilyName) ?? packageFamilies[0] }
        if let linked = known.first(where: { DirectoryLink.isLink(root.appendingPathComponent($0)) }) { return linked }
        func lastWritten(_ name: String) -> Date {
            let dir = root.appendingPathComponent(name)
            return ["config.json", "Local State"].compactMap { file in
                (try? fm.attributesOfItem(atPath: dir.appendingPathComponent(file).path))?[.modificationDate] as? Date
            }.max() ?? .distantPast
        }
        for name in known.dropFirst() where lastWritten(name) > lastWritten(best) { best = name }
        return best
    }

    /// `name_publisherid`, the shape Claude checks: [a-z0-9.-]+_[a-z0-9]+.
    static func isFamilyName(_ name: String) -> Bool {
        let parts = name.split(separator: "_", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return false }
        let lower = Set("abcdefghijklmnopqrstuvwxyz0123456789")
        return parts[0].allSatisfy { lower.contains($0) || $0 == "." || $0 == "-" } && parts[1].allSatisfy(lower.contains)
    }
    public var sharedDir: URL { profilesDir.appendingPathComponent("_shared-sessions") }
    /// Claude Desktop's data dir for a third-party provider (Foundry, Bedrock,
    /// Vertex, a gateway). Claude decides at launch whether to run on one from
    /// the setup in here, not in `claudeDir` — so, like `claudeDir`, it is a
    /// link to the active profile's own copy, or absent for a profile with none.
    public var thirdPartyDir: URL {
        #if os(Windows)
        home.appendingPathComponent("AppData/Local/Claude-3p")
        #else
        PlatformPaths.appData(home: home).appendingPathComponent("Claude-3p")
        #endif
    }
    private static let thirdPartySlotsName = "_third-party"
    private var thirdPartySlotsDir: URL { profilesDir.appendingPathComponent(Self.thirdPartySlotsName) }
    func thirdPartySlot(of name: String) -> URL { thirdPartySlotsDir.appendingPathComponent(name) }
    /// The org Claude files sessions under on a third-party provider that has
    /// no Anthropic organization of its own.
    static let localOrgID = "00000000-0000-4000-8000-000000000001"

    /// A folder Claude runs from for a profile, with its own session trees and
    /// account: the profile's folder, or its third-party slot (as `Claude-3p`).
    private struct SessionHome {
        let dir: URL
        let thirdParty: Bool
        /// Path under `profilesDir`, which also names its copy in a backup.
        let relativePath: String
    }

    private func sessionHomes(of name: String) -> [SessionHome] {
        var homes = [SessionHome(dir: profilesDir.appendingPathComponent(name), thirdParty: false, relativePath: name)]
        if isRealDirectory(thirdPartySlot(of: name)) { homes.append(thirdPartyHome(of: name)) }
        return homes
    }

    private func thirdPartyHome(of name: String) -> SessionHome {
        SessionHome(dir: thirdPartySlot(of: name), thirdParty: true,
                    relativePath: "\(Self.thirdPartySlotsName)/\(name)")
    }

    /// The home Claude runs from while `name` is active.
    private func liveHome(of name: String) -> SessionHome {
        let slot = thirdPartySlot(of: name)
        if isRealDirectory(slot), startsOnThirdParty(slot) { return thirdPartyHome(of: name) }
        return sessionHomes(of: name)[0]
    }

    /// What Claude checks at launch: a provider setup is applied in `dir`
    /// (its config library), and claude.ai sign-in was not chosen over it.
    func startsOnThirdParty(_ dir: URL) -> Bool { appliedThirdPartySetup(in: dir) != nil }

    /// The setup Claude starts on from `dir`, if it starts on a provider.
    private func appliedThirdPartySetup(in dir: URL) -> [String: Any]? {
        func json(_ url: URL) -> [String: Any]? {
            (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
        let library = dir.appendingPathComponent("configLibrary")
        guard let applied = json(library.appendingPathComponent("_meta.json"))?["appliedId"] as? String,
              UUID(uuidString: applied) != nil,
              let setup = json(library.appendingPathComponent("\(applied).json")), !setup.isEmpty,
              json(dir.appendingPathComponent("claude_desktop_config.json"))?["deploymentMode"] as? String != "1p"
        else { return nil }
        return setup
    }

    /// The provider Claude runs on for `name` instead of its claude.ai
    /// sign-in, or nil when it starts on claude.ai.
    public func thirdPartyProvider(profile name: String) -> ThirdPartyProvider? {
        let slot = thirdPartySlot(of: name)
        guard isRealDirectory(slot), let setup = appliedThirdPartySetup(in: slot) else { return nil }
        return ThirdPartyProvider(id: setup["inferenceProvider"] as? String)
    }

    private func orgIDs(of sessionHome: SessionHome) -> Set<String> {
        let ids = orgIDs(of: sessionHome.dir)
        return sessionHome.thirdParty && ids.isEmpty ? [Self.localOrgID] : ids
    }

    /// Where Claude keeps `account`/`org` sessions in `tree`. Agent-mode
    /// sessions can sit under the ids' first 8 characters instead; Claude
    /// takes that short folder whenever it exists, else the full one.
    private func orgDir(in tree: URL, account: String, org: String) -> URL {
        let full = tree.appendingPathComponent(account).appendingPathComponent(org)
        guard tree.lastPathComponent == "local-agent-mode-sessions" else { return full }
        func short(_ id: String) -> String { UUID(uuidString: id) == nil ? id : String(id.prefix(8)).lowercased() }
        let shortDir = tree.appendingPathComponent(short(account)).appendingPathComponent(short(org))
        return itemExists(shortDir) ? shortDir : full
    }
    // Display order for the unified list, one name per line. `_` prefix keeps
    // profiles() from listing it. Order is a plain list, never dir renames —
    // renaming a profile would log its CLI side out (path = Keychain identity).
    private var orderFile: URL { profilesDir.appendingPathComponent("_order") }
    private var autoSetupDisabledFile: URL { profilesDir.appendingPathComponent("_auto-setup-disabled") }
    // The profile that was active when `Claude-3p` was last left empty: a setup
    // Claude makes there afterwards is that profile's. Claude itself records
    // nothing that ties a setup to the profile it was made in.
    private var thirdPartyOwnerFile: URL { profilesDir.appendingPathComponent("_third-party-owner") }

    // MARK: - Inspection

    public func claudeDirState() -> ClaudeDirState {
        if isSymlink(claudeDir) {
            let target = try? DirectoryLink.destination(of: claudeDir)
            let valid = target.map { isRealDirectory($0) } ?? false
            return .symlink(target: target, valid: valid)
        }
        switch itemType(claudeDir) {
        case nil: return .missing
        case .typeDirectory?: return .realDirectory
        default: return .otherFile
        }
    }

    public func profiles() -> [String] {
        let names = (try? fm.contentsOfDirectory(atPath: profilesDir.path)) ?? []
        return names
            .filter { !$0.hasPrefix("_") && !$0.hasPrefix(".") && isRealDirectory(profilesDir.appendingPathComponent($0)) }
            .sorted()
    }

    public func savedOrder() -> [String] {
        guard let raw = try? String(contentsOf: orderFile, encoding: .utf8) else { return [] }
        return raw.split(whereSeparator: \.isNewline).map(String.init)
    }

    public func saveOrder(_ names: [String]) throws {
        try fm.createDirectory(at: profilesDir, withIntermediateDirectories: true)
        try (names.joined(separator: "\n") + "\n").write(to: orderFile, atomically: true, encoding: .utf8)
    }

    /// Sort `names` by the saved order; names not in the file (created outside
    /// the app, or before ordering existed) fall to the end alphabetically — so
    /// a freshly created profile shows up last until the user drags it.
    public func ordered(_ names: [String]) -> [String] {
        let rank = Dictionary(savedOrder().enumerated().map { ($1, $0) },
                              uniquingKeysWith: { first, _ in first })
        return names.sorted {
            switch (rank[$0], rank[$1]) {
            case let (a?, b?): return a < b
            case (_?, nil):    return true
            case (nil, _?):    return false
            default:           return $0 < $1
            }
        }
    }

    public func activeProfile() -> String? {
        guard case .symlink(let target?, true) = claudeDirState(),
              target.deletingLastPathComponent().path == profilesDir.path
        else { return nil }
        return target.lastPathComponent
    }

    public var sharedHistoryEnabled: Bool { isRealDirectory(sharedDir) }

    /// Deleting the active or last Desktop profile opts out of adopting a new
    /// standalone Claude login. Explicit setup re-enables it.
    public var automaticSetupAllowed: Bool { !itemExists(autoSetupDisabledFile) }

    public static func sanitize(_ raw: String) -> String? {
        // @ and . allowed so email addresses work as profile names.
        let allowed = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-@."
        let name = String(raw.filter { allowed.contains($0) })
        return name.isEmpty || name.allSatisfy({ $0 == "." }) ? nil : name
    }

    // MARK: - Operations

    /// First-run migration: move the real Claude dir into a profile (or create an
    /// empty profile if the dir is missing) and replace it with a symlink.
    public func migrate(name rawName: String) throws {
        guard let name = Self.sanitize(rawName) else { throw ProfileError.invalidName }
        try fm.createDirectory(at: profilesDir, withIntermediateDirectories: true)
        let dest = profilesDir.appendingPathComponent(name)
        guard !itemExists(dest) else { throw ProfileError.profileExists(name) }

        switch claudeDirState() {
        case .realDirectory:
            // A rename, never a copy: Claude's data can be many gigabytes.
            try DirectoryLink.moveFolder(claudeDir, to: dest)
        case .missing:
            try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        case .symlink, .otherFile:
            throw ProfileError.nothingToMigrate
        }
        try pointClaudeDir(at: dest)
        try stowThirdParty(owner: name, known: true) // the setup Claude had goes with its data
        try pointThirdPartyDir(for: name)
        if itemExists(autoSetupDisabledFile) { try fm.removeItem(at: autoSetupDisabledFile) }
        removeLegacyLink()
    }

    /// Before Claude moved to `Claude-Data`, Windows profiles linked
    /// `%APPDATA%\Claude` into `%APPDATA%\Claude-Profiles`. Claude no longer
    /// reads there, so that link is dropped, with its profile folder only
    /// when nothing is in it. Anything with data stays where it is.
    func removeLegacyLink() {
        guard claudeDataRoot != nil, isSymlink(legacyClaudeDir),
              let target = try? DirectoryLink.destination(of: legacyClaudeDir),
              target.deletingLastPathComponent().standardizedFileURL.path == legacyProfilesDir.standardizedFileURL.path
        else { return }
        try? DirectoryLink.remove(at: legacyClaudeDir)
        if isRealDirectory(target), (try? fm.contentsOfDirectory(atPath: target.path))?.isEmpty == true {
            try? fm.removeItem(at: target)
        }
    }

    public func switchTo(name: String) throws {
        let dest = profilesDir.appendingPathComponent(name)
        guard isRealDirectory(dest) else { throw ProfileError.profileNotFound(name) }
        try stowThirdParty(owner: activeProfile())
        // A setup no profile is known to own stays put until claimed; it must not
        // block a profile that has its own (checked before anything moves).
        if isRealDirectory(thirdPartyDir), isRealDirectory(thirdPartySlot(of: name)) {
            throw ProfileError.unclaimedThirdParty
        }
        try pointClaudeDir(at: dest)
        try pointThirdPartyDir(for: name)
        // The Desktop switch stands whether or not the CLI can come along.
        try? followInCLI()
    }

    /// Put a CLI that follows Claude Desktop on the active profile's account.
    /// Safe to call often: a profile's account is only known once it has
    /// signed in, which can be long after the switch to it.
    public func followInCLI() throws {
        let cli = CLIProfileManager(home: home)
        guard cli.followsDesktop else { return }
        try? cli.takeOverLauncher() // `claude install` can put its link back
        if let account = activeAccountID() { try cli.follow(accountID: account) }
        cli.syncEditors()
    }

    /// Start the CLI following Claude Desktop, from the account in use now.
    public func startCLIFollowing() throws {
        try CLIProfileManager(home: home).startFollowingDesktop(accountID: activeAccountID())
    }

    private func activeAccountID() -> String? {
        activeProfile().flatMap { desktopLogin(profile: $0)?.sealed.accountID }
    }

    @discardableResult
    public func createProfile(name rawName: String) throws -> String {
        guard let name = Self.sanitize(rawName) else { throw ProfileError.invalidName }
        try fm.createDirectory(at: profilesDir, withIntermediateDirectories: true)
        let dir = profilesDir.appendingPathComponent(name)
        guard !itemExists(dir) else { throw ProfileError.profileExists(name) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if sharedHistoryEnabled {
            for tree in Self.sessionTrees {
                let sharedTree = sharedDir.appendingPathComponent(tree)
                guard isRealDirectory(sharedTree) else { continue }
                try DirectoryLink.create(at: dir.appendingPathComponent(tree), pointingTo: sharedTree)
            }
        }
        return name
    }

    // MARK: - Third-party provider setups

    /// True when the profile keeps its own third-party setup (Foundry, Bedrock,
    /// Vertex, a gateway), so Claude starts on that provider in it.
    public func hasThirdPartySetup(profile name: String) -> Bool { isRealDirectory(thirdPartySlot(of: name)) }

    /// A real `Claude-3p` that no profile is known to own — one made before
    /// profiles kept it apart. Until it is claimed, it serves every profile
    /// that has no setup of its own, so ask before switching.
    public var hasUnclaimedThirdParty: Bool {
        guard isRealDirectory(thirdPartyDir) else { return false }
        guard let active = activeProfile() else { return true }
        return thirdPartyOwner() != active
    }

    /// Give an unclaimed `Claude-3p` to `name` (it must have no setup of its
    /// own), or set it aside when nil. Then `Claude-3p` follows the active
    /// profile again. Needs Claude quit. Returns where a set-aside setup went.
    @discardableResult
    public func claimThirdParty(for name: String?, now: Date = Date()) throws -> URL? {
        guard isRealDirectory(thirdPartyDir) else { return nil }
        var setAside: URL?
        if let name {
            guard isRealDirectory(profilesDir.appendingPathComponent(name)) else { throw ProfileError.profileNotFound(name) }
            try stowThirdParty(owner: name, known: true)
        } else {
            setAside = try setAsideThirdParty(thirdPartyDir, label: "unclaimed", now: now)
        }
        if let active = activeProfile() { try pointThirdPartyDir(for: active) }
        return setAside
    }

    /// Take the profile's third-party setup away, so Claude starts on its
    /// claude.ai sign-in again. The setup is set aside, not deleted. Needs
    /// Claude quit when the profile is active. Returns where it went.
    @discardableResult
    public func removeThirdPartySetup(of name: String, now: Date = Date()) throws -> URL? {
        let slot = thirdPartySlot(of: name)
        guard isRealDirectory(slot) else { return nil }
        let active = activeProfile() == name
        if active, isSymlink(thirdPartyDir) { try DirectoryLink.remove(at: thirdPartyDir) }
        let dst = try setAsideThirdParty(slot, label: name, now: now)
        if active { try pointThirdPartyDir(for: name) }
        return dst
    }

    /// `_third-party/_set-aside/<label>-<timestamp>`: kept for recovery, used by no profile.
    private func setAsideThirdParty(_ dir: URL, label: String, now: Date) throws -> URL {
        let parent = thirdPartySlotsDir.appendingPathComponent("_set-aside")
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        var dst = parent.appendingPathComponent("\(label)-\(timestamp(now))")
        var n = 2
        while itemExists(dst) { dst = parent.appendingPathComponent("\(label)-\(timestamp(now))-\(n)"); n += 1 }
        try fm.moveItem(at: dir, to: dst)
        return dst
    }

    // MARK: - Rename / delete

    /// Rename a profile. If it is the active one, the symlink is repointed —
    /// callers must have Claude quit in that case.
    @discardableResult
    public func renameProfile(_ name: String, to rawNewName: String) throws -> String {
        guard let newName = Self.sanitize(rawNewName) else { throw ProfileError.invalidName }
        guard newName != name else { return name }
        let src = profilesDir.appendingPathComponent(name)
        guard isRealDirectory(src) else { throw ProfileError.profileNotFound(name) }
        let dst = profilesDir.appendingPathComponent(newName)
        guard !itemExists(dst) else { throw ProfileError.profileExists(newName) }
        let slot = thirdPartySlot(of: name)
        let newSlot = thirdPartySlot(of: newName)
        guard !itemExists(slot) || !itemExists(newSlot) else { throw ProfileError.refusedToClobber(newSlot.path) }
        let wasActive = activeProfile() == name
        try fm.moveItem(at: src, to: dst)
        if itemExists(slot) { try fm.moveItem(at: slot, to: newSlot) }
        if thirdPartyOwner() == name { try setThirdPartyOwner(newName) }
        if wasActive { // keep the links valid
            try pointClaudeDir(at: dst)
            try pointThirdPartyDir(for: newName)
        }
        return newName
    }

    /// Delete a profile — this is "logout": the account's login state is removed.
    /// Callers must have Claude quit before deleting the active profile. Its
    /// link is removed too, so deleting the last profile leaves no broken link.
    public func deleteProfile(name: String) throws {
        let dir = profilesDir.appendingPathComponent(name)
        guard isRealDirectory(dir) else { throw ProfileError.profileNotFound(name) }
        let wasActive = activeProfile() == name
        if wasActive || profiles().count == 1 {
            try Data().write(to: autoSetupDisabledFile, options: .atomic)
        }
        if wasActive {
            if !itemExists(thirdPartySlot(of: name)) { try stowThirdParty(owner: name) } // goes with the profile
            try DirectoryLink.remove(at: claudeDir)
            if isSymlink(thirdPartyDir) { try DirectoryLink.remove(at: thirdPartyDir) }
        }
        do {
            try DirectoryLink.removeTree(at: dir) // shared trees are symlinks inside it — shared history survives
        } catch {
            if wasActive, isRealDirectory(dir) {
                try? pointClaudeDir(at: dir)
                try? pointThirdPartyDir(for: name)
            }
            throw error
        }
        let slot = thirdPartySlot(of: name)
        if itemExists(slot) { try DirectoryLink.removeTree(at: slot) }
        if thirdPartyOwner() == name { try setThirdPartyOwner(nil) }
    }

    /// Merge every profile's session trees into `_shared-sessions` and symlink them back.
    /// Returns the backup directory, or nil when there was nothing to migrate (idempotent re-run).
    ///
    /// `promoteActive` makes the live account own the master: its `<account>/<org>`
    /// becomes the real session pile and every other account links to it. Claude
    /// then always reads and writes a real directory, never a symlink its own
    /// writes could shadow with a fresh (empty) one — the cause of sessions
    /// vanishing from the sidebar after a switch. Callers that run at a known-idle
    /// moment (switch, Claude quit, launch) pass true; tests default to false.
    ///
    /// A profile's third-party slot shares its sessions too. With Claude down
    /// (`promoteActive`), a third-party setup the active profile made since the
    /// last switch moves into its slot first, so it joins right away.
    @discardableResult
    public func enableSharedHistory(now: Date = Date(), promoteActive: Bool = false) throws -> URL? {
        let names = profiles()
        let active = promoteActive ? activeProfile() : nil
        if let active, isRealDirectory(thirdPartyDir), !itemExists(thirdPartySlot(of: active)) {
            try stowThirdParty(owner: active)
            if !itemExists(thirdPartyDir) { try pointThirdPartyDir(for: active) }
        }

        // Backup first: copy every real (not yet symlinked) session tree.
        let backup = try backupRealTrees(tag: "backup", now: now)

        // Merge each profile tree into the shared tree, then symlink it back.
        for tree in Self.sessionTrees {
            let sharedTree = sharedDir.appendingPathComponent(tree)
            try fm.createDirectory(at: sharedTree, withIntermediateDirectories: true)
            for sessionHome in names.flatMap(sessionHomes(of:)) {
                let link = sessionHome.dir.appendingPathComponent(tree)
                if isSymlink(link) { continue }
                if isRealDirectory(link) {
                    try merge(contentsOf: link, into: sharedTree)
                    try DirectoryLink.removeTree(at: link)
                }
                // Missing trees get linked too, so future sessions land in the shared tree.
                try DirectoryLink.create(at: link, pointingTo: sharedTree)
            }
            let preferred = active.flatMap { activeOrgDir(in: sharedTree, profile: $0) }
            let master = try consolidateOrgDirs(in: sharedTree, preferred: preferred)
            try prelinkAccounts(in: sharedTree, master: master, profiles: names)
        }
        return backup
    }

    /// The active account's `<account>/<org>` path inside `tree`, once Claude has
    /// recorded its ids. With several orgs it must be the org Claude will run
    /// under: Claude Desktop 4.23118+ opens its session dir with O_NOFOLLOW and
    /// refuses to save into a symlink (ENOTDIR), so a master in the wrong org
    /// silently drops every new session. Without evidence of the live org, prefer
    /// one that already holds real sessions, else any that exists, else the first —
    /// whichever we pick becomes the real master and the rest link to it, so every
    /// org of the account still resolves to the pile.
    private func activeOrgDir(in tree: URL, profile name: String) -> URL? {
        let running = liveHome(of: name)
        guard let account = accountID(of: running.dir) else { return nil }
        let orgs = orgIDs(of: running).sorted()
        guard !orgs.isEmpty else { return nil }
        if let live = lastUsedOrg(of: running.dir, account: account, among: orgs) {
            return orgDir(in: tree, account: account, org: live)
        }
        let candidates = orgs.map { orgDir(in: tree, account: account, org: $0) }
        return candidates.first(where: isRealDirectory)
            ?? candidates.first(where: itemExists)
            ?? candidates.first
    }

    /// The org Claude last ran this account under, newest evidence wins: the
    /// `dxt:allowlistLastUpdated:<org>` stamp in config.json and the mtime of
    /// `plugin-list/<account>/<org>` — Claude refreshes both only for the org it
    /// is signed in to. Nil when neither exists for any org.
    func lastUsedOrg(of profileDir: URL, account: String, among orgs: [String]) -> String? {
        let config = configJSON(of: profileDir) ?? [:]
        let pluginList = profileDir.appendingPathComponent("plugin-list").appendingPathComponent(account)
        var best: (org: String, at: Date)?
        for org in orgs {
            var stamps: [Date] = []
            if let raw = config["dxt:allowlistLastUpdated:\(org)"] as? String, let at = Self.parseISODate(raw) {
                stamps.append(at)
            }
            let listed = pluginList.appendingPathComponent(org)
            if let at = (try? fm.attributesOfItem(atPath: listed.path))?[.modificationDate] as? Date {
                stamps.append(at)
            }
            guard let at = stamps.max() else { continue }
            if best == nil || at > best!.at { best = (org, at) } // orgs are sorted: ties keep the first
        }
        return best?.org
    }

    private static func parseISODate(_ raw: String) -> Date? {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let at = fmt.date(from: raw) { return at }
        fmt.formatOptions = [.withInternetDateTime]
        return fmt.date(from: raw)
    }

    public enum LiveOrgState: Equatable {
        /// Sharing off, nothing active, or no telling which org Claude runs under.
        case unknown
        /// The live org dir is the real master in every shared tree — all good.
        case master
        /// The live org dir is a symlink: Claude cannot save sessions until a
        /// promoting relink (Claude quit) makes it the real master.
        case linked
        /// Missing, or a real island beside the master: Claude saves fine but
        /// shows only part of the combined list until the next relink.
        case detached
    }

    /// Where the org Claude is (most likely) running under stands in the shared
    /// trees. Read-only and cheap, so safe to poll while Claude runs.
    public func liveOrgState() -> LiveOrgState {
        guard sharedHistoryEnabled, let name = activeProfile() else { return .unknown }
        let running = liveHome(of: name)
        guard let account = accountID(of: running.dir) else { return .unknown }
        let orgs = orgIDs(of: running).sorted()
        guard let org = lastUsedOrg(of: running.dir, account: account, among: orgs) ?? (orgs.count == 1 ? orgs[0] : nil)
        else { return .unknown }
        var state = LiveOrgState.master
        for tree in Self.sessionTrees {
            let sharedTree = sharedDir.appendingPathComponent(tree)
            let live = orgDir(in: sharedTree, account: account, org: org)
            if isSymlink(live) { return .linked }
            let realOrgs = ((try? realSubdirectories(of: sharedTree)) ?? [])
                .flatMap { (try? realSubdirectories(of: $0)) ?? [] }
            if realOrgs.isEmpty { continue } // nothing shared in this tree yet
            if !isRealDirectory(live) || realOrgs.count > 1 { state = .detached }
        }
        return state
    }

    /// Undo sharing. Merged sessions cannot be split back per account, so the
    /// honest semantics are: every profile keeps its own real copy of the
    /// combined history (for the account/org ids Claude recorded at login),
    /// and sessions created afterwards stay per-profile. Only touches links —
    /// a profile whose tree is still a real directory is left alone.
    public func disableSharedHistory() throws {
        guard sharedHistoryEnabled else { return }
        let homes = profiles().flatMap(sessionHomes(of:))
        for tree in Self.sessionTrees {
            let sharedTree = sharedDir.appendingPathComponent(tree)
            for sessionHome in homes {
                let link = sessionHome.dir.appendingPathComponent(tree)
                guard isSymlink(link) else { continue }
                try DirectoryLink.remove(at: link)
                try fm.createDirectory(at: link, withIntermediateDirectories: true)
                guard isRealDirectory(sharedTree), let account = accountID(of: sessionHome.dir) else { continue }
                for org in orgIDs(of: sessionHome) {
                    let shared = orgDir(in: sharedTree, account: account, org: org)
                    let src = DirectoryLink.resolvingLinks(shared)
                    let dst = link.appendingPathComponent(shared.deletingLastPathComponent().lastPathComponent)
                        .appendingPathComponent(shared.lastPathComponent) // short or full, as Claude had it
                    guard isRealDirectory(src), !itemExists(dst) else { continue }
                    try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.copyItem(at: src, to: dst)
                }
            }
        }
        try DirectoryLink.removeTree(at: sharedDir)
    }

    /// Copy every real (not-yet-symlinked) session tree to
    /// `~/claude-session-<tag>-<timestamp>/<profile>/<tree>` (a third-party slot's
    /// under `_third-party/<profile>/<tree>`). Nil when nothing is real
    /// (everything already symlinked into the shared tree, or no sessions yet).
    @discardableResult
    private func backupRealTrees(tag: String, now: Date) throws -> URL? {
        var realTrees: [(path: String, tree: String)] = []
        for sessionHome in profiles().flatMap(sessionHomes(of:)) {
            for tree in Self.sessionTrees where isRealDirectory(sessionHome.dir.appendingPathComponent(tree)) {
                realTrees.append((sessionHome.relativePath, tree))
            }
        }
        guard !realTrees.isEmpty else { return nil }
        let backupDir = home.appendingPathComponent("claude-session-\(tag)-\(timestamp(now))")
        for (path, tree) in realTrees {
            let src = profilesDir.appendingPathComponent(path).appendingPathComponent(tree)
            let dst = backupDir.appendingPathComponent(path).appendingPathComponent(tree)
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: src, to: dst)
        }
        return backupDir
    }

    private func timestamp(_ now: Date) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        return fmt.string(from: now)
    }

    public struct RestoreResult {
        /// The current trees, saved before restoring so the restore is itself reversible.
        public let prerestoreBackup: URL?
        /// The `_shared-sessions` pile, moved aside. Post-enable sessions live here as one
        /// undifferentiated set — they cannot be split back per account.
        public let sharedArchive: URL?
        /// Profiles renamed since the backup, matched to their old folder by
        /// account: current name → name in the backup.
        public var renamed: [String: String] = [:]
    }

    /// True per-account rollback: reset every existing profile to its own sessions from
    /// `backupDir` (a `claude-session-backup-*` written when sharing was enabled). Pre-enable
    /// history comes back exactly; the shared pile is archived — not deleted, and not
    /// re-attributed, because sessions made while sharing was on have no per-account origin.
    /// Needs Claude down, like enable/disable.
    @discardableResult
    public func restoreFromBackup(_ backupDir: URL, now: Date = Date()) throws -> RestoreResult {
        // Reject a stray folder: it must hold at least one <profile>/<sessionTree>
        // (or _third-party/<profile>/<sessionTree>).
        let folders = try realSubdirectories(of: backupDir)
            + realSubdirectories(of: backupDir.appendingPathComponent(Self.thirdPartySlotsName))
        guard folders.contains(where: { prof in
                  Self.sessionTrees.contains { isRealDirectory(prof.appendingPathComponent($0)) }
              })
        else { throw ProfileError.invalidBackup(backupDir.lastPathComponent) }

        // Save the current state first so this restore can itself be undone.
        let prerestore = try backupRealTrees(tag: "prerestore", now: now)

        // Which backup folder is whose: read before anything is reset.
        let sources = try backupSources(in: backupDir)

        // Reset each existing profile to the backup's copy — or an empty tree when the
        // backup predates it (a profile created after sharing was enabled).
        for name in profiles() {
            for tree in Self.sessionTrees {
                let target = profilesDir.appendingPathComponent(name).appendingPathComponent(tree)
                if itemExists(target) { try DirectoryLink.removeTree(at: target) } // symlink or real dir
                let src = sources[name].map { backupDir.appendingPathComponent($0).appendingPathComponent(tree) }
                if let src, isRealDirectory(src) {
                    try fm.copyItem(at: src, to: target)
                } else {
                    try fm.createDirectory(at: target, withIntermediateDirectories: true)
                }
            }
            // The third-party slot, whose sessions are backed up under its own path.
            for sessionHome in sessionHomes(of: name).dropFirst() {
                for tree in Self.sessionTrees {
                    let target = sessionHome.dir.appendingPathComponent(tree)
                    if itemExists(target) { try DirectoryLink.removeTree(at: target) }
                    let src = backupDir.appendingPathComponent(sessionHome.relativePath).appendingPathComponent(tree)
                    if isRealDirectory(src) {
                        try fm.copyItem(at: src, to: target)
                    } else {
                        try fm.createDirectory(at: target, withIntermediateDirectories: true)
                    }
                }
            }
        }

        // Archive the combined pile instead of deleting it; this also flips
        // sharedHistoryEnabled back to false (the shared dir no longer exists).
        var archive: URL?
        if isRealDirectory(sharedDir) {
            let dst = home.appendingPathComponent("claude-shared-archive-\(timestamp(now))")
            try fm.moveItem(at: sharedDir, to: dst)
            archive = dst
        }
        // ponytail: not transactional across profiles; the prerestore backup is the recovery path.
        var result = RestoreResult(prerestoreBackup: prerestore, sharedArchive: archive)
        result.renamed = sources.filter { $0.key != $0.value }
        return result
    }

    /// Current profile → its folder in `backupDir`. Backups are keyed by the
    /// profile's name at backup time, so a profile renamed since then has no
    /// folder of its own name (#11). Its sessions are filed under its Claude
    /// account id, which a rename doesn't change, so that finds the folder:
    /// 1. the same-named folder, unless it clearly holds a different account
    ///    (the name was reused after a rename);
    /// 2. otherwise the one unclaimed folder holding the profile's account;
    /// 3. otherwise, when exactly one profile and one folder named after no
    ///    current profile are left, each other. Sessions are filed under
    ///    their account, so even a wrong pairing never shows one account's
    ///    history to another; the prerestore backup undoes it.
    func backupSources(in backupDir: URL) throws -> [String: String] {
        var folders: [String: Set<String>] = [:] // backup folder → accounts filed in it
        for folder in try realSubdirectories(of: backupDir) {
            let trees = Self.sessionTrees.map { folder.appendingPathComponent($0) }.filter(isRealDirectory)
            guard !trees.isEmpty else { continue }
            folders[folder.lastPathComponent] = Set(try trees.flatMap { try realSubdirectories(of: $0) }.map(\.lastPathComponent))
        }
        let names = profiles()
        let accounts = Dictionary(uniqueKeysWithValues: names.map { ($0, knownAccounts(of: $0)) })
        var sources: [String: String] = [:]
        var claimed: Set<String> = []
        for name in names {
            guard let held = folders[name] else { continue }
            let mine = accounts[name] ?? []
            if mine.isEmpty || held.isEmpty || !mine.isDisjoint(with: held) {
                sources[name] = name
                claimed.insert(name)
            }
        }
        for name in names where sources[name] == nil {
            let mine = accounts[name] ?? []
            guard !mine.isEmpty else { continue }
            let matches = folders.filter { !claimed.contains($0.key) && !mine.isDisjoint(with: $0.value) }
            guard matches.count == 1, let folder = matches.first?.key else { continue }
            sources[name] = folder
            claimed.insert(folder)
        }
        let leftProfiles = names.filter { sources[$0] == nil && folders[$0] == nil }
        let leftFolders = folders.keys.filter { !claimed.contains($0) && !names.contains($0) }
        if leftProfiles.count == 1, leftFolders.count == 1 {
            sources[leftProfiles[0]] = leftFolders[0]
        }
        return sources
    }

    /// Claude account ids this profile's sessions are filed under: the one it
    /// recorded at login, else the account folders of its own (unshared) trees.
    private func knownAccounts(of name: String) -> Set<String> {
        let dir = profilesDir.appendingPathComponent(name)
        if let account = accountID(of: dir) { return [account] }
        var found: Set<String> = []
        for tree in Self.sessionTrees {
            let path = dir.appendingPathComponent(tree)
            guard isRealDirectory(path) else { continue } // a shared link holds everyone's
            found.formUnion(((try? realSubdirectories(of: path)) ?? []).map(\.lastPathComponent))
        }
        return found
    }

    /// Safe while Claude is running: only creates missing symlinks — never merges,
    /// moves, or deletes. Lets an inactive account that logged in earlier join the
    /// combined list without waiting for a full quit-time merge.
    /// The active profile is skipped: Claude may be about to create its own org dir,
    /// and a symlink there would make every save fail (Claude 4.23118+ refuses a
    /// symlinked session dir). Its dir joins the pile at the next promoting relink.
    /// Returns how many links were created.
    @discardableResult
    public func prelinkKnownAccounts() throws -> Int {
        guard sharedHistoryEnabled else { return 0 }
        let active = activeProfile()
        let names = profiles().filter { $0 != active }
        var created = 0
        for tree in Self.sessionTrees {
            let sharedTree = sharedDir.appendingPathComponent(tree)
            var orgDirs: [URL] = []
            for account in try realSubdirectories(of: sharedTree) {
                orgDirs.append(contentsOf: try realSubdirectories(of: account))
            }
            // Steady state has exactly one real org dir (the master). More than one
            // means a merge is pending — leave that to the next quit-time relink.
            guard orgDirs.count == 1 else { continue }
            created += try prelinkAccounts(in: sharedTree, master: orgDirs[0], profiles: names)
        }
        return created
    }

    /// Accounts that logged in but never opened a Code/agent session have no
    /// <account>/<org> dir at all, so their sidebar stays empty even after a merge.
    /// Claude records both uuids in the profile right after login — use them to
    /// symlink the account's org dir to the master ahead of time.
    @discardableResult
    private func prelinkAccounts(in tree: URL, master: URL?, profiles names: [String]) throws -> Int {
        guard let master else { return 0 }
        var created = 0
        for sessionHome in names.flatMap(sessionHomes(of:)) {
            guard let account = accountID(of: sessionHome.dir) else { continue }
            for org in orgIDs(of: sessionHome) {
                let orgDir = orgDir(in: tree, account: account, org: org)
                guard !itemExists(orgDir) else { continue } // real or already linked
                try fm.createDirectory(at: orgDir.deletingLastPathComponent(), withIntermediateDirectories: true)
                try DirectoryLink.create(at: orgDir, pointingTo: master)
                created += 1
            }
        }
        return created
    }

    /// True once Claude has written the profile's account/org ids — i.e. the
    /// account has completed its first login. Before that, prelinking is
    /// impossible (the ids are unknowable), which is why a brand-new profile's
    /// sidebar starts empty even with shared history on.
    public func hasAccountIDs(profile name: String) -> Bool {
        let dir = profilesDir.appendingPathComponent(name)
        return accountID(of: dir) != nil && !orgIDs(of: dir).isEmpty
    }

    /// Last usage-limit numbers Claude Desktop saw for this profile's account,
    /// read from the profile's own HTTP cache. Nil when nothing is cached.
    ///
    /// The active profile also reads Claude's data folder outside `claudeDir`
    /// (see `externalDataDirs`), unless that folder is plainly another
    /// account's: it is where Claude Desktop for Windows records what it sees.
    public func usage(profile name: String) -> ProfileUsage? {
        let dir = profilesDir.appendingPathComponent(name)
        let ids = orgIDs(of: dir)
        var found = [UsageReader.usage(inProfileDir: dir, orgIDs: ids)]
        if name == activeProfile() {
            for external in externalDataDirs() {
                let externalIDs = orgIDs(of: external)
                guard ids.isEmpty || externalIDs.isEmpty || !ids.isDisjoint(with: externalIDs) else { continue }
                found.append(UsageReader.usage(inProfileDir: external, orgIDs: ids.isEmpty ? externalIDs : ids))
            }
        }
        return found.compactMap { $0 }.max { $0.asOf < $1.asOf }
    }

    /// Folders where Claude Desktop keeps its data instead of `claudeDir`.
    /// Claude Desktop for Windows (MSIX) moved it in late 2026 to
    /// `%LOCALAPPDATA%\Claude-Data\<package family, lowercased>`, with a
    /// README beside it; earlier MSIX builds kept it virtualized in the
    /// package's `LocalCache\Roaming\Claude`. The `Claude` link this app
    /// switches doesn't reach either, so they hold whichever account Claude
    /// Desktop is signed in to. Empty off Windows. `localAppData` is for tests.
    public func externalDataDirs(localAppData: URL? = nil) -> [URL] {
        guard let local = localAppData ?? PlatformPaths.localAppData(home: home) else { return [] }
        var candidates: [URL] = []
        let dataRoot = local.appendingPathComponent("Claude-Data")
        // Once profiles are set up there, Claude's folder is the profile link
        // itself, and the profiles beside it are not Claude's: neither is outside.
        let managed = [claudeDir, profilesDir].map { $0.standardizedFileURL.path.lowercased() }
        for name in ((try? fm.contentsOfDirectory(atPath: dataRoot.path)) ?? []).sorted() where !name.hasPrefix(".") {
            let dir = dataRoot.appendingPathComponent(name)
            if managed.contains(dir.standardizedFileURL.path.lowercased()), !isRealDirectory(claudeDir) { continue }
            candidates.append(dir)
        }
        let packages = local.appendingPathComponent("Packages")
        for name in ((try? fm.contentsOfDirectory(atPath: packages.path)) ?? []).sorted()
        where name.lowercased().hasPrefix("claude_") {
            candidates.append(packages.appendingPathComponent(name).appendingPathComponent("LocalCache/Roaming/Claude"))
        }
        // A data folder Claude has used has a config or a cache; a marker-only one doesn't.
        return candidates.filter {
            isRealDirectory($0.appendingPathComponent("Cache"))
                || itemType($0.appendingPathComponent("config.json")) == .typeRegular
        }
    }

    // MARK: - Before any profile

    /// Claude's own data folders while no profile is set up, Claude's folder
    /// first. They hold the account signed in: the Mac app adopts it as its
    /// first profile, and the Windows tray reads it where it is. Empty once
    /// there are profiles, and off Windows. `localAppData` is for tests.
    public func signedInDirs(localAppData: URL? = nil) -> [URL] {
        guard localAppData != nil || PlatformPaths.localAppData(home: home) != nil, profiles().isEmpty else { return [] }
        var seen: Set<String> = []
        return ([claudeDir] + externalDataDirs(localAppData: localAppData)).filter {
            seen.insert($0.standardizedFileURL.path.lowercased()).inserted
                && itemType($0.appendingPathComponent("config.json")) == .typeRegular
        }
    }

    /// The signed-in account's cached usage: from the folder Claude is signed
    /// in from, and the others of the same organizations.
    public func signedInUsage(localAppData: URL? = nil) -> ProfileUsage? {
        let dirs = signedInDirs(localAppData: localAppData)
        guard let main = dirs.first(where: { DesktopLogin.sealed(inProfileDir: $0) != nil }) ?? dirs.first
        else { return nil }
        let ids = orgIDs(of: main)
        return dirs.compactMap { dir -> ProfileUsage? in
            let others = orgIDs(of: dir)
            guard ids.isEmpty || others.isEmpty || !ids.isDisjoint(with: others) else { return nil }
            return UsageReader.usage(inProfileDir: dir, orgIDs: ids.isEmpty ? others : ids)
        }.max { $0.asOf < $1.asOf }
    }

    /// `desktopLogin` for that account, with the folder whose `Local State`
    /// holds the key that opens it.
    public func signedInLogin(localAppData: URL? = nil)
        -> (dir: URL, sealed: DesktopLogin.Sealed, orgIDs: Set<String>)? {
        for dir in signedInDirs(localAppData: localAppData) {
            if let sealed = DesktopLogin.sealed(inProfileDir: dir) { return (dir, sealed, orgIDs(of: dir)) }
        }
        return nil
    }

    /// What a live usage lookup needs from a profile: Claude's sealed sign-in
    /// and the organizations the profile has used.
    public func desktopLogin(profile name: String) -> (sealed: DesktopLogin.Sealed, orgIDs: Set<String>)? {
        let dir = profilesDir.appendingPathComponent(name)
        guard let sealed = DesktopLogin.sealed(inProfileDir: dir) else { return nil }
        return (sealed, orgIDs(of: dir))
    }

    /// ownerAccountId from cowork-enabled-cli-ops.json — written on login.
    private func accountID(of profileDir: URL) -> String? {
        guard let data = try? Data(contentsOf: profileDir.appendingPathComponent("cowork-enabled-cli-ops.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return json["ownerAccountId"] as? String
    }

    private func configJSON(of profileDir: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: profileDir.appendingPathComponent("config.json")) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// Org uuids from config.json `dxt:<name>:<org-uuid>` keys — written on login.
    private func orgIDs(of profileDir: URL) -> Set<String> {
        guard let json = configJSON(of: profileDir) else { return [] }
        var ids: Set<String> = []
        for key in json.keys where key.hasPrefix("dxt:") {
            let parts = key.split(separator: ":")
            if parts.count == 3, parts[2].count == 36 { ids.insert(String(parts[2])) }
        }
        return ids
    }

    // MARK: - Internals

    /// Repoint the `Claude` symlink. Never deletes anything that is not a symlink.
    /// Atomic (see DirectoryLink.replace): a crash mid-switch can never leave
    /// the path missing or dangling.
    private func pointClaudeDir(at dest: URL) throws {
        switch claudeDirState() {
        case .realDirectory, .otherFile:
            throw ProfileError.refusedToClobber(claudeDir.path)
        case .missing, .symlink:
            try DirectoryLink.replace(at: claudeDir, pointingTo: dest)
        }
    }

    /// Move a real `Claude-3p` into `owner`'s slot, so it starts on that provider
    /// and no other profile does — but only when it is known to be `owner`'s:
    /// made after `Claude-3p` was left empty for `owner` (or `known`, as in
    /// migration, where Claude's data has one owner). Any other real one, such as
    /// a setup from before profiles kept it apart, is left for `claimThirdParty`.
    private func stowThirdParty(owner: String?, known: Bool = false) throws {
        guard let owner, isRealDirectory(thirdPartyDir), known || thirdPartyOwner() == owner else { return }
        let slot = thirdPartySlot(of: owner)
        guard !itemExists(slot) else { throw ProfileError.refusedToClobber(thirdPartyDir.path) }
        try fm.createDirectory(at: thirdPartySlotsDir, withIntermediateDirectories: true)
        try fm.moveItem(at: thirdPartyDir, to: slot)
    }

    /// Link `Claude-3p` to the profile's slot, or remove the link when it has
    /// none: Claude then finds no provider setup and starts on its claude.ai
    /// sign-in. A real `Claude-3p` no profile owns is never touched.
    private func pointThirdPartyDir(for name: String) throws {
        let slot = thirdPartySlot(of: name)
        if isRealDirectory(slot) {
            guard isSymlink(thirdPartyDir) || !itemExists(thirdPartyDir) else {
                throw ProfileError.refusedToClobber(thirdPartyDir.path)
            }
            try fm.createDirectory(at: thirdPartyDir.deletingLastPathComponent(), withIntermediateDirectories: true)
            try DirectoryLink.replace(at: thirdPartyDir, pointingTo: slot)
            try setThirdPartyOwner(nil)
        } else {
            if isSymlink(thirdPartyDir) { try DirectoryLink.remove(at: thirdPartyDir) }
            if !itemExists(thirdPartyDir) { try setThirdPartyOwner(name) } // what Claude makes next is name's
        }
    }

    private func thirdPartyOwner() -> String? {
        (try? String(contentsOf: thirdPartyOwnerFile, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func setThirdPartyOwner(_ name: String?) throws {
        if let name {
            try fm.createDirectory(at: profilesDir, withIntermediateDirectories: true)
            try (name + "\n").write(to: thirdPartyOwnerFile, atomically: true, encoding: .utf8)
        } else if itemExists(thirdPartyOwnerFile) {
            try fm.removeItem(at: thirdPartyOwnerFile)
        }
    }

    /// Recursive copy that never overwrites an existing file.
    private func merge(contentsOf src: URL, into dst: URL) throws {
        try fm.createDirectory(at: dst, withIntermediateDirectories: true)
        for name in try fm.contentsOfDirectory(atPath: src.path) {
            let s = src.appendingPathComponent(name)
            let d = dst.appendingPathComponent(name)
            if !itemExists(d) {
                try fm.copyItem(at: s, to: d)
            } else if isRealDirectory(s), isRealDirectory(d) {
                try merge(contentsOf: s, into: d)
            }
            // else: destination exists — never overwrite.
        }
    }

    /// Collapse a shared tree to a single real `<account>/<org>` master with every
    /// other org dir symlinked to it. The master is `preferred` (the active
    /// account's org dir) when given — relocated there so the live Claude owns a
    /// real pile — otherwise the real dir with the most files. Returns the master.
    ///
    /// The final pass points every other org entry straight at the master: real
    /// islands (a fresh dir Claude wrote before it was linked) are merged in, and
    /// stale/looping symlinks are re-pointed — so a moved master never leaves a
    /// broken link or a growing symlink chain behind.
    @discardableResult
    private func consolidateOrgDirs(in tree: URL, preferred: URL? = nil) throws -> URL? {
        // Every <account>/<org> entry, real dirs and symlinks alike.
        func orgEntries() throws -> [URL] {
            var out: [URL] = []
            for account in try realSubdirectories(of: tree) {
                for name in (try? fm.contentsOfDirectory(atPath: account.path)) ?? [] {
                    let u = account.appendingPathComponent(name)
                    if isRealDirectory(u) || isSymlink(u) { out.append(u) }
                }
            }
            return out
        }

        let realOrgs = try orgEntries().filter(isRealDirectory).sorted { $0.path < $1.path }
        guard !realOrgs.isEmpty else { return nil }

        // The pile: real dir with the most files (deterministic tie-break by path).
        var pile = realOrgs[0]
        var bestCount = fileCount(in: pile)
        for dir in realOrgs.dropFirst() {
            let count = fileCount(in: dir)
            if count > bestCount { pile = dir; bestCount = count }
        }

        // Master follows the active account: relocate the pile into its org dir,
        // leaving a symlink where the pile used to be so old accounts still resolve.
        // Fold any island already at `preferred` into the pile first, then move the
        // pile wholesale — so none of the pile's files can be lost to a name clash.
        var master = pile
        if let preferred, preferred.path != pile.path {
            if isRealDirectory(preferred) { try merge(contentsOf: preferred, into: pile) }
            if itemExists(preferred) { try DirectoryLink.removeTree(at: preferred) } // island dir or stale symlink
            try fm.createDirectory(at: preferred.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: pile, to: preferred)
            try DirectoryLink.create(at: pile, pointingTo: preferred)
            master = preferred
        }

        // ponytail: rewrites all links every relink (O(accounts)); fine at this scale.
        for entry in try orgEntries() where entry.path != master.path {
            if isRealDirectory(entry) {
                try merge(contentsOf: entry, into: master)
                try DirectoryLink.removeTree(at: entry)
            } else if (try? DirectoryLink.destination(of: entry))?.path == master.path {
                continue // already points straight at the master
            } else {
                try DirectoryLink.remove(at: entry)
            }
            try DirectoryLink.create(at: entry, pointingTo: master)
        }
        return master
    }

    private func realSubdirectories(of url: URL) throws -> [URL] {
        guard isRealDirectory(url) else { return [] }
        return try fm.contentsOfDirectory(atPath: url.path)
            .map { url.appendingPathComponent($0) }
            .filter { isRealDirectory($0) }
    }

    private func fileCount(in dir: URL) -> Int {
        guard let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey]) else { return 0 }
        var count = 0
        for case let file as URL in enumerator
        where (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            count += 1
        }
        return count
    }

    // lstat semantics: attributesOfItem does not traverse the final symlink,
    // so these are safe on broken symlinks and never confuse a link with a dir.
    // The link checks cover Windows junctions, which can read as directories
    // (or not at all, once dangling).
    private func itemType(_ url: URL) -> FileAttributeType? {
        (try? fm.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
    }

    private func itemExists(_ url: URL) -> Bool { itemType(url) != nil || isSymlink(url) }
    private func isSymlink(_ url: URL) -> Bool { DirectoryLink.isLink(url) }
    private func isRealDirectory(_ url: URL) -> Bool { itemType(url) == .typeDirectory && !isSymlink(url) }
}
