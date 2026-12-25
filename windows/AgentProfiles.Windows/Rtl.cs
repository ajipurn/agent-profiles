using System.Globalization;
using System.Linq;
using System.Threading;
using System.Windows;
using System.Windows.Markup;
using Forms = System.Windows.Forms;

namespace AgentProfiles.Windows;

/// <summary>
/// What Hebrew needs from WPF and Windows Forms: mirrored layout, the language
/// tag for text shaping, and message boxes that read right to left.
/// </summary>
public static class Rtl
{
    public static FlowDirection Flow => L10n.IsRightToLeft ? FlowDirection.RightToLeft : FlowDirection.LeftToRight;

    /// <summary>Once, first thing in Main: before any window or element exists.</summary>
    public static void Initialize()
    {
        if (!L10n.IsRightToLeft) return;
        var culture = L10n.Culture;
        CultureInfo.DefaultThreadCurrentCulture = culture;
        CultureInfo.DefaultThreadCurrentUICulture = culture;
        Thread.CurrentThread.CurrentCulture = culture;
        Thread.CurrentThread.CurrentUICulture = culture;
        // WPF otherwise tags every element en-US, which picks Latin shaping and digits.
        FrameworkElement.LanguageProperty.OverrideMetadata(
            typeof(FrameworkElement), new FrameworkPropertyMetadata(XmlLanguage.GetLanguage(culture.IetfLanguageTag)));
    }

    /// <summary>
    /// A number, a price or a percentage on its own: left to right, so "$3.50" and
    /// "65%" keep their sign where Hebrew readers expect it. WPF's bidi ignores
    /// the Unicode direction marks, so the element itself has to say so.
    /// </summary>
    public static T Ltr<T>(T element) where T : FrameworkElement
    {
        element.FlowDirection = FlowDirection.LeftToRight;
        return element;
    }

    public static bool HasHebrew(string text) => text.Any(letter => letter is >= '\u0590' and <= '\u05FF');

    /// <summary>Mirrors a window and everything in it.</summary>
    public static void Apply(FrameworkElement element) => element.FlowDirection = Flow;

    public static void Apply(Forms.ContextMenuStrip menu)
    {
        if (!L10n.IsRightToLeft) return;
        menu.RightToLeft = Forms.RightToLeft.Yes;
    }

    /// <summary>A message box that reads, and aligns, the way the rest of the app does.</summary>
    public static MessageBoxResult Show(Window owner, string text, string caption,
                                        MessageBoxButton buttons = MessageBoxButton.OK) =>
        MessageBox.Show(owner, text, caption, buttons, MessageBoxImage.None, MessageBoxResult.None,
                        L10n.IsRightToLeft ? MessageBoxOptions.RtlReading | MessageBoxOptions.RightAlign : MessageBoxOptions.None);
}
