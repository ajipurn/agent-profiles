import Foundation
import CodexProfilesCore

/// `agent-profiles`: the app's state, and its switches, from a terminal
/// (Raycast, Alfred, tmux, Claude Code's status line), and the engine of the
/// Windows tray. Reading comes straight from the files the app keeps. On macOS
/// switching is handed to the app through its URL scheme, so Claude or ChatGPT
/// quits and relaunches exactly as it does from the menu; the command waits
/// until the switch shows on disk. Elsewhere the command switches by itself.
public enum CLI {
    /// Everything the commands reach outside themselves, so tests can stand in.
    public struct Context: Sendable {
        public var home: URL
        public var codexPaths: CodexPaths
        /// Hands a switch to the app; nil where there is no Mac app (Windows, Linux).
        public var openInApp: (@Sendable (URL) throws -> Void)?
        /// Quits and restarts Claude Desktop when the command switches it by
        /// itself (no Mac app); nil where that isn't supported.
        public var claudeDesktop: (any DesktopAppControl)?
        public var fetchCodexUsage: @Sendable (AuthSnapshot) async throws -> UsageFetchResult
        public var output: @Sendable (String) -> Void
        public var errorOutput: @Sendable (String) -> Void
        /// Switching Claude Desktop waits for Claude to quit, up to about 11 s.
        public var switchTimeout: TimeInterval = 30
        public var pollInterval: TimeInterval = 0.25

        public init(
            home: URL,
            codexPaths: CodexPaths,
            openInApp: (@Sendable (URL) throws -> Void)?,
            fetchCodexUsage: @escaping @Sendable (AuthSnapshot) async throws -> UsageFetchResult,
            output: @escaping @Sendable (String) -> Void,
            errorOutput: @escaping @Sendable (String) -> Void
        ) {
            self.home = home
            self.codexPaths = codexPaths
            self.openInApp = openInApp
            self.fetchCodexUsage = fetchCodexUsage
            self.output = output
            self.errorOutput = errorOutput
        }

        public static func live() -> Context {
            let client = CodexUsageClient()
            #if os(macOS)
            let openInApp: (@Sendable (URL) throws -> Void)? = { url in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                process.arguments = ["-g", url.absoluteString] // -g: the frontmost app stays in front
                try process.run()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else {
                    throw CLIError.failed("Agent Profiles could not be reached; is it installed?")
                }
            }
            #else
            let openInApp: (@Sendable (URL) throws -> Void)? = nil
            #endif
            var context = Context(
                home: FileManager.default.homeDirectoryForCurrentUser,
                codexPaths: .default(),
                openInApp: openInApp,
                fetchCodexUsage: { try await client.fetch(snapshot: $0) },
                output: { print($0) },
                errorOutput: { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
            )
            #if os(Windows)
            context.claudeDesktop = WindowsClaudeDesktop()
            #endif
            return context
        }
    }

    /// 0 when done, 1 when it failed, 2 when the command line was wrong.
    public static func run(_ arguments: [String], context: Context) async -> Int32 {
        var words: [String] = []
        var json = false, wait = true, help = false, positionalOnly = false, allCodex = false, record = false
        var live = false, askNow = false
        var days: Int?
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            if positionalOnly || !argument.hasPrefix("-") || argument == "-" {
                words.append(argument)
                continue
            }
            switch argument {
            case "--json": json = true
            case "--no-wait": wait = false
            case "--all-codex": allCodex = true
            case "--record": record = true
            case "--live": live = true
            case "--now": askNow = true
            case "-h", "--help": help = true
            case "--": positionalOnly = true // names that start with a dash come after it
            // Anything but a number in range is caught below.
            case "--days": days = rest.popFirst().flatMap { Int($0) } ?? 0
            case _ where argument.hasPrefix("--days="): days = Int(argument.dropFirst("--days=".count)) ?? 0
            default: return fail(.usage("unknown option \(argument)"), context, json: json)
            }
        }
        if help || words.first == "help" {
            context.output(usage)
            return 0
        }
        if words.isEmpty { words = ["status"] }
        if let days {
            guard words[0] == "history" else { return fail(.usage("--days only goes with history"), context, json: json) }
            guard Commands.historyDays.contains(days) else {
                return fail(.usage("--days takes a number of days from 1 to \(Commands.historyDays.upperBound)"), context,
                            json: json)
            }
        }
        if (allCodex || record || live || askNow), words[0] != "usage" {
            return fail(.usage("--all-codex, --record, --live and --now only go with usage"), context, json: json)
        }
        if askNow, !live { return fail(.usage("--now goes with --live"), context, json: json) }

