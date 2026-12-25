using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;

namespace AgentProfiles.Windows;

/// <summary>A page per provider: its usage in a header card, then its own settings and actions.</summary>
public sealed partial class SettingsWindow
{
    /// <summary>The header card every provider page starts with.</summary>
    UIElement Hero(string id, string subtitle, string? note, string? footnote, Action? refresh,
                   FrameworkElement? accessory = null)
    {
        var button = refresh is null ? null : PanelParts.PillButton(
            state.IsRefreshing ? L10n.Tr("Refreshing…") : L10n.Tr("Refresh"), refresh, state.Busy is null && !state.IsRefreshing);
        // A provider that is off shows no rings, even while numbers from before are still around.
        var on = id is Claude or Codex || state.Settings.EnabledProviders.Contains(id);
        return SettingsParts.Hero(id, state.Title(id), Tint(id), subtitle, on ? Limits(id) : [], note, footnote, button, accessory,
                                  state.Settings.ShowUsed, state.Settings.ResetAsClock);
    }

    /// <summary>"Session: 72% left" and "Weekly: 41% left", for an account or profile row.</summary>
    List<string> Shares(UsageWindow? session, UsageWindow? weekly)
    {
        var parts = new List<string>();
        if (session is not null) parts.Add(L10n.Tr("Session: {0}", Format.Share(session.Left, state.Settings.ShowUsed)));
        if (weekly is not null) parts.Add(L10n.Tr("Weekly: {0}", Format.Share(weekly.Left, state.Settings.ShowUsed)));
        return parts;
    }

    // MARK: Claude

    void ClaudePage()
    {
        var profiles = state.Lists?.Claude ?? [];
        var codeProfiles = state.Lists?.ClaudeCode ?? [];
        // With no profile set up this is the account signed in now, under no name.
        var active = state.ActiveClaude;

        var summary = new List<string>();
        if (profiles.Count == 0)
        {
            summary.Add(active is not null ? L10n.Tr("Signed in on this PC")
                : state.Usage is null ? L10n.Tr("Loading usage…") : L10n.Tr("Not signed in on this PC"));
        }
        else
        {
            summary.Add(profiles.Count == 1 ? L10n.Tr("1 profile") : L10n.Tr("{0} profiles", profiles.Count));
            if (profiles.FirstOrDefault(profile => profile.Active)?.Name is { Length: > 0 } desktop)
                summary.Add(L10n.Tr("Desktop: {0}", L10n.Latin(desktop)));
            if (codeProfiles.FirstOrDefault(profile => profile.Active) is { } cli)
                summary.Add("Claude Code: " + CliTitle(cli));
        }
        var note = active?.Usage is not null ? L10n.Tr("No usage limits reported.")
            : state.Errors.GetValueOrDefault("usage")
              ?? (state.Usage is null ? L10n.Tr("Loading usage…")
                  : active is null ? L10n.Tr("Sign in to Claude Desktop to see its usage here.")
                  : L10n.Tr("No usage seen yet. Claude Desktop shows it once it has checked its limits."));
        Add(Hero(Claude, string.Join(" · ", summary), note, Format.Updated(active?.Usage?.AsOf),
                 () => _ = state.RefreshAsync(force: true)));
        if (state.Errors.GetValueOrDefault("lists") is { } error) AddNotice(Glyphs.Warning, error, Theme.Red);
        if (active?.Usage is { } latest && state.IsStale(latest))
            AddNotice(Glyphs.Info, L10n.Tr("Claude hasn't saved new usage numbers since then, so what's left now is unknown."), Theme.Warning);

        if (profiles.Count == 0)
        {
            // Usage shows without any of this; profiles only matter for switching between accounts.
            Add(SettingsParts.Section(L10n.Tr("Switch Between Accounts"), null,
                SettingsParts.TextRow(L10n.Tr("Optional, only for switching between several Claude accounts: save the account signed in now as your first profile. Claude closes and opens again.")),
                NameRow(L10n.Tr("Name"), "main", L10n.Tr("Set up profiles"), name =>
                    state.PerformAsync(L10n.Tr("Setting up Claude Desktop profiles"), "setup", "claude", name))));
        }
        else
        {
            var rows = profiles.Select(profile => ClaudeProfileRow(profile, codeProfiles)).ToList();
            rows.Add(NameRow(L10n.Tr("New profile"), "", L10n.Tr("Create"), name =>
                state.PerformAsync(L10n.Tr("Creating a profile"), "new", "claude", name)));
            Add(SettingsParts.Section(L10n.Tr("Profiles"), L10n.Tr("Switching the Desktop profile restarts Claude."), rows.ToArray()));

            var relink = state.SharedHistoryNeedsRelink
                ? SettingsParts.Row(L10n.Tr("The shared session list isn't joined to this account yet. Claude closes and opens again."), null,
                    PanelParts.PillButton(L10n.Tr("Join the shared list"), () =>
                        Perform(L10n.Tr("Joining the shared session list"), L10n.Tr("{0} failed", L10n.Tr("Shared session history")),
                                "shared-history", "relink"), state.Busy is null))
                : null;
            Add(SettingsParts.Section(L10n.Tr("Session History"), null,
                SettingsParts.SwitchRow(L10n.Tr("Shared session history"),
                    L10n.Tr("One list of Claude Code and Cowork sessions in Claude Desktop for every profile. Claude closes and opens again; the sessions are backed up first."),
                    state.SharedHistory, on =>
                        Perform(on ? L10n.Tr("Turning shared history on") : L10n.Tr("Turning shared history off"),
                                L10n.Tr("{0} failed", L10n.Tr("Shared session history")), "shared-history", on ? "on" : "off"),
                    enabled: state.Busy is null),
                relink));
        }

        UIElement? picker = null;
        if (codeProfiles.Count > 0)
        {
            var items = codeProfiles.Select(profile => (CliTitle(profile), profile.Active, (Action)(() =>
                Perform(L10n.Tr("Switching Claude Code"), L10n.Tr("{0} failed", "Claude Code"),
                        "switch", "claude-cli", profile.Name ?? "default")))).ToArray();
            var current = codeProfiles.FirstOrDefault(profile => profile.Active);
            picker = SettingsParts.Row(L10n.Tr("Claude Code uses"), null,
                PanelParts.MenuButton(current is null ? "—" : CliTitle(current), items, state.Busy is null));
        }
        Add(SettingsParts.Section("Claude Code (CLI)\u200E",
            L10n.Tr("A small claude.cmd placed first on your PATH picks the account. Same as Claude Desktop keeps one set of memory, settings and sessions; any other profile is its own config folder."),
            picker,
            SettingsParts.Row(L10n.Tr("Profile shim"), null,
                PanelParts.PillButton(L10n.Tr("Install the claude profile shim"), async () => await InstallShimAsync())),
            NameRow(L10n.Tr("New Claude Code profile"), "", L10n.Tr("Create"), name =>
                state.PerformAsync(L10n.Tr("Creating a profile"), "new", "claude-cli", name))));
    }

