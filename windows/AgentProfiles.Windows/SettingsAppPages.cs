using System;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace AgentProfiles.Windows;

/// <summary>The pages that are not about one provider: General, the system tray and About.</summary>
public sealed partial class SettingsWindow
{
    // MARK: General

    void GeneralPage()
    {
        var settings = state.Settings;
        Add(SettingsParts.Section(L10n.Tr("Panel"), L10n.Tr("Clicking a percentage or a reset time in the panel flips it too."),
            SettingsParts.SwitchRow(L10n.Tr("Show estimated cost"),
                L10n.Tr("Priced from the local Claude Code and Codex logs on this PC."),
                settings.ShowCost, on => Change(() => settings.ShowCost = on)),
            SettingsParts.SwitchRow(L10n.Tr("Show used instead of left"),
                L10n.Tr("The panel, the icon's bars and its tooltip show how much is used."),
                settings.ShowUsed, on => Change(() => settings.ShowUsed = on)),
            SettingsParts.SwitchRow(L10n.Tr("Show resets as clock times"),
                L10n.Tr("“Resets 15:40” instead of “Resets in 2h 5m”."),
                settings.ResetAsClock, on => Change(() => settings.ResetAsClock = on)),
            SettingsParts.SwitchRow(L10n.Tr("Hide email addresses"), L10n.Tr("Helps when sharing your screen."),
                settings.HidePersonal, on => Change(() => settings.HidePersonal = on)),
            SettingsParts.SwitchRow(L10n.Tr("Show provider status incidents"),
                L10n.Tr("From each provider's public status page. Hide one with its ✕ until it is resolved."),
                settings.ShowIncidents, on => Change(() =>
                {
                    settings.ShowIncidents = on;
                    _ = state.RefreshIncidentsAsync();
                }))));

        var chosen = L10n.Parse(settings.Language);
        var languages = new[] { AppLanguage.System, AppLanguage.English, AppLanguage.Hebrew }
            .Select(option => (L10n.Title(option), option == chosen, (Action)(() => Change(() => settings.Language = L10n.Code(option)))))
            .ToArray();
        Add(SettingsParts.Section(L10n.Tr("Language"), null,
            SettingsParts.Row(L10n.Tr("Language"), L10n.Tr("Language changes take effect after restarting Agent Profiles."),
                PanelParts.MenuButton(L10n.Title(chosen), languages))));

        Add(SettingsParts.Section(L10n.Tr("Startup"), null,
            SettingsParts.SwitchRow(L10n.Tr("Launch at sign-in"), null, Startup.IsEnabled, on => Startup.Set(on))));

        Add(SettingsParts.Section(null, null,
            SettingsParts.ButtonRow(PanelParts.PillButton(L10n.Tr("Quit Agent Profiles"), () => Application.Current.Shutdown()))));
    }

    // MARK: System tray

    void TrayPage()
    {
        Add(SettingsParts.Section(null, null, TrayPreview()));
        Add(SettingsParts.Section(L10n.Tr("Show usage for"),
            state.Settings.EnabledProviders.Count == 0
                ? L10n.Tr("Turn on another provider under Providers in the sidebar to show it here.") : null,
            ProviderTiles()));
        Add(SettingsParts.Section(L10n.Tr("Icon"), null,
            SettingsParts.SwitchRow(L10n.Tr("Show percentage in the icon"),
                L10n.Tr("The number is a second tray icon next to the bars. If you don't see it, drag it out of the hidden icons (^)."),
                state.Settings.ShowPercent, on => Change(() => state.Settings.ShowPercent = on)),
            state.Settings.ShowPercent
                ? SettingsParts.Row(L10n.Tr("Percentage shows"), null, PanelParts.Segments(
                    [("session", L10n.Tr("Session")), ("weekly", L10n.Tr("Weekly")), ("tighter", L10n.Tr("Whichever is lower"))],
                    state.Settings.PercentMetric, key => Change(() => state.Settings.PercentMetric = key)))
                : null));
        Add(SettingsParts.Section(L10n.Tr("Switch Automatically"), null,
            SettingsParts.SwitchRow(L10n.Tr("Follow the active app"),
                L10n.Tr("Bringing Claude, ChatGPT/Codex or Antigravity to the front switches the icon to it."),
                state.Settings.FollowActiveApp, on => Change(() => state.Settings.FollowActiveApp = on))));
    }

