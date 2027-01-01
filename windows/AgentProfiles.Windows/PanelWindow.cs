using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace AgentProfiles.Windows;

/// <summary>Everything one provider's card shows, as the Mac's UsageCardModel.</summary>
public sealed record CardModel(string Id, string Name, string Hex)
{
    public string? Account { get; init; }
    public string? Badge { get; init; }
    public string? Subtitle { get; init; }
    public List<Limit> Limits { get; init; } = [];
    /// <summary>Lines under the limits; <c>Used</c> is the share of a cap (0-100), drawn as a thin bar.</summary>
    public List<(string Title, string Value, double? Used)> Details { get; init; } = [];
    public string? Notice { get; init; }
    public bool NoticeIsError { get; init; }
    public bool NoticeIsWarning { get; init; }
    /// <summary>Old numbers: the card dims them, as the tray icon does.</summary>
    public bool IsStale { get; init; }
    /// <summary>Shown instead of the limits when there are none.</summary>
    public string? Placeholder { get; init; }
    public Incident? Incident { get; init; }
    public string? DashboardURL { get; init; }

    /// <summary>The lowest share left across its limits, for the Overview's order.</summary>
    public double? Tightest => Limits.Select(limit => limit.Left).Where(left => left is not null).Min();
}

/// <summary>
/// The panel that opens from the tray icon, laid out like the Mac one:
/// estimated cost, a tab per provider (and All, once More Providers are on),
/// the selected provider's usage with pace, the other accounts to switch to,
/// actions, and a footer. Rebuilt whenever the state changes.
/// </summary>
public sealed class PanelWindow : Window
{
    public const double PanelWidth = 340;
    const double FiveHours = 5 * 3600, OneWeek = 7 * 86400;
    const string Overview = "overview";

    readonly AppState state;
    readonly StackPanel content = new() { Margin = new Thickness(14) };
    readonly ScrollViewer scroller;
    readonly DispatcherTimer clock = new() { Interval = TimeSpan.FromSeconds(30) };
    string selected = "claude";

    public event Action? OpenSettings;
    public event Action? QuitRequested;
    public event Action<string, string>? Failed;

    public PanelWindow(AppState state)
    {
        this.state = state;
        Title = "Agent Profiles";
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        ResizeMode = ResizeMode.NoResize;
        ShowInTaskbar = false;
        Topmost = true;
        Rtl.Apply(this);
        Width = PanelWidth + 24;
        SizeToContent = SizeToContent.Height;
        scroller = PanelParts.Scroller(content);
        Content = new Border
        {
            Margin = new Thickness(12),
            CornerRadius = new CornerRadius(14),
            Background = Theme.Window,
            BorderBrush = Theme.CardBorder,
            BorderThickness = new Thickness(1),
            Effect = new DropShadowEffect { BlurRadius = 18, ShadowDepth = 2, Opacity = 0.28 },
            Child = scroller,
        };
        Deactivated += (_, _) => Hide();
        IsVisibleChanged += (_, _) => { if (IsVisible) clock.Start(); else clock.Stop(); };
        clock.Tick += (_, _) => Build(); // countdowns and pace move with the clock
        KeyDown += (_, e) =>
        {
            if (e.Key == Key.Escape) Hide();
            if (Keyboard.Modifiers != ModifierKeys.Control) return;
            if (e.Key == Key.R) _ = state.RefreshAsync(force: true);
            if (e.Key == Key.OemComma) { Hide(); OpenSettings?.Invoke(); }
            if (e.Key == Key.Q) QuitRequested?.Invoke();
        };
        SizeChanged += (_, _) => Place();
        state.Changed += () => { if (IsVisible) Build(); };
    }

    bool opening;

    public void Toggle()
    {
        if (opening) return;
        if (IsVisible)
        {
            Hide();
            return;
        }
        opening = true;
        try
        {
            selected = state.DisplayedId;
            Build();
            Show();
            Place();
            Activate();
        }
        finally
        {
            opening = false;
        }
        _ = state.RefreshAsync();
    }

    /// <summary>
    /// By the notification area: at the right end of the screen, or at the left end on a
    /// right-to-left Windows, where the taskbar keeps it. Above the taskbar, or below it when it is on top.
    /// </summary>
    void Place()
    {
        var area = SystemParameters.WorkArea;
        scroller.MaxHeight = Math.Max(200, area.Height - 60);
        var right = area.Right - ActualWidth;
        Left = Taskbar.NotificationAreaCenter(this) is { } middle
            ? Math.Max(area.Left, Math.Min(right, middle - ActualWidth / 2))
            : right;
        Top = area.Top > 0 ? area.Top : area.Bottom - ActualHeight;
    }

    void Build()
    {
        content.Children.Clear();
        if (state.Busy is { } busy) Add(PanelParts.Notice(Glyphs.Refresh, busy + "…", Theme.Accent), 0);
        if (state.Settings.ShowCost) Add(CostCard.Build(state, Build));
        Add(Switcher());
        if (selected == Overview) Add(OverviewList());
        else BuildProvider();
        Add(Footer());
    }

    void Add(UIElement element, double spacing = 14)
    {
        if (element is FrameworkElement framework && content.Children.Count > 0)
            framework.Margin = new Thickness(framework.Margin.Left, spacing, framework.Margin.Right, framework.Margin.Bottom);
        content.Children.Add(element);
    }

    // MARK: Cards

    CardModel Card(string id) => id switch
    {
        "claude" => ClaudeCard(),
        "codex" => CodexCard(),
        _ => ProviderCard(id),
    };