    internal static string CliTitle(NamedProfile profile) =>
        profile.Name == NamedProfile.Desktop ? L10n.Tr("Same as Claude Desktop")
        : profile.Name is { } name ? L10n.Latin(name) : L10n.Tr("Default");

    UIElement ClaudeProfileRow(NamedProfile profile, List<NamedProfile> codeProfiles)
    {
        var name = profile.Name ?? "";
        var tags = new List<string>();
        if (profile.Active) tags.Add(L10n.Tr("Desktop"));
        if (codeProfiles.Any(cli => cli.Active && (cli.Name == name || cli.Name == NamedProfile.Desktop && profile.Active)))
            tags.Add("CLI");

        var usage = state.Usage?.Claude?.FirstOrDefault(entry => entry.Name == name)?.Usage;
        var parts = profile.Active && usage is not null && state.IsStale(usage) ? [] : Shares(usage?.Session, usage?.Weekly);
        if (usage is not null) parts.Add(Format.Updated(usage.AsOf));
        var detail = parts.Count > 0 ? string.Join(" · ", parts) : L10n.Tr("No usage data yet");

        var control = profile.Active ? null : PanelParts.PillButton(L10n.Tr("Switch"), () =>
            Perform(L10n.Tr("Switching {0} to {1}", "Claude", L10n.Latin(name)), L10n.Tr("{0}: switch failed", "Claude"),
                    "switch", "claude", name), state.Busy is null);
        return SettingsParts.AccountRow(name, L10n.Latin(name), profile.Active, tags, detail, Tint(Claude), control);
    }

