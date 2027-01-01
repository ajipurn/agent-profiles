using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using System.Windows.Threading;

namespace AgentProfiles.Windows;

/// <summary>
/// What the engine last reported, refreshed on a schedule: profiles every
/// minute; Claude and the active Codex account every 2 minutes; every saved
/// Codex account every 10; More Providers and cost every 5.
/// </summary>
public sealed class AppState
{
    public Engine Engine { get; } = new();
    public Settings Settings { get; } = Settings.Load();

    public ProfileLists? Lists { get; private set; }
    public StatusReport? Status { get; private set; }
    public UsageReport? Usage { get; private set; }
    public List<SavedCodexUsage> SavedCodex { get; private set; } = [];
    public List<ProviderUsage> Providers { get; private set; } = [];
    public List<ProviderInfo> ProviderInfos { get; private set; } = [];
    public CostReport? Cost { get; private set; }
    /// <summary>Open incidents on the status pages of Claude, Codex and the providers that are on.</summary>
    public List<Incident> Incidents { get; private set; } = [];

    /// <summary>Why the last read failed, per part ("claude", "codex", "providers", "cost").</summary>
    public Dictionary<string, string> Errors { get; } = [];
    /// <summary>A switch or setup in progress, said in a few words.</summary>
    public string? Busy { get; private set; }
    /// <summary>The provider of the app in front (claude, codex, antigravity), when the icon follows it.</summary>
    public string? ActiveApp { get; set; }

    public event Action? Changed;

    /// <summary>Saves the settings and tells everyone showing them (the tray icon, the panel, Settings).</summary>
    public void SettingsChanged()
    {
        Settings.Save();
        Changed?.Invoke();
    }

    readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromMinutes(1) };
    DateTime listsAt, usageAt, savedCodexAt, providersAt, costAt, incidentsAt;
    bool refreshing, forceQueued;

    public void Start()
    {
        timer.Tick += async (_, _) => await RefreshAsync();
        timer.Start();
        _ = LoadProviderInfosAsync();
        _ = RefreshAsync(force: true);
    }

    /// <summary>What the tray icon shows and the panel opens on.</summary>
    public string DisplayedId =>
        Settings.FollowActiveApp && ActiveApp is { } app && IsShowable(app) ? app
        : IsShowable(Settings.ShowUsageFor) ? Settings.ShowUsageFor
        : "claude";

    public bool IsShowable(string id) => id is "claude" or "codex" || Settings.EnabledProviders.Contains(id);

    public ClaudeProfileUsage? ActiveClaude => Usage?.Claude?.FirstOrDefault(profile => profile.Active);

    public bool SharedHistory => Status?.Claude?.SharedHistory == true;

    /// <summary>Shared history is on, but the account in use doesn't own the
    /// shared list yet (its first sign-in, say): until a relink, Claude shows
    /// it only part of the list, or can't save new sessions to it.</summary>
    public bool SharedHistoryNeedsRelink =>
        SharedHistory && Status?.Claude?.SharedHistoryState is "linked" or "detached";

    /// <summary>Numbers older than this, while Claude Desktop runs and could refresh them, stop posing as live.</summary>
    static readonly TimeSpan StaleAfter = TimeSpan.FromMinutes(30);

    public bool IsStale(ClaudeUsage usage) => DateTimeOffset.Now - usage.AsOf > StaleAfter && ForegroundWatcher.ClaudeDesktopRunning();

    /// <summary>The icon's two bars, as shares left: session (top) and weekly (bottom).</summary>
    public (double? Session, double? Weekly) Headline(string id) => id switch
    {
        // Old numbers say nothing about now: the icon shows empty, dimmed bars.
        "claude" => ActiveClaude?.Usage is { } usage && !IsStale(usage) ? (usage.Session?.Left, usage.Weekly?.Left) : (null, null),
        "codex" => Usage?.Codex is { Error: null } codex ? (codex.Session?.Left, codex.Weekly?.Left) : (null, null),
        _ => Providers.FirstOrDefault(provider => provider.Id == id)?.Primary is { } primary
            ? (primary.ElementAtOrDefault(0)?.Left, primary.ElementAtOrDefault(1)?.Left)
            : (null, null),
    };

    /// <summary>The open incident the panel shows for a provider: none when incidents are off or this one is hidden.</summary>
    public Incident? IncidentFor(string id) => Settings.ShowIncidents
        ? Incidents.FirstOrDefault(incident => incident.Id == id && !Settings.HiddenIncidents.Contains(Key(incident)))
        : null;

    /// <summary>Hides an incident until it closes; a new one for the same provider shows again.</summary>
    public void HideIncident(Incident incident)
    {
        if (!Settings.HiddenIncidents.Contains(Key(incident))) Settings.HiddenIncidents.Add(Key(incident));
        SettingsChanged();
    }

    static string Key(Incident incident) => incident.Id + "\n" + incident.Title;

    /// <summary>Reads the status pages now (incidents turned on in Settings).</summary>
    public async Task RefreshIncidentsAsync()
    {
        if (!Settings.ShowIncidents)
        {
            Incidents = [];
            return;
        }
        await Read("incidents", async () =>
        {
            Incidents = await Engine.RunAsync<List<Incident>>(["providers", "status", "claude", "codex", .. Settings.EnabledProviders]);
            // Forget hidden incidents that have closed, so the list doesn't grow.
            var open = Incidents.Select(Key).ToHashSet();
            if (Settings.HiddenIncidents.RemoveAll(key => !open.Contains(key)) > 0) Settings.Save();
        });
        incidentsAt = DateTime.UtcNow;
    }

    public string Title(string id) => id switch
    {
        "claude" => "Claude",
        "codex" => "Codex",
        _ => ProviderInfos.FirstOrDefault(info => info.Id == id)?.Name ?? id,
    };

    /// <summary>Reads what is due; <paramref name="force"/> reads everything now.</summary>
    public async Task RefreshAsync(bool force = false)
    {
        if (Busy is not null) return;
        if (refreshing)
        {
            // The Refresh button during a timed round: read everything again right after it.
            forceQueued |= force;
            return;
        }
        refreshing = true;
        Changed?.Invoke();
        try
        {
            var now = DateTime.UtcNow;
            if (force || now - listsAt >= TimeSpan.FromMinutes(1))
            {
                await Read("lists", async () => Lists = await Engine.RunAsync<ProfileLists>("list"));
                await Read("status", async () => Status = await Engine.RunAsync<StatusReport>("status"));
                listsAt = now;
            }
            var allCodex = force || now - savedCodexAt >= TimeSpan.FromMinutes(10);
            if (allCodex || now - usageAt >= TimeSpan.FromMinutes(2))
            {
                await Read("usage", async () =>
                {
                    // --live: Claude's numbers asked for now with Claude's own sign-in, as the Mac app
                    // does (Claude Desktop saves them only when it shows them); --now on Refresh.
                    string[] live = force ? ["--live", "--now"] : ["--live"];
                    var report = await Engine.RunAsync<UsageReport>(allCodex
                        ? ["usage", "--all-codex", "--record", .. live]
                        : ["usage", "--record", .. live]);
                    Usage = report;
                    if (report.CodexAccounts is { } saved) SavedCodex = saved;
                });
                usageAt = now;
                if (allCodex) savedCodexAt = now;
            }
            if (force || now - providersAt >= TimeSpan.FromMinutes(5))
            {
                await RefreshProvidersAsync();
                providersAt = now;
            }
            if (force || now - costAt >= TimeSpan.FromMinutes(5))
            {
                await Read("cost", async () => Cost = await Engine.RunAsync<CostReport>("cost"));
                costAt = now;
            }
            if (force || now - incidentsAt >= TimeSpan.FromMinutes(5))
                await RefreshIncidentsAsync();
        }
        finally
        {
            refreshing = false;
            Changed?.Invoke();
        }
        if (forceQueued)
        {
            forceQueued = false;
            await RefreshAsync(force: true);
        }
    }

    /// <summary>A round is reading now: the panel's Refresh tile says so.</summary>
    public bool IsRefreshing => refreshing;

    public async Task RefreshProvidersAsync()
    {
        var enabled = Settings.EnabledProviders.ToArray();
        if (enabled.Length == 0)
        {
            Providers = [];
            return;
        }
        await Read("providers", async () =>
            Providers = await Engine.RunAsync<List<ProviderUsage>>(["providers", "usage", .. enabled]));
    }

    public async Task LoadProviderInfosAsync()
    {
        await Read("providers", async () => ProviderInfos = await Engine.RunAsync<List<ProviderInfo>>("providers"));
        Changed?.Invoke();
    }

    /// <summary>
    /// Switches, sets up or creates through the engine, then reads everything
    /// again. Returns the failure, if any, to show.
    /// </summary>
    public async Task<string?> PerformAsync(string busy, params string[] arguments)
    {
        if (Busy is not null) return L10n.Tr("Agent Profiles is still busy with the last change.");
        Busy = busy;
        Changed?.Invoke();
        string? failure = null;
        try
        {
            await Engine.RunAsync(arguments);
        }
        catch (EngineException exception)
        {
            failure = exception.Message;
        }
        finally
        {
            Busy = null;
        }
        await RefreshAsync(force: true);
        return failure;
    }

    async Task Read(string part, Func<Task> read)
    {
        try
        {
            await read();
            Errors.Remove(part);
        }
        catch (Exception exception) when (exception is EngineException or System.Text.Json.JsonException)
        {
            Errors[part] = exception.Message;
        }
        // Each part shows as soon as it is in, not after the slowest one (the cost scan, the status pages).
        Changed?.Invoke();
    }
}
