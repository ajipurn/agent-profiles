import Foundation

/// Where per-user app data lives, derived from a home directory so every
/// core stays testable against a fake home.
public enum PlatformPaths {
    /// `appData` relative to the home directory — also what shell scripts
    /// put after `$HOME/`.
    /// macOS: `Library/Application Support`. Windows: `AppData/Roaming`
    /// (the default `%APPDATA%`; redirected profiles are not handled yet).
    /// Elsewhere: `.config`, so the cores build and test on Linux CI.
    public static var appDataRelativePath: String {
        #if os(macOS)
        "Library/Application Support"
        #elseif os(Windows)
        "AppData/Roaming"
        #else
        ".config"
        #endif
    }

    /// The per-user data root that Electron calls `appData` — the parent of
    /// Claude Desktop's own data dir, and where this app keeps its stores.
    public static func appData(home: URL) -> URL {
        home.appendingPathComponent(appDataRelativePath, isDirectory: true)
    }

    /// Windows' `%LOCALAPPDATA%` (`AppData/Local`) under `home`; nil elsewhere.
    /// Claude Desktop for Windows keeps its data there since late 2026.
    public static func localAppData(home: URL) -> URL? {
        #if os(Windows)
        home.appendingPathComponent("AppData/Local", isDirectory: true)
        #else
        nil
        #endif
    }

    /// The path native APIs (SQLite, Win32) take: "C:\dir\name" on Windows,
    /// where `URL.path` may spell it "/C:/dir/name".
    public static func nativePath(_ url: URL) -> String? {
        #if os(Windows)
        try? Win32.path(url)
        #else
        url.path
        #endif
    }
}
