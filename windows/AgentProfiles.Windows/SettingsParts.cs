using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Shapes;

namespace AgentProfiles.Windows;

/// <summary>
/// What Settings draws beyond the panel's parts: the Mac's grouped form
/// (cards of rows with hairlines), the sidebar's colored icon
/// tiles, usage rings and the card at the top of a provider's page.
/// </summary>
static class SettingsParts
{
    /// <summary>A heading over one card of rows with hairlines between them, and an optional footnote. Null rows are left out.</summary>
    public static UIElement Section(string? title, string? footer, params UIElement?[] rows)
    {
        var section = new StackPanel { Margin = new Thickness(0, 0, 0, 18) };
        if (title is not null)
        {
            var heading = PanelParts.Label(title, 12.5, FontWeights.SemiBold);
            heading.Margin = new Thickness(10, 0, 10, 7);
            section.Children.Add(heading);
        }
        var list = new StackPanel();
        foreach (var row in rows.OfType<UIElement>())
        {
            if (list.Children.Count > 0) list.Children.Add(PanelParts.Divider(new Thickness(12, 0, 12, 0)));
            list.Children.Add(row);
        }
        section.Children.Add(PanelParts.Card(list, padding: 0));
        if (footer is not null)
        {
            var note = PanelParts.Secondary(footer, 11);
            note.Margin = new Thickness(10, 6, 10, 0);
            section.Children.Add(note);
        }
        return section;
    }

    public static Border Padded(UIElement child) => new() { Child = child, Padding = new Thickness(12, 9, 12, 9), MinHeight = 40 };

    /// <summary>A title and, under it, a line of explanation: the start side of every row.</summary>
    public static StackPanel Texts(string title, string? subtitle)
    {
        var texts = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        var label = PanelParts.Label(title, 12.5, FontWeights.Normal);
        label.TextWrapping = TextWrapping.Wrap;
        texts.Children.Add(label);
        if (subtitle is not null)
        {
            var note = PanelParts.Secondary(subtitle, 11);
            note.Margin = new Thickness(0, 2, 0, 0);
            texts.Children.Add(note);
        }
        return texts;
    }

    public static UIElement Row(string title, string? subtitle, FrameworkElement? control, FrameworkElement? leading = null)
    {
        var row = new DockPanel();
        if (leading is not null)
        {
            leading.Margin = new Thickness(0, 0, 10, 0);
            leading.VerticalAlignment = VerticalAlignment.Center;
            DockPanel.SetDock(leading, Dock.Left);
            row.Children.Add(leading);
        }
        if (control is not null)
        {
            control.Margin = new Thickness(14, 0, 0, 0);
            control.VerticalAlignment = VerticalAlignment.Center;
            DockPanel.SetDock(control, Dock.Right);
            row.Children.Add(control);
        }
        row.Children.Add(Texts(title, subtitle));
        return Padded(row);
    }

    public static UIElement SwitchRow(string title, string? subtitle, bool on, Action<bool> changed, bool enabled = true) =>
        Row(title, subtitle, PanelParts.Switch(on, changed, enabled));

    public static UIElement TextRow(string text) => Padded(PanelParts.Secondary(text, 12));

    /// <summary>Buttons at the end of a row, as the Mac's forms place them.</summary>
    public static UIElement ButtonRow(params FrameworkElement[] buttons)
    {
        var line = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        foreach (var button in buttons)
        {
            button.Margin = new Thickness(8, 0, 0, 0);
            line.Children.Add(button);
        }
        return Padded(line);
    }

    /// <summary>Initials on the provider's color: an account or a profile.</summary>
    public static FrameworkElement Avatar(string name, Brush tint)
    {
        var initials = PanelParts.Label(AccountEntry.Initials(name), 10, FontWeights.Bold, tint);
        initials.HorizontalAlignment = HorizontalAlignment.Center;
        return new Border
        {
            Width = 26, Height = 26, CornerRadius = new CornerRadius(13), Background = Theme.Faint(tint, 40), Child = initials,
        };
    }

    /// <summary>An account or profile: avatar, name with its tags, a line under it, and what can be done with it.</summary>
    public static UIElement AccountRow(string name, string shown, bool active, IEnumerable<string> tags, string detail,
                                       Brush tint, FrameworkElement? control)
    {
        var row = new DockPanel();
        var avatar = Avatar(name, tint);
        avatar.Margin = new Thickness(0, 0, 10, 0);
        DockPanel.SetDock(avatar, Dock.Left);
        row.Children.Add(avatar);
        if (control is not null)
        {
            control.Margin = new Thickness(10, 0, 0, 0);
            control.VerticalAlignment = VerticalAlignment.Center;
            DockPanel.SetDock(control, Dock.Right);
            row.Children.Add(control);
        }
        var texts = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        var line = new WrapPanel();
        line.Children.Add(PanelParts.Label(shown, 12.5, active ? FontWeights.SemiBold : FontWeights.Normal));
        foreach (var tag in tags)
        {
            var label = PanelParts.Label(tag, 10, FontWeights.SemiBold, tint);
            label.Margin = new Thickness(6, 1, 0, 0);
            line.Children.Add(label);
        }
        texts.Children.Add(line);
        texts.Children.Add(PanelParts.Secondary(detail, 11));
        row.Children.Add(texts);
        return Padded(row);
    }

