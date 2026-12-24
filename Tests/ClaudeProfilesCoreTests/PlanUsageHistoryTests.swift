import Foundation
import Testing
@testable import ClaudeProfilesCore

/// Claude Desktop's own usage log, plan-usage-history.json, keeps the numbers
/// up to date when its HTTP cache no longer does.
final class PlanUsageHistoryTests {
    let org = "b9589ac7-88be-4169-803d-df4e9199cb77"
    let otherOrg = "1d97db2f-3b3c-4d9c-bbd4-85bc56a22df8"

    func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
    func millis(_ text: String) -> Int { Int(date(text).timeIntervalSince1970 * 1000) }

    /// What the cache last held: weekly 2 %, resetting on the 21st, and a Fable window.
    var cached: ProfileUsage {
        ProfileUsage(fiveHour: nil,
                     sevenDay: .init(percent: 2, resetsAt: date("2026-12-21T13:00:00Z")),
                     scoped: [.init(name: "Fable", window: .init(percent: 0, resetsAt: date("2026-12-21T13:00:00Z")))],
                     asOf: date("2026-12-14T18:32:30Z"), orgID: org)
    }

    func log(_ samples: String) -> [PlanUsageHistory.Sample] {
        PlanUsageHistory.samples(json: Data(#"{"version":2,"samples":[\#(samples)]}"#.utf8))
    }

    @Test func testNewerSampleUpdatesPercentAndKeepsResetStillAhead() throws {
        let samples = log("""
            {"t":\(millis("2026-12-13T15:23:34Z")),"org":"\(org)","u":{"sd":92}},
            {"t":\(millis("2026-12-20T18:10:33Z")),"org":"\(org)","u":{"sd":100}},
            {"t":\(millis("2026-12-20T19:00:00Z")),"org":"\(otherOrg)","u":{"sd":5}}
            """)
        let usage = try #require(PlanUsageHistory.merge(cached, with: samples, orgIDs: []))
        #expect(usage.sevenDay?.percent == 100)
        #expect(usage.sevenDay?.resetsAt == date("2026-12-21T13:00:00Z"))
        #expect(usage.asOf == date("2026-12-20T18:10:33Z"))
        #expect(usage.orgID == org)
        #expect(usage.fiveHour == nil)
        #expect(usage.scoped.map(\.name) == ["Fable"]) // the log doesn't cover it: kept
    }

    @Test func testOlderSamplesLeaveTheCacheAlone() {
        let samples = log(#"{"t":\#(millis("2026-12-13T15:23:34Z")),"org":"\#(org)","u":{"sd":92}}"#)
        #expect(PlanUsageHistory.merge(cached, with: samples, orgIDs: []) == cached)
    }

    @Test func testResetPassedByTheSampleDropsTheResetTime() throws {
        let samples = log(#"{"t":\#(millis("2026-12-22T09:00:00Z")),"org":"\#(org)","u":{"sd":4,"fh":30,"sn":7}}"#)
        let usage = try #require(PlanUsageHistory.merge(cached, with: samples, orgIDs: []))
        #expect(usage.sevenDay == .init(percent: 4, resetsAt: nil))
        #expect(usage.fiveHour == .init(percent: 30, resetsAt: nil))
        #expect(usage.scoped.first { $0.name == "Sonnet" }?.window.percent == 7)
    }

    @Test func testLogAloneGivesUsageForTheProfilesOrg() throws {
        let samples = log("""
            {"t":\(millis("2026-12-20T18:10:33Z")),"org":"\(otherOrg)","u":{"sd":5}},
            {"t":\(millis("2026-12-20T18:00:00Z")),"org":"\(org)","u":{"sd":100,"fh":null}}
            """)
        let usage = try #require(PlanUsageHistory.merge(nil, with: samples, orgIDs: [org]))
        #expect(usage.sevenDay?.percent == 100)
        #expect(usage.fiveHour == nil)
        #expect(usage.orgID == org)
        // Another org's log is not this profile's usage.
        #expect(PlanUsageHistory.merge(nil, with: samples, orgIDs: ["00000000-0000-0000-0000-000000000000"]) == nil)
    }

    @Test func testVersionOneFile() throws {
        let data = Data(#"{"version":1,"samples":[{"t":1797790233054,"fh":10,"sd":null}]}"#.utf8)
        let samples = PlanUsageHistory.samples(json: data)
        #expect(samples.count == 1)
        let usage = try #require(PlanUsageHistory.merge(nil, with: samples, orgIDs: [org]))
        #expect(usage.fiveHour?.percent == 10)
        #expect(usage.sevenDay == nil)
    }

    @Test func testGarbageIsNoHistory() {
        #expect(PlanUsageHistory.samples(json: Data("not json".utf8)).isEmpty)
        #expect(PlanUsageHistory.samples(json: Data(#"{"version":2,"samples":[{"t":"x"},{"t":1,"u":{}}]}"#.utf8)).isEmpty)
    }
}
