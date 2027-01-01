# Agent Profiles for Windows

The tray app (`AgentProfiles.exe`, C# / WPF) and the engine (`agent-profiles.exe`,
the Swift CLI) ship side by side in one folder. The design, and what is still
open, is in [docs/WINDOWS.md](../docs/WINDOWS.md).

## Install

`scripts/install-windows.ps1` installs for the current user, without admin rights:
the files go to `%LOCALAPPDATA%\Programs\AgentProfiles`, an `agent-profiles`
command goes on the user PATH (a small launcher in `bin\`, so the engine's DLLs
stay off PATH), and the tray gets a Start menu shortcut and starts at sign-in.

```powershell
# From a downloaded build: the unzipped folder or the .zip itself
.\scripts\install-windows.ps1 -From "$HOME\Downloads\AgentProfiles-Windows-x64"

# From the latest GitHub release, once releases carry AgentProfiles-Windows-x64.zip
irm https://raw.githubusercontent.com/ajipurn/agent-profiles/main/scripts/install-windows.ps1 | iex
```

Run it again with a newer build to update. `-Uninstall` removes the app, the
command, the shortcut and the sign-in entry. `-NoStartup` skips the sign-in entry
and `-NoLaunch` skips starting the tray. Profiles are never touched, so the
downloaded folder can be deleted after installing.

## Try a build

Every push builds `AgentProfiles-Windows-x64.zip` in GitHub Actions: workflow
**Windows app**, artifact **AgentProfiles-Windows-x64**.

1. Download the zip and install it with the script above, or unzip it to a
   folder of your own.
2. Run `AgentProfiles.exe`. Its icon appears in the notification area.
3. Click the icon for the panel. Right-click it for Settings and Quit.

The build is not signed yet, so SmartScreen may ask once ("More info" →
"Run anyway").

## Language

The tray speaks English and Hebrew. Choose **Settings → Language**, then quit and
start the app again. **System** follows Windows' display language; English is the
fallback. Hebrew mirrors the panel, Settings and the tray menu to right-to-left;
account names, emails and paths keep their left-to-right order.

- The text lives in the code as English sentences, `L10n.Tr("Switch to {0}", name)`,
  and the Hebrew in `HebrewStrings.cs`. Translate a whole sentence; `{0}`, `{1}` may
  change places. A sentence with no entry shows in English.
- `python3 -m unittest discover -s scripts/tests -v` checks that every sentence in
  the code has a Hebrew entry, that the placeholders agree, and that no entry is stale.
- The tray starts the engine with `AGENT_PROFILES_LANGUAGE` set to its own language.
  The engine's messages and provider titles are English until it ships the Mac app's
  `AgentLocalization` catalog; the tray already translates the provider titles it knows.
- For a one-off run in another language, set `AGENT_PROFILES_LANGUAGE=he` (or `en`) in the
  environment; it wins over the saved choice.

## Build it yourself

You need the Swift toolchain for Windows and the .NET 8 SDK:

```powershell
swift build -c release --product agent-profiles
dotnet publish windows\AgentProfiles.Windows -c Release -r win-x64 --self-contained -o out\app
copy .build\release\agent-profiles.exe out\app\
```

Copy the Swift runtime DLLs and the VC++ runtime DLLs (from Visual Studio's
`VC\Redist\MSVC\…\x64\Microsoft.VC*.CRT`) next to `agent-profiles.exe` as well;
the CI workflow shows how. The zip carries both, so it runs on a fresh Windows
or Windows Server (Desktop Experience) with nothing else installed. `AGENT_PROFILES_ENGINE` points the tray at another
`agent-profiles.exe` while developing.

For a screenshot, or to check a change without the tray, `AgentProfiles.exe --snapshot panel.png [tab]`
saves the panel on that tab (`claude`, `codex`, `overview` or a provider's id) as a PNG and
quits. It runs next to a running tray; `--cost-history` opens the cost chart for that run only.
With `AGENT_PROFILES_ENGINE` pointing at a stub that prints sample JSON, it shows no real accounts.
`--snapshot-settings settings.png [page]` does the same for the Settings window, saving the sidebar and
the whole of one page (`general`, `tray`, `claude`, `codex`, a provider's id or `about`).

On macOS and Linux, `dotnet build windows/AgentProfiles.Windows` compiles the
tray (`EnableWindowsTargeting`), but it only runs on Windows.
