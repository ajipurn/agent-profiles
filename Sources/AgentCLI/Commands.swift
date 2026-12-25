import Foundation
import ClaudeProfilesCore
import CodexProfilesCore
import UsageCostCore
import UsageHistoryCore

struct Commands {
    let context: CLI.Context
    let json: Bool

    var claude: ProfileManager { ProfileManager(home: context.home) }
    var claudeCode: CLIProfileManager { CLIProfileManager(home: context.home) }
    var codex: AccountSwitcher { AccountSwitcher(paths: context.codexPaths, clients: NullCodexClients()) }

    // MARK: - status

    func status() throws {
        let now = Date()
        let desktop = claude.activeProfile()
        let provider = desktop.flatMap(claude.thirdPartyProvider(profile:))
        let usage = provider != nil ? nil : desktop.flatMap(claude.usage(profile:)).map { ClaudeUsageReport($0, now: now) }
        try? claude.followInCLI() // a sign-in may have told us the account since the switch
        let follows = claudeCode.followsDesktop
        let code = claudeCode.activeProfile()
        let account = codexAccount()

        if json {
            return emit([
                "claude": ["profile": orNull(desktop), "usage": orNull(usage?.json),
                           "provider": orNull(provider.map(\.jsonID)),
                           "sharedHistory": claude.sharedHistoryEnabled,
                           // master: the list is whole; linked/detached: it needs a relink
                           "sharedHistoryState": sharedHistoryState] as [String: Any],
                // null is the default account, the plain ~/.claude
                "claudeCode": ["profile": orNull(code), "followsDesktop": follows] as [String: Any],
                "codex": ["signedIn": account.signedIn, "account": orNull(account.report?.json)] as [String: Any],
            ] as [String: Any])
        }
        var claudeLine = desktop ?? (claude.profiles().isEmpty ? "not set up" : "no active profile")
        if let provider { claudeLine += ": " + provider.noLimitText } else if let usage { claudeLine += ": " + usage.text(now: now) }
        context.output([
            row(.claude, claudeLine),
            row(.claudeCLI, follows ? "follows Claude Desktop" : code ?? "default"),
            row(.codex, account.text),
        ].joined(separator: "\n"))
    }

    var sharedHistoryState: String {
        switch claude.liveOrgState() {
        case .unknown: "unknown"
        case .master: "master"
        case .linked: "linked"
        case .detached: "detached"
        }
    }

    /// The live Codex login, by the saved account it matches.
    func codexAccount() -> (signedIn: Bool, report: CodexAccountReport?, text: String) {
        guard let live = try? codex.liveState(), let file = live.file else { return (false, nil, "signed out") }
        let profiles = (try? codex.profiles()) ?? []
        if let profile = profiles.first(where: { $0.id == live.matchingProfileID }) {
            let report = CodexAccountReport(profile, active: true)
            return (true, report, report.name)
        }
        return (true, nil, "signed in as \(file.identity?.email ?? "an unsaved account") (not saved)")
    }

    // MARK: - list

    func list(_ only: Provider?) throws {
        let providers = only.map { [$0] } ?? Provider.allCases
        var objects: [String: Any] = [:]
        var sections: [String] = []
        for provider in providers {
            let entries: [ListEntry]
            switch provider {
            case .claude:
                let active = claude.activeProfile()
                entries = claude.ordered(claude.profiles()).map { ListEntry(name: $0, active: $0 == active) }
            case .claudeCLI:
                try? claude.followInCLI()
                let follows = claudeCode.followsDesktop
                let active = claudeCode.activeProfile()
                let isDefault = !follows && active == nil
                let following = claudeCode.isSetUp && claude.activeProfile() != nil
                    ? [ListEntry(name: CLIProfileManager.desktopChoice, active: follows)] : []
                // Default, the plain ~/.claude, is null in JSON.
                entries = following
                    + [ListEntry(name: "default", active: isDefault, json: ["name": NSNull(), "active": isDefault])]
                    + claudeCodeNames().map { ListEntry(name: $0, active: $0 == active) }
            case .codex:
                let activeID = (try? codex.liveState())?.matchingProfileID
                entries = try codexProfiles().map {
                    let report = CodexAccountReport($0, active: $0.id == activeID)
                    return ListEntry(name: report.name, active: report.active, json: report.json)
                }
            }
            objects[provider.jsonKey] = entries.map { $0.json }
            let lines = entries.map { ($0.active ? "* " : "  ") + $0.name }
            sections.append(section(only == nil ? provider.title : nil, lines))
        }
        if json { return emit(only.map { objects[$0.jsonKey]! } ?? objects) }
        context.output(sections.joined(separator: "\n"))
    }

