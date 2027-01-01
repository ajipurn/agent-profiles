using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Shapes;

namespace AgentProfiles.Windows;

/// <summary>
/// Estimated spend, as on the Mac: a period switcher, a ring of each
/// provider's share with the total in the middle, a legend, and on request
/// the last 30 days as stacked bars with the costliest models. Hovering a day
/// shows that day's models.
/// </summary>
public static class CostCard
{
    static readonly (string Id, string Name, string Hex)[] Slices = [("claude", "Claude", "#D97757"), ("codex", "Codex", "#4C6EF5")];

    public static UIElement Build(AppState state, Action changed)
    {
        var settings = state.Settings;
        var panel = new StackPanel();

        var header = new DockPanel { Margin = new Thickness(0, 0, 0, 12) };
        var title = new StackPanel { Orientation = Orientation.Horizontal };
        title.Children.Add(PanelParts.Label(L10n.Tr("Cost"), 13, FontWeights.SemiBold));
        var info = PanelParts.Glyph(Glyphs.Info, 11);
        info.Margin = new Thickness(6, 1, 0, 0);
        info.ToolTip = L10n.Tr("API list prices for what the local logs show; on a subscription, not a bill.");
        title.Children.Add(info);
        if (state.Cost?.Days is { Count: > 0 })
        {
            var toggle = PanelParts.IconButton(Glyphs.Chart,
                settings.CostHistoryShown ? L10n.Tr("Hide daily history") : L10n.Tr("Show daily history and top models"),
                () => { settings.CostHistoryShown = !settings.CostHistoryShown; settings.Save(); changed(); });
            if (toggle.Child is TextBlock glyph && settings.CostHistoryShown) glyph.Foreground = Theme.Accent;
            DockPanel.SetDock(toggle, Dock.Right);
            header.Children.Add(toggle);
        }
        var periods = PanelParts.Segments(
            [("today", L10n.Tr("Today")), ("yesterday", L10n.Tr("Yesterday")), ("last30Days", L10n.Tr("30 Days"))],
            settings.CostPeriod, key => { settings.CostPeriod = key; settings.Save(); changed(); });
        periods.Margin = new Thickness(8, 0, 4, 0);
        DockPanel.SetDock(periods, Dock.Right);
        header.Children.Add(periods);
        header.Children.Add(title);
        panel.Children.Add(header);

        if (state.Cost is not { } cost)
        {
            panel.Children.Add(PanelParts.Secondary(state.Errors.GetValueOrDefault("cost") ?? L10n.Tr("Adding up local logs…")));
            return PanelParts.Card(panel, padding: 14);
        }
        var period = settings.CostPeriod switch { "yesterday" => cost.Yesterday, "last30Days" => cost.Last30Days, _ => cost.Today };
        var amounts = new[] { period.Claude, period.Codex };

        var row = new DockPanel();
        var ring = Ring(amounts.Select(amount => amount.Dollars).ToArray(), period.Total.Dollars);
        ring.Margin = new Thickness(0, 0, 16, 0);
        DockPanel.SetDock(ring, Dock.Left);
        row.Children.Add(ring);
        var legend = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        for (var index = 0; index < Slices.Length; index++)
            legend.Children.Add(LegendLine(Slices[index].Name, amounts[index], Theme.Hex(Slices[index].Hex), index > 0));
        row.Children.Add(legend);
        panel.Children.Add(row);

        if (settings.CostHistoryShown && cost.Days is { Count: > 0 } days)
            panel.Children.Add(History(days, period, settings.CostPeriod));
        return PanelParts.Card(panel, padding: 14);
    }

