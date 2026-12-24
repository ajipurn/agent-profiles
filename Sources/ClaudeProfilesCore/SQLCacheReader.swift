import Foundation
import PlatformSupport

/// Chromium's SQL disk cache, which Claude Desktop for Windows uses since late
/// 2026 in place of the simple cache. `Cache_Data` then holds an `index` file
/// ("SQLCacheWal3") and shards `sqldb0`, `sqldb1`, …, each a SQLite database in
/// WAL mode (verified against real files):
///
///     resources(res_id, last_used, …, doomed, …, cache_key TEXT, head BLOB)
///     blobs(blob_id, res_id, start, end, check_sum, blob BLOB)
///
/// `cache_key` is the same key the simple cache stores; the body is the
/// entry's blobs in `start` order; `head` is the pickled response info, whose
/// raw headers carry the response's `date:`.
///
/// Claude keeps these databases open, so they are never opened in place:
/// a shard that mentions a usage URL is copied, with its WAL, into a private
/// folder, read there, and the copy deleted. Nothing of Claude's is locked or
/// changed. Like the rest of UsageReader, every step fails soft.
extension UsageReader {
    static let sqlShardPrefix = "sqldb"

    /// Usage responses in the SQL cache at `cacheDir`; empty when there is
    /// none, or when this platform has no SQLite.
    static func sqlCacheUsages(in cacheDir: URL) -> [ProfileUsage] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: cacheDir.path) else { return [] }
        let shards = names.filter(isShardName).sorted()
        guard !shards.isEmpty, ReadOnlySQLite.isAvailable else { return [] }

        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-profiles-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        var found: [ProfileUsage] = []
        for shard in shards {
            guard let database = SharedFileRead.data(at: cacheDir.appendingPathComponent(shard)) else { continue }
            let wal = SharedFileRead.data(at: cacheDir.appendingPathComponent(shard + "-wal"))
            // Most shards hold no usage response: skip them without a copy.
            guard mentionsUsage(database) || wal.map(mentionsUsage) == true else { continue }
            do {
                try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
                let copy = scratch.appendingPathComponent(shard)
                try database.write(to: copy)
                if let wal { try wal.write(to: scratch.appendingPathComponent(shard + "-wal")) }
                found += usages(inShardCopy: copy)
            } catch {
                continue
            }
        }
        return found
    }

    /// "sqldb0", "sqldb12" — not "sqldb0-wal" or "sqldb0-journal".
    static func isShardName(_ name: String) -> Bool {
        let number = name.dropFirst(sqlShardPrefix.count)
        return name.hasPrefix(sqlShardPrefix) && !number.isEmpty && number.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static let usageNeedle = Array("/usage".utf8)

    static func mentionsUsage(_ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return false }
            return ByteSearch.find(usageNeedle, in: base, count: raw.count) != nil
        }
    }

    /// The usage responses in one shard, read from a private copy.
    static func usages(inShardCopy copy: URL) -> [ProfileUsage] {
        guard let path = PlatformPaths.nativePath(copy), let db = ReadOnlySQLite(path: path, privateCopy: true) else {
            return []
        }
        struct Resource {
            var key: String
            var lastUsed: Int64
            var head: Data
            var body = Data()
        }
        var resources: [Int64: Resource] = [:]
        var order: [Int64] = []
        let query = """
            SELECT r.res_id, r.last_used, r.cache_key, r.head, b.blob
            FROM resources r JOIN blobs b ON b.res_id = r.res_id
            WHERE r.doomed = 0 AND r.cache_key LIKE '%/api/organizations/%/usage%'
            ORDER BY r.res_id, b.start
            """
        let complete = db.rows(query) { row in
            let id = row.int64(0)
            if resources[id] == nil {
                guard let key = row.text(2) else { return true }
                resources[id] = Resource(key: key, lastUsed: row.int64(1), head: row.blob(3))
                order.append(id)
            }
            // A usage response is a few KB; past the cap it is skipped below.
            if let size = resources[id]?.body.count, size <= maxEntrySize {
                resources[id]?.body.append(row.blob(4))
            }
            return true
        }
        guard complete else { return [] }

        return order.compactMap { id -> ProfileUsage? in
            guard let resource = resources[id], resource.body.count <= maxEntrySize,
                  let key = usageKey(resource.key) else { return nil }
            let asOf = responseDate(inHead: resource.head) ?? chromiumDate(resource.lastUsed)
            return decode(body: resource.body, orgID: key.org, asOf: asOf, spendIncluded: key.spendIncluded)
        }
    }

    /// The `date:` header in a pickled response head: the raw headers are
    /// NUL-separated ("HTTP/1.1 200\0date:Sun, 13 Dec 2026 13:29:00 GMT\0…").
    static func responseDate(inHead head: Data) -> Date? {
        let bytes = [UInt8](head)
        let name = Array("date:".utf8)
        var index = 0
        while index + name.count < bytes.count {
            if index > 0, bytes[index - 1] == 0,
               zip(bytes[index ..< index + name.count], name).allSatisfy({ $0 | 0x20 == $1 }) {
                let start = index + name.count
                let end = bytes[start...].firstIndex(of: 0) ?? bytes.count
                let value = String(decoding: bytes[start ..< end], as: UTF8.self).trimmingCharacters(in: .whitespaces)
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = TimeZone(identifier: "GMT")
                formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
                return formatter.date(from: value)
            }
            index += 1
        }
        return nil
    }

    /// Chromium's internal time: microseconds since 1601-01-01 UTC.
    static func chromiumDate(_ microseconds: Int64) -> Date {
        Date(timeIntervalSince1970: Double(microseconds) / 1_000_000 - 11_644_473_600)
    }
}
