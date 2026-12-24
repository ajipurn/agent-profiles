using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Shapes;

namespace AgentProfiles.Windows;

/// <summary>Icons from Windows' own icon font (Segoe Fluent Icons, or MDL2 on Windows 10).</summary>
public static class Glyphs
{
    public const char Info = '\uE946';
    public const char Chart = '\uE9D2';
    public const char Bars = '\uE908';
    public const char AddPerson = '\uE8FA';
    public const char Refresh = '\uE72C';
    public const char Picture = '\uEB9F';
    public const char Sliders = '\uE9E9';
    public const char Gear = '\uE713';
    public const char Power = '\uE7E8';
    public const char Eye = '\uE890';
    public const char EyeOff = '\uED1A';
    public const char Open = '\uE8A7';
    public const char Bolt = '\uE945';
    public const char Warning = '\uE7BA';
    public const char Flame = '\uECAD';
    public const char Arrow = '\uE72A';
    public const char Grid = '\uF0E2';
    public const char ChevronDown = '\uE70D';
    public const char Check = '\uE73E';
    public const char Terminal = '\uE756';
    public const char Close = '\uE711';
}

/// <summary>The panel's building blocks, drawn the way the Mac panel draws them.</summary>
public static class PanelParts
{
    /// <summary>A card: faint fill, hairline border, rounded.</summary>
    public static Border Card(UIElement child, double padding = 12, double radius = 12) => new()
    {
        Child = child, Background = Theme.Card, BorderBrush = Theme.CardBorder, BorderThickness = new Thickness(1),
        CornerRadius = new CornerRadius(radius), Padding = new Thickness(padding),
    };

    /// <summary>Rounds a border's ends fully, whatever height it ends up with (a fixed large radius draws an ellipse).</summary>
    public static Border Capsule(Border border)
    {
        border.SizeChanged += (_, _) => border.CornerRadius = new CornerRadius(border.ActualHeight / 2);
        return border;
    }

    public static TextBlock Label(string text, double size, FontWeight weight, Brush? color = null) => new()
    {
        Text = text, FontSize = size, FontWeight = weight, Foreground = color ?? Theme.Text,
        TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center,
    };

    public static TextBlock Secondary(string text, double size = 11, bool wrap = true) => new()
    {
        Text = text, FontSize = size, Foreground = Theme.Secondary,
        TextWrapping = wrap ? TextWrapping.Wrap : TextWrapping.NoWrap, TextTrimming = TextTrimming.CharacterEllipsis,
        VerticalAlignment = VerticalAlignment.Center,
    };

    /// <summary>A number, a price or a percentage: kept left to right inside Hebrew.</summary>
    public static TextBlock Number(string text, double size, FontWeight weight, Brush? color = null) =>
        Rtl.Ltr(Label(text, size, weight, color));

    /// <summary>An icon that keeps its own direction in a mirrored panel.</summary>
    public static TextBlock Glyph(char glyph, double size, Brush? color = null) => new()
    {
        Text = glyph.ToString(), FontFamily = Theme.Icons, FontSize = size, Foreground = color ?? Theme.Secondary,
        VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center,
        FlowDirection = FlowDirection.LeftToRight,
    };

    /// <summary>
    /// A provider's mark in its brand color, from the same path data as the Mac
    /// app; a provider without one gets its initial. Never mirrored.
    /// </summary>
    public static FrameworkElement Logo(string id, string name, Brush color, double size)
    {
        if (id == "overview") return Glyph(Glyphs.Grid, size * 0.95, color);
        if (LogoPaths.For(id) is { } data)
        {
            try
            {
                var geometry = Geometry.Parse("F0 " + data);
                geometry.Freeze();
                return new Viewbox
                {
                    Width = size, Height = size, FlowDirection = FlowDirection.LeftToRight,
                    Child = new Canvas
                    {
                        Width = 24, Height = 24,
                        Children = { new Path { Data = geometry, Fill = color } },
                    },
                };
            }
            catch (FormatException)
            {
                // Falls through to the initial.
            }
        }
        return new TextBlock
        {
            Text = name.Length > 0 ? name[..1].ToUpperInvariant() : "?", FontSize = size * 0.8, FontWeight = FontWeights.Bold,
            Foreground = color, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
        };
    }

    /// <summary>The logo on a faint circle of its color.</summary>
    public static FrameworkElement LogoBadge(string id, string name, Brush color, double diameter, double logo) => new Border
    {
        Width = diameter, Height = diameter, CornerRadius = new CornerRadius(diameter / 2),
        Background = Theme.Faint(color), Child = Logo(id, name, color, logo), VerticalAlignment = VerticalAlignment.Center,
    };