    static UIElement LegendLine(string name, CostAmount amount, Brush color, bool spaced)
    {
        var line = new DockPanel { Margin = new Thickness(0, spaced ? 8 : 0, 0, 0) };
        var dot = new Ellipse { Width = 8, Height = 8, Fill = color, Margin = new Thickness(0, 5, 7, 0), VerticalAlignment = VerticalAlignment.Top };
        DockPanel.SetDock(dot, Dock.Left);
        line.Children.Add(dot);
        var value = PanelParts.Number(Format.Dollars(amount.Dollars), 12.5, FontWeights.Medium, Theme.Secondary);
        value.VerticalAlignment = VerticalAlignment.Top;
        DockPanel.SetDock(value, Dock.Right);
        line.Children.Add(value);
        var text = new StackPanel();
        text.Children.Add(PanelParts.Label(name, 12.5, FontWeights.Medium));
        text.Children.Add(PanelParts.Secondary(Format.Tokens(amount.Tokens), 10.5, wrap: false));
        line.Children.Add(text);
        return line;
    }

    /// <summary>A donut of each provider's share, with a small gap between slices, and the total inside.</summary>
    static FrameworkElement Ring(double[] dollars, double total)
    {
        const double size = 92, thickness = 13, gap = 0.012;
        var radius = (size - thickness) / 2;
        var center = new Point(size / 2, size / 2);
        var canvas = new Canvas { Width = size, Height = size };
        canvas.Children.Add(new Ellipse
        {
            Width = size - thickness, Height = size - thickness, Stroke = Theme.Well, StrokeThickness = thickness,
            Margin = new Thickness(thickness / 2),
        });
        if (total > 0)
        {
            var cursor = 0.0;
            for (var index = 0; index < dollars.Length && index < Slices.Length; index++)
            {
                var start = cursor;
                cursor += dollars[index] / total;
                var end = cursor - (cursor - start > gap * 2 ? gap : 0);
                if (end - start <= 0.0005) continue;
                var brush = Theme.Hex(Slices[index].Hex);
                if (end - start >= 0.9995)
                {
                    canvas.Children.Add(new Ellipse
                    {
                        Width = size - thickness, Height = size - thickness, Stroke = brush, StrokeThickness = thickness,
                        Margin = new Thickness(thickness / 2),
                    });
                    continue;
                }
                Point At(double share)
                {
                    var angle = (share * 360 - 90) * Math.PI / 180;
                    return new Point(center.X + radius * Math.Cos(angle), center.Y + radius * Math.Sin(angle));
                }
                var figure = new PathFigure { StartPoint = At(start), IsClosed = false };
                figure.Segments.Add(new ArcSegment(At(end), new Size(radius, radius), 0, end - start > 0.5, SweepDirection.Clockwise, true));
                canvas.Children.Add(new Path
                {
                    Data = new PathGeometry([figure]), Stroke = brush, StrokeThickness = thickness,
                    StrokeStartLineCap = PenLineCap.Flat, StrokeEndLineCap = PenLineCap.Flat,
                });
            }
        }
        var middle = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        var sum = PanelParts.Number(Format.CompactDollars(total), 16, FontWeights.SemiBold);
        sum.HorizontalAlignment = HorizontalAlignment.Center;
        middle.Children.Add(sum);
        var estimate = PanelParts.Secondary(L10n.Tr("est."), 10, wrap: false);
        estimate.HorizontalAlignment = HorizontalAlignment.Center;
        middle.Children.Add(estimate);
        return new Grid { Width = size, Height = size, Children = { canvas, middle } };
    }