    /// <summary>The tray icon drawn large with what each bar means, next to how it looks on the taskbar, as the Mac's preview does.</summary>
    UIElement TrayPreview()
    {
        const double session = 72, weekly = 41;
        var used = state.Settings.ShowUsed;
        var row = new DockPanel();

        // The tray icon's proportions: meters 15×6 and 15×4 with 3 between them.
        var bars = new StackPanel { Width = 45, VerticalAlignment = VerticalAlignment.Center };
        bars.Children.Add(PanelParts.Bar(session, Theme.Text, 16, used));
        var lower = PanelParts.Bar(weekly, Theme.Text, 11, used);
        lower.Margin = new Thickness(0, 8, 0, 0);
        bars.Children.Add(lower);
        // The number stands left of the bars, as the two tray icons do.
        var percent = state.Settings.ShowPercent;
        var (metric, share) = state.Settings.PercentMetric switch
        {
            "weekly" => (L10n.Tr("Weekly"), weekly),
            "tighter" => (L10n.Tr("Whichever is lower"), Math.Min(session, weekly)),
            _ => (L10n.Tr("Session"), session),
        };
        var meters = new StackPanel { Orientation = Orientation.Horizontal };
        if (percent)
        {
            var number = PanelParts.Label((used ? 100 - share : share).ToString("0"), 24, FontWeights.Bold);
            number.VerticalAlignment = VerticalAlignment.Center;
            number.Margin = new Thickness(0, 0, 10, 0);
            meters.Children.Add(number);
        }
        meters.Children.Add(bars);
        var large = new Border
        {
            Child = meters, Background = Theme.Track, CornerRadius = new CornerRadius(10), Padding = new Thickness(9, 9, 9, 9),
            Margin = new Thickness(0, 0, 14, 0), FlowDirection = FlowDirection.LeftToRight,
        };
        DockPanel.SetDock(large, Dock.Left);
        row.Children.Add(large);

        // The icons themselves, on a patch of the taskbar's color: they are drawn for that, not for this page.
        var icons = new StackPanel { Orientation = Orientation.Horizontal, FlowDirection = FlowDirection.LeftToRight };
        void Show(System.Drawing.Icon icon) => icons.Children.Add(new Image
        {
            Source = System.Windows.Interop.Imaging.CreateBitmapSourceFromHIcon(icon.Handle, Int32Rect.Empty,
                                                                                BitmapSizeOptions.FromEmptyOptions()),
            Width = 16, Height = 16, Margin = new Thickness(3, 0, 3, 0),
        });
        if (percent && TrayIcon.Share(state.Settings.PercentMetric, session, weekly, used) is { } value)
        {
            using var drawnNumber = TrayIcon.RenderNumber(value);
            Show(drawnNumber);
        }
        using var drawnBars = TrayIcon.Render(session, weekly, used);
        Show(drawnBars);
        var taskbar = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        taskbar.Children.Add(new Border
        {
            Child = icons,
            Background = Theme.Hex(Theme.TaskbarIsLight ? "#EEEEEE" : "#1F1F1F"), CornerRadius = new CornerRadius(5),
            Padding = new Thickness(6, 5, 6, 5), HorizontalAlignment = HorizontalAlignment.Center,
        });
        var caption = PanelParts.Secondary(L10n.Tr("Preview"), 10);
        caption.HorizontalAlignment = HorizontalAlignment.Center;
        caption.Margin = new Thickness(0, 4, 0, 0);
        taskbar.Children.Add(caption);
        DockPanel.SetDock(taskbar, Dock.Right);
        row.Children.Add(taskbar);

        var legend = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        if (percent)
        {
            var first = LegendLine(L10n.Tr("Percentage shows"), metric + " · " + Format.Share(share, used));
            first.Margin = new Thickness(0, 0, 0, 7);
            legend.Children.Add(first);
        }
        legend.Children.Add(LegendLine(L10n.Tr("Top bar"), L10n.Tr("Session") + " · " + Format.Share(session, used)));
        var second = LegendLine(L10n.Tr("Bottom bar"), L10n.Tr("Weekly") + " · " + Format.Share(weekly, used));
        second.Margin = new Thickness(0, 7, 0, 0);
        legend.Children.Add(second);
        row.Children.Add(legend);
        return new Border { Child = row, Padding = new Thickness(12, 14, 12, 14) };
    }

