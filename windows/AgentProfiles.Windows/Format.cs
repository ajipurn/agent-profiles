using System;
using System.Globalization;

namespace AgentProfiles.Windows;

public static class Format
{
    /// <summary>"85% left", or "15% used" when Settings says so.</summary>
    public static string Share(double? left, bool showUsed) =>
        left is not { } value ? "—"
        : showUsed ? L10n.Tr("{0}% used", Math.Round(100 - value))
        : L10n.Tr("{0}% left", Math.Round(value));

    /// <summary>A limit's share, or for a report too old to trust "Unknown · was 58% left".</summary>
    public static string Share(Limit limit, bool showUsed) =>
        limit is { Left: null, LastSeen: { } seen } ? L10n.Tr("Unknown · was {0}", Share(seen, showUsed)) : Share(limit.Left, showUsed);

    /// <summary>"$12.40", as the Mac writes money; a currency without a sign here keeps its code.</summary>
    public static string Money(double value, string currency)
    {
        var number = value.ToString("#,0.00", CultureInfo.InvariantCulture);
        return currency.ToUpperInvariant() switch
        {
            "USD" => "$" + number,
            "EUR" => "€" + number,
            "GBP" => "£" + number,
            "ILS" => "₪" + number,
            _ => currency + " " + number,
        };
    }

    /// <summary>The compact form for tabs and the tray icon: "85%".</summary>
    public static string Percent(double? left) => left is { } value ? $"{Math.Round(value)}%" : "—";

    public static string? Reset(DateTimeOffset? at)
    {
        if (at is not { } date) return null;
        var left = date - DateTimeOffset.Now;
        if (left <= TimeSpan.Zero) return L10n.Tr("Resets now");
        return L10n.Tr("Resets in {0}", Duration(left));
    }

    public static string Duration(TimeSpan span)
    {
        if (span.TotalDays >= 1) return L10n.Tr("{0}d {1}h", (int)span.TotalDays, span.Hours);
        if (span.TotalHours >= 1) return L10n.Tr("{0}h {1}m", (int)span.TotalHours, span.Minutes);
        return L10n.Tr("{0}m", Math.Max(1, (int)Math.Ceiling(span.TotalMinutes)));
    }

    public static string Updated(DateTimeOffset? at)
    {
        if (at is not { } date) return "";
        var age = DateTimeOffset.Now - date;
        return age < TimeSpan.FromMinutes(1) ? L10n.Tr("Updated just now") : L10n.Tr("Updated {0} ago", Duration(age));
    }

    public static string Dollars(double value) =>
        value >= 1000 ? (value / 1000).ToString("$0.00K", CultureInfo.InvariantCulture) : value.ToString("$0.00", CultureInfo.InvariantCulture);

    /// <summary>"$43", "$1.4K", "$0.59": fits the cost ring's hole.</summary>
    public static string CompactDollars(double value) =>
        value >= 1000 ? (value / 1000).ToString("$0.0K", CultureInfo.InvariantCulture)
        : value is > 0 and < 10 ? value.ToString("$0.00", CultureInfo.InvariantCulture)
        : value.ToString("$0", CultureInfo.InvariantCulture);

    /// <summary>"Resets in 3h 53m", or as a clock time: "Resets 15:40", "Resets tomorrow 09:00", "Resets Fri 09:00", "Resets 12 Nov".</summary>
    public static string? Reset(DateTimeOffset? at, bool clock)
    {
        if (!clock) return Reset(at);
        if (at is not { } date || date <= DateTimeOffset.Now) return null;
        return L10n.Tr("Resets {0}", Clock(date.ToLocalTime()));
    }

    static string Clock(DateTimeOffset date)
    {
        var now = DateTimeOffset.Now;
        var time = date.ToString("t", L10n.Culture);
        if (date.Date == now.Date) return time;
        if (date.Date == now.Date.AddDays(1)) return L10n.Tr("tomorrow {0}", time);
        if (date - now < TimeSpan.FromDays(6)) return date.ToString("ddd", L10n.Culture) + " " + time;
        return date.ToString("d MMM", L10n.Culture);
    }

    /// <summary>A reset short enough for an account row: "2h 13m", or as a clock time "15:40", "Fri", "12 Nov".</summary>
    public static string ShortReset(DateTimeOffset date, bool clock)
    {
        var ahead = date - DateTimeOffset.Now;
        if (!clock) return Duration(ahead);
        var local = date.ToLocalTime();
        if (ahead < TimeSpan.FromDays(1)) return local.ToString("t", L10n.Culture);
        if (ahead < TimeSpan.FromDays(6)) return local.ToString("ddd", L10n.Culture);
        return local.ToString("d MMM", L10n.Culture);
    }

    /// <summary>"j•••@example.com" when personal details are hidden; anything without an @ stays.</summary>
    public static string Personal(string? text, bool hide)
    {
        if (string.IsNullOrEmpty(text)) return text ?? "";
        var at = text.IndexOf('@');
        return hide && at > 0 ? text[0] + "•••" + text[at..] : text;
    }

    /// <summary>"Limit in 3h 5m", or "Limit reached".</summary>
    public static string LimitIn(DateTimeOffset? at) =>
        at is { } date && date > DateTimeOffset.Now ? L10n.Tr("Limit in {0}", Duration(date - DateTimeOffset.Now)) : L10n.Tr("Limit reached");

    /// <summary>"950", "12.4K", "118.7M", "3.5B", without the word.</summary>
    public static string TokenCount(long tokens) => tokens switch
    {
        >= 1_000_000_000 => (tokens / 1e9).ToString("0.0B", CultureInfo.InvariantCulture),
        >= 1_000_000 => (tokens / 1e6).ToString("0.0M", CultureInfo.InvariantCulture),
        >= 1_000 => (tokens / 1e3).ToString("0.0K", CultureInfo.InvariantCulture),
        _ => tokens.ToString(CultureInfo.InvariantCulture),
    };

    public static string Tokens(long tokens) => tokens switch
    {
        >= 1_000_000_000 => L10n.Tr("{0:0.0}B tokens", tokens / 1_000_000_000.0),
        >= 1_000_000 => L10n.Tr("{0:0.0}M tokens", tokens / 1_000_000.0),
        >= 1_000 => L10n.Tr("{0:0.0}K tokens", tokens / 1_000.0),
        _ => L10n.Tr("{0} tokens", tokens),
    };
}
