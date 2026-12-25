import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import ClaudeProfilesCore
import PlatformSupport

/// `usage --live`: each Claude Desktop profile's usage asked for now, with
/// Claude's own sign-in, as the Mac app's ClaudeLiveUsage does. Recent Claude
/// Desktop versions save the numbers on disk only when they show them, so the
/// cache alone falls hours behind.
///
/// The engine runs once per call, so the waits between asks and the last
/// answer are kept in `<app data>/AgentProfiles/claude-live-usage.json`: the
/// usage numbers only, never a token. A token is opened in memory for the one
/// request to Anthropic's own usage endpoint, and is never refreshed, written
/// back or saved. Windows only: elsewhere the Mac app asks for itself.
struct ClaudeLiveUsage {
    /// Between two asks for one profile; the tray reads usage every two minutes.
    static let interval: TimeInterval = 110
    static let retryAfterFailure: TimeInterval = 300
    static let retryAfterRateLimit: TimeInterval = 900

    struct Entry: Codable, Equatable {
        var nextAsk: Date
        /// The last good answer, as the endpoint sent it.
        var body: String?
        var orgID: String?
        var asOf: Date?
    }

    let file: URL

    init(home: URL) {
        file = PlatformPaths.appData(home: home).appendingPathComponent("AgentProfiles/claude-live-usage.json")
    }

    /// Whether to ask now. `force` (the Refresh button) skips the wait between
    /// asks, not the longer waits after a failure or a rate limit.
    static func due(_ entry: Entry?, now: Date, force: Bool) -> Bool {
        guard let next = entry?.nextAsk, next > now else { return true }
        return force && next.timeIntervalSince(now) <= interval
    }

    /// The last good answer, decoded again.
    static func stored(_ entry: Entry?) -> ProfileUsage? {
        guard let entry, let body = entry.body.flatMap({ Data(base64Encoded: $0) }),
              let orgID = entry.orgID, let asOf = entry.asOf
        else { return nil }
        return DesktopLogin.usage(fromResponse: body, orgID: orgID, asOf: asOf)
    }

    /// The live numbers of each named profile that has some, asking those that are due.
    /// The empty name is the account signed in before any profile is set up.
    func usage(profiles: [String], manager: ProfileManager, force: Bool, now: Date = Date()) async -> [String: ProfileUsage] {
        #if os(Windows)
        var state = load().filter { profiles.contains($0.key) }
        let session = URLSession(configuration: Self.configuration)
        for name in profiles where Self.due(state[name], now: now, force: force) {
            state[name] = await ask(name, manager: manager, previous: state[name], session: session, now: now)
        }
        save(state)
        return state.compactMapValues(Self.stored)
        #else
        return [:]
        #endif
    }

    static var configuration: URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 20
        return config
    }

    private func ask(_ name: String, manager: ProfileManager, previous: Entry?, session: URLSession,
                     now: Date) async -> Entry {
        var entry = previous ?? Entry(nextAsk: now)
        entry.nextAsk = now.addingTimeInterval(Self.retryAfterFailure)
        let source = name.isEmpty
            ? manager.signedInLogin()
            : manager.desktopLogin(profile: name).map {
                (dir: manager.profilesDir.appendingPathComponent(name), sealed: $0.sealed, orgIDs: $0.orgIDs)
            }
        guard let login = source,
              let key = DesktopLogin.windowsKey(inProfileDir: login.dir),
              let opened = DesktopLogin.decrypt(login.sealed.tokenCache, windowsKey: key),
              let token = DesktopLogin.best(DesktopLogin.tokens(decrypted: opened), accountID: login.sealed.accountID,
                                            orgIDs: login.orgIDs, now: now),
              let request = DesktopLogin.usageRequest(for: token)
        else { return entry }
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let answeredAt = Date()
            if status == 200, DesktopLogin.usage(fromResponse: data, orgID: token.orgID, asOf: answeredAt) != nil {
                entry.body = data.base64EncodedString()
                entry.orgID = token.orgID
                entry.asOf = answeredAt
                entry.nextAsk = now.addingTimeInterval(Self.interval)
            } else if status == 429 {
                entry.nextAsk = now.addingTimeInterval(Self.retryAfterRateLimit)
            }
        } catch {
            // Offline or timed out: the failure wait set above.
        }
        return entry
    }

    func load() -> [String: Entry] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return (try? decoder.decode([String: Entry].self, from: data)) ?? [:]
    }

    func save(_ state: [String: Entry]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(state) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