    CardModel ClaudeCard()
    {
        var active = state.ActiveClaude;
        var cli = state.Lists?.ClaudeCode?.FirstOrDefault(profile => profile.Active)?.Name;
        var card = new CardModel("claude", "Claude", "#D97757")
        {
            Account = active?.Name,
            Badge = active is null ? null : cli == active.Name ? L10n.Tr("Desktop") + " · CLI" : L10n.Tr("Desktop"),
            Incident = state.IncidentFor("claude"),
            DashboardURL = "https://claude.ai/settings/usage",
        };
        if (state.Usage?.Claude is not { Count: > 0 })
            return card with { Placeholder = state.Errors.GetValueOrDefault("usage") ?? L10n.Tr("Sign in to Claude Desktop to see its usage here.") };
        if (active?.Usage is not { } usage)
            return card with { Placeholder = L10n.Tr("No usage seen yet. Claude Desktop shows it once it has checked its limits.") };
        var limits = new List<Limit?>
        {
            Limit.From(L10n.Tr("Session"), usage.Session, FiveHours),
            Limit.From(L10n.Tr("Weekly"), usage.Weekly, OneWeek),
        };
        limits.AddRange((usage.Scoped ?? []).Select(scoped => Limit.From(L10n.Tr("Weekly · {0}", scoped.Name ?? L10n.Tr("Model")), scoped, OneWeek)));
        var details = new List<(string, string, double?)>();
        if (usage.ExtraUsage is { } extra)
        {
            var spent = L10n.Latin(Format.Money(extra.Used, extra.Currency));
            double? used = null;
            if (extra.Limit is { } cap)
            {
                spent = L10n.Tr("{0} of {1}", spent, L10n.Latin(Format.Money(cap, extra.Currency)));
                used = Math.Min(100, 100 * extra.Used / Math.Max(cap, 0.01));
            }
            details.Add((L10n.Tr("Extra usage"), spent, used));
        }
        var stale = state.IsStale(usage);
        var rows = limits.OfType<Limit>().ToList();
        if (stale) rows = rows.Select(limit => limit.Outdated(DateTimeOffset.Now)).ToList();
        return card with
        {
            Subtitle = Format.Updated(usage.AsOf), Limits = rows, Details = details, IsStale = stale, NoticeIsWarning = stale,
            Notice = stale ? L10n.Tr("Claude hasn't saved new usage numbers since then, so what's left now is unknown.") : null,
        };
    }

    CardModel CodexCard()
    {
        var codex = state.Usage?.Codex;
        var card = new CardModel("codex", "Codex", "#4C6EF5")
        {
            Account = codex?.Account?.Email ?? codex?.Account?.Name,
            Badge = codex?.Plan is { Length: > 0 } plan ? char.ToUpperInvariant(plan[0]) + plan[1..] : null,
            Incident = state.IncidentFor("codex"),
            DashboardURL = "https://chatgpt.com/codex/settings/usage",
        };
        if (codex is null) return card with { Placeholder = state.Errors.GetValueOrDefault("usage") ?? L10n.Tr("Loading usage…") };
        if (codex.Error is { } error) return card with { Notice = error, NoticeIsError = true };
        var limits = new List<Limit?> { Limit.From(L10n.Tr("Session"), codex.Session, FiveHours), Limit.From(L10n.Tr("Weekly"), codex.Weekly, OneWeek) };
        limits.AddRange((codex.Additional ?? []).Select(extra => Limit.From(extra.Name ?? L10n.Tr("Model"), extra)));
        return card with { Subtitle = Format.Updated(codex.FetchedAt), Limits = limits.OfType<Limit>().ToList() };
    }

    CardModel ProviderCard(string id)
    {
        var provider = state.Providers.FirstOrDefault(entry => entry.Id == id);
        var card = new CardModel(id, provider?.Name ?? state.Title(id), provider?.BrandHex ?? "#808080")
        {
            Account = provider?.Account,
            Badge = provider?.Plan,
            Subtitle = Format.Updated(provider?.FetchedAt),
            Incident = state.IncidentFor(id),
            DashboardURL = provider?.DashboardURL,
        };
        if (provider is null) return card with { Placeholder = state.Errors.GetValueOrDefault("providers") ?? L10n.Tr("Loading usage…") };
        // Titles come from the engine in English; known ones are translated, the rest (model names) pass through.
        var limits = (provider.Windows ?? [])
            .Select(window => new Limit(window.Title, window.Left, window.ResetsAt, window.WindowSeconds, window.Group)).ToList();
        var details = (provider.Details ?? []).Select(detail => (L10n.Tr(detail.Title), detail.Value, detail.UsedPercent)).ToList();
        return card with
        {
            Limits = limits, Details = details, Notice = provider.Error, NoticeIsError = provider.Error is not null,
            Placeholder = limits.Count == 0 && details.Count == 0 && provider.Error is null ? L10n.Tr("No usage limits reported.") : null,
        };
    }

    // MARK: Tabs

    List<string> TabIds()
    {
        var ids = new List<string>();
        if (state.Settings.EnabledProviders.Count > 0) ids.Add(Overview);
        ids.Add("claude");
        ids.Add("codex");
        ids.AddRange(state.Settings.EnabledProviders);
        return ids;
    }

