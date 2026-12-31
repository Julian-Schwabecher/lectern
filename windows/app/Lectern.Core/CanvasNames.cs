// What app/canvas.swift makes of what a school's Canvas says: its address, the names of courses and of their files.
using System.Globalization;
using System.Net;
using System.Text.RegularExpressions;

namespace Lectern.Core;

public static partial class CanvasNames
{
    /// <summary>"q.school.edu" or a full address, without what follows the host. http only for a test on this PC.</summary>
    public static Uri? Origin(string raw)
    {
        var s = raw.Trim();
        if (s.Length == 0) return null;
        if (!s.Contains("://")) s = "https://" + s;
        if (!Uri.TryCreate(s, UriKind.Absolute, out var uri) || uri.Host.Length == 0) return null;
        return uri.Scheme == Uri.UriSchemeHttps || uri.Scheme == Uri.UriSchemeHttp && IsThisPc(uri)
            ? new UriBuilder(uri.Scheme, uri.Host, uri.IsDefaultPort ? -1 : uri.Port).Uri : null;
    }

    internal static bool IsThisPc(Uri uri) => uri.Host is "127.0.0.1" or "localhost";

    /// <summary>As canvas.json has it: no slash at the end.</summary>
    public static string Written(Uri origin) => origin.GetLeftPart(UriPartial.Authority);

    public static string CleanToken(string raw)
    {
        var s = raw.Trim();
        return s.StartsWith("bearer ", StringComparison.OrdinalIgnoreCase) ? s[7..].Trim() : s;
    }

    /// <summary>A name that can be a word list and a folder, or null.</summary>
    public static string? SafeName(string raw)
    {
        var s = Spaces().Replace(raw.Trim().Replace('/', ' ').Replace(':', ' ').Replace('\\', ' '), " ");
        s = Files.SafeName(Spaces().Replace(Files.SafeName(s), " "));
        if (s.Length >= 150) s = Files.SafeName(s[..(char.IsHighSurrogate(s[148]) ? 148 : 149)]);
        return WordLists.IsSafe(s) ? s : null;
    }

    /// <summary>The code of a course, as a timetable names it: "MATH101-01", "Math 101" and "F26 MATH-101-01" are
    /// MATH101. A term ("FA26", "Fall 2026"), a section and a year at school ("Grade 11") are none.</summary>
    public static string CourseCode(string raw)
    {
        // "MATH_V 100" is MATH100, taught in Vancouver.
        var parts = Campus().Replace(raw, "").Split([.. raw.Where(c => !char.IsLetter(c) && !char.IsNumber(c)).Distinct()], StringSplitOptions.RemoveEmptyEntries);
        static bool Usable(string code) => (WordLists.IsCourseCode(code) || ScheduleTitles.IsLongCourseCode(code)) && !NoCode().IsMatch(code) || FewDigits().IsMatch(code);
        // Two parts can be a code when none is one by itself. A word in small letters needs a number that is one of a
        // course: "Math 101", not "Year 10" or "Psych 2026".
        var pairs = parts.Zip(parts.Skip(1)).Where(p => p.First.Length > 1 && p.First.All(char.IsLetter) && char.IsNumber(p.Second[0])
            && (p.First == p.First.ToUpperInvariant() || CourseNumber().IsMatch(p.Second))).Select(p => p.First + p.Second);
        if (parts.Concat(pairs).Select(p => p.ToUpperInvariant()).FirstOrDefault(Usable) is { } code)
            return HalfYear().Match(code) is { Success: true } plain ? plain.Groups[1].Value : code;
        // "18.06", "6.S081 Fall 2026", "F26-15-112-A": first, or right behind the term. "12.24.2026" is a date.
        var bare = TermBefore().Replace(raw.ToUpperInvariant(), "");
        var number = FirstPart().Match(bare).Value;
        return WordLists.IsNumberCode(number) ? number : "";
    }

    /// <summary>What a course's word list and folder are called.</summary>
    public static string ClassName(string code, string name, long id, IReadOnlySet<string> taken)
    {
        var numbered = $"Course {id}";
        var first = SafeName(code.Length == 0 ? name : code) ?? numbered;
        if (!taken.Contains(first)) return first;
        return SafeName((first.Length > 120 ? first[..120] : first) + $" {id}") ?? numbered;
    }

    public static string StripHtml(string html)
    {
        var s = Hidden().Replace(html, " ");
        s = LineEnd().Replace(s, "\n");
        s = Tag().Replace(s, " ");
        return Blanks().Replace(WebUtility.HtmlDecode(s).Replace('\u00A0', ' '), " ");
    }

    static readonly string[] Documents = ["pdf", "txt", "md", "text", "html", "htm", "docx", "pptx", "rtf", "csv"];

