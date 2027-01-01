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

    /// <summary>What was found in each line. A term is read two weeks at a time, with the same lines each time, and a line is asked
    /// the same from many places: of a hundred questions more than ninety have their answer here. `Forget` ends it.</summary>
    internal sealed class Answers<T>
    {
        const int Most = 200_000;   // of one kind, in all of them together
        static int count;
        static readonly ConcurrentBag<Answers<T>> all = [];
        readonly ConcurrentDictionary<string, T> _of = new(StringComparer.Ordinal);

        public Answers() => all.Add(this);

        public bool Has(string line, [System.Diagnostics.CodeAnalysis.MaybeNullWhen(false)] out T answer) => _of.TryGetValue(line, out answer);

        public T Keep(string line, T answer)
        {
            if (Interlocked.Increment(ref count) > Most) Forget();
            return _of[line] = answer;
        }

        public static void Forget()
        {
            if (Interlocked.Exchange(ref count, 0) == 0) return;
            foreach (var one in all) one._of.Clear();
        }
    }

    /// <summary>After a timetable is read nobody asks for its lines again.</summary>
    internal static void Forget()
    {
        Answers<bool>.Forget();
        Answers<object?>.Forget();
    }

    sealed class Pattern(Regex regex)
    {
        public readonly Regex Regex = regex;
        public readonly Answers<bool> Found = new();
        public readonly Answers<object?> First = new();
        /// <summary>By what comes in the place of a match.</summary>
        public readonly ConcurrentDictionary<string, Answers<object?>> Replaced = new(StringComparer.Ordinal);
    }

    /// <summary>By the string itself and not its letters, which can be two thousand.</summary>
    static readonly ConcurrentDictionary<string, Pattern> patterns = new(ReferenceEqualityComparer.Instance);

    /// <summary>Null for a pattern that is put together while the program runs: it is asked once.</summary>
    static Pattern? Written(string pattern) =>
        patterns.TryGetValue(pattern, out var known) ? known
            : ReferenceEquals(string.IsInterned(pattern), pattern) ? patterns.GetOrAdd(pattern, static p => new(Re(p))) : null;

    internal static bool Has(string text, string pattern)
    {
        if (Written(pattern) is not { } known) return Re(pattern).IsMatch(text);
        return known.Found.Has(text, out var found) ? found : known.Found.Keep(text, known.Regex.IsMatch(text));
    }

    /// <summary>Whether a line only stands around a timetable.</summary>
    internal static bool IsFrameLine(string line) => Has(line, FrameLine);

    /// <summary>The first match and its groups, "" for one that took no part. Nobody changes them.</summary>
    internal static string[]? FirstMatch(string pattern, string text)
    {
        var known = Written(pattern);
        if (known is not null && known.First.Has(text, out var found)) return (string[]?)found;
        string[]? first = (known?.Regex ?? Re(pattern)).Match(text) is { Success: true } m ? [.. m.Groups.Cast<Group>().Select(g => g.Value)] : null;
        known?.First.Keep(text, first);
        return first;
    }

    internal static string Replace(string pattern, string text, string with = " ")
    {
        if (Written(pattern) is not { } known) return Re(pattern).Replace(text, with);
        var answers = known.Replaced.GetOrAdd(with, static _ => new());
        return answers.Has(text, out var found) ? (string)found! : (string)answers.Keep(text, known.Regex.Replace(text, with))!;
    }

    internal static List<string> Matches(string pattern, string text) => [.. Re(pattern).Matches(text).Select(m => m.Value)];

    internal static Span SpanOf(Group g) => g.Success ? new(g.Index, g.Length) : new(-1, 0);

    internal static string Sub(string text, Span span) => text.Substring(span.At, span.Length);

    /// <summary>The time zone of this PC, for the times of a file that are written with theirs. Who reads one sets it, on the thread that reads.</summary>
    [ThreadStatic] internal static TimeZoneInfo? zone;
    internal static TimeZoneInfo Zone => zone ?? TimeZoneInfo.Local;
}