    /// <summary>30 days of stacked bars; hovering a day swaps the model list for that day's.</summary>
    static UIElement History(List<CostDay> days, CostPeriod period, string periodKey)
    {
        const double height = 46;
        var peak = Math.Max(days.Max(day => day.Total.Dollars), 0.01);
        var panel = new StackPanel();
        panel.Children.Add(PanelParts.Divider(new Thickness(0, 12, 0, 8)));

        var heading = new DockPanel { Margin = new Thickness(0, 0, 0, 8) };
        var amount = PanelParts.Number("", 11, FontWeights.SemiBold, Theme.Secondary);
        DockPanel.SetDock(amount, Dock.Right);
        heading.Children.Add(amount);
        var dayTitle = PanelParts.Label("", 11, FontWeights.SemiBold);
        heading.Children.Add(dayTitle);
        panel.Children.Add(heading);

        var models = new StackPanel { Margin = new Thickness(0, 8, 0, 0) };
        var bars = new Grid { Height = height };
        var columns = new List<FrameworkElement>();
        void Show(CostDay? day)
        {
            dayTitle.Text = day is null ? L10n.Tr("Last 30 days") : DayTitle(day.Date);
            amount.Text = Format.Dollars(day?.Total.Dollars ?? days.Sum(entry => entry.Total.Dollars));
            foreach (var column in columns) column.Opacity = day is null || ReferenceEquals(column.Tag, day) ? 1 : 0.45;
            models.Children.Clear();
            var lines = day?.Models ?? period.Models ?? [];
            if (lines.Count == 0) return;
            models.Children.Add(PanelParts.Secondary(
                day is null ? L10n.Tr("Top models · {0}", PeriodTitle(periodKey)) : L10n.Tr("Top models"), 10.5, wrap: false));
            foreach (var line in lines.Take(4)) models.Children.Add(ModelLine(line));
        }
        for (var index = 0; index < days.Count; index++)
        {
            var day = days[index];
            bars.ColumnDefinitions.Add(new ColumnDefinition());
            var stack = new StackPanel { VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(1, 0, 1, 0) };
            // Claude at the bottom, as the Mac stacks them.
            for (var slice = Slices.Length - 1; slice >= 0; slice--)
            {
                var dollars = slice == 0 ? day.Claude.Dollars : day.Codex.Dollars;
                if (dollars <= 0) continue;
                stack.Children.Add(new Border { Height = Math.Max(1, height * dollars / peak), Background = Theme.Hex(Slices[slice].Hex) });
            }
            if (day.Total.Dollars <= 0) stack.Children.Add(new Border { Height = 2, Background = Theme.Track, CornerRadius = new CornerRadius(1) });
            var column = new Border { Background = Brushes.Transparent, Child = stack, Tag = day, ToolTip = null };
            column.MouseEnter += (_, _) => Show(day);
            column.MouseLeave += (_, _) => Show(null);
            Grid.SetColumn(column, index);
            bars.Children.Add(column);
            columns.Add(column);
        }
        panel.Children.Add(bars);
        panel.Children.Add(models);
        Show(null);
        return panel;
    }

    static UIElement ModelLine(CostModelLine line)
    {
        var row = new DockPanel { Margin = new Thickness(0, 5, 0, 0) };
        var dot = new Ellipse
        {
            Width = 6, Height = 6, Margin = new Thickness(0, 0, 6, 0),
            Fill = Theme.Hex(line.Provider == "codex" ? Slices[1].Hex : Slices[0].Hex),
        };
        DockPanel.SetDock(dot, Dock.Left);
        row.Children.Add(dot);
        var dollars = PanelParts.Number(Format.Dollars(line.Dollars), 11, FontWeights.Medium);
        dollars.MinWidth = 48;
        dollars.TextAlignment = TextAlignment.Right;
        DockPanel.SetDock(dollars, Dock.Right);
        row.Children.Add(dollars);
        var tokens = PanelParts.Number(Format.TokenCount(line.Tokens), 10.5, FontWeights.Normal, Theme.Tertiary);
        tokens.Margin = new Thickness(6, 0, 6, 0);
        DockPanel.SetDock(tokens, Dock.Right);
        row.Children.Add(tokens);
        row.Children.Add(PanelParts.Number(line.Model, 11, FontWeights.Normal));
        return row;
    }

    static string PeriodTitle(string key) => key switch
    {
        "yesterday" => L10n.Tr("Yesterday"),
        "last30Days" => L10n.Tr("30 Days"),
        _ => L10n.Tr("Today"),
    };

    /// <summary>"Sat 21 Dec", in the app's language.</summary>
    static string DayTitle(string date) =>
        DateTime.TryParseExact(date, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var day)
            ? day.ToString("ddd d MMM", L10n.Culture)
            : date;
}