    /// <summary>A limit with its bar and reset, for those the header's rings have no room for.</summary>
    public static UIElement LimitRow(Limit limit, bool showUsed, bool clock)
    {
        var rows = new StackPanel();
        var top = new DockPanel();
        var share = PanelParts.Secondary(Format.Share(limit, showUsed), 11.5, wrap: false);
        DockPanel.SetDock(share, Dock.Right);
        top.Children.Add(share);
        top.Children.Add(PanelParts.Label(FullTitle(limit), 12.5, FontWeights.Normal));
        rows.Children.Add(top);
        var bar = PanelParts.Bar(limit.Left, Theme.Bar(limit.Pace(DateTimeOffset.Now).Verdict), 6, showUsed);
        bar.Margin = new Thickness(0, 6, 0, 0);
        rows.Children.Add(bar);
        if (Format.Reset(limit.ResetsAt, clock) is { } reset)
        {
            var note = PanelParts.Secondary(reset, 11);
            note.Margin = new Thickness(0, 4, 0, 0);
            rows.Children.Add(note);
        }
        return Padded(rows);
    }

    public static string FullTitle(Limit limit) =>
        limit.Group is { } group ? L10n.Tr(group) + " · " + L10n.Tr(limit.Title) : L10n.Tr(limit.Title);

    /// <summary>The logo on a soft rounded square of its color, as the Mac's ProviderBadge.</summary>
    public static FrameworkElement Badge(string id, string name, Brush color, double size) => new Border
    {
        Width = size, Height = size, CornerRadius = new CornerRadius(size * 0.28), Background = Theme.Faint(color, 36),
        BorderBrush = Theme.Faint(color, 56), BorderThickness = new Thickness(1), VerticalAlignment = VerticalAlignment.Center,
        Child = PanelParts.Logo(id, name, color, Math.Round(size * 0.56)),
    };

    /// <summary>A sidebar icon: a white mark on a tile of the page's color, faint and gray while off.</summary>
    public static FrameworkElement Tile(Brush tint, FrameworkElement glyph, bool off = false)
    {
        var color = off ? Color.FromRgb(128, 128, 128) : (tint as SolidColorBrush)?.Color ?? Colors.Gray;
        static Color Mix(Color color, byte toward, double amount) => Color.FromRgb(
            (byte)(color.R + (toward - color.R) * amount), (byte)(color.G + (toward - color.G) * amount),
            (byte)(color.B + (toward - color.B) * amount));
        glyph.HorizontalAlignment = HorizontalAlignment.Center;
        glyph.VerticalAlignment = VerticalAlignment.Center;
        return new Border
        {
            Width = 22, Height = 22, CornerRadius = new CornerRadius(5.5), Child = glyph, Opacity = off ? 0.6 : 1,
            Background = new LinearGradientBrush(Mix(color, 255, 0.16), Mix(color, 0, 0.06), 90),
            VerticalAlignment = VerticalAlignment.Center,
        };
    }

    /// <summary>A ring filled clockwise by <paramref name="share"/> (0-100), with an optional number in the hole.</summary>
    public static FrameworkElement Ring(double share, Brush tint, Brush track, double diameter, double thickness, string? label = null)
    {
        var grid = new Grid
        {
            Width = diameter, Height = diameter, FlowDirection = FlowDirection.LeftToRight, VerticalAlignment = VerticalAlignment.Center,
        };
        grid.Children.Add(new Ellipse { Stroke = track, StrokeThickness = thickness });
        var fraction = Math.Clamp(share / 100, 0, 1);
        if (fraction >= 0.999)
        {
            grid.Children.Add(new Ellipse { Stroke = tint, StrokeThickness = thickness });
        }
        else if (fraction > 0)
        {
            var center = diameter / 2;
            var radius = (diameter - thickness) / 2;
            var angle = fraction * 2 * Math.PI;
            var figure = new PathFigure { StartPoint = new Point(center, center - radius), IsClosed = false };
            figure.Segments.Add(new ArcSegment(new Point(center + radius * Math.Sin(angle), center - radius * Math.Cos(angle)),
                                               new Size(radius, radius), 0, fraction > 0.5, SweepDirection.Clockwise, true));
            grid.Children.Add(new Path
            {
                Data = new PathGeometry([figure]), Stroke = tint, StrokeThickness = thickness,
                StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round,
            });
        }
        if (label is not null)
        {
            var text = PanelParts.Number(label, 10.5, FontWeights.SemiBold);
            text.HorizontalAlignment = HorizontalAlignment.Center;
            grid.Children.Add(text);
        }
        return grid;
    }

