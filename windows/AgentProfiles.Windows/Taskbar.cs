using System;
using System.Runtime.InteropServices;
using System.Windows.Media;

namespace AgentProfiles.Windows;

/// <summary>
/// Where the notification area is. It sits at the right end of the taskbar,
/// except on a right-to-left Windows (Hebrew, Arabic), where it is at the left end.
/// </summary>
public static class Taskbar
{
    /// <summary>The middle of the notification area, across the screen, in WPF units; null when it can't be found.</summary>
    public static double? NotificationAreaCenter(Visual visual)
    {
        var taskbar = FindWindow("Shell_TrayWnd", null);
        if (taskbar == IntPtr.Zero) return null;
        var area = FindWindowEx(taskbar, IntPtr.Zero, "TrayNotifyWnd", null);
        if (area == IntPtr.Zero || !GetWindowRect(area, out var bounds) || bounds.Right <= bounds.Left) return null;
        return (bounds.Left + bounds.Right) / 2.0 / VisualTreeHelper.GetDpi(visual).DpiScaleX;
    }

    struct Bounds
    {
        public int Left, Top, Right, Bottom;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr FindWindow(string className, string? windowName);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string className, string? windowName);

    [DllImport("user32.dll")]
    static extern bool GetWindowRect(IntPtr window, out Bounds bounds);
}
