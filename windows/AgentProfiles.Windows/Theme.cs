using Microsoft.Win32;
using System.Windows.Media;

namespace AgentProfiles.Windows;

/// <summary>Colors following Windows' light or dark app mode.</summary>
public static class Theme
{
    public static bool IsLight
    {
        get
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            return key?.GetValue("AppsUseLightTheme") is not int value || value != 0;
        }
    }

    /// <summary>The taskbar has its own light or dark setting, which the tray icon follows.</summary>
    public static bool TaskbarIsLight
    {
        get
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            return key?.GetValue("SystemUsesLightTheme") is int value && value != 0;
        }
    }

    static Brush Rgb(byte r, byte g, byte b, byte a = 255)
    {
        var brush = new SolidColorBrush(Color.FromArgb(a, r, g, b));
        brush.Freeze();
        return brush;
    }

    // The Mac panel's colors: the window background, a faint fill and hairline
    // for cards, and the system blue, red and yellow of each appearance.
    public static Brush Window => IsLight ? Rgb(236, 236, 236) : Rgb(30, 30, 30);
    public static Brush Card => IsLight ? Rgb(0, 0, 0, 11) : Rgb(255, 255, 255, 11);
    public static Brush CardHover => IsLight ? Rgb(0, 0, 0, 23) : Rgb(255, 255, 255, 23);
    public static Brush CardBorder => IsLight ? Rgb(0, 0, 0, 15) : Rgb(255, 255, 255, 18);
    /// <summary>A pop-up list floats over other text, so it is opaque.</summary>
    public static Brush Menu => IsLight ? Rgb(246, 246, 246) : Rgb(44, 44, 44);
    public static Brush Text => IsLight ? Rgb(26, 26, 26) : Rgb(242, 242, 242);
    public static Brush Secondary => IsLight ? Rgb(96, 96, 96) : Rgb(170, 170, 170);
    /// <summary>Empty part of a bar.</summary>
    public static Brush Track => IsLight ? Rgb(0, 0, 0, 20) : Rgb(255, 255, 255, 31);
    /// <summary>Behind a segmented control, the cost ring and the plan badge.</summary>
    public static Brush Well => IsLight ? Rgb(0, 0, 0, 18) : Rgb(255, 255, 255, 18);
    public static Brush Accent => IsLight ? Rgb(0, 122, 255) : Rgb(10, 132, 255);
    public static Brush Selected => IsLight ? Rgb(255, 255, 255) : Window;
    public static Brush Hover => IsLight ? Rgb(0, 0, 0, 18) : Rgb(255, 255, 255, 18);
    /// <summary>Where an even burn would be, on a usage bar.</summary>
    public static Brush Tick => IsLight ? Rgb(0, 0, 0, 115) : Rgb(255, 255, 255, 115);

    /// <summary>A bar's fill: its color, a little lighter at the leading end.</summary>
    public static Brush Gradient(Brush brush)
    {
        if (brush is not SolidColorBrush { Color: var color }) return brush;
        var start = Color.FromArgb((byte)(color.A * 0.8), color.R, color.G, color.B);
        var gradient = new LinearGradientBrush(start, color, new System.Windows.Point(0, 0), new System.Windows.Point(1, 0));
        gradient.Freeze();
        return gradient;
    }

    /// <summary>Blue while there is room, yellow at a quarter left, red at a tenth.</summary>
    public static Brush Level(double? left) => left switch
    {
        null => Rgb(140, 140, 140),
        <= 10 => Red,
        <= 25 => Yellow,
        _ => Accent,
    };

    public static Brush Tertiary => IsLight ? Rgb(0, 0, 0, 90) : Rgb(255, 255, 255, 90);
    public static Brush Green => IsLight ? Rgb(16, 140, 60) : Rgb(80, 200, 110);
    /// <summary>Yellow is unreadable as small text on a light panel; orange-brown there.</summary>
    public static Brush Warning => IsLight ? Rgb(184, 107, 0) : Yellow;
    public static Brush Yellow => IsLight ? Rgb(255, 204, 0) : Rgb(255, 214, 10);
    public static Brush Red => IsLight ? Rgb(255, 59, 48) : Rgb(255, 69, 58);
    public static Brush Orange => IsLight ? Rgb(255, 149, 0) : Rgb(255, 159, 10);

    /// <summary>The bar's color: one blue for every provider, yellow when cutting it close, red when running out.</summary>
    public static Brush Bar(Verdict verdict) => verdict switch
    {
        Verdict.Tight => Yellow,
        Verdict.Over => Red,
        _ => Accent,
    };

    /// <summary>Text in the verdict's color, dark enough to read on a light panel.</summary>
    public static Brush VerdictText(Verdict verdict) => verdict switch
    {
        Verdict.Tight => Warning,
        Verdict.Over => Red,
        _ => Secondary,
    };

    /// <summary>The brand color, faint: the circle behind a provider's logo.</summary>
    public static Brush Faint(Brush brush, byte alpha = 34) =>
        brush is SolidColorBrush solid ? Rgb(solid.Color.R, solid.Color.G, solid.Color.B, alpha) : Track;

    /// <summary>Windows 11's icon font, with Windows 10's as the fallback.</summary>
    public static readonly FontFamily Icons = new("Segoe Fluent Icons, Segoe MDL2 Assets");

    public static Brush Hex(string hex)
    {
        try
        {
            var color = (Color)ColorConverter.ConvertFromString(hex);
            var brush = new SolidColorBrush(color);
            brush.Freeze();
            return brush;
        }
        catch (System.FormatException)
        {
            return Accent;
        }
    }
}
