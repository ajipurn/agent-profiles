import Foundation

/// Claude Desktop's own log of the limits it has seen, `plan-usage-history.json`
/// in its data folder. Claude appends a sample each time it checks its limits
/// (at most every 4.5 minutes) and keeps 30 days:
///
///     {"version":2,"samples":[{"t":<ms>,"org":"<uuid>","u":{"sd":100,"fh":12}}]}
///
/// `u` holds utilization percentages under short names (Claude's own map:
/// five_hour fh, seven_day sd, seven_day_opus so, seven_day_sonnet sn, …).
/// Version 1 files had `fh` and `sd` beside `t`, without an org.
///
/// Recent Claude Desktop versions no longer leave every usage response in
/// their HTTP cache, so this log is often newer than the cache: the cached
/// response gives the windows' reset times, the log the latest percentages.
/// Reset times are not in the log; a window whose cached reset has passed by
/// the sample's time keeps its percentage without a reset time.
enum PlanUsageHistory {
    static let fileName = "plan-usage-history.json"

    struct Sample: Equatable {
        let time: Date
        let org: String?
        let values: [String: Double?]
    }

    static func samples(inProfileDir dir: URL) -> [Sample] {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(fileName)) else { return [] }
        return samples(json: data)
    }

    static func samples(json data: Data) -> [Sample] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = object["samples"] as? [Any] else { return [] }
        let version = UsageReader.number(object["version"]) ?? 1
        return raw.compactMap { entry in
            guard let sample = entry as? [String: Any], let millis = UsageReader.number(sample["t"]) else { return nil }
            let fields = version >= 2 ? (sample["u"] as? [String: Any] ?? [:]) : sample.filter { ["fh", "sd"].contains($0.key) }
            var values: [String: Double?] = [:]
            for (key, value) in fields {
                if value is NSNull { values[key] = .some(nil) } else if let number = UsageReader.number(value) { values[key] = number }
            }
            guard !values.isEmpty else { return nil }
            return Sample(time: Date(timeIntervalSince1970: millis / 1000), org: sample["org"] as? String, values: values)
        }
    }

    /// `cached` brought up to the newest sample, when one is newer. Samples
    /// are taken for `cached`'s org, else for `orgIDs`, else any.
    static func merge(_ cached: ProfileUsage?, with samples: [Sample], orgIDs: Set<String>) -> ProfileUsage? {
        let wanted: Set<String> = cached.map { [$0.orgID] } ?? orgIDs
        var pool = wanted.isEmpty ? samples : samples.filter { $0.org.map(wanted.contains) ?? false }
        if pool.isEmpty { pool = samples.filter { $0.org == nil } } // version 1 names no org
        guard let sample = pool.max(by: { $0.time < $1.time }) else { return cached }
        if let cached, sample.time <= cached.asOf { return cached }

        /// A window's new percentage; its cached reset time only while that is still ahead.
        func window(_ key: String, _ old: ProfileUsage.Window?) -> ProfileUsage.Window? {
            guard let value = sample.values[key] else { return old } // not reported: keep what we had
            guard let percent = value else { return nil }             // reported as none
            let reset = old?.resetsAt.flatMap { $0 > sample.time ? $0 : nil }
            return .init(percent: percent, resetsAt: reset)
        }
        let five = window("fh", cached?.fiveHour)
        let seven = window("sd", cached?.sevenDay)
        guard five != nil || seven != nil else { return cached }

        var scoped = cached?.scoped ?? []
        for (key, name) in [("so", "Opus"), ("sn", "Sonnet")] {
            let index = scoped.firstIndex { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            let updated = window(key, index.map { scoped[$0].window })
            switch (index, updated) {
            case let (index?, updated?): scoped[index] = .init(name: scoped[index].name, window: updated)
            case let (index?, nil): scoped.remove(at: index)
            case let (nil, updated?): scoped.append(.init(name: name, window: updated))
            case (nil, nil): break
            }
        }
        return ProfileUsage(fiveHour: five, sevenDay: seven, scoped: scoped, extraUsage: cached?.extraUsage,
                            asOf: sample.time, orgID: sample.org ?? cached?.orgID ?? "",
                            spendIncluded: cached?.spendIncluded ?? true)
    }
}
