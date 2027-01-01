using System;
using System.Collections.Generic;
using System.Globalization;

namespace AgentProfiles.Windows;

/// <summary>What the user picked in Settings; <see cref="System"/> follows Windows' display language.</summary>
public enum AppLanguage
{
    System,
    English,
    Hebrew,
}

/// <summary>
/// The tray's text. The English source sentence is the key, so a sentence that
/// has no translation yet stays readable. Like the Mac app, the language is
/// resolved once per process: the icon, the panel and Settings all agree until
/// the app restarts.
/// </summary>
public static class L10n
{
    /// <summary>A process-only override, the same variable the Mac app reads. For tests and screenshots.</summary>
    public const string OverrideVariable = "AGENT_PROFILES_LANGUAGE";

    static string? preference;
    static AppLanguage? resolved;

    /// <summary>The saved choice (<see cref="Code"/>), set once at startup, before any text is built.</summary>
    public static void Configure(string? savedPreference) => preference ??= savedPreference;

    /// <summary>English or Hebrew, never <see cref="AppLanguage.System"/>.</summary>
    public static AppLanguage Language => resolved ??= Resolve(
        Environment.GetEnvironmentVariable(OverrideVariable) is { Length: > 0 } forced ? forced : preference,
        [CultureInfo.CurrentUICulture.Name, CultureInfo.InstalledUICulture.Name]);

    public static bool IsRightToLeft => Language == AppLanguage.Hebrew;

    /// <summary>Numbers and separators follow the language; English keeps whatever Windows uses.</summary>
    public static CultureInfo Culture => IsRightToLeft ? new CultureInfo("he-IL") : CultureInfo.CurrentCulture;

    public static string Code(AppLanguage language) => language switch
    {
        AppLanguage.English => "en",
        AppLanguage.Hebrew => "he",
        _ => "system",
    };

    public static AppLanguage Parse(string? code) => code?.Trim().ToLowerInvariant() switch
    {
        "en" => AppLanguage.English,
        "he" or "iw" => AppLanguage.Hebrew,
        _ => AppLanguage.System,
    };

    /// <summary>A saved choice wins; otherwise the first supported language of the display languages; English.</summary>
    public static AppLanguage Resolve(string? choice, IEnumerable<string> displayLanguages)
    {
        if (Parse(choice) is var picked and not AppLanguage.System) return picked;
        foreach (var name in displayLanguages)
        {
            var code = name.Replace('_', '-').Split('-')[0].ToLowerInvariant();
            if (code is "he" or "iw") return AppLanguage.Hebrew;
            if (code == "en") return AppLanguage.English;
        }
        return AppLanguage.English;
    }

    /// <summary>
    /// The sentence in the app's language. Without arguments the text is used as
    /// is, so a "{" that came from a name is never taken for a placeholder.
    /// </summary>
    public static string Tr(string key, params object?[] arguments)
    {
        var text = Language == AppLanguage.Hebrew && HebrewStrings.Catalog.TryGetValue(key, out var hebrew) ? hebrew : key;
        return arguments.Length == 0 ? text : string.Format(Culture, text, arguments);
    }

    /// <summary>The name of a language in itself, for the Language picker.</summary>
    public static string Title(AppLanguage language) => language switch
    {
        AppLanguage.English => "English",
        AppLanguage.Hebrew => "עברית",
        _ => Tr("System"),
    };

    /// <summary>
    /// Keeps an account name, an email or a path in left-to-right order inside
    /// a right-to-left sentence. Nothing changes in English.
    /// </summary>
    public static string Latin(string? text) =>
        string.IsNullOrEmpty(text) || !IsRightToLeft ? text ?? "" : "\u202A" + text + "\u202C";
}
