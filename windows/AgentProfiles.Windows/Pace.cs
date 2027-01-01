using System;
using System.Collections.Generic;
using System.Linq;

namespace AgentProfiles.Windows;

/// <summary>How a limit is doing: room to spare, cutting it close, or running out first.</summary>
public enum Verdict
{
    Comfortable,
    Tight,
    Over,
}

/// <summary>
/// One limit as the panel shows it, with what is left (0-100) rather than what
/// is used. <see cref="WindowSeconds"/> is the window's length, for pacing.
/// </summary>
public sealed record Limit(string Title, double? Left, DateTimeOffset? ResetsAt, double? WindowSeconds = null, string? Group = null)
{
    public static Limit? From(string title, UsageWindow? window, double? windowSeconds = null, string? group = null) =>
        window is null ? null : new Limit(title, window.Left, window.ResetsAt, window.WindowSeconds ?? windowSeconds, group);

    /// <summary>The share last reported, kept while <see cref="Left"/> is unknown because that report is too old.</summary>
    public double? LastSeen { get; init; }

    /// <summary>
    /// A report too old to say what is left now. Its figure and reset time stay
    /// only while its window hasn't reset since.
    /// </summary>
    public Limit Outdated(DateTimeOffset now) =>
        ResetsAt is { } reset && reset <= now ? this with { Left = null, ResetsAt = null }
        : this with { Left = null, LastSeen = Left };

    public Pace Pace(DateTimeOffset now) => new(Left, ResetsAt, WindowSeconds, now);

    /// <summary>The verdict from the level alone, for accounts not in use, where a burn rate would describe a past session.</summary>
    public Verdict Level => new Pace(Left, null, null, DateTimeOffset.Now).Verdict;

    /// <summary>A reset worth showing next to a compact meter: still ahead, on a window that has been used.</summary>
    public DateTimeOffset? PendingReset(DateTimeOffset now) =>
        ResetsAt is { } reset && reset > now && Left is { } left && Math.Round(left) < 100 ? reset : null;
}

/// <summary>
/// Where the current burn rate lands by the reset, as the Mac app works it out
/// (after OpenUsage): the share projected to be left, where an even burn would
/// be now, and when the limit runs out if that comes first.
/// </summary>
public readonly struct Pace
{
    /// <summary>Windows younger than this have too little history to project.</summary>
    const double MinElapsedShare = 0.05;

    public Verdict Verdict { get; }
    /// <summary>Share projected to be left at the reset; negative when over the limit.</summary>
    public double? ProjectedLeft { get; }
    /// <summary>The share an even burn would leave right now, 0-100.</summary>
    public double? EvenLeft { get; }
    public DateTimeOffset? RunsOutAt { get; }

    public Pace(double? left, DateTimeOffset? resetsAt, double? window, DateTimeOffset now)
    {
        ProjectedLeft = null;
        EvenLeft = null;
        RunsOutAt = null;
        if (left is not { } remaining)
        {
            Verdict = Verdict.Comfortable;
            return;
        }
        var used = 100 - remaining;
        if (resetsAt is { } reset && window is { } length && length > 0 && reset > now)
        {
            var ahead = Math.Min((reset - now).TotalSeconds, length);
            var elapsedShare = 1 - ahead / length;
            EvenLeft = 100 * (1 - elapsedShare);
            if (elapsedShare >= MinElapsedShare && used > 0)
            {
                var projected = used / elapsedShare;
                ProjectedLeft = 100 - projected;
                if (projected > 100)
                {
                    var rate = used / (length - ahead); // % per second
                    RunsOutAt = now.AddSeconds(remaining / rate);
                }
            }
        }
        if (Math.Round(remaining) <= 0) Verdict = Verdict.Over;
        else if (ProjectedLeft is { } projectedLeft)
            Verdict = projectedLeft >= 10 ? Verdict.Comfortable : projectedLeft > 0.5 ? Verdict.Tight : Verdict.Over;
        else Verdict = remaining <= 10 ? Verdict.Over : remaining <= 20 ? Verdict.Tight : Verdict.Comfortable;
    }
}

/// <summary>Another account to switch to, with its 5-hour and weekly windows.</summary>
public sealed record AccountEntry(string Id, string Title, Limit? Session, Limit? Weekly, int Order)
{
    /// <summary>What the account can use now: the tighter of its two windows, since either one running out blocks it.</summary>
    public double? Usable => (Session?.Left, Weekly?.Left) switch
    {
        ({ } session, { } weekly) => Math.Min(session, weekly),
        var (session, weekly) => session ?? weekly,
    };

    /// <summary>
    /// The one account with more left than every other, and well clear at over
    /// 40%, worth a "Most left" mark. None when several tie as whole percents.
    /// </summary>
    public static AccountEntry? Leader(IReadOnlyList<AccountEntry> accounts)
    {
        static double? Shown(AccountEntry account) => account.Usable is { } usable ? Math.Round(usable) : null;
        if (accounts.Count < 2) return null;
        var best = accounts.MaxBy(account => Shown(account) ?? 0)!;
        if (Shown(best) is not { } top || top <= 40) return null;
        return accounts.Where(account => account != best).Select(Shown).All(shown => (shown ?? 0) < top) ? best : null;
    }

    /// <summary>Most usable first; accounts without numbers last, in their saved order.</summary>
    public static List<AccountEntry> Sorted(IEnumerable<AccountEntry> accounts) =>
        accounts.OrderBy(account => account.Usable is null)
                .ThenByDescending(account => account.Usable ?? 0)
                .ThenBy(account => account.Order)
                .ToList();

    /// <summary>"WO" for work, "JD" for jane.doe@…</summary>
    public static string Initials(string name)
    {
        var at = name.IndexOf('@');
        var basePart = at > 0 ? name[..at] : name;
        var words = basePart.Split([' ', '.', '_', '-'], StringSplitOptions.RemoveEmptyEntries);
        var letters = words.Length > 1
            ? string.Concat(words.Take(2).Select(word => word[0]))
            : new string(basePart.Take(2).ToArray());
        return letters.ToUpperInvariant();
    }
}