    async System.Threading.Tasks.Task InstallShimAsync()
    {
        try
        {
            var setup = await state.Engine.RunAsync<ShimSetup>("setup", "claude-cli");
            var folder = Path.GetDirectoryName(setup.Shim)!;
            if (UserPath.StartsWith(folder))
            {
                Rtl.Show(this, L10n.Tr("The claude profile shim is installed and first on your PATH."), "Claude Code");
                return;
            }
            var answer = Rtl.Show(this,
                L10n.Tr("Installed {0}.", L10n.Latin(setup.Shim)) + "\n\n"
                + L10n.Tr("Put its folder first on your PATH now? Terminals opened afterwards use it."),
                "Claude Code", MessageBoxButton.YesNo);
            if (answer == MessageBoxResult.Yes) UserPath.Prepend(folder);
        }
        catch (EngineException exception)
        {
            Failed?.Invoke(L10n.Tr("Claude Code setup failed"), exception.Message);
        }
    }

    // MARK: Codex

    void CodexPage()
    {
        var codex = state.Usage?.Codex;
        var hide = state.Settings.HidePersonal;
        var who = codex?.Account?.Email ?? codex?.Account?.Name;
        var subtitle = who is not null ? L10n.Tr("Signed in as {0}", L10n.Latin(Format.Personal(who, hide)))
            : codex is null ? L10n.Tr("Loading usage…")
            // Usage with no account is a sign-in that hasn't been saved yet, not a signed-out Codex.
            : codex.Error is null ? L10n.Tr("Signed in on this PC") : L10n.Tr("Not signed in");
        if (codex?.Plan is { Length: > 0 } plan) subtitle += " · " + char.ToUpperInvariant(plan[0]) + plan[1..];
        var note = codex?.Error ?? (codex is null ? state.Errors.GetValueOrDefault("usage") ?? L10n.Tr("Loading usage…")
                                                  : L10n.Tr("No usage limits reported."));
        Add(Hero(Codex, subtitle, note, Format.Updated(codex?.FetchedAt), () => _ = state.RefreshAsync(force: true)));

        var accounts = state.Lists?.Codex ?? state.SavedCodex.Select(saved => saved.Account).ToList();
        var rows = accounts.Select(CodexAccountRow).ToList();
        if (rows.Count == 0) rows.Add(SettingsParts.TextRow(L10n.Tr("No saved accounts yet.")));
        rows.Add(SettingsParts.ButtonRow(PanelParts.PillButton(L10n.Tr("Add Codex account…"),
            () => CodexSignIn.Start(state, Failed), state.Busy is null, primary: true)));
        Add(SettingsParts.Section(L10n.Tr("Accounts"),
            L10n.Tr("Add an account: a console opens to sign in with codex login. The account in use stays saved and comes back if you cancel."),
            rows.ToArray()));
    }

    UIElement CodexAccountRow(CodexAccount account)
    {
        var hide = state.Settings.HidePersonal;
        var name = account.Name is { Length: > 0 } saved ? saved : account.Email ?? account.Id;
        var parts = new List<string>();
        if (account.Email is { Length: > 0 } email && email != name) parts.Add(L10n.Latin(Format.Personal(email, hide)));
        var entry = state.SavedCodex.FirstOrDefault(other => other.Account.Id == account.Id);
        parts.AddRange(Shares(entry?.Usage?.Session, entry?.Usage?.Weekly));
        if (entry?.Error is not null || entry?.Usage?.Error is not null) parts.Add(L10n.Tr("Usage unavailable"));

        // The engine finds a Codex account by its email or name, as the panel asks for it.
        var target = account.Email ?? account.Name;
        var control = account.Active ? null : PanelParts.PillButton(L10n.Tr("Switch"), () =>
            Perform(L10n.Tr("Switching {0} to {1}", "Codex", L10n.Latin(Format.Personal(target, hide))),
                    L10n.Tr("{0}: switch failed", "Codex"), "switch", "codex", target), state.Busy is null);
        return SettingsParts.AccountRow(name, L10n.Latin(Format.Personal(name, hide)), account.Active,
                                        account.Active ? [L10n.Tr("Active")] : [],
                                        parts.Count > 0 ? string.Join(" · ", parts) : "—", Tint(Codex), control);
    }

    // MARK: More Providers