    /// <summary>
    /// The provider picker: up to three tabs get their logo, name and percentage
    /// side by side; more get a strip of logo tiles with the percentage under each.
    /// </summary>
    UIElement Switcher()
    {
        var ids = TabIds();
        if (!ids.Contains(selected)) selected = "claude";
        var compact = ids.Count > 3;
        var grid = new System.Windows.Controls.Primitives.UniformGrid { Rows = 1 };
        foreach (var id in ids)
        {
            var on = id == selected;
            var hex = id switch { "claude" => "#D97757", "codex" => "#4C6EF5", _ => state.Providers.FirstOrDefault(p => p.Id == id)?.BrandHex ?? "#808080" };
            var color = !on ? Theme.Secondary : id == Overview ? Theme.Accent : Theme.Hex(hex);
            var (session, weekly) = state.Headline(id);
            var left = session ?? weekly;
            var shown = left is { } value && state.Settings.ShowUsed ? 100 - value : left;
            var percent = PanelParts.Number(id == Overview ? L10n.Tr("All") : Format.Percent(shown), compact ? 10 : 11, FontWeights.Medium, Theme.Secondary);
            percent.HorizontalAlignment = HorizontalAlignment.Center;
            var logo = PanelParts.Logo(id, state.Title(id), color, compact ? 15 : 14);
            UIElement label;
            if (compact)
            {
                var stack = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center };
                stack.Children.Add(WithDot(logo, id));
                percent.Margin = new Thickness(0, 2, 0, 0);
                stack.Children.Add(percent);
                label = stack;
            }
            else
            {
                var stack = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center };
                stack.Children.Add(WithDot(logo, id));
                var name = PanelParts.Label(id == Overview ? L10n.Tr("Overview") : state.Title(id), 12.5,
                                            on ? FontWeights.SemiBold : FontWeights.Medium, on ? Theme.Text : Theme.Secondary);
                name.Margin = new Thickness(6, 0, 6, 0);
                stack.Children.Add(name);
                if (id != Overview) stack.Children.Add(percent);
                label = stack;
            }
            var tab = PanelParts.Capsule(new Border
            {
                Child = label, Padding = new Thickness(2, compact ? 5 : 6, 2, compact ? 5 : 6), Margin = new Thickness(1),
                CornerRadius = new CornerRadius(14), Cursor = Cursors.Hand, ToolTip = id == Overview ? L10n.Tr("Overview") : state.Title(id),
                Background = on ? Theme.Selected : Brushes.Transparent,
                Effect = on ? new DropShadowEffect { BlurRadius = 3, ShadowDepth = 1, Opacity = 0.18 } : null,
            });
            var target = id;
            tab.MouseLeftButtonUp += (_, _) => Select(target);
            grid.Children.Add(tab);
        }
        return PanelParts.Capsule(new Border { Child = grid, Background = Theme.Well, CornerRadius = new CornerRadius(16), Padding = new Thickness(2) });
    }

    /// <summary>Opens a tab. A provider's tab also picks what the tray icon shows, as on the Mac.</summary>
    void Select(string id)
    {
        selected = id;
        if (id == Overview)
        {
            Build();
            return;
        }
        state.ActiveApp = null; // the pick also overrides the app in front
        state.Settings.ShowUsageFor = id;
        state.SettingsChanged(); // rebuilds this panel and redraws the icon
    }

    /// <summary>An orange dot on a logo whose provider has an open incident.</summary>
    UIElement WithDot(FrameworkElement logo, string id)
    {
        if (state.IncidentFor(id) is null) return logo;
        var dot = new System.Windows.Shapes.Ellipse
        {
            Width = 5, Height = 5, Fill = Theme.Orange, HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, -2, -3, 0),
        };
        return new Grid { Children = { logo, dot }, HorizontalAlignment = HorizontalAlignment.Center };
    }

    // MARK: Provider

    void BuildProvider()
    {
        var card = Card(selected);
        Add(UsageCard(card, interactive: true));
        switch (selected)
        {
            case "claude":
                var claude = (state.Usage?.Claude ?? []).Where(profile => !profile.Active)
                    .Select((profile, order) => new AccountEntry(profile.Name, profile.Name,
                        Limit.From(L10n.Tr("Session"), profile.Usage?.Session, FiveHours), Limit.From(L10n.Tr("Weekly"), profile.Usage?.Weekly, OneWeek), order))
                    .ToList();
                if (claude.Count > 0) Add(Accounts(claude, Theme.Hex("#D97757"), name => Switch("claude", name, name)));
                if (state.SharedHistoryNeedsRelink) Add(RelinkHint());
                if (state.Lists?.ClaudeCode is { Count: > 0 } code) Add(ClaudeCodePicker(code));
                break;
            case "codex":
                var codex = state.SavedCodex.Select((entry, order) => new AccountEntry(entry.Account.Id, entry.Account.Email ?? entry.Account.Name,
                        Limit.From(L10n.Tr("Session"), entry.Usage?.Session, FiveHours), Limit.From(L10n.Tr("Weekly"), entry.Usage?.Weekly, OneWeek), order))
                    .ToList();
                if (codex.Count > 0)
                    Add(Accounts(codex, Theme.Hex("#4C6EF5"), id =>
                    {
                        var account = state.SavedCodex.FirstOrDefault(entry => entry.Account.Id == id)?.Account;
                        Switch("codex", account?.Email ?? account?.Name ?? id, account?.Email ?? account?.Name ?? id);
                    }));
                break;
        }
        Add(ActionRow(card));
    }

    void Switch(string provider, string name, string shown) =>
        _ = Report(state.PerformAsync(L10n.Tr("Switching {0} to {1}", state.Title(provider), L10n.Latin(shown)), "switch", provider, name),
                   state.Title(provider));

    async System.Threading.Tasks.Task Report(System.Threading.Tasks.Task<string?> work, string title)
    {
        if (await work is { } failure) Failed?.Invoke(L10n.Tr("{0}: switch failed", title), failure);
    }

    /// <summary>The selected provider: logo, name, plan and account, any incident or notice, then its limits.</summary>
    FrameworkElement UsageCard(CardModel card, bool interactive, bool hidePersonal = false)
    {
        var hide = hidePersonal || state.Settings.HidePersonal;
        var brand = Theme.Hex(card.Hex);
        var panel = new StackPanel { Opacity = card.IsStale ? 0.72 : 1 };

        var header = new DockPanel { Margin = new Thickness(2, 0, 2, 0) };
        var badge = PanelParts.LogoBadge(card.Id, card.Name, brand, 34, 22);
        badge.Margin = new Thickness(0, 0, 10, 0);
        DockPanel.SetDock(badge, Dock.Left);
        header.Children.Add(badge);
        if (interactive && card.DashboardURL is { } url)
        {
            var open = PanelParts.IconButton(Glyphs.Open, L10n.Tr("Open {0} usage dashboard", card.Name), () => Shell.Open(url));
            DockPanel.SetDock(open, Dock.Right);
            header.Children.Add(open);
        }
        var titles = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        var line = new StackPanel { Orientation = Orientation.Horizontal };
        line.Children.Add(PanelParts.Label(card.Name, 15, FontWeights.SemiBold));
        if (card.Badge is { Length: > 0 } plan)
            line.Children.Add(new Border
            {
                Child = PanelParts.Label(plan, 10, FontWeights.SemiBold, Theme.Secondary), Background = Theme.Well,
                CornerRadius = new CornerRadius(8), Padding = new Thickness(6, 1, 6, 2), Margin = new Thickness(6, 0, 0, 0),
                VerticalAlignment = VerticalAlignment.Center,
                // A plan's name reads left to right; a translated tag follows the panel.
                FlowDirection = plan.Any(letter => letter is >= '\u0590' and <= '\u05FF') ? FlowDirection.RightToLeft : FlowDirection.LeftToRight,
            });
        titles.Children.Add(line);
        var account = card.Account is { Length: > 0 } name ? L10n.Latin(Format.Personal(name, hide)) : null;
        var subtitle = string.Join(" · ", new[] { account, card.Subtitle }.Where(text => !string.IsNullOrEmpty(text)));
        if (subtitle.Length > 0) titles.Children.Add(PanelParts.Secondary(subtitle, 11, wrap: false));
        header.Children.Add(titles);
        panel.Children.Add(header);

        if (card.Incident is { } incident)
        {
            var notice = PanelParts.Notice(Glyphs.Bolt, incident.Title, incident.Major ? Theme.Red : Theme.Warning,
                                           interactive ? incident.Url : null, L10n.Tr("Status"),
                                           L10n.Tr("Reported problem at {0}, from its status page:", card.Name),
                                           interactive ? () => state.HideIncident(incident) : null,
                                           L10n.Tr("Hide until it is resolved"));
            notice.Margin = new Thickness(0, 10, 0, 0);
            panel.Children.Add(notice);
        }
        if (card.Notice is { } text)
        {
            var notice = PanelParts.Notice(card.NoticeIsError || card.NoticeIsWarning ? Glyphs.Warning : Glyphs.Info, text,
                                           card.NoticeIsError ? Theme.Red : card.NoticeIsWarning ? Theme.Warning : Theme.Secondary);
            notice.Margin = new Thickness(0, 10, 0, 0);
            panel.Children.Add(notice);
        }
        if (card.Limits.Count > 0 || card.Details.Count > 0 || card.Placeholder is not null)
        {
            var limits = new StackPanel();
            if (card.Limits.Count == 0 && card.Placeholder is { } placeholder)
                limits.Children.Add(PanelParts.Secondary(placeholder, 12));
            string? group = null;
            var now = DateTimeOffset.Now;
            for (var index = 0; index < card.Limits.Count; index++)
            {
                var limit = card.Limits[index];
                var spacing = index == 0 ? 0 : 14.0;
                if (limit.Group is { } heading && heading != group)
                {
                    var title = PanelParts.Label(L10n.Tr(heading), 13, FontWeights.SemiBold);
                    title.Margin = new Thickness(0, index == 0 ? 0 : 18, 0, 0);
                    limits.Children.Add(title);
                    spacing = 10;
                }
                group = limit.Group;
                var row = LimitRow(limit, now, interactive);
                row.Margin = new Thickness(0, spacing, 0, 0);
                limits.Children.Add(row);
            }
            if (card.Details.Count > 0)
            {
                if (card.Limits.Count > 0) limits.Children.Add(PanelParts.Divider(new Thickness(0, 14, 0, 10)));
                foreach (var (title, value, used) in card.Details) limits.Children.Add(DetailRow(title, value, used, state.Settings.ShowUsed));
            }
            var box = PanelParts.Card(limits, padding: 14);
            box.Margin = new Thickness(0, 10, 0, 0);
            panel.Children.Add(box);
        }
        return panel;
    }

    /// <summary>Title and pace, the bar with an even-burn tick when it matters, then what's left and the reset; both click to change how they read.</summary>
    FrameworkElement LimitRow(Limit limit, DateTimeOffset now, bool interactive)
    {
        var settings = state.Settings;
        var pace = limit.Pace(now);
        var grouped = limit.Group is not null;
        var row = new StackPanel();

        var top = new DockPanel();
        if (PaceNote(limit, pace) is { } note)
        {
            DockPanel.SetDock(note, Dock.Right);
            top.Children.Add(note);
        }
        // Under a group heading the title is secondary, as in Antigravity's Usage view.
        var title = L10n.Tr(limit.Title);
        top.Children.Add(grouped ? PanelParts.Label(title, 12, FontWeights.Medium, Theme.Secondary) : PanelParts.Label(title, 13, FontWeights.SemiBold));
        row.Children.Add(top);

        var bar = PanelParts.Bar(limit.Left, Theme.Bar(pace.Verdict), 7, settings.ShowUsed,
                                 pace.Verdict == Verdict.Comfortable ? null : pace.EvenLeft);
        bar.Margin = new Thickness(0, 7, 0, 7);
        row.Children.Add(bar);

        var bottom = new DockPanel();
        if (Format.Reset(limit.ResetsAt, settings.ResetAsClock) is { } reset)
        {
            var resetText = PanelParts.Secondary(reset, 12, wrap: false);
            UIElement resetElement = resetText;
            if (interactive)
                resetElement = Toggle(resetText, settings.ResetAsClock ? L10n.Tr("Show as countdown") : L10n.Tr("Show as clock time"),
                                      () => settings.ResetAsClock = !settings.ResetAsClock);
            DockPanel.SetDock(resetElement, Dock.Right);
            bottom.Children.Add(resetElement);
        }
        var share = PanelParts.Label(Format.Share(limit, settings.ShowUsed), 12, FontWeights.Medium);
        share.HorizontalAlignment = HorizontalAlignment.Left;
        bottom.Children.Add(interactive
            ? Toggle(share, settings.ShowUsed ? L10n.Tr("Show what's left") : L10n.Tr("Show what's used"), () => settings.ShowUsed = !settings.ShowUsed)
            : share);
        row.Children.Add(bottom);
        return row;
    }

    /// <summary>Text that flips a display setting for every value in the panel.</summary>
    FrameworkElement Toggle(FrameworkElement text, string tooltip, Action flip)
    {
        var holder = new Border { Child = text, Background = Brushes.Transparent, Cursor = Cursors.Hand, ToolTip = tooltip, HorizontalAlignment = HorizontalAlignment.Left };
        holder.MouseLeftButtonUp += (_, _) => { flip(); state.SettingsChanged(); };
        return holder;
    }

    /// <summary>"~30% left at reset", "~5% spare" in yellow, or "Limit in 2h 10m" in red.</summary>
    static FrameworkElement? PaceNote(Limit limit, Pace pace)
    {
        switch (pace.Verdict)
        {
            case Verdict.Comfortable when pace.ProjectedLeft is { } left:
                return PanelParts.Secondary(L10n.Tr("~{0}% left at reset", Math.Round(left)), 11, wrap: false);
            case Verdict.Tight when pace.ProjectedLeft is { } left:
                return PanelParts.Label(L10n.Tr("~{0}% spare", Math.Max(1, Math.Round(left))), 11, FontWeights.Medium, Theme.Warning);
            case Verdict.Over:
                var stack = new StackPanel { Orientation = Orientation.Horizontal };
                var flame = PanelParts.Glyph(Glyphs.Flame, 11, Theme.Red);
                flame.Margin = new Thickness(0, 0, 4, 0);
                stack.Children.Add(flame);
                var at = Math.Round(limit.Left ?? 0) <= 0 ? null : pace.RunsOutAt ?? limit.ResetsAt;
                stack.Children.Add(PanelParts.Label(Format.LimitIn(at), 11, FontWeights.Medium, Theme.Red));
                return stack;
            default:
                return null;
        }
    }

    /// <summary>"Extra usage        $12.40 of $50.00", with a thin bar when capped.</summary>
    static UIElement DetailRow(string title, string value, double? used, bool showUsed)
    {
        var row = new DockPanel();
        var text = PanelParts.Label(value, 12, FontWeights.SemiBold);
        if (!Rtl.HasHebrew(value)) Rtl.Ltr(text); // a price from the engine, "$3.20"
        DockPanel.SetDock(text, Dock.Right);
        row.Children.Add(text);
        row.Children.Add(PanelParts.Label(title, 12, FontWeights.Medium, Theme.Secondary));
        var stack = new StackPanel { Margin = new Thickness(0, 0, 0, 8) };
        stack.Children.Add(row);
        if (used is { } share)
        {
            var bar = PanelParts.Bar(100 - share, Theme.Bar(new Limit(title, 100 - share, null).Level), 4, showUsed);
            bar.Margin = new Thickness(0, 5, 0, 0);
            stack.Children.Add(bar);
        }
        return stack;
    }

    // MARK: Accounts

    const double ColumnWidth = 64;

    /// <summary>
    /// "Switch Account": the other accounts, most left first, with "5h" and
    /// "Week" over each row's two windows. Clicking a row switches to it.
    /// </summary>
    UIElement Accounts(List<AccountEntry> accounts, Brush tint, Action<string> choose)
    {
        var sorted = AccountEntry.Sorted(accounts);
        var best = AccountEntry.Leader(sorted);
        var now = DateTimeOffset.Now;
        var showsResets = sorted.Any(account => account.Session?.PendingReset(now) is not null || account.Weekly?.PendingReset(now) is not null);
        var panel = new StackPanel();

        var heading = new DockPanel { Margin = new Thickness(4, 0, 12, 6) };
        foreach (var column in new[] { L10n.Tr("Week"), L10n.Tr("5h") })
        {
            var label = PanelParts.Label(column, 10, FontWeights.Medium, Theme.Tertiary);
            label.Width = ColumnWidth;
            label.Margin = new Thickness(10, 0, 0, 0);
            DockPanel.SetDock(label, Dock.Right);
            heading.Children.Add(label);
        }
        heading.Children.Add(PanelParts.Label(L10n.Tr("Switch Account"), 11, FontWeights.SemiBold, Theme.Secondary));
        panel.Children.Add(heading);

        var list = new StackPanel();
        for (var index = 0; index < sorted.Count; index++)
        {
            if (index > 0) list.Children.Add(PanelParts.Divider(new Thickness(44, 0, 8, 0)));
            list.Children.Add(AccountRow(sorted[index], tint, sorted[index] == best, showsResets, now, choose));
        }
        panel.Children.Add(PanelParts.Card(list, padding: 4));
        return panel;
    }

    UIElement AccountRow(AccountEntry account, Brush tint, bool isBest, bool showsResets, DateTimeOffset now, Action<string> choose)
    {
        var hide = state.Settings.HidePersonal;
        var title = Format.Personal(account.Title, hide);
        var row = new DockPanel();

        var initials = PanelParts.Label(AccountEntry.Initials(account.Title), 10, FontWeights.Bold, tint);
        initials.HorizontalAlignment = HorizontalAlignment.Center;
        var arrow = PanelParts.Glyph(Glyphs.Arrow, 11, Brushes.White);
        arrow.Visibility = Visibility.Collapsed;
        var avatar = new Border
        {
            Width = 26, Height = 26, CornerRadius = new CornerRadius(13), Background = Theme.Faint(tint, 36),
            Child = new Grid { Children = { initials, arrow } }, Margin = new Thickness(0, 0, 10, 0), VerticalAlignment = VerticalAlignment.Center,
        };
        DockPanel.SetDock(avatar, Dock.Left);
        row.Children.Add(avatar);

        foreach (var limit in new[] { account.Weekly, account.Session })
        {
            var column = WindowColumn(limit, showsResets, now);
            DockPanel.SetDock(column, Dock.Right);
            row.Children.Add(column);
        }

        var names = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        names.Children.Add(PanelParts.Label(L10n.Latin(title), 12.5, FontWeights.Medium));
        if (isBest) names.Children.Add(PanelParts.Label(L10n.Tr("Most left"), 9.5, FontWeights.SemiBold, Theme.Green));
        row.Children.Add(names);

        var tooltip = string.Join("\n", title, TooltipLine(L10n.Tr("Session (5h)"), account.Session), TooltipLine(L10n.Tr("Weekly"), account.Weekly));
        var clickable = PanelParts.Clickable(row, () => choose(account.Id), tooltip, padding: new Thickness(8, 7, 8, 7));
        clickable.IsEnabled = state.Busy is null;
        clickable.MouseEnter += (_, _) =>
        {
            if (!clickable.IsEnabled) return;
            avatar.Background = tint;
            initials.Visibility = Visibility.Collapsed;
            arrow.Visibility = Visibility.Visible;
        };
        clickable.MouseLeave += (_, _) =>
        {
            avatar.Background = Theme.Faint(tint, 36);
            initials.Visibility = Visibility.Visible;
            arrow.Visibility = Visibility.Collapsed;
        };
        return clickable;
    }

    string TooltipLine(string name, Limit? limit)
    {
        if (limit?.Left is not { } left) return L10n.Tr("{0}: no data yet", name);
        var text = name + ": " + Format.Share(left, false);
        return Format.Reset(limit.ResetsAt, state.Settings.ResetAsClock) is { } reset ? text + " · " + reset : text;
    }

    /// <summary>"62%" over a bar, then when it resets, once the window has been used.</summary>
    FrameworkElement WindowColumn(Limit? limit, bool showsReset, DateTimeOffset now)
    {
        var verdict = limit?.Level ?? Verdict.Comfortable;
        var shown = limit?.Left is { } left && state.Settings.ShowUsed ? 100 - left : limit?.Left;
        var column = new StackPanel { Width = ColumnWidth, Margin = new Thickness(10, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
        var percent = PanelParts.Number(Format.Percent(shown), 11, FontWeights.Medium,
                                        verdict == Verdict.Comfortable ? Theme.Text : Theme.VerdictText(verdict));
        percent.HorizontalAlignment = HorizontalAlignment.Left; // the side the bar fills from, in either direction
        column.Children.Add(percent);
        var bar = PanelParts.Bar(limit?.Left, Theme.Bar(verdict), 4, state.Settings.ShowUsed);
        bar.Margin = new Thickness(0, 3, 0, 0);
        column.Children.Add(bar);
        if (showsReset)
        {
            var date = limit?.PendingReset(now);
            var reset = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 3, 0, 0), Opacity = date is null ? 0 : 1 };
            reset.Children.Add(PanelParts.Glyph(Glyphs.Refresh, 7.5));
            var text = PanelParts.Number(date is { } at ? Format.ShortReset(at, state.Settings.ResetAsClock) : " ", 9.5, FontWeights.Medium, Theme.Secondary);
            text.Margin = new Thickness(2, 0, 0, 0);
            text.FlowDirection = Rtl.Flow;
            reset.Children.Add(text);
            column.Children.Add(reset);
        }
        return column;
    }

    /// <summary>After a profile's first sign-in its sessions sit apart from the
    /// shared list until a relink, which needs Claude closed for a moment.</summary>
    UIElement RelinkHint()
    {
        var panel = new StackPanel();
        panel.Children.Add(PanelParts.Secondary(L10n.Tr("The shared session list isn't joined to this account yet. Claude closes and opens again."), 11));
        var button = PanelParts.PillButton(L10n.Tr("Join the shared list"), async () =>
            await Report(state.PerformAsync(L10n.Tr("Joining the shared session list"), "shared-history", "relink"), L10n.Tr("Shared session history")),
            state.Busy is null);
        button.Margin = new Thickness(0, 8, 0, 0);
        panel.Children.Add(button);
        return PanelParts.Card(panel, padding: 10);
    }

    UIElement ClaudeCodePicker(List<NamedProfile> profiles)
    {
        static string Title(NamedProfile profile) => profile.Name is { } name ? L10n.Latin(name) : L10n.Tr("Default");
        var row = new DockPanel();
        var items = profiles.Select(profile => (Title(profile), profile.Active, (Action)(async () =>
            await Report(state.PerformAsync(L10n.Tr("Switching Claude Code"), "switch", "claude-cli", profile.Name ?? "default"), "Claude Code")))).ToArray();
        var active = profiles.FirstOrDefault(profile => profile.Active);
        var picker = PanelParts.MenuButton(active is null ? "—" : Title(active), items, state.Busy is null);
        picker.Margin = new Thickness(0, -3, -6, -3);
        DockPanel.SetDock(picker, Dock.Right);
        row.Children.Add(picker);
        var label = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        var terminal = PanelParts.Glyph(Glyphs.Terminal, 13, Theme.Text);
        terminal.Margin = new Thickness(0, 0, 6, 0);
        label.Children.Add(terminal);
        label.Children.Add(PanelParts.Label("Claude Code", 12, FontWeights.Medium));
        row.Children.Add(label);
        return PanelParts.Card(row, padding: 8);
    }

    // MARK: Actions

    UIElement ActionRow(CardModel card)
    {
        var tiles = new List<UIElement>();
        var idle = state.Busy is null;
        switch (card.Id)
        {
            case "claude":
                tiles.Add(state.Lists?.Claude is { Count: > 0 }
                    ? PanelParts.ActionTile(Glyphs.AddPerson, L10n.Tr("New Profile"), ShowSettings)
                    : PanelParts.ActionTile(Glyphs.AddPerson, L10n.Tr("Set Up"), ShowSettings));
                break;
            case "codex":
                tiles.Add(PanelParts.ActionTile(Glyphs.AddPerson, L10n.Tr("Add Account"), () => { Hide(); CodexSignIn.Start(state, Failed); }, idle));
                break;
        }
        tiles.Add(PanelParts.ActionTile(Glyphs.Refresh, state.IsRefreshing ? L10n.Tr("Refreshing…") : L10n.Tr("Refresh"),
                                        () => _ = state.RefreshAsync(force: true)));
        if (card.Id is not ("claude" or "codex") && card.DashboardURL is { } url)
            tiles.Add(PanelParts.ActionTile(Glyphs.Chart, L10n.Tr("Dashboard"), () => { Hide(); Shell.Open(url); }));
        tiles.Add(PanelParts.ActionTile(Glyphs.Picture, L10n.Tr("Copy Image"), () => CopyImage(card)));
        tiles.Add(PanelParts.ActionTile(Glyphs.Sliders, L10n.Tr("Manage"), ShowSettings));
        var row = new System.Windows.Controls.Primitives.UniformGrid { Rows = 1, Margin = new Thickness(-4, 0, -4, 0) };
        foreach (var tile in tiles) row.Children.Add(tile);
        return row;
    }

    void ShowSettings()
    {
        Hide();
        OpenSettings?.Invoke();
    }

    UIElement Footer()
    {
        var row = new DockPanel();
        var settings = state.Settings;
        var buttons = new StackPanel { Orientation = Orientation.Horizontal };
        buttons.Children.Add(PanelParts.IconButton(Glyphs.Bars, settings.ShowUsed ? L10n.Tr("Show what's left") : L10n.Tr("Show what's used"),
            () => { settings.ShowUsed = !settings.ShowUsed; state.SettingsChanged(); }));
        buttons.Children.Add(PanelParts.IconButton(settings.HidePersonal ? Glyphs.EyeOff : Glyphs.Eye,
            settings.HidePersonal ? L10n.Tr("Show email addresses") : L10n.Tr("Hide email addresses"),
            () => { settings.HidePersonal = !settings.HidePersonal; settings.Save(); Build(); }));
        buttons.Children.Add(PanelParts.IconButton(Glyphs.Gear, L10n.Tr("Settings") + " (Ctrl+,)", ShowSettings));
        buttons.Children.Add(PanelParts.IconButton(Glyphs.Power, L10n.Tr("Quit Agent Profiles") + " (Ctrl+Q)", () => QuitRequested?.Invoke()));
        DockPanel.SetDock(buttons, Dock.Right);
        row.Children.Add(buttons);
        var name = PanelParts.Label("Agent Profiles", 11, FontWeights.Medium, Theme.Tertiary);
        name.Margin = new Thickness(4, 0, 0, 0);
        row.Children.Add(name);
        return row;
    }

    // MARK: Overview

    /// <summary>Every provider at a glance, the one closest to running out first. Clicking a row opens its tab.</summary>
    UIElement OverviewList()
    {
        var cards = TabIds().Where(id => id != Overview).Select(Card)
            .Select((card, order) => (card, order))
            .OrderBy(entry => entry.card.Tightest ?? 101).ThenBy(entry => entry.order)
            .Select(entry => entry.card).ToList();
        var panel = new StackPanel();
        var heading = PanelParts.Label(L10n.Tr("Closest to running out first"), 11, FontWeights.SemiBold, Theme.Secondary);
        heading.Margin = new Thickness(4, 0, 0, 5);
        panel.Children.Add(heading);
        var list = new StackPanel();
        for (var index = 0; index < cards.Count; index++)
        {
            if (index > 0) list.Children.Add(PanelParts.Divider(new Thickness(44, 0, 8, 0)));
            list.Children.Add(OverviewRow(cards[index]));
        }
        panel.Children.Add(PanelParts.Card(list, padding: 4));
        return panel;
    }

    UIElement OverviewRow(CardModel card)
    {
        var settings = state.Settings;
        var row = new DockPanel();
        var brand = Theme.Hex(card.Hex);
        var logo = PanelParts.LogoBadge(card.Id, card.Name, brand, 28, 15);
        logo.Margin = new Thickness(0, 0, 10, 0);
        DockPanel.SetDock(logo, Dock.Left);
        row.Children.Add(card.Incident is null ? logo : WithDot(logo, card.Id));

        var meters = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        if (card.Limits.Count == 0) meters.Children.Add(PanelParts.Glyph(L10n.IsRightToLeft ? '\uE76B' : '\uE76C', 10, Theme.Tertiary)); // a chevron toward the tab
        foreach (var limit in card.Limits.Take(2))
        {
            var line = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, meters.Children.Count == 0 ? 0 : 5, 0, 0) };
            var shortTitle = PanelParts.Label(Short(limit.Title), 9, FontWeights.SemiBold, Theme.Tertiary);
            shortTitle.Width = 30;
            shortTitle.TextAlignment = TextAlignment.Right;
            line.Children.Add(shortTitle);
            var bar = PanelParts.Bar(limit.Left, Theme.Bar(limit.Level), 4, settings.ShowUsed);
            bar.Width = 50;
            bar.Margin = new Thickness(6, 0, 6, 0);
            line.Children.Add(bar);
            var shown = limit.Left is { } left && settings.ShowUsed ? 100 - left : limit.Left;
            var percent = PanelParts.Number(Format.Percent(shown), 10.5, FontWeights.Medium, Theme.VerdictText(limit.Level));
            percent.MinWidth = 34;
            percent.TextAlignment = TextAlignment.Right;
            line.Children.Add(percent);
            meters.Children.Add(line);
        }
        DockPanel.SetDock(meters, Dock.Right);
        row.Children.Add(meters);

        var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        text.Children.Add(PanelParts.Label(card.Name, 12.5, FontWeights.SemiBold));
        var soonest = card.Limits.Take(2).Select(limit => limit.ResetsAt).Where(at => at > DateTimeOffset.Now).Min();
        var subtitle = card.Limits.Count == 0 && (card.Notice ?? card.Placeholder) is { } message ? message
            : card.Account is { Length: > 0 } account ? L10n.Latin(Format.Personal(account, settings.HidePersonal)) : card.Badge ?? "";
        // "↻ 1h 59m · account": the soonest reset of the two limits shown, then who.
        var resetLine = new DockPanel();
        if (soonest is { } reset)
        {
            var when = new StackPanel { Orientation = Orientation.Horizontal };
            when.Children.Add(PanelParts.Glyph(Glyphs.Refresh, 8.5));
            var countdown = PanelParts.Secondary(Format.ShortReset(reset, settings.ResetAsClock) + (subtitle.Length > 0 ? " · " : ""), 10.5, wrap: false);
            countdown.Margin = new Thickness(3, 0, 0, 0);
            when.Children.Add(countdown);
            DockPanel.SetDock(when, Dock.Left);
            resetLine.Children.Add(when);
        }
        var detail = PanelParts.Secondary(subtitle, 10.5, wrap: false);
        if (card.NoticeIsError && card.Limits.Count == 0) detail.Foreground = Theme.Red;
        resetLine.Children.Add(detail);
        text.Children.Add(resetLine);
        row.Children.Add(text);

        var tooltip = string.Join("\n", card.Limits.Select(limit =>
        {
            var name = limit.Group is { } group ? L10n.Tr(group) + " · " + L10n.Tr(limit.Title) : L10n.Tr(limit.Title);
            return TooltipLine(name, limit);
        }));
        var target = card.Id;
        row.Opacity = card.IsStale ? 0.7 : 1;
        return PanelParts.Clickable(row, () => Select(target), tooltip.Length > 0 ? tooltip : null, padding: new Thickness(8, 7, 8, 7));
    }

    /// <summary>Short labels for the meters: "5h", "Wk", "Mo", "Day", else the first word.</summary>
    static string Short(string title) =>
        title is "Session" or "5h limit" || title == L10n.Tr("Session") ? L10n.Tr("5h")
        : title is "Weekly" or "Weekly limit" || title == L10n.Tr("Weekly") ? L10n.Tr("Wk")
        : title == "Monthly" ? L10n.Tr("Mo")
        : title == "Daily" ? L10n.Tr("Day")
        : L10n.Tr(title).Split(' ')[0];

    // MARK: Image

    /// <summary>The card as a picture on the clipboard, email addresses masked, to share without the panel.</summary>
    void CopyImage(CardModel card)
    {
        var image = Render(UsageCard(card with { Notice = null }, interactive: false, hidePersonal: true), PanelWidth, padding: 16);
        try
        {
            Clipboard.SetImage(image);
        }
        catch (System.Runtime.InteropServices.COMException exception)
        {
            Failed?.Invoke(L10n.Tr("Copy Image"), exception.Message);
        }
    }

    /// <summary>An element drawn on the panel's background at twice the screen's resolution.</summary>
    internal static BitmapSource Render(FrameworkElement element, double width, double padding)
    {
        var root = new Border { Child = element, Background = Theme.Window, Padding = new Thickness(padding), Width = width + padding * 2 };
        Rtl.Apply(root);
        root.Measure(new Size(root.Width, double.PositiveInfinity));
        root.Arrange(new Rect(root.DesiredSize));
        root.UpdateLayout();
        const double scale = 2;
        var bitmap = new RenderTargetBitmap((int)Math.Ceiling(root.ActualWidth * scale), (int)Math.Ceiling(root.ActualHeight * scale),
                                            96 * scale, 96 * scale, PixelFormats.Pbgra32);
        bitmap.Render(root);
        bitmap.Freeze();
        return bitmap;
    }

    /// <summary>
    /// For screenshots and checks: the whole panel on the given tab, saved as a
    /// PNG without showing a window (<c>AgentProfiles.exe --snapshot file.png [tab]</c>).
    /// </summary>
    public void SaveSnapshot(string path, string? tab)
    {
        selected = tab ?? state.DisplayedId;
        Build();
        var panel = (Border)Content;
        Content = null;
        var image = Render(panel, PanelWidth + 24, padding: 0);
        Content = panel;
        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(image));
        using var file = File.Create(path);
        encoder.Save(file);
    }
}

/// <summary>Adding a Codex account: <c>codex login</c> in its own console, so it can show its sign-in link and wait.</summary>
public static class CodexSignIn
{
    public static void Start(AppState state, Action<string, string>? failed)
    {
        var start = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "cmd.exe"))
        {
            UseShellExecute = true,
            Arguments = $"/d /c title Agent Profiles - Codex sign-in & \"{state.Engine.Executable}\" login codex & pause",
        };
        try
        {
            using var process = Process.Start(start);
            process?.WaitForExitAsync().ContinueWith(_ => Application.Current.Dispatcher.Invoke(() => _ = state.RefreshAsync(force: true)));
        }
        catch (System.ComponentModel.Win32Exception exception)
        {
            failed?.Invoke(L10n.Tr("Codex sign-in could not start"), exception.Message);
        }
    }
}