        let commands = Commands(context: context, json: json)
        do {
            switch (words[0], words.count) {
            case ("status", 1): try commands.status()
            case ("list", 1...2): try commands.list(try words.dropFirst().first.map(provider))
            case ("usage", 1...2):
                try await commands.usage(try words.dropFirst().first.map(provider), allCodex: allCodex, record: record,
                                         live: live, now: askNow)
            case ("providers", _): try await commands.providers(Array(words.dropFirst()))
            case ("setup", 2...3): try await commands.setup(try provider(words[1]), name: words.dropFirst(2).first)
            case ("new", 3): try commands.newProfile(try provider(words[1]), name: words[2])
            case ("save", 3): try commands.save(try provider(words[1]), name: words[2])
            case ("login", 2...3):
                guard try provider(words[1]) == .codex else { throw CLIError.usage("only codex signs in here: login codex [name]") }
                try await commands.loginCodex(name: words.dropFirst(2).first)
            case ("shared-history", 2): try await commands.sharedHistory(words[1])
            case ("shared-history", _): throw CLIError.usage("shared-history takes on, off or relink")
            case ("setup", _), ("new", _), ("save", _):
                throw CLIError.usage("\(words[0]) takes a provider and a name, e.g. \(words[0]) claude work")
            case ("cost", 1): await commands.cost()
            case ("history", 1...2): try await commands.history(try words.dropFirst().first.map(provider), days: days ?? 7)
            case ("switch", 3): try await commands.switchTo(try provider(words[1]), name: words[2], wait: wait)
            case ("switch", _): throw CLIError.usage("switch takes a provider and a name, e.g. switch claude work")
            case (let command, _) where ["status", "list", "usage", "cost", "history"].contains(command):
                throw CLIError.usage("too many arguments for \(command)")
            case (let command, _): throw CLIError.usage("unknown command \(command)")
            }
            return 0
        } catch let error as CLIError {
            return fail(error, context, json: json)
        } catch {
            return fail(.failed(error.localizedDescription), context, json: json)
        }
    }

    static func provider(_ word: String) throws -> Provider {
        guard let provider = Provider(rawValue: word) else {
            throw CLIError.usage("unknown provider \(word); use claude, claude-cli or codex")
        }
        return provider
    }

    /// With --json the error is also an object on stdout, `{"error": "…"}`,
    /// so a program reading the output always gets JSON.
    static func fail(_ error: CLIError, _ context: Context, json: Bool = false) -> Int32 {
        let (message, code): (String, Int32) = switch error {
        case .usage(let message): (message, 2)
        case .failed(let message): (message, 1)
        }
        if json, let data = try? JSONSerialization.data(withJSONObject: ["error": message], options: [.sortedKeys]) {
            context.output(String(decoding: data, as: UTF8.self))
        }
        context.errorOutput("agent-profiles: \(message)" + (code == 2 ? "\nRun agent-profiles help for the commands." : ""))
        return code
    }

    static let usage = """
    usage: agent-profiles [command] [--json]

      status                    the active Claude Desktop profile and its usage, the
                                Claude Code profile and the Codex account (default)
      list [claude|claude-cli|codex]
                                profiles and accounts; * marks the active ones
      usage [claude|codex] [--all-codex] [--record] [--live [--now]]
                                Claude Desktop usage as Claude last saw it, and the
                                active Codex account's usage, fetched now;
                                --all-codex also fetches every saved Codex account,
                                --record adds the readings to the usage history,
                                --live asks Anthropic for Claude's numbers with
                                Claude's own sign-in (Windows; at most every two
                                minutes a profile, --now skips that wait)
      providers [usage [id …]]  the other providers (Gemini, Antigravity, Copilot, …)
                                and whether they are signed in; with usage, their
                                usage fetched now (every signed-in one unless named)
      providers status [id …]   open incidents on the status pages of those
                                providers, Claude and Codex included
      cost                      estimated cost today, yesterday and over 30 days,
                                from local Claude Code and Codex logs; with --json
                                also each day and the costliest models
      history [claude|codex] [--days N]
                                each account's peaks over the last N days (7 unless
                                given, up to 30) and how often a limit filled up,
                                from the readings the app keeps while it runs
      switch claude|claude-cli|codex <name>
                                switch and wait until it is done; on macOS through
                                the Agent Profiles app (--no-wait returns right away),
                                on Windows by itself, closing and reopening Claude
      switch claude-cli :desktop
                                claude follows the Claude Desktop account, with
                                the same ~/.claude memory, settings and sessions

      setup claude <name>       the Claude Desktop login in use becomes profile <name>
                                (Windows; on macOS the app sets profiles up)
      shared-history on|off|relink
                                one list of Claude Code and Cowork sessions in Claude
                                Desktop for every profile (Windows; closes and reopens
                                Claude); relink after a profile's first sign-in
      setup claude-cli          install the claude shim that picks the Claude Code
                                profile, and say how to put it on PATH
      new claude|claude-cli <name>
                                an empty profile that logs in on first use
      save codex <name>         keep the Codex login in use as a saved account
      login codex [name]        sign in to another Codex account here and save it

      --json                    machine-readable output; a failure is {"error": "…"}
    """
}

public enum Provider: String, CaseIterable, Sendable {
    case claude, claudeCLI = "claude-cli", codex

    var title: String {
        switch self {
        case .claude: "Claude Desktop"
        case .claudeCLI: "Claude Code"
        case .codex: "Codex"
        }
    }
}

enum CLIError: Error, Equatable {
    case usage(String)
    case failed(String)
}