    /// Every name Claude Code can switch to: its own profiles and the Desktop
    /// ones, whose config folder the app makes on first use.
    func claudeCodeNames() -> [String] {
        claude.ordered(Array(Set(claudeCode.profiles()).union(claude.profiles())))
    }

    /// Favorites first, then in the order picked in Settings: the hotkey order.
    func codexProfiles() throws -> [Profile] {
        ProfileList.arranged(try codex.profiles(), query: "", favoritesOnly: false,
                             settings: codex.store.loadSettings(), activeID: nil, usage: [:])
    }

    // MARK: - usage

    /// `allCodex` also fetches every saved Codex account, as the menu does.
    /// `record` appends the readings to the usage history the app keeps, for
    /// a host that has no Mac app recording them (the Windows tray).
    /// `live` asks Anthropic for Claude's numbers where Claude's sign-in allows
    /// (Windows; see ClaudeLiveUsage), and the newer of those and the cached
    /// ones wins; `now` asks again without the usual wait (the Refresh button).
    func usage(_ only: Provider?, allCodex: Bool = false, record: Bool = false,
               live: Bool = false, now askNow: Bool = false) async throws {
        guard only != .claudeCLI else {
            throw CLIError.usage("Claude Code shares its account's usage with Claude Desktop; use usage claude")
        }
        let now = Date()
        var objects: [String: Any] = [:]
        var sections: [String] = []
        var samples: [UsageSample] = []
        if only != .codex {
            let active = claude.activeProfile()
            // A profile on a provider is billed per use: no limits to report.
            var usages = claude.ordered(claude.profiles()).map { name in
                let provider = claude.thirdPartyProvider(profile: name)
                return (name, provider, provider != nil ? nil : claude.usage(profile: name))
            }
            // Nothing set up yet (Windows): the account signed in, under no
            // name, so its limits show as the Mac app's first profile does.
            let unnamed = usages.isEmpty && !claude.signedInDirs().isEmpty
            if unnamed { usages = [("", nil, claude.signedInUsage())] }
            if live {
                let manager = claude
                let fresh = await ClaudeLiveUsage(home: context.home)
                    .usage(profiles: usages.filter { $0.1 == nil }.map(\.0), manager: manager, force: askNow, now: now)
                usages = usages.map { name, provider, cached in
                    guard let answer = fresh[name] else { return (name, provider, cached) }
                    guard let cached else { return (name, provider, answer) }
                    return (name, provider, answer.asOf >= cached.asOf ? answer : cached)
                }
            }
            // The history is kept by profile name, so the unnamed account has none.
            samples += usages.compactMap { name, _, usage in
                name.isEmpty ? nil : usage.map { UsageSample.claude(name, $0) }
            }
            let reports = usages.map { name, provider, usage in (name, provider, usage.map { ClaudeUsageReport($0, now: now) }) }
            objects[Provider.claude.jsonKey] = reports.map { name, provider, usage in
                ["name": name, "active": unnamed || name == active, "usage": orNull(usage?.json),
                 "provider": orNull(provider.map(\.jsonID))] as [String: Any]
            }
            let width = reports.map { $0.0.count }.max() ?? 0
            let lines = reports.map { name, provider, usage in
                name.padding(toLength: width + 2, withPad: " ", startingAt: 0)
                    + (provider?.noLimitText ?? usage?.text(now: now) ?? "no usage seen yet")
            }
            sections.append(section(only == nil ? Provider.claude.title : nil, lines))
        }
        if only != .claude {
            var activeID: UUID?
            var lines: [String] = []
            do {
                let report = try await codexUsage()
                activeID = report.account.flatMap { UUID(uuidString: $0.id) }
                if let activeID { samples.append(.codex(activeID, report.usage)) }
                objects[Provider.codex.jsonKey] = report.json
                lines.append(report.text(now: now))
            } catch CLIError.failed(let message) where only == nil || allCodex {
                // One provider failing leaves the other's numbers standing.
                objects[Provider.codex.jsonKey] = ["error": message]
                lines.append(message)
            }
            if allCodex {
                let saved = await savedCodexUsage(except: activeID)
                samples += saved.compactMap { entry in entry.usage.map { .codex(entry.profile.id, $0) } }
                objects["codexAccounts"] = saved.map(\.json)
                lines += saved.map { $0.text(now: now) }
            }
            sections.append(section(only == nil ? Provider.codex.title : nil, lines))
        }
        if record, !samples.isEmpty {
            await UsageHistory(home: context.home).record(samples)
        }
        if json {
            guard let only else { return emit(objects) }
            // One provider is just its value, except Codex with its saved accounts.
            if only == .codex, allCodex { return emit(objects) }
            return emit(objects[only.jsonKey]!)
        }
        context.output(sections.joined(separator: "\n"))
    }

