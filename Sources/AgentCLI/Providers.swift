import Foundation
import ProvidersCore

/// Usage of the providers beyond Claude and Codex (Gemini, Antigravity,
/// Copilot, …), read the way the app's More Providers do: from the sign-in
/// each provider's own tool keeps, never written back.
extension Commands {
    /// `providers`: every provider and whether it is signed in on this
    /// computer. `providers usage [id …]`: usage of those, or of every
    /// signed-in one, fetched now.
    func providers(_ words: [String]) async throws {
        let environment = ProviderEnvironment(home: context.home)
        let all = ProviderRegistry.all
        switch words.first {
        case nil:
            let rows = all.map { ($0, $0.isSignedIn(in: environment)) }
            if json {
                return emit(rows.map { provider, signedIn in
                    ["id": provider.id, "name": provider.name, "brandHex": provider.brandHex, "signedIn": signedIn,
                     "appBundleIDs": provider.appBundleIDs] as [String: Any]
                })
            }
            let width = all.map(\.id.count).max() ?? 0
            context.output(rows.map { provider, signedIn in
                provider.id.padding(toLength: width + 2, withPad: " ", startingAt: 0)
                    + (signedIn ? "signed in" : "not signed in")
            }.joined(separator: "\n"))
        case "usage":
            let ids = Array(words.dropFirst())
            if let unknown = ids.first(where: { id in !all.contains { $0.id == id } }) {
                throw CLIError.usage("unknown provider \(unknown); use one of " + all.map(\.id).joined(separator: ", "))
            }
            let chosen = ids.isEmpty ? all.filter { $0.isSignedIn(in: environment) } : all.filter { ids.contains($0.id) }
            let reports = await Self.fetch(chosen, in: environment)
            if json { return emit(reports.map(\.json)) }
            context.output(reports.isEmpty ? "No provider is signed in." : reports.map { $0.text(now: Date()) }.joined(separator: "\n"))
        case "status":
            try await statusPages(Array(words.dropFirst()), in: environment)
        case let word?:
            throw CLIError.usage("unknown providers command \(word); use providers, providers usage [id …] or providers status [id …]")
        }
    }

    /// Status pages of Claude and Codex and of the providers that have one.
    static let statusPages: [String: URL] = {
        var pages = ["claude": URL(string: "https://status.claude.com")!, "codex": URL(string: "https://status.openai.com")!]
        for provider in ProviderRegistry.all { pages[provider.id] = provider.statusPageURL }
        return pages
    }()

    /// `providers status [id …]`: open incidents on the status pages of
    /// those providers (Claude and Codex included), or of every one that has
    /// a page. Public Statuspage JSON, no sign-in. Only providers with an
    /// incident are listed; a page that can't be read is left out.
    func statusPages(_ ids: [String], in environment: ProviderEnvironment) async throws {
        if let unknown = ids.first(where: { id in id != "claude" && id != "codex" && !ProviderRegistry.all.contains { $0.id == id } }) {
            throw CLIError.usage("unknown provider \(unknown)")
        }
        let pages = (ids.isEmpty ? Array(Self.statusPages.keys) : ids).compactMap { id in Self.statusPages[id].map { (id, $0) } }
        let session = environment.session
        let found = await withTaskGroup(of: (String, StatusIncident?).self) { group in
            for (id, url) in pages {
                group.addTask { (id, try? await StatusPage.fetch(url, session: session)) }
            }
            var found: [(String, StatusIncident)] = []
            for await (id, incident) in group { if let incident { found.append((id, incident)) } }
            return found.sorted { $0.0 < $1.0 }
        }
        if json {
            return emit(found.map { id, incident in
                ["id": id, "level": incident.level.rawValue, "title": incident.title,
                 "url": incident.pageURL.absoluteString, "major": incident.isMajor] as [String: Any]
            })
        }
        context.output(found.isEmpty ? "No open incidents."
                       : found.map { "\($0.0): \($0.1.title) (\($0.1.level.rawValue))" }.joined(separator: "\n"))
    }

    /// All at once, reported in the order asked for.
    static func fetch(_ providers: [any UsageProvider], in environment: ProviderEnvironment) async -> [ProviderReport] {
        await withTaskGroup(of: (Int, ProviderReport).self) { group in
            for (index, provider) in providers.enumerated() {
                group.addTask {
                    do {
                        return (index, ProviderReport(provider: provider, snapshot: try await provider.fetch(in: environment)))
                    } catch {
                        return (index, ProviderReport(provider: provider, error: error.localizedDescription))
                    }
                }
            }
            var reports: [(Int, ProviderReport)] = []
            for await report in group { reports.append(report) }
            return reports.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }
}

struct ProviderReport {
    var provider: any UsageProvider
    var snapshot: ProviderSnapshot?
    var error: String?

    var json: [String: Any] {
        func window(_ window: ProviderWindow) -> [String: Any] {
            ["title": window.title, "group": orNull(window.group), "usedPercent": window.usedPercent,
             "resetsAt": orNull(window.resetsAt.map(isoDate)), "windowSeconds": orNull(window.windowSeconds)]
        }
        return [
            "id": provider.id,
            "name": provider.name,
            "brandHex": provider.brandHex,
            "account": orNull(snapshot?.account),
            "plan": orNull(snapshot?.plan),
            "windows": snapshot?.windows.map(window) ?? [],
            // The two the menu bar icon shows: top bar, then bottom bar.
            "primary": snapshot?.primaryWindows.map(window) ?? [],
            "details": snapshot?.details.map {
                ["title": $0.title, "value": $0.value, "usedPercent": orNull($0.usedPercent)] as [String: Any]
            } ?? [],
            "fetchedAt": orNull(snapshot.map { isoDate($0.fetchedAt) }),
            "error": orNull(error),
            "dashboardURL": orNull(provider.dashboardURL?.absoluteString),
        ]
    }

    func text(now: Date) -> String {
        var head = provider.name
        if let plan = snapshot?.plan { head += " (\(plan))" }
        if let account = snapshot?.account { head += " " + account }
        guard let snapshot else { return head + ": " + (error ?? "no usage") }
        var lines = [head]
        for window in snapshot.windows {
            let title = window.group.map { "\($0) · \(window.title)" } ?? window.title
            var line = "  \(title): \(Int(window.usedPercent.rounded()))% used"
            if let resetsAt = window.resetsAt, resetsAt > now {
                line += ", resets in \(Self.duration(resetsAt.timeIntervalSince(now)))"
            }
            lines.append(line)
        }
        lines += snapshot.details.map { "  \($0.title): \($0.value)" }
        if let error { lines.append("  " + error) }
        return lines.joined(separator: "\n")
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        if minutes >= 1440 { return "\(minutes / 1440)d \(minutes % 1440 / 60)h" }
        if minutes >= 60 { return "\(minutes / 60)h \(minutes % 60)m" }
        return "\(max(1, minutes))m"
    }
}
