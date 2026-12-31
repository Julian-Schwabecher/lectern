// Times, dates and sizes in the Mac app's words.
using System.Diagnostics;
using System.Globalization;
using System.IO;
using Lectern.Core;

namespace Lectern.App;

public static class Clock
{
    /// <summary>A test sets a time of its own, so its pictures are the same every day.</summary>
    public static DateTime? Fixed { get; set; }
    public static DateTime Now => Fixed ?? DateTime.Now;
    public static DateTime Today => Now.Date;
}

public static class Format
{
    private static readonly CultureInfo words = CultureInfo.GetCultureInfo("en-US");
    public static string Stamp(DateTime at, string how) => at.ToString(how, words);
    public static string Stamp(TimeOnly at) => at.ToString("HH:mm", words);
    public static string Hours(DateTime from, DateTime to) => $"{Stamp(from, "HH:mm")}–{Stamp(to, "HH:mm")}";

    /// <summary>04:12, or 1:04:12.</summary>
    public static string Time(double seconds)
    {
        var t = TimeSpan.FromSeconds(Math.Max(0, Math.Floor(seconds)));
        return t.TotalHours >= 1 ? $"{(int)t.TotalHours}:{t.Minutes:00}:{t.Seconds:00}" : $"{t.Minutes:00}:{t.Seconds:00}";
    }

    /// <summary>The same for a screen reader: "4 minutes 12 seconds".</summary>
    public static string SpokenTime(double seconds)
    {
        var t = TimeSpan.FromSeconds(Math.Max(0, Math.Floor(seconds)));
        List<string> parts = [];
        if (t.TotalHours >= 1) parts.Add(Count((int)t.TotalHours, "hour"));
        if (t.Minutes > 0) parts.Add(Count(t.Minutes, "minute"));
        if (t.Seconds > 0 || parts.Count == 0) parts.Add(Count(t.Seconds, "second"));
        return string.Join(" ", parts);
    }

    /// <summary>49 min, 1 h 12 min.</summary>
    public static string Length(TimeSpan length)
    {
        var minutes = (int)Math.Round(length.TotalMinutes);
        return minutes >= 60 ? $"{minutes / 60} h {minutes % 60} min" : minutes < 1 && length > TimeSpan.Zero ? $"{(int)length.TotalSeconds} s" : $"{minutes} min";
    }

    public static string Count(int n, string one, string? many = null) => $"{n} {(n == 1 ? one : many ?? one + "s")}";

    public static string Bytes(long bytes) => bytes >= 1_000_000_000 ? $"{bytes / 1e9:0.#} GB" : $"{Math.Max(1, Math.Round(bytes / 1e6)):0} MB";

    /// <summary>"Today 14:10", "Yesterday 14:10", "Mon Dec 21, 14:10".</summary>
    public static string When(DateTime? at) => at is not { } t ? "No date"
        : t.Date == Clock.Today ? $"Today {Stamp(t, "HH:mm")}"
        : t.Date == Clock.Today.AddDays(-1) ? $"Yesterday {Stamp(t, "HH:mm")}"
        : t.Date == Clock.Today.AddDays(1) ? $"Tomorrow {Stamp(t, "HH:mm")}"
        : Stamp(t, t.Year == Clock.Today.Year ? "ddd MMM d, HH:mm" : "ddd MMM d yyyy, HH:mm");

    /// <summary>The same in the middle of a line.</summary>
    public static string Inline(string when) => when.StartsWith("Today") || when.StartsWith("Tomorrow") || when.StartsWith("Yesterday") ? char.ToLower(when[0]) + when[1..] : when;

    /// <summary>What a list of lectures is grouped by.</summary>
    public static string Group(DateTime? at)
    {
        if (at is not { } t) return "No date";
        return (Clock.Today - t.Date).Days switch
        {
            <= 0 => "Today",
            1 => "Yesterday",
            <= 6 => "Last 7 days",
            _ => Stamp(t, t.Year == Clock.Today.Year ? "MMMM" : "MMMM yyyy"),
        };
    }

