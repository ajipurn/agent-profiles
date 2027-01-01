using System;
using System.IO;
using System.Linq;
using System.Threading;
using System.Windows;

namespace AgentProfiles.Windows;

/// <summary>
/// A tray app: no main window, one instance. The icon, the panel and Settings
/// all draw the same <see cref="AppState"/>.
/// </summary>
public static class Program
{
    [STAThread]
    public static void Main(string[] args)
    {
        if (args is ["--snapshot", var path, .. var rest])
        {
            Snapshot(path, rest.FirstOrDefault(word => !word.StartsWith("--")), rest.Contains("--cost-history"));
            return;
        }
        if (args is ["--snapshot-tray", var sheet])
        {
            TraySheet(sheet);
            return;
        }
        if (args is ["--snapshot-settings", var target, .. var page])
        {
            Snapshot(target, page.FirstOrDefault(), costHistory: false, settingsWindow: true);
            return;
        }
        using var single = new Mutex(initiallyOwned: true, @"Local\AgentProfiles.Windows", out var first);
        if (!first) return;

        // The language is fixed for this run, before any text or window exists.
        L10n.Configure(Settings.Load().Language);
        Rtl.Initialize();
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        // Written down rather than shown in .NET's error box, which says nothing a user can act on.
        System.Windows.Forms.Application.ThreadException += (_, e) => Log(e.Exception);
        app.DispatcherUnhandledException += (_, e) =>
        {
            Log(e.Exception);
            e.Handled = true;
        };
        var state = new AppState();
        using var tray = new TrayIcon();
        using var foreground = new ForegroundWatcher();
        var panel = new PanelWindow(state);
        SettingsWindow? settings = null;

        void Fail(string title, string message) => tray.Notify(title, message, error: true);

        void ShowSettings()
        {
            if (settings is null)
            {
                settings = new SettingsWindow(state);
                settings.Failed += Fail;
                settings.Closed += (_, _) => settings = null;
            }
            settings.Show();
            settings.Activate();
        }

        void UpdateTray()
        {
            var id = state.DisplayedId;
            var (session, weekly) = state.Headline(id);
            var used = state.Settings.ShowUsed;
            var lines = string.Join("\n", L10n.Tr("Agent Profiles — {0}", state.Title(id)),
                                    L10n.Tr("Session: {0}", Format.Share(session, used)),
                                    L10n.Tr("Weekly: {0}", Format.Share(weekly, used)));
            if (state.Busy is { } busy) lines = busy + "…";
            tray.Update(session, weekly, lines, used, state.Settings.ShowPercent ? state.Settings.PercentMetric : null);
        }

        tray.Clicked += () => app.Dispatcher.BeginInvoke(panel.Toggle);
        tray.OpenSettings += () => app.Dispatcher.BeginInvoke(ShowSettings);
        tray.RefreshRequested += () => _ = state.RefreshAsync(force: true);
        tray.QuitRequested += app.Shutdown;
        panel.OpenSettings += ShowSettings;
        panel.QuitRequested += app.Shutdown;
        panel.Failed += Fail;
        foreground.ProviderActivated += provider =>
        {
            if (state.ActiveApp == provider) return;
            state.ActiveApp = provider;
            UpdateTray();
        };
        state.Changed += UpdateTray;
        state.ActiveApp = ForegroundWatcher.ProviderFor(ForegroundWatcher.GetForegroundWindow());

        state.Start();
        app.Run();
    }

    /// <summary>
    /// Reads everything once, saves the panel on <paramref name="tab"/> (or the
    /// Settings page of that name) as a PNG and quits, without a tray icon and
    /// alongside a running tray. For screenshots; AGENT_PROFILES_ENGINE can point
    /// it at sample data.
    /// </summary>
    static void Snapshot(string path, string? tab, bool costHistory, bool settingsWindow = false)
    {
        L10n.Configure(Settings.Load().Language);
        Rtl.Initialize();
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        var state = new AppState();
        state.Settings.CostHistoryShown = costHistory; // this run only; nothing is saved
        app.Dispatcher.InvokeAsync(async () =>
        {
            await state.LoadProviderInfosAsync();
            await state.RefreshAsync(force: true);
            if (settingsWindow) new SettingsWindow(state).SaveSnapshot(Path.GetFullPath(path), tab);
            else if (tab == "settings") new SettingsWindow(state).SaveSnapshot(Path.GetFullPath(path));
            else new PanelWindow(state).SaveSnapshot(Path.GetFullPath(path), tab);
            app.Shutdown();
        });
        app.Run();
    }

    /// <summary>Where errors go: %APPDATA%\AgentProfiles\errors.log, started over once it grows large.</summary>
    static void Log(Exception exception)
    {
        try
        {
            var folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "AgentProfiles");
            Directory.CreateDirectory(folder);
            var file = Path.Combine(folder, "errors.log");
            if (File.Exists(file) && new FileInfo(file).Length > 200_000) File.Delete(file);
            File.AppendAllText(file, $"{DateTime.Now:s} {exception}{Environment.NewLine}");
        }
        catch (Exception failure) when (failure is IOException or UnauthorizedAccessException)
        {
            // Nowhere to write it: the app carries on all the same.
        }
    }

    /// <summary>The tray icon enlarged, at each taskbar scale, with and without the number:
    /// <c>--snapshot-tray file.png</c>, to check it stays readable.</summary>
    static void TraySheet(string path)
    {
        int[] sizes = [16, 20, 24, 32];
        (double Session, double Weekly, string? Metric)[] states =
            [(72, 35, null), (72, 35, "weekly"), (8, 64, "session"), (100, 100, "session")];
        // Each cell holds the pair as the tray does: the number, then the bars.
        const int cell = 160;
        using var sheet = new System.Drawing.Bitmap(cell * 2 * sizes.Length, cell * states.Length);
        using (var graphics = System.Drawing.Graphics.FromImage(sheet))
        {
            graphics.Clear(Theme.TaskbarIsLight ? System.Drawing.Color.FromArgb(238, 238, 238) : System.Drawing.Color.FromArgb(31, 31, 31));
            graphics.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.NearestNeighbor;
            graphics.PixelOffsetMode = System.Drawing.Drawing2D.PixelOffsetMode.Half;
            for (var row = 0; row < states.Length; row++)
                for (var column = 0; column < sizes.Length; column++)
                {
                    var (session, weekly, metric) = states[row];
                    var size = sizes[column];
                    var shown = size * (cell / 32);
                    void Put(System.Drawing.Icon icon, int slot)
                    {
                        using var drawn = icon.ToBitmap();
                        graphics.DrawImage(drawn, (column * 2 + slot) * cell + (cell - shown) / 2,
                                           row * cell + (cell - shown) / 2, shown, shown);
                    }
                    if (metric is not null && TrayIcon.Share(metric, session, weekly, false) is { } share)
                    {
                        using var number = TrayIcon.RenderNumber(share, size);
                        Put(number, 0);
                    }
                    using var bars = TrayIcon.Render(session, weekly, false, size);
                    Put(bars, 1);
                }
        }
        sheet.Save(path, System.Drawing.Imaging.ImageFormat.Png);
    }
}