    /// <summary>
    /// The top of a provider's page: a card washed with the brand color, holding
    /// the mark, name, one line of state, an optional control, the main limits
    /// as rings (or a note), then when they were read and Refresh.
    /// </summary>
    public static UIElement Hero(string id, string name, Brush tint, string subtitle, IReadOnlyList<Limit> limits, string? note,
                                 string? footnote, FrameworkElement? refresh, FrameworkElement? accessory, bool showUsed, bool clock)
    {
        var panel = new StackPanel();

        var header = new DockPanel();
        var badge = Badge(id, name, tint, 50);
        badge.Margin = new Thickness(0, 0, 12, 0);
        DockPanel.SetDock(badge, Dock.Left);
        header.Children.Add(badge);
        if (accessory is not null)
        {
            accessory.Margin = new Thickness(10, 0, 0, 0);
            accessory.VerticalAlignment = VerticalAlignment.Center;
            DockPanel.SetDock(accessory, Dock.Right);
            header.Children.Add(accessory);
        }
        var titles = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        titles.Children.Add(PanelParts.Label(name, 18, FontWeights.SemiBold));
        titles.Children.Add(PanelParts.Secondary(subtitle, 12));
        header.Children.Add(titles);
        panel.Children.Add(header);

        if (limits.Count > 0)
        {
            var tiles = new System.Windows.Controls.Primitives.UniformGrid { Rows = 1, Margin = new Thickness(-4, 14, -4, 0) };
            // Three side by side leave no room for text next to a ring, so it goes under it.
            foreach (var limit in limits.Take(3)) tiles.Children.Add(RingTile(limit, showUsed, clock, limits.Count > 2));
            panel.Children.Add(tiles);
        }
        else if (note is not null)
        {
            var box = Well(PanelParts.Secondary(note, 12));
            box.Margin = new Thickness(0, 14, 0, 0);
            panel.Children.Add(box);
        }

        if (!string.IsNullOrEmpty(footnote) || refresh is not null)
        {
            var footer = new DockPanel { Margin = new Thickness(0, 12, 0, 0) };
            if (refresh is not null)
            {
                DockPanel.SetDock(refresh, Dock.Right);
                footer.Children.Add(refresh);
            }
            footer.Children.Add(PanelParts.Secondary(footnote ?? "", 11));
            panel.Children.Add(footer);
        }

        var solid = (tint as SolidColorBrush)?.Color ?? Colors.Gray;
        return new Border
        {
            Child = panel, CornerRadius = new CornerRadius(14), Padding = new Thickness(16), Margin = new Thickness(0, 0, 0, 18),
            BorderThickness = new Thickness(1), BorderBrush = Theme.Faint(tint, 64),
            Background = new LinearGradientBrush(Color.FromArgb(66, solid.R, solid.G, solid.B),
                                                 Color.FromArgb(15, solid.R, solid.G, solid.B), new Point(0, 0), new Point(1, 1)),
        };
    }

    /// <summary>A quiet box inside the header card.</summary>
    static Border Well(UIElement child) => new()
    {
        Child = child, Background = Theme.Faint(Theme.Window, 140), BorderBrush = Theme.CardBorder,
        BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(10), Padding = new Thickness(9, 8, 9, 8),
    };

    static UIElement RingTile(Limit limit, bool showUsed, bool clock, bool stacked)
    {
        var row = new DockPanel { LastChildFill = true };
        var shown = limit.Left is { } left && showUsed ? 100 - left : limit.Left;
        var ring = Ring(shown ?? 0, Theme.Bar(limit.Pace(DateTimeOffset.Now).Verdict), Theme.Track, 44, 4.5, Format.Percent(shown));
        ring.Margin = stacked ? new Thickness(0, 0, 0, 6) : new Thickness(0, 0, 8, 0);
        ring.HorizontalAlignment = HorizontalAlignment.Center;
        DockPanel.SetDock(ring, stacked ? Dock.Top : Dock.Left);
        row.Children.Add(ring);

        var texts = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        texts.Children.Add(PanelParts.Label(L10n.Tr(limit.Title), 12, FontWeights.Medium));
        if (limit.Group is { } group) texts.Children.Add(PanelParts.Secondary(L10n.Tr(group), 10, wrap: false));
        texts.Children.Add(PanelParts.Secondary(limit.LastSeen is null && Format.Reset(limit.ResetsAt, clock) is { } next ? next : Format.Share(limit, showUsed),
                                                  10.5, wrap: false));
        // Long names and times wrap rather than being cut off.
        foreach (TextBlock text in texts.Children)
        {
            text.TextWrapping = TextWrapping.Wrap;
            if (!stacked) continue;
            text.TextAlignment = TextAlignment.Center;
            text.HorizontalAlignment = HorizontalAlignment.Center;
        }
        row.Children.Add(texts);

        var tile = Well(row);
        tile.Margin = new Thickness(4, 0, 4, 0);
        tile.ToolTip = FullTitle(limit) + ": " + Format.Share(limit, showUsed)
            + (Format.Reset(limit.ResetsAt, clock) is { } reset ? "\n" + reset : "");
        return tile;
    }
}
