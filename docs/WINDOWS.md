# Windows port

Agent Profiles on Windows is two programs in one folder:

- **`agent-profiles.exe`**, the engine. It is the Swift CLI, built from the
  same cores as the Mac app (`ClaudeProfilesCore`, `CodexProfilesCore`,
  `ProvidersCore`, `UsageCostCore`, `UsageHistoryCore`). Every command
  answers with `--json`.
- **`AgentProfiles.exe`**, the tray app. It is C#/.NET 8 WPF, in `windows/`.
  It owns timing, settings and drawing:
  - It runs the engine once per read or action.
  - It renders the JSON: tray icon, panel, settings and notifications.
  - It never touches the profile folders itself.

The engine runs once per command, not as a long-lived daemon. A crash is
contained to one command, nothing has to stay in sync, and the commands stay
useful from a terminal. The tray serializes its calls, so two engine runs
never write the same store at once.

## What the tray reads

| Command | Gives |
| --- | --- |
| `status --json` | The active Claude Desktop profile and its shared-history state, the Claude Code profile and the Codex account. |
| `list --json` | The saved profiles and accounts. |
| `usage --json [--all-codex] [--record] [--live [--now]]` | Claude usage from each profile's cache, and Codex usage. Codex is the active account, or every saved account with `--all-codex`. Before any profile is set up, `claude` holds one entry with an empty name: the account Claude Desktop is signed in to, read where it is, with nothing moved. A failing part is reported as an error inside its own section; the command does not fail as a whole. With `--record`, the readings are appended to `usage-history.jsonl`. With `--live`, Claude's numbers are also asked for now with Claude Desktop's own sign-in (opened with the DPAPI-sealed key in the profile's `Local State`), at most every two minutes a profile, 5 minutes after a failure and 15 after a rate limit; the newer of the live and cached numbers wins. `--now` skips the two-minute wait (the Refresh button). The waits and the last answer, numbers only, are kept in `%APPDATA%\AgentProfiles\claude-live-usage.json`. |
| `providers --json [usage] [id …]` | Extra providers (Gemini, Antigravity, Copilot, …): signed in or not, and their usage, with the window lengths for pacing and a `dashboardURL` where the provider has one. |
| `providers status --json [id …]` | Open incidents on the status pages of Claude, Codex and the providers that have one, from public Statuspage JSON. Only providers with an incident are listed. |
| `cost --json` | Estimated cost today, yesterday and over 30 days, each with its costliest `models`, and `days`: the last 30 days, oldest first, for the panel's chart. |
| `history --json` | Peaks and readings over the last days. |
| `switch … --json` | Switches Claude Desktop, Claude Code or Codex. On Windows the engine does it itself, since there is no Mac app to hand it to. |
| `shared-history on\|off\|relink --json` | Turns shared session history on or off for Claude Desktop, or relinks it to the account in use. Closes and reopens Claude. |

With `--json`, a failure prints `{"error": "…"}` to stdout and exits 1.

## Phases

0. **Facts.** Run `scripts/windows-research.ps1` on a Windows PC with Claude
   Desktop, Claude Code and Codex signed in. It answers:
   - which cache format Claude Desktop uses (Chromium simple cache or blockfile),
   - whether Claude is a Squirrel or MSIX install,
   - where Claude Code keeps its login,
   - Codex's paths.
1. **Engine foundations.** These can be tested on macOS and in Windows CI:
   - provider usage,
   - `usage` that survives a signed-out Codex,
   - Codex usage for every saved account,
   - history recording,
   - JSON errors,
   - `CODEX_HOME`,
   - `Processes.isRunning` on Windows.
2. **Windows switching.** This needs phase 0:
   - Claude Desktop: find and close `claude.exe` (every process of it), switch, relink shared history, relaunch.
   - Codex: the same for the ChatGPT/Codex app, with `AccountSwitcher` and a Windows client controller.
   - Claude Code: a `claude.cmd` shim on PATH in place of the POSIX one.
   - Codex sign-in: in a console window, with file credential storage.
