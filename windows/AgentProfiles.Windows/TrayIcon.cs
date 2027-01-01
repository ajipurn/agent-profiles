using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using Forms = System.Windows.Forms;

namespace AgentProfiles.Windows;

/// <summary>
/// The notification-area icons: two bars, the session window on top and the
/// weekly one below, drawn as the Mac menu bar icon (UsageIcon.swift): one ink,
/// dark or light with the taskbar, dimmed for old or missing numbers. The Mac
/// writes a percentage beside them; a tray icon is square, so the number is a
/// second icon next to the bars. The tooltip carries the numbers.
/// </summary>
public sealed class TrayIcon : IDisposable
{
    readonly Forms.NotifyIcon icon = new() { Visible = true, Text = "Agent Profiles" };
    Icon? current;
    // Created after the bars: Windows puts a newer icon to the left, where the Mac has the number.
    readonly Forms.NotifyIcon number = new() { Text = "Agent Profiles" };
    Icon? currentNumber;

    public event Action? Clicked;
    public event Action? OpenSettings;
    public event Action? RefreshRequested;
    public event Action? QuitRequested;

    public TrayIcon()
    {
        void Click(object? sender, Forms.MouseEventArgs e)
        {
            if (e.Button == Forms.MouseButtons.Left) Clicked?.Invoke();
        }
        icon.MouseUp += Click;
        number.MouseUp += Click;
        var menu = new Forms.ContextMenuStrip();
        menu.Items.Add(L10n.Tr("Open"), null, (_, _) => Clicked?.Invoke());
        menu.Items.Add(L10n.Tr("Refresh"), null, (_, _) => RefreshRequested?.Invoke());
        menu.Items.Add(L10n.Tr("Settings…"), null, (_, _) => OpenSettings?.Invoke());
        menu.Items.Add(new Forms.ToolStripSeparator());
        menu.Items.Add(L10n.Tr("Quit Agent Profiles"), null, (_, _) => QuitRequested?.Invoke());
        Rtl.Apply(menu);
        icon.ContextMenuStrip = menu;
        number.ContextMenuStrip = menu;
        Update(null, null, "Agent Profiles");
    }

    /// <summary>The bars fill by what is left, or by what is used when <paramref name="showUsed"/>.
    /// With a <paramref name="metric"/>, its percentage shows in an icon of its own.</summary>
    public void Update(double? session, double? weekly, string tooltip, bool showUsed = false, string? metric = null)
    {
        var next = Render(session, weekly, showUsed);
        icon.Icon = next;
        current?.Dispose();
        current = next;
        // Windows cuts tooltips at 127 characters.
        var text = tooltip.Length > 127 ? tooltip[..126] + "…" : tooltip;
        icon.Text = text;
        number.Text = text;
        // Off, or nothing to write yet: the bars stand alone.
        if (metric is null || Share(metric, session, weekly, showUsed) is not { } share)
        {
            number.Visible = false;
            return;
        }
        var drawn = RenderNumber(share);
        number.Icon = drawn;
        currentNumber?.Dispose();
        currentNumber = drawn;
        number.Visible = true;
    }

    public void Notify(string title, string text, bool error = false) =>
        icon.ShowBalloonTip(5000, title, text, error ? Forms.ToolTipIcon.Warning : Forms.ToolTipIcon.Info);

    /// <summary>The number's value: the chosen window, falling back to the other one as the Mac does.</summary>
    public static double? Share(string metric, double? session, double? weekly, bool showUsed)
    {
        var left = metric switch
        {
            "weekly" => weekly ?? session,
            "tighter" => session is { } a && weekly is { } b ? Math.Min(a, b) : session ?? weekly,
            _ => session ?? weekly,
        };
        return left is { } value ? Math.Clamp(showUsed ? 100 - value : value, 0, 100) : null;
    }

    /// <summary>The two bars.</summary>
    public static Icon Render(double? session, double? weekly, bool showUsed, int? pixels = null) => Draw(pixels, (graphics, size) =>
    {
        // The Mac's meters are 15×6 and 15×4 with 3 between them, snapped here to whole pixels.
        var scale = size / 16.0;
        int Pixels(double units) => (int)Math.Round(units * scale, MidpointRounding.AwayFromZero);
        int width = Pixels(15), top = Pixels(6), gap = Pixels(3), bottom = Pixels(4), line = Math.Max(1, Pixels(1));
        var x = (size - width) / 2;
        var y = (size - top - gap - bottom) / 2;
        // Old or failed numbers arrive as unknown, and dim the icon as on the Mac.
        var dimmed = session is null && weekly is null;
        DrawBar(graphics, new RectangleF(x, y, width, top), line, session, dimmed, showUsed);
        DrawBar(graphics, new RectangleF(x, y + top + gap, width, bottom), line, weekly, dimmed, showUsed);
    });

