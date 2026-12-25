import Foundation
import PlatformSupport

/// Claude Code (CLI) profiles. Nothing like the Desktop flow: no symlink, no
/// app lifecycle. Each profile is its own CLAUDE_CONFIG_DIR; Claude Code keeps
/// every config dir's login isolated by itself (its Keychain entries are keyed
/// by the dir's path). A tiny `claude` shim on PATH reads the selected profile
/// name from a text file at every launch, so switching = rewriting that file —
/// it applies to `claude` commands started from then on, never to running ones.
public final class CLIProfileManager: Sendable {
    public let home: URL
    private var fm: FileManager { .default }

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home.standardizedFileURL
    }

    // Lives under the `_` prefix so ProfileManager.profiles() never lists it.
    public var cliDir: URL { PlatformPaths.appData(home: home).appendingPathComponent("Claude-Profiles/_cli") }
    public var profilesDir: URL { cliDir.appendingPathComponent("profiles") }
    public var shim: URL { cliDir.appendingPathComponent("bin/claude") }
    /// Windows' shim: a batch file, which cmd, PowerShell and other programs
    /// all find on PATH as `claude`.
    public var windowsShim: URL { cliDir.appendingPathComponent("bin/claude.cmd") }
    public var profileTool: URL { cliDir.appendingPathComponent("bin/claude-profile") }
    private var activeFile: URL { cliDir.appendingPathComponent("active") }

    /// The one line the user adds to ~/.zshrc. Prepending keeps the shim ahead
    /// of the real binary no matter where it is installed.
    public static let pathLine =
        #"export PATH="\#(shellBase)/bin:$PATH""#

    /// Windows: the PowerShell line that puts the shim first on the user's
    /// PATH. Claude Code installs into the user's own folders, which the user
    /// PATH lists, so first there is ahead of it.
    public static let windowsPathLine =
        #"[Environment]::SetEnvironmentVariable('Path', "$env:APPDATA\Claude-Profiles\_cli\bin;" + [Environment]::GetEnvironmentVariable('Path', 'User'), 'User')"#

    /// `_cli` as the scripts spell it, so they follow PlatformPaths too.
    static let shellBase = "$HOME/\(PlatformPaths.appDataRelativePath)/Claude-Profiles/_cli"

    public var isSetUp: Bool {
        #if os(Windows)
        fm.fileExists(atPath: windowsShim.path)
        #else
        fm.isExecutableFile(atPath: shim.path)
        #endif
    }

    /// UI-only flag: hides the Default (~/.claude) row. Nothing about the
    /// default account itself changes — the shim still falls back to it.
    public var defaultHidden: Bool {
        (try? fm.attributesOfItem(atPath: cliDir.appendingPathComponent("hide-default").path)) != nil
    }

    public func setDefaultHidden(_ hidden: Bool) throws {
        let flag = cliDir.appendingPathComponent("hide-default")
        if hidden {
            try fm.createDirectory(at: cliDir, withIntermediateDirectories: true)
            try Data().write(to: flag)
        } else {
            try? fm.removeItem(at: flag)
        }
    }

    public func profiles() -> [String] {
        let names = (try? fm.contentsOfDirectory(atPath: profilesDir.path)) ?? []
        return names
            .filter { !$0.hasPrefix(".") && isDirectory(profilesDir.appendingPathComponent($0)) }
            .sorted()
    }

    /// nil = the default account: plain ~/.claude, untouched by this app.
    /// Also nil while following Claude Desktop, which uses no profile folder.
    public func activeProfile() -> String? {
        guard !followsDesktop, let raw = try? String(contentsOf: activeFile, encoding: .utf8) else { return nil }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return profiles().contains(name) ? name : nil
    }

    /// nil switches back to the default account. Either way the CLI stops
    /// following Claude Desktop.
    public func setActive(_ name: String?) throws {
        if let name, !profiles().contains(name) { throw ProfileError.profileNotFound(name) }
        if followsDesktop { try stopFollowingDesktop() }
        guard let name else {
            try? fm.removeItem(at: activeFile)
            return
        }
        try (name + "\n").write(to: activeFile, atomically: true, encoding: .utf8)
    }

    // MARK: - Following Claude Desktop

    /// The name `switch claude-cli` takes for following Claude Desktop. No
    /// profile can have it: `:` isn't allowed in profile names.
    public static let desktopChoice = ":desktop"

    /// Following Claude Desktop keeps Claude Code on the plain ~/.claude, so
    /// memory, settings and sessions stay one set, and moves only the login:
    /// the shim points CLAUDE_SECURESTORAGE_CONFIG_DIR, which Claude Code
    /// keys its stored login on, at a folder for the account.
    ///
    /// The file is there while following. It names the account's folder under
    /// `logins/`, or is empty for the login Claude Code already had.
    private var followFile: URL { cliDir.appendingPathComponent("follow") }
    /// The account of the login Claude Code had before following began.
    private var ownAccountFile: URL { cliDir.appendingPathComponent("follow-own-account") }
    public var loginsDir: URL { cliDir.appendingPathComponent("logins") }
    /// What Claude Code remembered about each account (`oauthAccount`).
    private var accountsDir: URL { cliDir.appendingPathComponent("accounts") }
    private var configFile: URL { home.appendingPathComponent(".claude.json").resolvingSymlinksInPath() }

    public var followsDesktop: Bool { fm.fileExists(atPath: followFile.path) }

    public func startFollowingDesktop(accountID: String?) throws {
        try fm.createDirectory(at: cliDir, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: ownAccountFile.path) {
            let current = (readConfig()?["oauthAccount"] as? [String: Any])?["accountUuid"] as? String
            try Data((current ?? "").utf8).write(to: ownAccountFile, options: .atomic)
        }
        if !followsDesktop { try Data().write(to: followFile, options: .atomic) }
        if let accountID { try follow(accountID: accountID) }
        try? takeOverLauncher()
        syncEditors()
    }

    public func stopFollowingDesktop() throws {
        guard followsDesktop else { return }
        if let own = ownAccount { try showAccount(own) }
        try fm.removeItem(at: followFile)
        try? restoreLauncher()
        editors.point(at: nil)
    }

    /// Claude Desktop is on this account now. Does nothing unless following,
    /// or when the CLI is on it already.
    public func follow(accountID: String) throws {
        guard followsDesktop, Self.isAccountID(accountID) else { return }
        let slot = accountID == ownAccount ? "" : accountID
        let current = (try? String(contentsOf: followFile, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard slot != current else { return }
        if !slot.isEmpty {
            try fm.createDirectory(at: loginsDir.appendingPathComponent(slot), withIntermediateDirectories: true)
        }
        try showAccount(accountID)
        try Data((slot.isEmpty ? "" : slot + "\n").utf8).write(to: followFile, options: .atomic)
    }

    private var editors: EditorLogin { EditorLogin(home: home, loginsDir: loginsDir) }

    /// Keep the editor extensions on the same login as the shim. Safe to call
    /// often; does nothing unless following.
    public func syncEditors() {
        guard followsDesktop else { return }
        let slot = (try? String(contentsOf: followFile, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        editors.point(at: Self.isAccountID(slot) ? slot : nil)
    }

    private var ownAccount: String? {
        guard let raw = try? String(contentsOf: ownAccountFile, encoding: .utf8) else { return nil }
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.isAccountID(id) ? id : nil
    }

    private static func isAccountID(_ id: String) -> Bool {
        !id.isEmpty && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    private func readConfig() -> [String: Any]? {
        guard let data = try? Data(contentsOf: configFile) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// ~/.claude.json is shared between the logins, and its `oauthAccount` is
    /// what Claude Code shows and sends as the signed-in account. Keep the one
    /// there now, and put back the one kept for `accountID`; with none kept,
    /// Claude Code fills it in again itself.
    private func showAccount(_ accountID: String) throws {
        guard var config = readConfig() else { return }
        let current = config["oauthAccount"] as? [String: Any]
        let currentID = current?["accountUuid"] as? String
        guard currentID != accountID else { return }
        if let current, let currentID, Self.isAccountID(currentID) {
            try fm.createDirectory(at: accountsDir, withIntermediateDirectories: true)
            try writePrivate(current, to: accountsDir.appendingPathComponent(currentID + ".json"))
        }
        let kept = (try? Data(contentsOf: accountsDir.appendingPathComponent(accountID + ".json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        guard current != nil || kept != nil else { return }
        config["oauthAccount"] = kept
        try writePrivate(config, to: configFile)
    }

    /// Readable by this user only, and never half written.
    private func writePrivate(_ object: [String: Any], to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .withoutEscapingSlashes])
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        defer { try? fm.removeItem(at: temporary) }
        guard fm.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        #if os(Windows)
        try data.write(to: url, options: .atomic)
        #else
        guard rename(temporary.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        #endif
    }

    // MARK: - Claude Code's own launcher

    /// Scripts, editors and other agents often run Claude Code by the full path
    /// of its launcher, which no PATH shim sees. So while following, the
    /// launcher is a script of ours too. Claude Code's updater leaves a launcher
    /// it didn't create alone, and keeps adding versions under `versions/`.
    public var launcher: URL { home.appendingPathComponent(".local/bin/claude") }
    private var versionsDir: URL { home.appendingPathComponent(".local/share/claude/versions") }
    private static let launcherMarker = "# Claude Profiles launcher"

    /// Safe to call often. Only the native installer's link into `versions/` is
    /// replaced: anything else at that path is somebody else's and stays.
    /// Windows keeps its launcher, an .exe no script can stand in for.
    public func takeOverLauncher() throws {
        #if !os(Windows)
        guard followsDesktop else { return }
        let script = launcherScript
        if let target = try? fm.destinationOfSymbolicLink(atPath: launcher.path) {
            let resolved = URL(fileURLWithPath: target, relativeTo: launcher.deletingLastPathComponent())
                .resolvingSymlinksInPath()
            guard resolved.deletingLastPathComponent().path == versionsDir.resolvingSymlinksInPath().path else { return }
        } else {
            guard let current = ownLauncher, current != script else { return }
        }
        try replaceLauncher { temporary in
            try Data(script.utf8).write(to: temporary)
            try FilePermissions.set(0o755, at: temporary)
        }
        #endif
    }

    /// Put Claude Code's link back, on the newest version installed.
    public func restoreLauncher() throws {
        #if !os(Windows)
        guard ownLauncher != nil, let newest = newestVersion else { return }
        try replaceLauncher { temporary in
            try fm.createSymbolicLink(atPath: temporary.path, withDestinationPath: newest.path)
        }
        #endif
    }

    #if !os(Windows)
    /// The launcher's text, if it is our script.
    private var ownLauncher: String? {
        guard (try? fm.destinationOfSymbolicLink(atPath: launcher.path)) == nil,
              let handle = try? FileHandle(forReadingFrom: launcher) else { return nil }
        defer { try? handle.close() }
        // Claude Code itself can be at this path, and it is huge.
        guard let head = try? handle.read(upToCount: 8192),
              let text = String(data: head, encoding: .utf8),
              text.contains(Self.launcherMarker) else { return nil }
        return text
    }

    private var newestVersion: URL? {
        let names = (try? fm.contentsOfDirectory(atPath: versionsDir.path)) ?? []
        return names
            .filter { $0.allSatisfy { $0 == "." || ($0.isASCII && $0.isNumber) } && $0.first?.isNumber == true }
            .sorted { $0.compare($1, options: .numeric) == .orderedAscending }
            .last
            .map { versionsDir.appendingPathComponent($0) }
    }

    /// Never leaves the path empty or half written.
    private func replaceLauncher(_ make: (URL) throws -> Void) throws {
        let temporary = launcher.deletingLastPathComponent()
            .appendingPathComponent(".claude.\(UUID().uuidString)")
        defer { try? fm.removeItem(at: temporary) }
        try make(temporary)
        guard rename(temporary.path, launcher.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Paths are written out in full: a caller may have changed HOME.
    private var launcherScript: String {
        func quoted(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }
        return """
        #!/bin/sh
        \(Self.launcherMarker)
        # Claude Code, on the account Claude Desktop is on, for whatever runs it
        # by this path. Turning "same as Claude Desktop" off puts its link back.
        base=\(quoted(cliDir.path))
        versions=\(quoted(versionsDir.path))
        if [ -z "${CLAUDE_CONFIG_DIR:-}" ] && [ -f "$base/follow" ]; then
        \(Self.followScript)
        fi
        newest=$(PATH=/usr/bin:/bin; ls "$versions" 2>/dev/null | grep -E '^[0-9]+([.][0-9]+)*$' |
            sort -t. -k1,1n -k2,2n -k3,3n -k4,4n | tail -n 1)
        if [ -n "$newest" ]; then exec "$versions/$newest" "$@"; fi
        echo "claude (Claude Profiles launcher): no Claude Code version in $versions" >&2
        exit 127

        """
    }
    #endif

    @discardableResult
    public func createProfile(name rawName: String) throws -> String {
        guard let name = ProfileManager.sanitize(rawName) else { throw ProfileError.invalidName }
        let dir = profilesDir.appendingPathComponent(name)
        guard (try? fm.attributesOfItem(atPath: dir.path)) == nil else { throw ProfileError.profileExists(name) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return name
    }

    /// Renaming moves the config dir — and the dir's *path* is what Claude Code
    /// keys its Keychain entry on, so the renamed profile is logged out and asks
    /// to log in again on its next run. Callers must warn the user first.
    @discardableResult
    public func renameProfile(_ name: String, to rawNewName: String) throws -> String {
        guard let newName = ProfileManager.sanitize(rawNewName) else { throw ProfileError.invalidName }
        guard newName != name else { return name }
        let src = profilesDir.appendingPathComponent(name)
        guard isDirectory(src) else { throw ProfileError.profileNotFound(name) }
        let dst = profilesDir.appendingPathComponent(newName)
        guard (try? fm.attributesOfItem(atPath: dst.path)) == nil else { throw ProfileError.profileExists(newName) }
        let wasActive = activeProfile() == name
        try fm.moveItem(at: src, to: dst)
        if wasActive { try setActive(newName) }
        return newName
    }

    /// Deleting removes the profile's data. Its login token stays orphaned in
    /// the user's Keychain — removing that would mean touching Keychain items,
    /// which this app never does.
    public func deleteProfile(name: String) throws {
        let dir = profilesDir.appendingPathComponent(name)
        guard isDirectory(dir) else { throw ProfileError.profileNotFound(name) }
        if activeProfile() == name { try setActive(nil) }
        try fm.removeItem(at: dir)
    }

    /// Idempotent: safe to re-run, always writes the current scripts.
    public func installShim() throws {
        #if os(Windows)
        try installWindowsShim()
        #else
        try fm.createDirectory(at: shim.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: profilesDir, withIntermediateDirectories: true)
        try Self.shimScript.write(to: shim, atomically: true, encoding: .utf8)
        try FilePermissions.set(0o755, at: shim)
        try Self.profileToolScript.write(to: profileTool, atomically: true, encoding: .utf8)
        try FilePermissions.set(0o755, at: profileTool)
        #endif
    }

    /// Writes `claude.cmd`; callable on any system so it can be tested.
    func installWindowsShim() throws {
        try fm.createDirectory(at: windowsShim.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: profilesDir, withIntermediateDirectories: true)
        try Data(Self.windowsShimScript.replacingOccurrences(of: "\n", with: "\r\n").utf8).write(to: windowsShim)
    }

    /// cmd's version of the shim: the profile named in `..\active` becomes
    /// CLAUDE_CONFIG_DIR unless one is set already, then the next `claude` on
    /// PATH that isn't this file runs with every argument. Lines and gotos
    /// rather than blocks: a block expands %vars% before it runs, and delayed
    /// expansion would eat a `!` in the arguments.
    static let windowsShimScript = #"""
        @echo off
        setlocal DisableDelayedExpansion
        set "SHIM_DIR=%~dp0"
        if defined CLAUDE_CONFIG_DIR goto run
        if not exist "%SHIM_DIR%..\follow" goto profile
        if defined CLAUDE_SECURESTORAGE_CONFIG_DIR goto run
        set "SLOT="
        set /p SLOT=<"%SHIM_DIR%..\follow"
        if not defined SLOT goto run
        if not exist "%SHIM_DIR%..\logins\%SLOT%\" goto run
        for %%I in ("%SHIM_DIR%..\logins\%SLOT%") do set "CLAUDE_SECURESTORAGE_CONFIG_DIR=%%~fI"
        goto run
        :profile
        if not exist "%SHIM_DIR%..\active" goto run
        set "ACTIVE="
        set /p ACTIVE=<"%SHIM_DIR%..\active"
        if not defined ACTIVE goto run
        if not exist "%SHIM_DIR%..\profiles\%ACTIVE%\" goto run
        for %%I in ("%SHIM_DIR%..\profiles\%ACTIVE%") do set "CLAUDE_CONFIG_DIR=%%~fI"
        :run
        for /f "delims=" %%C in ('where claude 2^>nul') do if /i not "%%~dpC"=="%SHIM_DIR%" (
          set "TARGET=%%C"
          goto found
        )
        echo claude: no Claude Code found on PATH besides this profile shim 1>&2
        exit /b 9009
        :found
        "%TARGET%" %*
        exit /b %ERRORLEVEL%
        """#

    private func isDirectory(_ url: URL) -> Bool {
        (try? fm.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeDirectory
    }

    /// Point Claude Code's login at the followed account's folder.
    private static let followScript = """
        slot=""
        IFS= read -r slot < "$base/follow" || :
        if [ -z "${CLAUDE_SECURESTORAGE_CONFIG_DIR:-}" ] && [ -n "$slot" ] && [ -d "$base/logins/$slot" ]; then
            CLAUDE_SECURESTORAGE_CONFIG_DIR="$base/logins/$slot"
            export CLAUDE_SECURESTORAGE_CONFIG_DIR
        fi
    """

    static let shimScript = """
    #!/bin/sh
    # Claude Profiles CLI shim — runs `claude` as the profile picked in the
    # menu bar app. An explicit CLAUDE_CONFIG_DIR (env or alias) always wins,
    # and the Default profile leaves everything untouched (plain ~/.claude).
    # Following Claude Desktop keeps ~/.claude and moves only the login.
    base="\(shellBase)"
    if [ -z "${CLAUDE_CONFIG_DIR:-}" ] && [ -f "$base/follow" ]; then
    \(followScript)
    elif [ -z "${CLAUDE_CONFIG_DIR:-}" ] && [ -f "$base/active" ]; then
        IFS= read -r name < "$base/active"
        if [ -n "$name" ] && [ -d "$base/profiles/$name" ]; then
            CLAUDE_CONFIG_DIR="$base/profiles/$name"
            export CLAUDE_CONFIG_DIR
        fi
    fi
    # exec the first `claude` on PATH that is not this shim
    self="$base/bin/claude"
    IFS='
    '
    for real in $(which -a claude 2>/dev/null); do
        if [ "$real" = "$self" ] || [ "$real" -ef "$self" ]; then continue; fi
        exec "$real" "$@"
    done
    # Programs that don't read the shell's startup files may not have it on PATH.
    if [ -x "$HOME/.local/bin/claude" ]; then exec "$HOME/.local/bin/claude" "$@"; fi
    echo "claude (Claude Profiles shim): real claude not found in PATH" >&2
    exit 127
    """

    static let profileToolScript = """
    #!/bin/sh
    # Claude Profiles — switch the profile `claude` uses, from the terminal.
    # Same effect as clicking a terminal icon in the menu bar app: rewrites
    # _cli/active, which the `claude` shim reads at every launch. Applies to
    # claude commands started from now on, never to ones already running.
    base="\(shellBase)"
    if [ -f "$base/follow" ]; then
        case "${1:-}" in
        "") echo "following Claude Desktop" ;;
        *) echo "claude-profile: the CLI follows Claude Desktop; change that in the app" >&2; exit 1 ;;
        esac
        exit 0
    fi
    case "${1:-}" in
    "")
        name=""
        if [ -f "$base/active" ]; then IFS= read -r name < "$base/active"; fi
        if [ -n "$name" ] && [ -d "$base/profiles/$name" ]; then
            echo "$name"
        else
            echo "default"
        fi
        ;;
    # `list`/`help` shadow profiles with those exact names — switch those in the app.
    list|-l|--list)
        echo "default"
        ls "$base/profiles" 2>/dev/null
        ;;
    help|-h|--help)
        echo "usage: claude-profile           show the active CLI profile"
        echo "       claude-profile <name>    switch to <name> (new claude runs only)"
        echo "       claude-profile default   back to the plain ~/.claude account"
        echo "       claude-profile list      list available profiles"
        ;;
    *)
        # A real profile dir wins over the `default` keyword.
        if [ -d "$base/profiles/$1" ]; then
            printf '%s\\n' "$1" > "$base/active"
            echo "CLI profile: $1 — applies to claude commands started from now on"
        elif [ "$1" = "default" ]; then
            rm -f "$base/active"
            echo "CLI profile: default (~/.claude) — applies to claude commands started from now on"
        else
            echo "claude-profile: no profile named '$1'" >&2
            { echo "profiles:"; echo "  default"; ls "$base/profiles" 2>/dev/null | sed 's/^/  /'; } >&2
            exit 1
        fi
        ;;
    esac
    """
}