3. **Tray app.**
   - Tray icon: two bars (session, weekly); the tooltip carries the numbers. Settings can add the percentage as a second icon beside them (off by default). Windows 11 may put a new icon in the hidden icons at first, and lets each one be dragged.
   - Panel by the tray, laid out like the Mac's: a cost ring with the 30-day chart and the costliest models, provider tabs with their logos (and All, once More Providers are on), usage cards with pace and status-page incidents (each can be hidden until it is resolved, or all turned off in Settings), accounts to switch to, an action row (Copy Image puts the card on the clipboard with email addresses masked) and a footer.
   - Settings window, toasts and launch at sign-in.
4. **Shipping.**
   - CI builds the engine (release) with its Swift runtime DLLs and `dotnet publish`es the tray. The result is one zip artifact to test.
   - Later: an installer, code signing and updates.

## Claude Desktop's data on Windows

Found on a real install (Claude 19.39161.4.0, MSIX, December 2026):

- **Where.** Claude Desktop keeps its data in
  `%LOCALAPPDATA%\Claude-Data\<package family, lowercased>`, for example
  `claude_pzs8sxrjxfjjc`, with a README beside it. Earlier MSIX builds kept it
  virtualized in `%LOCALAPPDATA%\Packages\<package>\LocalCache\Roaming\Claude`;
  Claude leaves only a `.user-data-left…` marker there once it has moved out.
  Neither is `%APPDATA%\Claude`, which Claude reads only when there is no
  `Claude-Data` (a Squirrel install). `ProfileManager.claudeDir` is that folder.
- **Profiles.** They live in `Claude-Data\Claude-Profiles`, and the data
  folder becomes a junction to the active one, as on macOS. Why there:
  - The package's manifest exempts only `Claude-Data` (and `Claude-3p`) from
    file-write virtualization. A profile anywhere else, `%APPDATA%` included,
    could get the package's writes diverted into its private copy.
  - Claude accepts a link at its data folder: its start-up check treats a
    junction to a local folder as a moved folder (`already_moved_behind_link`).
    A folder that is not a family name (`[a-z0-9.-]+_[a-z0-9]+`) is not one
    of Claude's, so `Claude-Profiles` beside it is left alone.
  - Setup moves the folder by a rename on the same volume, never a copy
    (`DirectoryLink.moveFolder`): it can be many gigabytes.
  - Setup also drops the older layout's `%APPDATA%\Claude` junction, with its
    profile folder only when that is empty.
- **Cowork service.** `CoworkVMService` keeps files in
  `local-agent-mode-sessions` open even with Claude closed, and Windows can't
  rename or move a folder with an open file inside. So `quit()` stops the
  service (every signed-in user may stop and start it) and `launch()` starts
  it again.
- **Shared history.** `shared-history on|off|relink` merges, splits or
  relinks the session lists, with Claude closed. `status` reports
  `sharedHistoryState`: `linked` or `detached` means the account in use does
  not own the shared list yet (after its first sign-in), and the tray offers
  a relink. The Mac app relinks whenever Claude quits; the tray does it on a
  switch, or when asked.
- **Cache format.** `Cache\Cache_Data` is Chromium's SQL disk cache: an
  `index` file (`SQLCacheWal3`) and SQLite shards `sqldb0`, `sqldb1`, … in
  WAL mode, not the simple cache's `*_0` files. `SQLCacheReader` reads it.
  Claude keeps the shards open, so the engine never opens them in place: it
  reads each shard that mentions `/usage` with every share flag, copies it
  with its `-wal` into a private temp folder, reads the copy with the
  `winsqlite3.dll` that ships with Windows, and deletes the copy.
- **Keys.** Claude asks for `/usage` with a query (`?via=plan&pace=1`,
  `?cedar_ember=1&skip_spend=1`); both formats store the same keys.

## Open questions

- Switching was checked against Claude 19.39161.4.0's code and in tests with
  a fake home; Claude itself signing in to a second profile behind the link
  is to be confirmed on a real install.
- Antigravity's sign-in on Windows is probably in Credential Manager (go-keyring).
  It is not read yet.
- Cursor, OpenCode and Kiro need SQLite, which the Windows Swift build may not
  have. Without it they fall back or report unsupported.
