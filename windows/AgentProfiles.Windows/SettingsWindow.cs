using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace AgentProfiles.Windows;

/// <summary>
/// Settings, laid out like the Mac app's: a sidebar (General, the system tray,
/// a page per provider with how much it has left, About) next to the chosen
/// page, drawn as grouped cards. The pages are in SettingsAppPages.cs and
/// SettingsProviderPages.cs.
/// </summary>
public sealed partial class SettingsWindow : Window
{
    const double WindowWidth = 760, WindowHeight = 580, SidebarWidth = 200;
    const string General = "general", Tray = "tray", Claude = "claude", Codex = "codex", About = "about";

    readonly AppState state;
    readonly StackPanel sidebar = new() { Margin = new Thickness(10, 12, 10, 12) };
    readonly StackPanel content = new() { Margin = new Thickness(20, 16, 20, 4) };
    readonly ScrollViewer detail;
    readonly DispatcherTimer clock = new() { Interval = TimeSpan.FromSeconds(30) };
    /// <summary>Text typed but not yet acted on, kept across the rebuilds a refresh causes.</summary>
    readonly Dictionary<string, string> drafts = [];
    readonly Dictionary<string, TextBox> fields = [];
    string page = General;

    public event Action<string, string>? Failed;

    public SettingsWindow(AppState state)
    {
        this.state = state;
        Title = L10n.Tr("Agent Profiles Settings");
        Rtl.Apply(this);
        Width = WindowWidth;
        Height = WindowHeight;
        MinWidth = 740;
        MinHeight = 540;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;

        var layout = new Grid();
        layout.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(SidebarWidth) });
        layout.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        layout.Children.Add(new Border
        {
            Child = PanelParts.Scroller(sidebar), Background = Theme.Hover, BorderBrush = Theme.CardBorder,
            BorderThickness = new Thickness(0, 0, 1, 0),
        });
        detail = PanelParts.Scroller(content);
        Grid.SetColumn(detail, 1);
        layout.Children.Add(detail);
        Content = layout;

        SourceInitialized += (_, _) => DarkTitleBar(this);
        Action changed = () => { if (IsVisible) Build(); };
        state.Changed += changed;
        clock.Tick += (_, _) => Build(); // countdowns move with the clock
        IsVisibleChanged += (_, _) => { if (IsVisible) clock.Start(); else clock.Stop(); };
        Closed += (_, _) => { state.Changed -= changed; clock.Stop(); };
        Build();
        _ = state.LoadProviderInfosAsync();
    }

    /// <summary>Opens a page: "general", "tray", "claude", "codex", a provider's id or "about".</summary>
    public void Open(string id)
    {
        page = id;
        Build();
        detail.ScrollToTop();
    }

    void Build()
    {
        Background = Theme.Window;
        // A refresh can land while a name is being typed: put the cursor back afterwards.
        var typing = fields.FirstOrDefault(field => field.Value.IsKeyboardFocused);
        var caret = typing.Value?.CaretIndex ?? 0;
        fields.Clear();

        BuildSidebar();
        content.Children.Clear();
        if (state.Busy is { } busy) AddNotice(Glyphs.Refresh, busy + "…", Theme.Accent);
        switch (page)
        {
            case General: GeneralPage(); break;
            case Tray: TrayPage(); break;
            case Claude: ClaudePage(); break;
            case Codex: CodexPage(); break;
            case About: AboutPage(); break;
            default: ProviderPage(page); break;
        }

        if (typing.Key is { } key && fields.TryGetValue(key, out var box))
            Dispatcher.InvokeAsync(() => { box.Focus(); box.CaretIndex = caret; }, DispatcherPriority.Input);
    }

    void Add(UIElement element) => content.Children.Add(element);

    void AddNotice(char glyph, string text, Brush color)
    {
        var notice = PanelParts.Notice(glyph, text, color);
        notice.Margin = new Thickness(0, 0, 0, 14);
        Add(notice);
    }

    // MARK: Sidebar

    void BuildSidebar()
    {
        sidebar.Children.Clear();
        SidebarRow(General, L10n.Tr("General"), () => SettingsParts.Tile(Theme.Hex("#8E8E93"), PanelParts.Glyph(Glyphs.Gear, 13, Brushes.White)));
        SidebarRow(Tray, L10n.Tr("System Tray"), () => SettingsParts.Tile(Theme.Hex("#48484A"), PanelParts.Glyph(Glyphs.Bars, 13, Brushes.White)));

        var heading = PanelParts.Label(L10n.Tr("Providers"), 11, FontWeights.SemiBold, Theme.Secondary);
        heading.Margin = new Thickness(8, 14, 8, 4);
        sidebar.Children.Add(heading);
        foreach (var id in new[] { Claude, Codex }.Concat(state.ProviderInfos.Select(provider => provider.Id)))
        {
            var name = state.Title(id);
            // Grok's brand gray would read as turned off, so its tile is near-black.
            var tint = id == "grok" ? Theme.Hex("#292929") : Tint(id);
            var (status, off) = RowState(id);
            SidebarRow(id, name, () => SettingsParts.Tile(tint, PanelParts.Logo(id, name, Brushes.White, 13), off), status, off);
        }
        if (state.ProviderInfos.Count == 0)
        {
            var note = PanelParts.Secondary(state.Errors.GetValueOrDefault("providers") ?? L10n.Tr("Looking for providers…"), 11);
            note.Margin = new Thickness(8, 4, 8, 4);
            sidebar.Children.Add(note);
        }

        sidebar.Children.Add(new Border { Height = 14 });
        SidebarRow(About, L10n.Tr("About"), () => SettingsParts.Tile(Theme.Hex("#8E8E93"), PanelParts.Glyph(Glyphs.Info, 13, Brushes.White)));
    }

    /// <summary>A page's row: its tile, its name, and at the end how its provider is doing.</summary>
    void SidebarRow(string id, string title, Func<FrameworkElement> icon, Func<bool, FrameworkElement>? status = null, bool off = false)
    {
        var on = id == page;
        var row = new DockPanel();
        var tile = icon();
        tile.Margin = new Thickness(0, 0, 8, 0);
        DockPanel.SetDock(tile, Dock.Left);
        row.Children.Add(tile);
        if (status is not null)
        {
            var mark = status(on);
            mark.Margin = new Thickness(4, 0, 0, 0);
            DockPanel.SetDock(mark, Dock.Right);
            row.Children.Add(mark);
        }
        row.Children.Add(PanelParts.Label(title, 12.5, FontWeights.Normal,
                                          on ? Brushes.White : off ? Theme.Secondary : Theme.Text));
        var clickable = PanelParts.Clickable(row, () => Open(id), radius: 6, padding: new Thickness(6, 4, 8, 4));
        if (on)
        {
            clickable.Background = Theme.Accent;
            clickable.MouseEnter += (_, _) => clickable.Background = Theme.Accent;
            clickable.MouseLeave += (_, _) => clickable.Background = Theme.Accent;
        }
        clickable.Margin = new Thickness(0, 0, 0, 2);
        sidebar.Children.Add(clickable);
    }

    /// <summary>"Off", a warning, or the share left on the limit closest to running out, with a small ring.</summary>
    (Func<bool, FrameworkElement>? Status, bool Off) RowState(string id)
    {
        if (id is not (Claude or Codex) && !state.Settings.EnabledProviders.Contains(id))
            return (selected => PanelParts.Label(L10n.Tr("Off"), 11, FontWeights.Normal,
                                                 selected ? Brushes.White : Theme.Secondary), true);

        var error = id switch
        {
            Claude => null,
            Codex => state.Usage?.Codex?.Error,
            _ => state.Providers.FirstOrDefault(provider => provider.Id == id) is { Error: { } message, Windows: null or [] }
                ? message : null,
        };
        if (error is not null)
            return (selected =>
            {
                var glyph = PanelParts.Glyph(Glyphs.Warning, 12, selected ? Brushes.White : Theme.Orange);
                glyph.ToolTip = error;
                return glyph;
            }, false);

        var tightest = Limits(id).Where(limit => limit.Left is not null).MinBy(limit => limit.Left);
        if (tightest is null) return (null, false);
        return (selected =>
        {
            var used = state.Settings.ShowUsed;
            var shown = used ? 100 - tightest.Left!.Value : tightest.Left!.Value;
            var line = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                ToolTip = SettingsParts.FullTitle(tightest) + ": " + Format.Share(tightest.Left, used),
            };
            var percent = PanelParts.Number(Format.Percent(shown), 10.5, FontWeights.Normal, selected ? Brushes.White : Theme.Secondary);
            percent.Margin = new Thickness(0, 0, 5, 0);
            line.Children.Add(percent);
            line.Children.Add(SettingsParts.Ring(shown,
                selected ? Brushes.White : Theme.Bar(tightest.Pace(DateTimeOffset.Now).Verdict),
                selected ? Theme.Faint(Brushes.White, 77) : Theme.Track, 14, 2.5));
            return line;
        }, false);
    }

    Brush Tint(string id) => Theme.Hex(id switch
    {
        Claude => "#D97757",
        Codex => "#4C6EF5",
        _ => state.ProviderInfos.FirstOrDefault(info => info.Id == id)?.BrandHex ?? "#808080",
    });

    /// <summary>A provider's limits as last read, in the order its header shows them.</summary>
    List<Limit> Limits(string id)
    {
        const double fiveHours = 5 * 3600, oneWeek = 7 * 86400;
        IEnumerable<Limit?> limits = [];
        switch (id)
        {
            case Claude when state.ActiveClaude?.Usage is { } claude:
                limits = new[]
                {
                    Limit.From(L10n.Tr("Session"), claude.Session, fiveHours),
                    Limit.From(L10n.Tr("Weekly"), claude.Weekly, oneWeek),
                }.Concat((claude.Scoped ?? []).Select(scoped =>
                    Limit.From(L10n.Tr("Weekly · {0}", scoped.Name ?? L10n.Tr("Model")), scoped, oneWeek)));
                // Old numbers say nothing about what is left now, as in the panel.
                if (state.IsStale(claude)) limits = limits.Select(limit => limit?.Outdated(DateTimeOffset.Now));
                break;
            case Codex when state.Usage?.Codex is { Error: null } codex:
                limits = new[]
                {
                    Limit.From(L10n.Tr("Session"), codex.Session, fiveHours),
                    Limit.From(L10n.Tr("Weekly"), codex.Weekly, oneWeek),
                }.Concat((codex.Additional ?? []).Select(extra => Limit.From(extra.Name ?? L10n.Tr("Model"), extra)));
                break;
            case not (Claude or Codex) when state.Providers.FirstOrDefault(entry => entry.Id == id) is { } provider:
                limits = (provider.Windows ?? [])
                    .Select(window => new Limit(window.Title, window.Left, window.ResetsAt, window.WindowSeconds, window.Group));
                break;
        }
        return limits.OfType<Limit>().ToList();
    }

    // MARK: Rows and actions

    /// <summary>A name to type and a button that acts on it.</summary>
    UIElement NameRow(string title, string initial, string action, Func<string, System.Threading.Tasks.Task<string?>> perform)
    {
        var key = page + "\n" + title;
        var (field, box) = PanelParts.TextField(drafts.GetValueOrDefault(key, initial), L10n.Tr("Name"), 140);
        fields[key] = box;
        box.TextChanged += (_, _) => drafts[key] = box.Text;
        async void Run()
        {
            var name = box.Text.Trim();
            if (name.Length == 0) { box.Focus(); return; }
            if (state.Busy is not null) return;
            drafts.Remove(key);
            if (await perform(name) is { } failure)
            {
                drafts[key] = name;
                Build();
                Failed?.Invoke(L10n.Tr("{0} failed", title), failure);
            }
        }
        box.KeyDown += (_, e) => { if (e.Key == System.Windows.Input.Key.Enter) Run(); };
        var controls = new StackPanel { Orientation = Orientation.Horizontal };
        controls.Children.Add(field);
        var button = PanelParts.PillButton(action, Run, state.Busy is null, primary: true);
        button.Margin = new Thickness(8, 0, 0, 0);
        controls.Children.Add(button);
        return SettingsParts.Row(title, null, controls);
    }

    /// <summary>Asks the engine for a change and says so if it failed.</summary>
    async void Perform(string busy, string failureTitle, params string[] arguments)
    {
        if (await state.PerformAsync(busy, arguments) is { } failure) Failed?.Invoke(failureTitle, failure);
    }

    /// <summary>Saves, tells the tray icon and the panel, and redraws (through <see cref="AppState.Changed"/>).</summary>
    void Change(Action change)
    {
        change();
        state.SettingsChanged();
        if (!IsVisible) Build();
    }

    // MARK: Window chrome and snapshots

    [DllImport("dwmapi.dll")]
    static extern int DwmSetWindowAttribute(IntPtr window, int attribute, ref int value, int size);

    /// <summary>A dark title bar in dark mode, so the window doesn't wear a white strip over a dark page.</summary>
    static void DarkTitleBar(Window window)
    {
        if (Theme.IsLight) return;
        var handle = new WindowInteropHelper(window).Handle;
        var on = 1;
        // DWMWA_USE_IMMERSIVE_DARK_MODE: 20 on current Windows, 19 on early Windows 10 builds.
        if (DwmSetWindowAttribute(handle, 20, ref on, sizeof(int)) != 0)
            DwmSetWindowAttribute(handle, 19, ref on, sizeof(int));
    }

    /// <summary>
    /// For screenshots and checks: the sidebar and the whole of one page as a PNG,
    /// without showing the window (<c>AgentProfiles.exe --snapshot-settings file.png [page]</c>).
    /// </summary>
    public void SaveSnapshot(string path, string? id = null)
    {
        Open(id ?? General);
        var layout = (FrameworkElement)Content;
        Content = null;
        layout.MinHeight = WindowHeight;
        var image = PanelWindow.Render(layout, WindowWidth, padding: 0);
        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(image));
        using var file = File.Create(path);
        encoder.Save(file);
    }
}