    /// <summary>The time in a row under such a heading.</summary>
    public static string RowTime(DateTime? at) => at is not { } t ? "" : (Clock.Today - t.Date).Days switch
    {
        <= 1 => Stamp(t, "HH:mm"),
        <= 6 => Stamp(t, "ddd HH:mm"),
        _ => Stamp(t, "ddd MMM d"),
    };

    public static string Join(params string?[] parts) => string.Join(" · ", parts.Where(p => !string.IsNullOrEmpty(p)));
}

/// <summary>Opens something outside Lectern.</summary>
public static class Open
{
    /// <summary>A test looks here instead of at the desktop.</summary>
    public static Action<string>? Instead { get; set; }

    public static void Link(string link)
    {
        if (Instead is { } instead) { instead(link); return; }
        try { Process.Start(new ProcessStartInfo(link) { UseShellExecute = true })?.Dispose(); }
        catch (System.ComponentModel.Win32Exception) { }   // nothing on this PC opens it
    }

    public static void Folder(string folder)
    {
        if (Instead is null) Directory.CreateDirectory(folder);
        Link(folder);
    }

    /// <summary>Its folder, with the file picked.</summary>
    public static void Reveal(string file)
    {
        if (Instead is { } instead) { instead(file); return; }
        if (File.Exists(file)) Process.Start("explorer.exe", $"/select,\"{file}\"")?.Dispose();
        else if (Path.GetDirectoryName(file) is { } folder && Directory.Exists(folder)) Link(folder);
    }
}

/// <summary>What the transcript calls each kind of mark. The engine writes these labels.</summary>
public static class Marks
{
    public static readonly (MarkKind Kind, string Title, string Icon, string Brush)[] All =
    [
        (MarkKind.DidntFollow, "Didn't follow", Icons.Question, "DidntFollowBrush"),
        (MarkKind.Matters, "This matters", Icons.Star, "MattersBrush"),
        (MarkKind.Deadline, "Deadline", Icons.Deadline, "DeadlineBrush"),
    ];
    /// <summary>A label the engine wrote: "this matters". One it does not know is shown as it is.</summary>
    public static (MarkKind Kind, string Title, string Icon, string Brush) Of(string label)
    {
        foreach (var mark in All) if (mark.Title.Equals(label.Trim(), StringComparison.OrdinalIgnoreCase)) return mark;
        return (MarkKind.Matters, label.Length > 0 ? char.ToUpper(label[0]) + label[1..] : "Mark", Icons.Star, "MattersBrush");
    }
}

/// <summary>Segoe Fluent Icons, all of them in Segoe MDL2 Assets of Windows 10 too.</summary>
public static class Icons
{
    public const string Menu = "\uE700", Today = "\uE706", Schedule = "\uE787", Activity = "\uE895", Lectures = "\uE8A5", Words = "\uE82D",
        Settings = "\uE713", Record = "\uE7C8", Stop = "\uE73B", Search = "\uE721", Microphone = "\uE720", Sound = "\uE767", Star = "\uE735",
        Question = "\uE9CE", Deadline = "\uE823", Warning = "\uE7BA", Error = "\uE783", Info = "\uE946", Done = "\uE73E", Close = "\uE711",
        More = "\uE712", Down = "\uE70D", Up = "\uE70E", Left = "\uE76B", Right = "\uE76C", Back = "\uE72B", Play = "\uE768", Pause = "\uE769",
        Copy = "\uE8C8", Folder = "\uE8B7", Rename = "\uE8AC", Delete = "\uE74D", Move = "\uE8DE", Contents = "\uE8FD", Add = "\uE710",
        Import = "\uE8B5", Retry = "\uE72C", Download = "\uE896", Night = "\uE708", Power = "\uE7E8", Lock = "\uE72E", Cloud = "\uE753",
        Bell = "\uEA8F", Keyboard = "\uE765", Document = "\uE7C3", Inbox = "\uE7B8", Edit = "\uE70F", Link = "\uE71B", Model = "\uE950", Open = "\uE8A7",
        Notes = "\uE70B", Larger = "\uE8E8", Smaller = "\uE8E7", Share = "\uE72D", Export = "\uEDE1";
}