    /// Saved Codex accounts other than the active one, fetched one after
    /// another; a refreshed token is saved back unless the account changed meanwhile.
    func savedCodexUsage(except activeID: UUID?) async -> [SavedCodexUsage] {
        let switcher = codex
        var results: [SavedCodexUsage] = []
        for profile in (try? codexProfiles()) ?? [] where profile.id != activeID {
            var entry = SavedCodexUsage(profile: profile)
            do {
                let snapshot = try switcher.store.loadSnapshot(profile.id)
                guard snapshot.isChatGPTSession else {
                    entry.error = "Signed in with an API key, which has no usage limits to show"
                    results.append(entry)
                    continue
                }
                let result = try await context.fetchCodexUsage(snapshot)
                if let updated = result.updatedSnapshot {
                    _ = try switcher.applyUsageRefresh(updated, replacing: snapshot, profileID: profile.id)
                }
                entry.usage = result.usage
            } catch {
                entry.error = "Usage could not be loaded: \(error.localizedDescription)"
            }
            results.append(entry)
        }
        return results
    }

    /// Fetched now, the way the app does it: a token refreshed on the way is
    /// saved back unless another switch or login replaced the login meanwhile.
    func codexUsage() async throws -> CodexUsageReport {
        let switcher = codex
        let live = try switcher.liveState()
        guard let file = live.file else { throw CLIError.failed("Codex is signed out") }
        guard file.isChatGPTSession else {
            throw CLIError.failed("Codex is signed in with an API key, which has no usage limits to show")
        }
        let result: UsageFetchResult
        do {
            result = try await context.fetchCodexUsage(file)
        } catch {
            throw CLIError.failed("Codex usage could not be loaded: \(error.localizedDescription)")
        }
        if let updated = result.updatedSnapshot {
            _ = try switcher.applyUsageRefresh(updated, replacing: file, profileID: live.matchingProfileID)
        }
        let profile = try switcher.profiles().first { $0.id == live.matchingProfileID }
        return CodexUsageReport(
            account: profile.map { CodexAccountReport($0, active: true) },
            fallbackName: file.identity?.email ?? "unsaved account",
            usage: result.usage
        )
    }

    // MARK: - cost

