import Foundation
import Testing
import PlatformSupport
@testable import ClaudeProfilesCore

/// Following Claude Desktop: one ~/.claude, one login per account.
final class CLIFollowDesktopTests {
    let fm = FileManager.default
    var home: URL!
    var cli: CLIProfileManager!
    var desktop: ProfileManager!

    let first = "11111111-aaaa-4bbb-8ccc-000000000001"
    let second = "22222222-aaaa-4bbb-8ccc-000000000002"

    init() throws {
        home = fm.temporaryDirectory.appendingPathComponent("claude-follow-tests-\(UUID().uuidString)")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        cli = CLIProfileManager(home: home)
        desktop = ProfileManager(home: home)
    }

    deinit {
        try? fm.removeItem(at: home)
    }

    private var configFile: URL { home.appendingPathComponent(".claude.json") }

    private func writeConfig(account: String?) throws {
        var config: [String: Any] = ["mcpServers": ["docs": ["command": "docs"]], "numStartups": 7]
        if let account { config["oauthAccount"] = ["accountUuid": account, "emailAddress": "\(account.prefix(1))@example.com"] }
        try JSONSerialization.data(withJSONObject: config).write(to: configFile)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configFile.path)
    }

    private func config() throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: configFile)) as? [String: Any])
    }

    private func shownAccount() throws -> String? {
        (try config()["oauthAccount"] as? [String: Any])?["accountUuid"] as? String
    }

    private func makeDesktopProfiles() throws {
        try desktop.migrate(name: "one")
        try desktop.createProfile(name: "two")
        for (name, account) in [("one", first), ("two", second)] {
            let json: [String: Any] = ["oauth:tokenCacheV2": "sealed", "lastKnownAccountUuid": account]
            try JSONSerialization.data(withJSONObject: json)
                .write(to: desktop.profilesDir.appendingPathComponent(name).appendingPathComponent("config.json"))
        }
    }

    @Test func desktopSwitchMovesTheLoginAndKeepsEverythingElse() throws {
        try makeDesktopProfiles()
        try writeConfig(account: first)
        try desktop.startCLIFollowing()
        #expect(cli.followsDesktop && cli.activeProfile() == nil)
        // The account the CLI is signed in to already needs no new login.
        #expect(try followSlot() == "")

        try desktop.switchTo(name: "two")
        #expect(try followSlot() == second)
        #expect(try shownAccount() == nil) // unknown so far: Claude Code asks
        #expect(try config()["numStartups"] as? Int == 7)
        #expect(try config()["mcpServers"] != nil)
        #expect(try fm.attributesOfItem(atPath: configFile.path)[.posixPermissions] as? Int == 0o600)

        // Claude Code signs the second account in and remembers it.
        try writeConfig(account: second)
        try desktop.switchTo(name: "one")
        #expect(try followSlot() == "")
        #expect(try shownAccount() == first)

        try desktop.switchTo(name: "two")
        #expect(try shownAccount() == second)

        // Stopping goes back to the login Claude Code had, details and all.
        try cli.stopFollowingDesktop()
        #expect(!cli.followsDesktop)
        #expect(try shownAccount() == first)
    }

    @Test func pickingAProfileStopsFollowing() throws {
        try makeDesktopProfiles()
        try writeConfig(account: first)
        try desktop.startCLIFollowing()
        try cli.createProfile(name: "work")
        try cli.setActive("work")
        #expect(!cli.followsDesktop && cli.activeProfile() == "work")
    }

    @Test func notFollowingLeavesTheConfigAlone() throws {
        try makeDesktopProfiles()
        try writeConfig(account: first)
        let before = try Data(contentsOf: configFile)
        try desktop.switchTo(name: "two")
        try desktop.followInCLI()
        #expect(try Data(contentsOf: configFile) == before)
        #expect(!cli.followsDesktop)
    }

    @Test func accountIDsThatAreNotIDsAreIgnored() throws {
        try writeConfig(account: first)
        try cli.startFollowingDesktop(accountID: "../../escape")
        #expect(try followSlot() == "")
        #expect(!fm.fileExists(atPath: cli.loginsDir.path))
    }

    // The POSIX shim: Windows runs claude.cmd instead.
    #if !os(Windows)
    /// The real script, with a `claude` that reports what it was given.
    @Test func shimPointsOnlyTheLoginAtTheAccount() throws {
        try makeDesktopProfiles()
        try writeConfig(account: first)
        try cli.installShim()
        try desktop.startCLIFollowing()
        let bin = home.appendingPathComponent("bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let fake = bin.appendingPathComponent("claude")
        try #"#!/bin/sh\#necho "${CLAUDE_CONFIG_DIR:-none}|${CLAUDE_SECURESTORAGE_CONFIG_DIR:-none}""#
            .write(to: fake, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)

        func run(_ extra: [String: String] = [:]) throws -> String {
            let process = Process()
            process.executableURL = cli.shim
            process.environment = ["HOME": home.path,
                                   "PATH": "\(cli.shim.deletingLastPathComponent().path):\(bin.path):/usr/bin:/bin"]
                .merging(extra) { _, new in new }
            let out = Pipe()
            process.standardOutput = out
            try process.run()
            process.waitUntilExit()
            return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        #expect(try run() == "none|none")
        try desktop.switchTo(name: "two")
        let login = cli.loginsDir.appendingPathComponent(second).path
        #expect(try run() == "none|\(login)")
        // An explicit choice wins.
        #expect(try run(["CLAUDE_CONFIG_DIR": "/elsewhere"]) == "/elsewhere|none")
        #expect(try run(["CLAUDE_SECURESTORAGE_CONFIG_DIR": "/own"]) == "none|/own")
    }
    #endif

    #if !os(Windows)
    private var versions: URL { home.appendingPathComponent(".local/share/claude/versions") }

    /// A native install: versions that say who they are, and the link to one.
    private func installNative(_ names: [String], linked: String) throws {
        try fm.createDirectory(at: versions, withIntermediateDirectories: true)
        for name in names {
            try addVersion(name)
        }
        try fm.createDirectory(at: cli.launcher.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: cli.launcher, withDestinationURL: versions.appendingPathComponent(linked))
    }

    private func addVersion(_ name: String) throws {
        let file = versions.appendingPathComponent(name)
        try "#!/bin/sh\necho \"\(name)|${CLAUDE_SECURESTORAGE_CONFIG_DIR:-none}|$*\"\n"
            .write(to: file, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }

    private func linkTarget() -> String? {
        (try? fm.destinationOfSymbolicLink(atPath: cli.launcher.path)).map { URL(fileURLWithPath: $0).lastPathComponent }
    }

    private func output(of executable: URL, _ arguments: [String], path: String) throws -> String {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = ["HOME": home.path, "PATH": path]
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        process.waitUntilExit()
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test func fullPathLauncherFollowsTooAndTheLinkComesBack() throws {
        try makeDesktopProfiles()
        try writeConfig(account: first)
        try installNative(["2.1.9", "2.1.10"], linked: "2.1.10")
        try desktop.startCLIFollowing()
        #expect(linkTarget() == nil)

        try desktop.switchTo(name: "two")
        let login = cli.loginsDir.appendingPathComponent(second).path
        #expect(try output(of: cli.launcher, ["-p", "a b"], path: "/usr/bin:/bin") == "2.1.10|\(login)|-p a b")
        // Updates only add a version; the launcher runs the newest.
        try addVersion("2.1.11")
        #expect(try output(of: cli.launcher, [], path: "/usr/bin:/bin") == "2.1.11|\(login)|")

        try cli.stopFollowingDesktop()
        #expect(linkTarget() == "2.1.11")
    }

    @Test func aLinkPutBackByClaudeIsTakenOverAgain() throws {
        try makeDesktopProfiles()
        try writeConfig(account: first)
        try installNative(["2.1.10"], linked: "2.1.10")
        try desktop.startCLIFollowing()
        try fm.removeItem(at: cli.launcher)
        try fm.createSymbolicLink(at: cli.launcher, withDestinationURL: versions.appendingPathComponent("2.1.10"))
        try desktop.followInCLI()
        #expect(linkTarget() == nil && fm.isExecutableFile(atPath: cli.launcher.path))
    }

    @Test func someoneElsesLauncherStays() throws {
        try makeDesktopProfiles()
        try writeConfig(account: first)
        try fm.createDirectory(at: cli.launcher.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\nexit 0\n".write(to: cli.launcher, atomically: true, encoding: .utf8)
        try desktop.startCLIFollowing()
        try cli.stopFollowingDesktop()
        #expect(try String(contentsOf: cli.launcher, encoding: .utf8) == "#!/bin/sh\nexit 0\n")
    }

    @Test func shimFindsClaudeWithoutItOnPath() throws {
        try installNative(["2.1.10"], linked: "2.1.10")
        try cli.installShim()
        #expect(try output(of: cli.shim, ["x"], path: "/usr/bin:/bin") == "2.1.10|none|x")
    }
    #endif

    private func followSlot() throws -> String {
        try String(contentsOf: cli.cliDir.appendingPathComponent("follow"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Editor extensions

    private var editorSettings: URL {
        PlatformPaths.appData(home: home).appendingPathComponent("Code/User/settings.json")
    }

    private func installEditor(settings: String?, extensionInstalled: Bool = true) throws {
        try fm.createDirectory(at: editorSettings.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let settings { try Data(settings.utf8).write(to: editorSettings) }
        if extensionInstalled {
            try fm.createDirectory(at: home.appendingPathComponent(".vscode/extensions/anthropic.claude-code-2.0.0"),
                                   withIntermediateDirectories: true)
        }
    }

    private func editorText() throws -> String { try String(contentsOf: editorSettings, encoding: .utf8) }

    private func editorVariables() throws -> [String: String] {
        let plain = JSONC.plain([UInt8](try Data(contentsOf: editorSettings)))
        let settings = try #require(try JSONSerialization.jsonObject(with: Data(plain)) as? [String: Any])
        let list = settings["claudeCode.environmentVariables"] as? [[String: String]] ?? []
        return Dictionary(uniqueKeysWithValues: list.map { ($0["name"]!, $0["value"]!) })
    }

    private func login(_ account: String) -> String {
        let folder = cli.loginsDir.appendingPathComponent(account)
        return PlatformPaths.nativePath(folder) ?? folder.path
    }

    @Test func editorExtensionFollowsAndTheRestOfItsSettingsStay() throws {
        try makeDesktopProfiles()
        try writeConfig(account: first)
        let rest = """
            // שלי: "claudeCode.environmentVariables": [] /* */
            "editor.note": "// not a comment, ] } ,",
            "nested": { "claudeCode.environmentVariables": 1 },
        """
        try installEditor(settings: """
        {
        \(rest)
            "claudeCode.environmentVariables": [ { "name": "MINE", "value": "1" }, ],
            "last": true,
        }
        """)
        try desktop.startCLIFollowing()
        #expect(try editorVariables() == ["MINE": "1"])

        try desktop.switchTo(name: "two")
        #expect(try editorVariables() == ["MINE": "1", "CLAUDE_SECURESTORAGE_CONFIG_DIR": login(second)])
        #expect(try editorText().contains(rest))
        #expect(try editorText().contains("\"last\": true,"))

        let written = try editorText()
        try desktop.followInCLI()
        #expect(try editorText() == written)

        try desktop.switchTo(name: "one")
        #expect(try editorVariables() == ["MINE": "1"])
        try desktop.switchTo(name: "two")
        try cli.setActive(nil)
        #expect(try editorVariables() == ["MINE": "1"])
    }

    @Test func editorVariablesWrittenAsAnObjectKeepTheOthers() throws {
        try makeDesktopProfiles()
        try writeConfig(account: first)
        try installEditor(settings: """
        {
            "claudeCode.environmentVariables": {
                "HTTPS_PROXY": "http://127.0.0.1:1",
            },
            "after": 1
        }
        """)
        func variables() throws -> [String: String] {
            let plain = JSONC.plain([UInt8](try Data(contentsOf: editorSettings)))
            let settings = try #require(try JSONSerialization.jsonObject(with: Data(plain)) as? [String: Any])
            return try #require(settings["claudeCode.environmentVariables"] as? [String: String])
        }
        try desktop.startCLIFollowing()
        try desktop.switchTo(name: "two")
        #expect(try variables() == ["HTTPS_PROXY": "http://127.0.0.1:1", "CLAUDE_SECURESTORAGE_CONFIG_DIR": login(second)])
        try cli.setActive(nil)
        #expect(try variables() == ["HTTPS_PROXY": "http://127.0.0.1:1"])
        #expect(try editorText().contains("\"after\": 1"))
    }

    @Test(arguments: ["{}", "", "{\n    \"a\": 1\n}\n"])
    func editorSettingsWithoutTheListGetOne(settings: String) throws {
        try makeDesktopProfiles()
        try writeConfig(account: first)
        try installEditor(settings: settings)
        try desktop.startCLIFollowing()
        #expect(try editorText() == settings)
        try desktop.switchTo(name: "two")
        #expect(try editorVariables() == ["CLAUDE_SECURESTORAGE_CONFIG_DIR": login(second)])
    }

    @Test(arguments: [
        #"{ "claudeCode.environmentVariables": [ { "name": "CLAUDE_CONFIG_DIR", "value": "/mine" } ] }"#,
        #"{ "claudeCode.environmentVariables": [ { "name": "CLAUDE_SECURESTORAGE_CONFIG_DIR", "value": "/mine" } ] }"#,
        #"{ "claudeCode.environmentVariables": "odd" }"#,
        #"{ broken"#,
    ])
    func editorSettingsTheUserDecidedOnStay(settings: String) throws {
        try makeDesktopProfiles()
        try writeConfig(account: first)
        try installEditor(settings: settings)
        try desktop.startCLIFollowing()
        try desktop.switchTo(name: "two")
        #expect(try editorText() == settings)
    }

    @Test func editorWithoutTheExtensionIsLeftAlone() throws {
        try makeDesktopProfiles()
        try writeConfig(account: first)
        try installEditor(settings: "{}", extensionInstalled: false)
        try desktop.startCLIFollowing()
        try desktop.switchTo(name: "two")
        #expect(try editorText() == "{}")
    }
}
