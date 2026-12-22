import Foundation
import Testing
import PlatformSupport
@testable import ClaudeProfilesCore

#if os(Windows)
/// Claude Desktop for Windows (MSIX, late 2026) runs from
/// %LOCALAPPDATA%\Claude-Data\<package family>. Profiles live beside it,
/// and that folder becomes the link to the active one, as on macOS.
final class ClaudeDataLayoutTests {
    let fm = FileManager.default
    let home: URL
    let pm: ProfileManager

    init() throws {
        home = fm.temporaryDirectory.appendingPathComponent("claude-data-layout-\(UUID().uuidString)")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        pm = ProfileManager(home: home)
    }

    deinit {
        try? fm.removeItem(at: home)
    }

    var dataRoot: URL { home.appendingPathComponent("AppData/Local/Claude-Data") }
    var dataFolder: URL { dataRoot.appendingPathComponent("claude_pzs8sxrjxfjjc") }

    func write(_ text: String, to url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
    func samePath(_ a: URL, _ b: URL) -> Bool {
        a.standardizedFileURL.path.lowercased() == b.standardizedFileURL.path.lowercased()
    }

    @Test func testWithoutClaudeDataTheOldPlacesStay() {
        #expect(samePath(pm.claudeDir, home.appendingPathComponent("AppData/Roaming/Claude")))
        #expect(samePath(pm.profilesDir, home.appendingPathComponent("AppData/Roaming/Claude-Profiles")))
    }

    @Test func testClaudeDataHoldsTheLinkAndTheProfiles() throws {
        try write("x", to: dataFolder.appendingPathComponent("config.json"))
        try write("readme", to: dataRoot.appendingPathComponent("README.txt"))
        #expect(samePath(pm.claudeDir, dataFolder))
        #expect(samePath(pm.profilesDir, dataRoot.appendingPathComponent("Claude-Profiles")))
    }

    @Test func testDataFolderNameFollowsThePackageFamily() throws {
        try fm.createDirectory(at: dataRoot.appendingPathComponent("Claude-Profiles"), withIntermediateDirectories: true)
        #expect(ProfileManager.dataFolderName(in: dataRoot) == "claude_pzs8sxrjxfjjc") // nothing there yet
        try fm.createDirectory(at: dataRoot.appendingPathComponent("AnthropicPBC.Claude_fnn82j28hfe8t"),
                               withIntermediateDirectories: true)
        #expect(ProfileManager.dataFolderName(in: dataRoot) == "anthropicpbc.claude_fnn82j28hfe8t")
        #expect(ProfileManager.isFamilyName("claudenestbeta_pzs8sxrjxfjjc"))
        #expect(!ProfileManager.isFamilyName("claude-profiles"))
        #expect(!ProfileManager.isFamilyName("_shared-sessions"))
    }

    @Test func testSetupMovesClaudesFolderIntoAProfileAndLinksIt() throws {
        try write("signed in", to: dataFolder.appendingPathComponent("config.json"))
        try pm.migrate(name: "main")

        #expect(DirectoryLink.isLink(dataFolder))
        #expect(pm.activeProfile() == "main")
        #expect(read(pm.profilesDir.appendingPathComponent("main/config.json")) == "signed in")
        // Claude reads through the link.
        #expect(read(dataFolder.appendingPathComponent("config.json")) == "signed in")
    }

    @Test func testSwitchingRepointsClaudesFolder() throws {
        try write("first", to: dataFolder.appendingPathComponent("config.json"))
        try pm.migrate(name: "main")
        try pm.createProfile(name: "work")
        try pm.switchTo(name: "work")

        #expect(pm.activeProfile() == "work")
        #expect(read(dataFolder.appendingPathComponent("config.json")) == nil) // a fresh sign-in
        try write("second", to: dataFolder.appendingPathComponent("config.json"))
        #expect(read(pm.profilesDir.appendingPathComponent("work/config.json")) == "second")

        try pm.switchTo(name: "main")
        #expect(read(dataFolder.appendingPathComponent("config.json")) == "first")
    }

    @Test func testSetupDropsTheEmptyLinkOfTheOldLayout() throws {
        let legacyProfile = home.appendingPathComponent("AppData/Roaming/Claude-Profiles/main")
        let legacyLink = home.appendingPathComponent("AppData/Roaming/Claude")
        try fm.createDirectory(at: legacyProfile, withIntermediateDirectories: true)
        try DirectoryLink.create(at: legacyLink, pointingTo: legacyProfile)
        let cli = home.appendingPathComponent("AppData/Roaming/Claude-Profiles/_cli/profiles/main")
        try fm.createDirectory(at: cli, withIntermediateDirectories: true)
        try write("x", to: dataFolder.appendingPathComponent("config.json"))

        try pm.migrate(name: "main")

        #expect(!DirectoryLink.isLink(legacyLink))
        #expect(!fm.fileExists(atPath: legacyLink.path))
        #expect(!fm.fileExists(atPath: legacyProfile.path))
        #expect(fm.fileExists(atPath: cli.path)) // Claude Code profiles stay where they are
    }

    @Test func testSetupKeepsAnOldProfileThatHasData() throws {
        let legacyProfile = home.appendingPathComponent("AppData/Roaming/Claude-Profiles/main")
        let legacyLink = home.appendingPathComponent("AppData/Roaming/Claude")
        try write("old", to: legacyProfile.appendingPathComponent("config.json"))
        try DirectoryLink.create(at: legacyLink, pointingTo: legacyProfile)
        try write("x", to: dataFolder.appendingPathComponent("config.json"))

        try pm.migrate(name: "main")

        #expect(!DirectoryLink.isLink(legacyLink))
        #expect(read(legacyProfile.appendingPathComponent("config.json")) == "old")
    }

    @Test func testSharedHistoryJoinsBothAccountsSessions() throws {
        let a1 = "11111111-1111-4111-8111-111111111111", o1 = "22222222-2222-4222-8222-222222222222"
        let a2 = "33333333-3333-4333-8333-333333333333", o2 = "44444444-4444-4444-8444-444444444444"
        func login(_ dir: URL, account: String, org: String) throws {
            try write(#"{"ownerAccountId":"\#(account)"}"#, to: dir.appendingPathComponent("cowork-enabled-cli-ops.json"))
            try write(#"{"dxt:allowlistLastUpdated:\#(org)":"2026-12-20T18:00:00.000Z"}"#,
                      to: dir.appendingPathComponent("config.json"))
        }
        try login(dataFolder, account: a1, org: o1)
        try write("s1", to: dataFolder.appendingPathComponent("claude-code-sessions/\(a1)/\(o1)/local_1.json"))
        try pm.migrate(name: "main")
        try pm.createProfile(name: "work")
        try pm.switchTo(name: "work")
        try login(dataFolder, account: a2, org: o2)
        try write("s2", to: dataFolder.appendingPathComponent("claude-code-sessions/\(a2)/\(o2)/local_2.json"))

        try pm.enableSharedHistory(promoteActive: true)

        // The account in use owns the real list, and sees both sessions.
        let live = dataFolder.appendingPathComponent("claude-code-sessions/\(a2)/\(o2)")
        #expect(read(live.appendingPathComponent("local_1.json")) == "s1")
        #expect(read(live.appendingPathComponent("local_2.json")) == "s2")
        #expect(pm.liveOrgState() == .master)

        try pm.switchTo(name: "main")
        try pm.enableSharedHistory(promoteActive: true)
        let other = dataFolder.appendingPathComponent("claude-code-sessions/\(a1)/\(o1)")
        #expect(!DirectoryLink.isLink(other))
        #expect(read(other.appendingPathComponent("local_2.json")) == "s2")
        #expect(pm.liveOrgState() == .master)
    }
}
#endif
