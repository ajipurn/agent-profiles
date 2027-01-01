import Foundation
import Testing
import PlatformSupport
@testable import ClaudeProfilesCore

/// Claude Desktop for Windows keeps its HTTP cache in Chromium's SQL backend
/// (`sqldb0`, `sqldb1`, … in Cache_Data). The fixture comes from
/// scripts/make-sql-cache-fixture.py.
final class SQLCacheReaderTests {
    let fm = FileManager.default
    let home: URL
    let org = "b9589ac7-88be-4169-803d-df4e9199cb77"

    init() throws {
        home = fm.temporaryDirectory.appendingPathComponent("sql-cache-tests-\(UUID().uuidString)")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
    }

    deinit {
        try? fm.removeItem(at: home)
    }

    var fixture: URL {
        Bundle.module.resourceURL!.appendingPathComponent("Fixtures/sql-cache")
    }

    /// A profile folder whose Cache/Cache_Data holds the named fixture files.
    func profile(with files: [String]) throws -> URL {
        let cache = home.appendingPathComponent("profile/Cache/Cache_Data")
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        for file in files {
            try fm.copyItem(at: fixture.appendingPathComponent(file), to: cache.appendingPathComponent(file))
        }
        return home.appendingPathComponent("profile")
    }

    func date(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text)!
    }

    @Test(.enabled(if: ReadOnlySQLite.isAvailable))
    func testReadsTheNewestUsageAcrossShardsIncludingTheWAL() throws {
        let dir = try profile(with: ["index", "sqldb0", "sqldb1", "sqldb1-wal"])
        let usage = try #require(UsageReader.usage(inProfileDir: dir))
        // sqldb1's response is newer and lives only in its WAL.
        #expect(usage.orgID == org)
        #expect(usage.fiveHour?.percent == 42.0)
        #expect(usage.sevenDay?.percent == 7.0)
        #expect(usage.asOf == date("2026-12-14T18:32:30Z")) // its `date:` header
        // The files stay as they were: read from a copy, never opened in place.
        let cache = dir.appendingPathComponent("Cache/Cache_Data")
        #expect(!fm.fileExists(atPath: cache.appendingPathComponent("sqldb1-shm").path))
        #expect(try Data(contentsOf: cache.appendingPathComponent("sqldb1-wal"))
            == Data(contentsOf: fixture.appendingPathComponent("sqldb1-wal")))
    }

    @Test(.enabled(if: ReadOnlySQLite.isAvailable))
    func testJoinsBlobsInOrderAndSkipsDoomedEntries() throws {
        let dir = try profile(with: ["index", "sqldb0"])
        let usages = UsageReader.sqlCacheUsages(in: dir.appendingPathComponent("Cache/Cache_Data"))
        // The doomed /usage entry (99 %) and the /settings entry are left out.
        #expect(usages.count == 1)
        let usage = try #require(usages.first)
        #expect(usage.fiveHour?.percent == 13.0)
        #expect(usage.sevenDay?.percent == 20.0)
        #expect(usage.asOf == date("2026-12-13T13:29:00Z"))
        #expect(!usage.spendIncluded) // ?skip_spend=1
    }

    @Test func testShardNames() {
        #expect(UsageReader.isShardName("sqldb0"))
        #expect(UsageReader.isShardName("sqldb12"))
        #expect(!UsageReader.isShardName("sqldb0-wal"))
        #expect(!UsageReader.isShardName("sqldb"))
        #expect(!UsageReader.isShardName("index"))
    }

    @Test func testResponseDateFromHeadAndChromiumTime() {
        var head = Data([0x5C, 0x0D, 0, 0] + [UInt8](repeating: 1, count: 20))
        head.append("HTTP/1.1 200\u{0}Date:Mon, 14 Dec 2026 18:32:30 GMT\u{0}server:cloudflare\u{0}".data(using: .utf8)!)
        #expect(UsageReader.responseDate(inHead: head) == date("2026-12-14T18:32:30Z"))
        #expect(UsageReader.responseDate(inHead: Data("HTTP/1.1 200\u{0}\u{0}".utf8)) == nil)
        #expect(abs(UsageReader.chromiumDate(13_441_642_146_754_024).timeIntervalSince(date("2026-12-13T13:29:06Z"))) < 1)
    }

    @Test func testUsageKeysWithAndWithoutQuery() {
        let base = "1/0/https://claude.ai/api/organizations/\(org)"
        #expect(UsageReader.usageKey(base + "/usage")?.org == org)
        #expect(UsageReader.usageKey(base + "/usage?via=plan&pace=1")?.spendIncluded == true)
        #expect(UsageReader.usageKey(base + "/usage?cedar_ember=1&skip_spend=1")?.spendIncluded == false)
        #expect(UsageReader.usageKey(base + "/usage_history") == nil)
        #expect(UsageReader.usageKey(base + "/settings") == nil)
    }

    @Test func testNoShardsMeansNoSQLUsage() throws {
        let dir = try profile(with: ["index"])
        #expect(UsageReader.sqlCacheUsages(in: dir.appendingPathComponent("Cache/Cache_Data")).isEmpty)
    }
}