    /// <summary>The kind of a document whose words can be read, or null.</summary>
    public static string? DocumentKind(string name, string contentType = "")
    {
        var ending = Path.GetExtension(name).TrimStart('.').ToLowerInvariant();
        if (Documents.Contains(ending)) return ending;
        var type = contentType.ToLowerInvariant();
        return type.Contains("pdf") ? "pdf" : type.Contains("html") ? "html" : type.Contains("wordprocessingml") ? "docx"
            : type.Contains("presentationml") ? "pptx" : type.StartsWith("text/") ? "txt" : null;
    }

    /// <summary>The name of a course's file on this PC. What Canvas says can hold a path, and must not lead out of the folder.</summary>
    public static string StoredName(string raw, string kind)
    {
        var name = Files.SafeName(raw.Replace('\\', '/').Split('/')[^1].Replace(':', '-'));
        if (name.Length == 0) name = "file";
        var ending = Path.GetExtension(name);
        if (ending.Length is < 2 or > 6 || ending.Contains(' ')) (name, ending) = ($"{name}.{kind}", $".{kind}");
        var stem = name[..^ending.Length];
        return stem.Length <= 100 ? name : Files.SafeName(stem[..(char.IsHighSurrogate(stem[99]) ? 99 : 100)]) + ending;
    }

    public static string Capital(string s) => s.Length == 0 ? s : s[..1].ToUpper(CultureInfo.InvariantCulture) + s[1..];

    [GeneratedRegex(@"\s+")] private static partial Regex Spaces();
    [GeneratedRegex(@"_[A-Z](?=[ -]?\d)")] private static partial Regex Campus();
    [GeneratedRegex(@"^([A-Z]{2,5}\d{2,4})[HY]\d$")] private static partial Regex HalfYear();
    [GeneratedRegex(@"^(?!20[2-9]\d$)[1-9](?:\d{2,3}[A-Za-z]?|[A-Z]{1,2})$")] private static partial Regex CourseNumber();
    [GeneratedRegex(@"^(?:(?:FA|FALL|AU|AUT|WI|WN|WIN|SP|SPR|SU|SUM|FS|SS|WS|US|FW|AY|CLASS|JAN|FEB|MAR|APR|MAY|JUN|JUNE|JUL|JULY|AUG|SEP|SEPT|OCT|NOV|DEC)(?:\d{2}|20[2-9]\d)"
        + @"|SEC(?:\d{2}|0\d+)|(?:TERM|LEC|TUT|LAB|PRA|SEM|ROOM|GRADE|YEAR|GROUP|LEVEL|UNIT|WEEK|BLOCK|OF|FOR|IN|IX)\d+)$")]
    private static partial Regex NoCode();
    // "MATH 1A", and "MATH 1" when the subject is a usual one: "ALGEBRA 2" and "SPANISH 3" are the names of classes at a school.
    [GeneratedRegex(@"^(?!(?:TERM|LEC|TUT|LAB|DIS|PRA|SEM|SECT?|PER|HALL|COURSE|ROOM|GRADE|YEAR|GROUP|LEVEL|UNIT|WEEK|BLOCK|SECTION|PERIOD|PART|PHASE|MODULE|COHORT|CLASS|DAY|TRACK|CALC|SEMESTER|QUARTER|SPRING|SUMMER|FALL|WINTER)\d)"
        + @"(?:[A-Z]{2,8}[1-9][A-Z]{1,2}|(?:MATH|PHYS|CHEM|BIOL|STAT|ECON|PSYC|PSYCH|HIST|ENGL|PHIL|ASTR|GEOG|GEOL|MCB|CS)[1-9])$")]
    private static partial Regex FewDigits();
    [GeneratedRegex(@"^\W*(?:(?:F|S|W|M|FA|FALL|SP|SPR|SPRING|SU|SUM|SUMMER|WI|WIN|WINTER|AU|AUT) ?(?:20)?\d\d|(?:20)?\d\d(?:F|S|W|FA|SP|SU|WI|AU))[-_: ]+")]
    private static partial Regex TermBefore();
    [GeneratedRegex(@"^[^-_: ]+(?:-\d{3}[A-Z]?)?(?![A-Z\d])")] private static partial Regex FirstPart();
    [GeneratedRegex(@"(?is)<(script|style)\b.*?</\1\s*>|<!--.*?-->")] private static partial Regex Hidden();
    [GeneratedRegex(@"(?i)<br\s*/?>|</(?:p|div|li|h[1-6]|tr|section|article)>")] private static partial Regex LineEnd();
    [GeneratedRegex(@"<[^>]+>")] private static partial Regex Tag();
    [GeneratedRegex(@"[ \t]+")] private static partial Regex Blanks();
}