    /// <summary>
    /// A thin capsule filled by what is left (or used, when Settings says so). A
    /// spent window's empty bar takes a faint wash of its color, so it reads as
    /// used up rather than unknown. <paramref name="evenTick"/> marks where an even burn would be.
    /// </summary>
    public static FrameworkElement Bar(double? left, Brush tint, double height, bool showUsed, double? evenTick = null)
    {
        var shown = left is { } value ? (showUsed ? 100 - value : value) : 0;
        var share = Math.Clamp(shown / 100, 0, 1);
        var spent = left is { } l && Math.Round(l) <= 0;
        var grid = new Grid { Height = height, VerticalAlignment = VerticalAlignment.Center };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(Math.Max(share, 0.0001), GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(Math.Max(1 - share, 0.0001), GridUnitType.Star) });
        var track = new Border
        {
            Height = height, CornerRadius = new CornerRadius(height / 2),
            Background = spent && !showUsed ? Theme.Faint(tint, 56) : Theme.Track,
        };
        Grid.SetColumnSpan(track, 2);
        grid.Children.Add(track);
        if (share > 0)
            grid.Children.Add(new Border
            {
                Height = height, CornerRadius = new CornerRadius(height / 2), Background = Theme.Gradient(tint), MinWidth = height,
            });
        if (evenTick is { } tick)
        {
            var at = Math.Clamp((showUsed ? 100 - tick : tick) / 100, 0, 1);
            // Taller than the bar without stretching it, as on the Mac.
            var marker = new Grid { Height = height + 4, Margin = new Thickness(0, -2, 0, -2) };
            marker.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(Math.Max(at, 0.0001), GridUnitType.Star) });
            marker.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(Math.Max(1 - at, 0.0001), GridUnitType.Star) });
            var line = new Border
            {
                Width = 2, CornerRadius = new CornerRadius(1), Background = Theme.Tick,
                HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 0, -1, 0),
            };
            marker.Children.Add(line);
            Grid.SetColumnSpan(marker, 2);
            grid.Children.Add(marker);
        }
        return grid;
    }

    /// <summary>A notice on a faint wash of its color: switching, sign-in, errors, incidents.</summary>
    public static Border Notice(char glyph, string text, Brush color, string? link = null, string? linkTitle = null,
                                string? heading = null, Action? dismiss = null, string? dismissTip = null)
    {
        var row = new DockPanel();
        var icon = Glyph(glyph, 12, color);
        icon.VerticalAlignment = VerticalAlignment.Top;
        icon.Margin = new Thickness(0, 1, 6, 0);
        DockPanel.SetDock(icon, Dock.Left);
        row.Children.Add(icon);
        if (dismiss is not null)
        {
            var close = Clickable(Glyph(Glyphs.Close, 9, color), dismiss, dismissTip, radius: 4, padding: new Thickness(3));
            close.VerticalAlignment = VerticalAlignment.Top;
            close.Margin = new Thickness(6, -1, -4, 0);
            DockPanel.SetDock(close, Dock.Right);
            row.Children.Add(close);
        }
        if (link is not null)
        {
            var open = Label(linkTitle ?? link, 11, FontWeights.SemiBold, color);
            open.Cursor = Cursors.Hand;
            open.Margin = new Thickness(8, 0, 0, 0);
            open.VerticalAlignment = VerticalAlignment.Top;
            open.MouseLeftButtonUp += (_, _) => Shell.Open(link);
            DockPanel.SetDock(open, Dock.Right);
            row.Children.Add(open);
        }
        var body = new TextBlock { FontSize = 11.5, FontWeight = FontWeights.Medium, Foreground = color, TextWrapping = TextWrapping.Wrap };
        if (heading is not null)
        {
            // A heading in the app's language over a text that arrives as it is (a status page's title).
            body.Inlines.Add(new System.Windows.Documents.Run(heading) { FontWeight = FontWeights.Bold });
            body.Inlines.Add(new System.Windows.Documents.LineBreak());
            body.Inlines.Add(new System.Windows.Documents.Run(text) { FontWeight = FontWeights.Normal });
        }
        else
        {
            body.Text = text;
        }
        row.Children.Add(body);
        return new Border
        {
            Child = row, Background = Theme.Faint(color, 30), CornerRadius = new CornerRadius(8),
            Padding = new Thickness(10, 7, 10, 7),
        };
    }

    /// <summary>Something to click that isn't a button: lights up while hovered.</summary>
    public static Border Clickable(UIElement child, Action action, string? tooltip = null, double radius = 8, Thickness? padding = null)
    {
        var border = new Border
        {
            Child = child, Background = Brushes.Transparent, CornerRadius = new CornerRadius(radius), Cursor = Cursors.Hand,
            Padding = padding ?? new Thickness(0), ToolTip = tooltip,
        };
        border.MouseEnter += (_, _) => { if (border.IsEnabled) border.Background = Theme.Hover; };
        border.MouseLeave += (_, _) => border.Background = Brushes.Transparent;
        border.MouseLeftButtonUp += (_, _) => { if (border.IsEnabled) action(); };
        border.IsEnabledChanged += (_, _) => border.Opacity = border.IsEnabled ? 1 : 0.45;
        return border;
    }

    /// <summary>An action tile: icon over a short label, as in the Mac panel's action row.</summary>
    public static Border ActionTile(char glyph, string title, Action action, bool enabled = true)
    {
        var stack = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center };
        stack.Children.Add(Glyph(glyph, 15, Theme.Text));
        var label = Label(title, 10.5, FontWeights.Medium);
        label.HorizontalAlignment = HorizontalAlignment.Center;
        label.Margin = new Thickness(0, 4, 0, 0);
        // A title longer than its tile ("העתקת תמונה") takes a second line.
        label.TextWrapping = TextWrapping.Wrap;
        label.TextAlignment = TextAlignment.Center;
        stack.Children.Add(label);
        var tile = Clickable(stack, action, radius: 10, padding: new Thickness(2, 8, 2, 8));
        tile.Background = Theme.Card;
        tile.BorderBrush = Theme.CardBorder;
        tile.BorderThickness = new Thickness(1);
        tile.Margin = new Thickness(4, 0, 4, 0);
        tile.MouseEnter += (_, _) => { if (tile.IsEnabled) tile.Background = Theme.CardHover; };
        tile.MouseLeave += (_, _) => tile.Background = Theme.Card;
        tile.IsEnabled = enabled;
        if (!enabled) tile.Opacity = 0.45;
        return tile;
    }

    /// <summary>A small borderless icon button for the footer.</summary>
    public static Border IconButton(char glyph, string tooltip, Action action)
    {
        var button = Clickable(Glyph(glyph, 13), action, tooltip, radius: 6, padding: new Thickness(6, 4, 6, 4));
        button.Margin = new Thickness(1, 0, 1, 0);
        return button;
    }

    /// <summary>A segmented control of small capsules: the cost periods.</summary>
    public static Border Segments((string Key, string Title)[] options, string selected, Action<string> choose)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal };
        foreach (var (key, title) in options)
        {
            var on = key == selected;
            var chip = Capsule(new Border
            {
                Child = new TextBlock
                {
                    Text = title, FontSize = 11, FontWeight = on ? FontWeights.SemiBold : FontWeights.Medium,
                    Foreground = on ? Theme.Text : Theme.Secondary,
                },
                Background = on ? Theme.Selected : Brushes.Transparent, CornerRadius = new CornerRadius(9),
                Padding = new Thickness(8, 2, 8, 3), Cursor = Cursors.Hand,
            });
            chip.MouseLeftButtonUp += (_, _) => choose(key);
            row.Children.Add(chip);
        }
        return Capsule(new Border { Child = row, Background = Theme.Well, CornerRadius = new CornerRadius(11), Padding = new Thickness(2) });
    }

    /// <summary>
    /// A small capsule button in the panel's own style, for a one-off action
    /// inside a card; <paramref name="primary"/> fills it with the accent.
    /// </summary>
    public static Border PillButton(string title, Action action, bool enabled = true, bool primary = false)
    {
        var rest = primary ? Theme.Accent : Theme.Track;
        var button = new Border
        {
            Child = Label(title, 11.5, FontWeights.Medium, primary ? Brushes.White : null),
            Background = rest, CornerRadius = new CornerRadius(7), Padding = new Thickness(11, 4, 11, 5), Cursor = Cursors.Hand,
            HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Center,
            IsEnabled = enabled, Opacity = enabled ? 1 : 0.45,
        };
        button.MouseEnter += (_, _) => button.Opacity = button.IsEnabled ? 0.82 : 0.45;
        button.MouseLeave += (_, _) => button.Opacity = button.IsEnabled ? 1 : 0.45;
        button.MouseLeftButtonUp += (_, _) => { if (button.IsEnabled) action(); };
        return button;
    }

    /// <summary>An on/off switch, as Windows 11 draws one: a capsule with a knob, filled with the accent while on.</summary>
    public static Border Switch(bool on, Action<bool> changed, bool enabled = true)
    {
        var knob = new Ellipse { Width = 12, Height = 12, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(3, 0, 3, 0) };
        var track = new Border
        {
            Width = 38, Height = 20, CornerRadius = new CornerRadius(10), BorderThickness = new Thickness(1), Child = knob,
            Cursor = Cursors.Hand, VerticalAlignment = VerticalAlignment.Center, IsEnabled = enabled, Opacity = enabled ? 1 : 0.45,
        };
        void Show()
        {
            track.Background = on ? Theme.Accent : Brushes.Transparent;
            track.BorderBrush = on ? Theme.Accent : Theme.Secondary;
            knob.Fill = on ? Brushes.White : Theme.Secondary;
            knob.HorizontalAlignment = on ? HorizontalAlignment.Right : HorizontalAlignment.Left;
        }
        Show();
        track.MouseLeftButtonUp += (_, _) =>
        {
            if (!track.IsEnabled) return;
            on = !on;
            Show();
            changed(on);
        };
        return track;
    }

    /// <summary>A text field in the panel's style: a faint rounded well, with a hint while it is empty.</summary>
    public static (Border Field, TextBox Box) TextField(string text, string hint, double width = 170)
    {
        var box = new TextBox
        {
            Text = text, BorderThickness = new Thickness(0), Background = Brushes.Transparent, Foreground = Theme.Text,
            CaretBrush = Theme.Text, FontSize = 12, VerticalContentAlignment = VerticalAlignment.Center, Padding = new Thickness(0),
        };
        var placeholder = Secondary(hint, 12, wrap: false);
        placeholder.IsHitTestVisible = false;
        placeholder.Margin = new Thickness(2, 0, 2, 0);
        placeholder.Visibility = text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        box.TextChanged += (_, _) => placeholder.Visibility = box.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        var grid = new Grid();
        grid.Children.Add(placeholder);
        grid.Children.Add(box);
        var field = new Border
        {
            Child = grid, Width = width, Background = Theme.Track, CornerRadius = new CornerRadius(7),
            Padding = new Thickness(8, 4, 8, 5), VerticalAlignment = VerticalAlignment.Center,
        };
        box.GotKeyboardFocus += (_, _) => { field.BorderBrush = Theme.Accent; field.BorderThickness = new Thickness(1); field.Padding = new Thickness(7, 3, 7, 4); };
        box.LostKeyboardFocus += (_, _) => { field.BorderThickness = new Thickness(0); field.Padding = new Thickness(8, 4, 8, 5); };
        return (field, box);
    }

    /// <summary>
    /// A borderless pop-up button, as the Mac panel's menus are: the choice and
    /// a small chevron, opening a list with a check by the current choice.
    /// </summary>
    public static Border MenuButton(string title, (string Title, bool Checked, Action Choose)[] items, bool enabled = true)
    {
        var face = new StackPanel { Orientation = Orientation.Horizontal };
        face.Children.Add(Label(title, 12, FontWeights.Medium));
        var chevron = Glyph(Glyphs.ChevronDown, 8);
        chevron.Margin = new Thickness(6, 1, 0, 0);
        face.Children.Add(chevron);

        var popup = new System.Windows.Controls.Primitives.Popup
        {
            StaysOpen = false, AllowsTransparency = true, Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom,
            VerticalOffset = 4, PopupAnimation = System.Windows.Controls.Primitives.PopupAnimation.Fade,
        };
        var button = Clickable(face, () => popup.IsOpen = !popup.IsOpen, radius: 6, padding: new Thickness(8, 3, 8, 4));
        popup.PlacementTarget = button;
        popup.Child = MenuList(items, () => popup.IsOpen = false);
        // The panel rebuilds itself; a menu left open would point at nothing.
        button.Unloaded += (_, _) => popup.IsOpen = false;
        button.IsEnabled = enabled;
        if (!enabled) button.Opacity = 0.45;
        return button;
    }

    /// <summary>The list a <see cref="MenuButton"/> opens: a card of rows, a check by the current one.</summary>
    public static Border MenuList((string Title, bool Checked, Action Choose)[] items, Action close)
    {
        var rows = new StackPanel { MinWidth = 150 };
        foreach (var (title, isChecked, choose) in items)
        {
            var line = new DockPanel();
            var check = Glyph(Glyphs.Check, 11, Theme.Text);
            check.Width = 16;
            check.Opacity = isChecked ? 1 : 0;
            check.Margin = new Thickness(0, 0, 6, 0);
            DockPanel.SetDock(check, Dock.Left);
            line.Children.Add(check);
            line.Children.Add(Label(title, 12, isChecked ? FontWeights.SemiBold : FontWeights.Normal));
            rows.Children.Add(Clickable(line, () => { close(); if (!isChecked) choose(); }, radius: 5, padding: new Thickness(8, 5, 12, 6)));
        }
        return new Border
        {
            Child = rows, Background = Theme.Menu, BorderBrush = Theme.CardBorder, BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(8), Padding = new Thickness(4), Margin = new Thickness(8, 2, 8, 10),
            FlowDirection = Rtl.Flow,
            Effect = new System.Windows.Media.Effects.DropShadowEffect { BlurRadius = 14, ShadowDepth = 3, Direction = 270, Opacity = 0.22 },
        };
    }

    /// <summary>
    /// A scroll view whose bar is a thin rounded thumb on no track, as Windows 11
    /// and the Mac draw it, instead of WPF's square gray bar with arrows.
    /// </summary>
    public static ScrollViewer Scroller(UIElement content)
    {
        var scroller = new ScrollViewer
        {
            Content = content, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
        };
        scroller.Resources.Add(typeof(System.Windows.Controls.Primitives.ScrollBar), ThinScrollBar());
        return scroller;
    }

    static Style ThinScrollBar()
    {
        static string Hex(Brush brush) => ((SolidColorBrush)brush).Color.ToString(System.Globalization.CultureInfo.InvariantCulture);
        var thumb = Hex(Theme.Tertiary);
        var hover = Hex(Theme.Secondary);
        var xaml = $"""
            <Style xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                   xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" TargetType="ScrollBar">
              <Setter Property="Width" Value="10"/>
              <Setter Property="MinWidth" Value="10"/>
              <Setter Property="Template">
                <Setter.Value>
                  <ControlTemplate TargetType="ScrollBar">
                    <Grid Background="Transparent">
                      <Track x:Name="PART_Track" IsDirectionReversed="True">
                        <Track.DecreaseRepeatButton>
                          <RepeatButton Command="ScrollBar.PageUpCommand" Opacity="0" Focusable="False"/>
                        </Track.DecreaseRepeatButton>
                        <Track.IncreaseRepeatButton>
                          <RepeatButton Command="ScrollBar.PageDownCommand" Opacity="0" Focusable="False"/>
                        </Track.IncreaseRepeatButton>
                        <Track.Thumb>
                          <Thumb>
                            <Thumb.Template>
                              <ControlTemplate TargetType="Thumb">
                                <Border x:Name="Knob" Background="{thumb}" CornerRadius="3" Width="6" Margin="0,4"/>
                                <ControlTemplate.Triggers>
                                  <Trigger Property="IsMouseOver" Value="True">
                                    <Setter TargetName="Knob" Property="Background" Value="{hover}"/>
                                  </Trigger>
                                  <Trigger Property="IsDragging" Value="True">
                                    <Setter TargetName="Knob" Property="Background" Value="{hover}"/>
                                  </Trigger>
                                </ControlTemplate.Triggers>
                              </ControlTemplate>
                            </Thumb.Template>
                          </Thumb>
                        </Track.Thumb>
                      </Track>
                    </Grid>
                  </ControlTemplate>
                </Setter.Value>
              </Setter>
            </Style>
            """;
        return (Style)System.Windows.Markup.XamlReader.Parse(xaml);
    }

    public static Border Divider(Thickness margin) => new()
    {
        Height = 1, Background = Theme.CardBorder, Margin = margin, SnapsToDevicePixels = true,
    };
}

/// <summary>Opens a web page in the default browser.</summary>
public static class Shell
{
    public static void Open(string url)
    {
        if (!Uri.TryCreate(url, UriKind.Absolute, out var uri) || uri.Scheme is not ("https" or "http")) return;
        try
        {
            System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(uri.AbsoluteUri) { UseShellExecute = true })?.Dispose();
        }
        catch (System.ComponentModel.Win32Exception)
        {
            // No browser to open it with: nothing to do.
        }
    }
}