    static FrameworkElement LegendLine(string title, string meaning)
    {
        var line = new StackPanel { Orientation = Orientation.Horizontal };
        line.Children.Add(new Border { Width = 14, Height = 2, CornerRadius = new CornerRadius(1), Background = Theme.Tertiary, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 1, 7, 0) });
        line.Children.Add(PanelParts.Label(title, 12.5, FontWeights.Medium));
        var text = PanelParts.Secondary(meaning, 12, wrap: false);
        text.Margin = new Thickness(7, 0, 0, 0);
        line.Children.Add(text);
        return line;
    }

    /// <summary>A tile per provider with its badge, a check on the one the icon shows.</summary>
    UIElement ProviderTiles()
    {
        var tiles = new System.Windows.Controls.Primitives.UniformGrid { Columns = 3 };
        var ids = new[] { Claude, Codex }.Concat(state.Settings.EnabledProviders).Distinct().ToList();
        var picked = ids.Contains(state.Settings.ShowUsageFor) ? state.Settings.ShowUsageFor : Claude;
        foreach (var id in ids)
        {
            var name = state.Title(id);
            var on = id == picked;
            var line = new DockPanel();
            var badge = SettingsParts.Badge(id, name, Tint(id), 22);
            badge.Margin = new Thickness(0, 0, 8, 0);
            DockPanel.SetDock(badge, Dock.Left);
            line.Children.Add(badge);
            var check = PanelParts.Glyph(Glyphs.Check, 11, Theme.Accent);
            check.Opacity = on ? 1 : 0;
            check.Margin = new Thickness(6, 0, 0, 0);
            DockPanel.SetDock(check, Dock.Right);
            line.Children.Add(check);
            line.Children.Add(PanelParts.Label(name, 12, on ? FontWeights.SemiBold : FontWeights.Normal));
            var tile = PanelParts.Clickable(line, () => Change(() => state.Settings.ShowUsageFor = id), radius: 8, padding: new Thickness(8, 6, 8, 6));
            var rest = on ? Theme.Faint(Theme.Accent, 30) : Theme.Hover;
            tile.Background = rest;
            tile.MouseLeave += (_, _) => tile.Background = rest;
            tile.BorderBrush = on ? Theme.Accent : Theme.CardBorder;
            tile.BorderThickness = new Thickness(on ? 1.5 : 1);
            tile.Margin = new Thickness(3);
            tiles.Children.Add(tile);
        }
        return new Border { Child = tiles, Padding = new Thickness(8) };
    }

    // MARK: About

    void AboutPage()
    {
        var panel = new StackPanel { Margin = new Thickness(0, 16, 0, 16) };
        void Centered(FrameworkElement element, double top)
        {
            element.HorizontalAlignment = HorizontalAlignment.Center;
            element.Margin = new Thickness(0, top, 0, 0);
            if (element is TextBlock text) text.TextAlignment = TextAlignment.Center;
            panel.Children.Add(element);
        }

        if (AppImage() is { } image)
            Centered(new Image { Source = image, Width = 96, Height = 96, FlowDirection = FlowDirection.LeftToRight }, 0);
        Centered(PanelParts.Label("Agent Profiles", 22, FontWeights.SemiBold), 10);
        var version = typeof(SettingsWindow).Assembly.GetName().Version?.ToString(3) ?? "dev";
        Centered(PanelParts.Secondary(L10n.Tr("Version {0}", L10n.Latin(version)), 12.5), 6);
        var about = PanelParts.Label(L10n.Tr("Switch Claude, Codex and Antigravity accounts and keep an eye on every AI tool's usage limits."),
                                     12.5, FontWeights.Normal);
        about.TextWrapping = TextWrapping.Wrap;
        about.MaxWidth = 380;
        Centered(about, 14);

        var badges = new WrapPanel();
        foreach (var id in new[] { Claude, Codex }.Concat(state.ProviderInfos.Select(provider => provider.Id)))
        {
            var badge = SettingsParts.Badge(id, state.Title(id), Tint(id), 24);
            badge.Margin = new Thickness(3);
            badge.ToolTip = state.Title(id);
            badges.Children.Add(badge);
        }
        Centered(badges, 14);

        Centered(PanelParts.Secondary(L10n.Tr("Inspired by OpenUsage by Robin Ebers and CodexBar by Peter Steinberger."), 11), 26);
        var disclaimer = PanelParts.Secondary(L10n.Tr("Not affiliated with Anthropic, OpenAI or any other provider shown."), 11);
        disclaimer.Foreground = Theme.Tertiary;
        Centered(disclaimer, 8);
        var engine = PanelParts.Secondary(L10n.Tr("Engine: {0}", L10n.Latin(state.Engine.Executable)), 10);
        engine.Foreground = Theme.Tertiary;
        Centered(engine, 20);
        Add(panel);
    }

    /// <summary>The largest picture in the app's own icon.</summary>
    static ImageSource? AppImage()
    {
        try
        {
            if (Application.GetResourceStream(new Uri("AppIcon.ico", UriKind.Relative)) is not { } resource) return null;
            using var stream = resource.Stream;
            var decoder = BitmapDecoder.Create(stream, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
            return decoder.Frames.MaxBy(frame => frame.PixelWidth * frame.Format.BitsPerPixel);
        }
        catch (Exception exception) when (exception is IOException or NotSupportedException or FileFormatException)
        {
            return null;
        }
    }
}