    /// <summary>The whole percent, as large as the icon holds.</summary>
    public static Icon RenderNumber(double share, int? pixels = null) => Draw(pixels, (graphics, size) =>
    {
        using var path = new GraphicsPath();
        using var family = new FontFamily("Segoe UI");
        path.AddString(Math.Round(share, MidpointRounding.AwayFromZero).ToString("0"), family, (int)FontStyle.Bold, 100,
                       PointF.Empty, StringFormat.GenericTypographic);
        var text = path.GetBounds();
        // Two digits fill the width; the height limit keeps a single digit from towering over them.
        var scale = Math.Min(size / text.Width, size * 0.75f / text.Height);
        using var fit = new Matrix();
        fit.Translate((size - text.Width * scale) / 2, (size - text.Height * scale) / 2);
        fit.Scale(scale, scale);
        fit.Translate(-text.X, -text.Y);
        path.Transform(fit);
        using var brush = new SolidBrush(Theme.TaskbarIsLight ? Color.Black : Color.White);
        graphics.FillPath(brush, path);
    });

    static Icon Draw(int? pixels, Action<Graphics, int> draw)
    {
        // Drawn at the size the taskbar shows (16 px at 100%, 20 at 125%), so nothing is resampled.
        var size = pixels ?? Math.Max(16, Forms.SystemInformation.SmallIconSize.Width);
        using var bitmap = new Bitmap(size, size);
        using (var graphics = Graphics.FromImage(bitmap))
        {
            graphics.SmoothingMode = SmoothingMode.AntiAlias;
            graphics.PixelOffsetMode = PixelOffsetMode.HighQuality;
            graphics.Clear(Color.Transparent);
            draw(graphics, size);
        }
        var handle = bitmap.GetHicon();
        try
        {
            return (Icon)Icon.FromHandle(handle).Clone();
        }
        finally
        {
            DestroyIcon(handle);
        }
    }

    /// <summary>A faint track, a 1 pt outline, and a square-ended fill clipped to the capsule.</summary>
    static void DrawBar(Graphics graphics, RectangleF bounds, float line, double? left, bool dimmed, bool showUsed)
    {
        var ink = Theme.TaskbarIsLight ? Color.Black : Color.White;
        Color Ink(double alpha) => Color.FromArgb((int)Math.Round(alpha * 255), ink);
        using var path = Rounded(bounds);
        using (var brush = new SolidBrush(Ink(dimmed ? 0.18 : 0.28)))
            graphics.FillPath(brush, path);
        var inner = RectangleF.Inflate(bounds, -line / 2, -line / 2);
        using (var outline = Rounded(inner))
        using (var pen = new Pen(Ink(dimmed ? 0.28 : 0.44), line))
            graphics.DrawPath(pen, outline);
        if (left is not { } value) return;
        var shown = Math.Clamp(showUsed ? 100 - value : value, 0, 100);
        if (shown <= 0) return;
        var filled = (float)Math.Max(1, Math.Round(bounds.Width * shown / 100));
        graphics.SetClip(new RectangleF(bounds.X, bounds.Y, filled, bounds.Height));
        using (var brush = new SolidBrush(Ink(dimmed ? 0.55 : 1)))
            graphics.FillPath(brush, path);
        graphics.ResetClip();
    }

    static GraphicsPath Rounded(RectangleF bounds)
    {
        var radius = bounds.Height / 2;
        var path = new GraphicsPath();
        path.AddArc(bounds.X, bounds.Y, radius * 2, bounds.Height, 90, 180);
        path.AddArc(bounds.Right - radius * 2, bounds.Y, radius * 2, bounds.Height, 270, 180);
        path.CloseFigure();
        return path;
    }

    [DllImport("user32.dll")]
    static extern bool DestroyIcon(IntPtr handle);

    public void Dispose()
    {
        number.Visible = false;
        number.Dispose();
        currentNumber?.Dispose();
        icon.Visible = false;
        icon.Dispose();
        current?.Dispose();
    }
}