    func cost() async {
        let summary = await CostScanner(sources: .standard(home: context.home)).scan()
        let providers = CostProvider.allCases
        if json {
            var object: [String: Any] = ["unpricedModels": summary.unpricedModels.sorted()]
            for period in CostPeriod.allCases {
                var amounts: [String: Any] = ["total": costJSON(summary.total(period))]
                for provider in providers { amounts[provider.rawValue] = costJSON(summary.amount(period, provider)) }
                amounts["models"] = summary.topModels(period).map(modelJSON)
                object[period.rawValue] = amounts
            }
            // The panel's daily chart: the last 30 days, oldest first, every day listed.
            object["days"] = Day.lastDays(30).map { day, _ in
                var entry: [String: Any] = ["date": Self.isoDay(day)]
                var total = CostAmount()
                for provider in providers {
                    let amount = summary.daily[day]?[provider] ?? CostAmount()
                    entry[provider.rawValue] = costJSON(amount)
                    total.dollars += amount.dollars
                    total.tokens += amount.tokens
                }
                entry["total"] = costJSON(total)
                entry["models"] = summary.topModels(on: day, limit: 4).map(modelJSON)
                return entry
            }
            return emit(object)
        }
        func cell(_ text: String) -> String { String(repeating: " ", count: max(0, 11 - text.count)) + text }
        var lines = [String(repeating: " ", count: 10) + (providers.map { cell(Provider.costTitle($0)) } + [cell("Total")]).joined()]
        for period in CostPeriod.allCases {
            let amounts = providers.map { summary.amount(period, $0) } + [summary.total(period)]
            lines.append(period.title.padding(toLength: 10, withPad: " ", startingAt: 0)
                + amounts.map { cell(Self.dollars($0.dollars)) }.joined())
        }
        if !summary.unpricedModels.isEmpty {
            lines.append("Not priced: " + summary.unpricedModels.sorted().joined(separator: ", "))
        }
        lines.append("API list prices for what the local logs show; on a subscription, not a bill.")
        context.output(lines.joined(separator: "\n"))
    }

    func costJSON(_ amount: CostAmount) -> [String: Any] { ["dollars": amount.dollars, "tokens": amount.tokens] }

    func modelJSON(_ line: (CostSummary.ModelKey, CostAmount)) -> [String: Any] {
        let (key, amount) = line
        return ["provider": key.provider.rawValue, "model": key.model, "dollars": amount.dollars, "tokens": amount.tokens]
    }

    /// "2026-12-21" for a yyyymmdd day.
    static func isoDay(_ day: Day) -> String {
        String(format: "%04d-%02d-%02d", day.value / 10_000, day.value / 100 % 100, day.value % 100)
    }

    static func dollars(_ value: Double) -> String { String(format: "$%.2f", value) }

    // MARK: - output

    /// A titled block when several providers are shown; lines alone for one.
    func section(_ title: String?, _ lines: [String]) -> String {
        ((title.map { [$0] } ?? []) + (lines.isEmpty ? ["  (none)"] : lines)).joined(separator: "\n")
    }

    func row(_ provider: Provider, _ text: String) -> String {
        provider.title.padding(toLength: 16, withPad: " ", startingAt: 0) + text
    }

    func emit(_ object: Any) {
        // An object JSON can't hold would raise, not throw; dates are strings by now.
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object,
                                                     options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return context.errorOutput("agent-profiles: could not write JSON") }
        context.output(String(decoding: data, as: UTF8.self))
    }
}

struct ListEntry {
    var name: String
    var active: Bool
    var json: [String: Any]

    init(name: String, active: Bool, json: [String: Any]? = nil) {
        self.name = name
        self.active = active
        self.json = json ?? ["name": name, "active": active]
    }
}

/// JSON has no nil; a missing value is an explicit null.
func orNull(_ value: Any?) -> Any { value ?? NSNull() }

extension Provider {
    var jsonKey: String {
        switch self {
        case .claude: "claude"
        case .claudeCLI: "claudeCode"
        case .codex: "codex"
        }
    }

    static func costTitle(_ provider: CostProvider) -> String {
        switch provider {
        case .claude: "Claude"
        case .codex: "Codex"
        }
    }
}