    void ProviderPage(string id)
    {
        if (state.ProviderInfos.FirstOrDefault(entry => entry.Id == id) is not { } info)
        {
            Add(SettingsParts.Section(null, null,
                SettingsParts.TextRow(state.Errors.GetValueOrDefault("providers") ?? L10n.Tr("Looking for providers…"))));
            return;
        }
        var on = state.Settings.EnabledProviders.Contains(id);
        var usage = on ? state.Providers.FirstOrDefault(entry => entry.Id == id) : null;
        var limits = on ? Limits(id) : [];
        var details = usage?.Details ?? [];

        var who = string.Join(" · ", new[]
        {
            usage?.Account is { } account ? L10n.Latin(Format.Personal(account, state.Settings.HidePersonal)) : null,
            usage?.Plan,
        }.Where(part => !string.IsNullOrEmpty(part)));
        var subtitle = !info.SignedIn ? L10n.Tr("Not signed in on this PC")
            : !on ? L10n.Tr("Signed in on this PC")
            : who.Length > 0 ? who : L10n.Tr("Signed in");
        var note = !on ? L10n.Tr("Off. Turn it on to see its limits here, in the panel and in the tray icon.")
            : usage is null ? state.Errors.ContainsKey("providers") ? L10n.Tr("No usage to show yet.") : L10n.Tr("Loading usage…")
            : usage.Error is not null ? L10n.Tr("No usage to show yet.")
            : details.Count == 0 ? L10n.Tr("No usage limits reported.") : null;

        var toggle = on
            ? PanelParts.Switch(true, enabled => SetProvider(id, enabled))
            : PanelParts.PillButton(L10n.Tr("Turn On"), () => SetProvider(id, true), primary: true);
        if (on) toggle.ToolTip = L10n.Tr("Turn {0} off", info.Name);
        Action? refresh = on ? () => _ = state.RefreshProvidersAsync() : null;
        Add(Hero(id, subtitle, note, on ? Format.Updated(usage?.FetchedAt) : null, refresh, toggle));

        if (on && (usage?.Error ?? state.Errors.GetValueOrDefault("providers")) is { } error)
            AddNotice(Glyphs.Warning, error, Theme.Warning);
        if (!on && !info.SignedIn)
            AddNotice(Glyphs.Warning, L10n.Tr("Sign in with {0}'s own app or CLI on this PC first.", info.Name), Theme.Warning);

        if (limits.Count > 3 || details.Count > 0)
        {
            var rows = limits.Skip(3)
                .Select(limit => SettingsParts.LimitRow(limit, state.Settings.ShowUsed, state.Settings.ResetAsClock))
                // Titles come from the engine in English; known ones are translated, the rest pass through.
                .Concat(details.Select(detail => SettingsParts.Row(L10n.Tr(detail.Title), null, Value(detail.Value))));
            Add(SettingsParts.Section(limits.Count > 3 ? L10n.Tr("More Limits") : L10n.Tr("Details"), null, rows.ToArray()));
        }

        var found = PanelParts.Label(info.SignedIn ? L10n.Tr("Found") : L10n.Tr("Not found"), 12, FontWeights.Medium,
                                     info.SignedIn ? Theme.Green : Theme.Secondary);
        var dashboard = usage?.DashboardURL is { } url
            ? SettingsParts.ButtonRow(PanelParts.PillButton(L10n.Tr("Open Dashboard"), () => Shell.Open(url)))
            : null;
        Add(SettingsParts.Section(L10n.Tr("Connection"),
            L10n.Tr("Turned on, Agent Profiles reads the sign-in {0}'s own app or CLI keeps on this PC, sends it only to {0}, and asks for your usage every five minutes. Sign in or out in {0}'s own tool.", info.Name),
            SettingsParts.Row(L10n.Tr("Sign-in on this PC"), null, found),
            dashboard));
    }

    /// <summary>A price or a count from the engine, kept left to right inside Hebrew.</summary>
    static TextBlock Value(string value)
    {
        var text = PanelParts.Secondary(value, 12, wrap: false);
        if (!Rtl.HasHebrew(value)) Rtl.Ltr(text);
        return text;
    }

    void SetProvider(string id, bool enabled)
    {
        Change(() =>
        {
            state.Settings.EnabledProviders.Remove(id);
            if (enabled) state.Settings.EnabledProviders.Add(id);
        });
        _ = state.RefreshProvidersAsync();
    }
}
