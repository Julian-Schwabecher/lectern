// Reads a timetable that is no calendar: pasted text, a table, JSON, or what stands in a picture or a PDF. A port of
// app/schedule.swift, function by function and under the same names, so that a fix there can be made here too.
// app/testdata/parser-db has more than a thousand timetables and what a person reads in each; both apps are held to them.
using System.Collections.Concurrent;
using System.Text.RegularExpressions;

namespace Lectern.Core;

/// <summary>A place in a line, as NSRange on the Mac.</summary>
internal readonly record struct Span(int At, int Length)
{
    public int End => At + Length;
}

/// <summary>A time of day as it is written: 24 hours, and 24:00 is not refused.</summary>
internal readonly record struct Hm(int H, int M);

internal static partial class TimetableText
{
    internal static readonly ConcurrentDictionary<string, Regex> regexes = new();

    /// <summary>A line that takes longer than this is no timetable, and who reads it says so.</summary>
    internal static readonly TimeSpan Patience = TimeSpan.FromSeconds(2);

    /// <summary>Every line is tried against the same patterns, and making one costs far more than using it.</summary>
    internal static Regex Re(string pattern) => regexes.GetOrAdd(pattern, static p => new Regex(p, RegexOptions.CultureInvariant, Patience));

    internal static bool Has(string text, string pattern) => Re(pattern).IsMatch(text);

    static readonly ConcurrentDictionary<string, bool> frames = new(StringComparer.Ordinal);

    /// <summary>Whether a line only stands around a timetable. The pattern is by far the slowest of all, and a term is read two
    /// weeks at a time, with the same lines each time.</summary>
    internal static bool IsFrameLine(string line)
    {
        if (frames.Count > 5000) frames.Clear();
        return frames.GetOrAdd(line, static l => Has(l, FrameLine));
    }

    /// <summary>The first match and its groups, "" for one that took no part.</summary>
    internal static string[]? FirstMatch(string pattern, string text) =>
        Re(pattern).Match(text) is { Success: true } m ? [.. m.Groups.Cast<Group>().Select(g => g.Value)] : null;

    internal static string Replace(string pattern, string text, string with = " ") => Re(pattern).Replace(text, with);

    internal static List<string> Matches(string pattern, string text) => [.. Re(pattern).Matches(text).Select(m => m.Value)];

    internal static Span SpanOf(Group g) => g.Success ? new(g.Index, g.Length) : new(-1, 0);

    internal static string Sub(string text, Span span) => text.Substring(span.At, span.Length);

    /// <summary>The time zone of this PC, for the times of a file that are written with theirs. Who reads one sets it, on the thread that reads.</summary>
    [ThreadStatic] internal static TimeZoneInfo? zone;
    internal static TimeZoneInfo Zone => zone ?? TimeZoneInfo.Local;
}
