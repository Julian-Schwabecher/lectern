// How a lecture's file name reads, and which class it is in. The same rules as transcribe_meetings.py
// (lecture_title, lecture_started_at, draft_class, course_code), so both sides say the same of one folder.
using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace Lectern.Core;

internal static partial class LibraryNames
{
    /// <summary>The longest name of a lecture: each of its files still has room for its ending (LONGEST_STEM).</summary>
    public const int LongestStem = 255 - 19 - 6;

    [GeneratedRegex(@"^(\d{4}-\d{2}-\d{2})(?: (\d{2})\.(\d{2}))?(?= |$)\s*(.*)$", RegexOptions.Singleline)]
    private static partial Regex Stem();

    [GeneratedRegex(@"^\d{4}-\d{2}-\d{2}")]
    private static partial Regex Dated();

    [GeneratedRegex(@"university of\b.*|.*\bcampus(?: \d+)?|new recording(?: \d+)?|recording(?: \d+)?|\(\d+\)|.*otter_ai.*|meeting|one-off|one off", RegexOptions.IgnoreCase)]
    private static partial Regex Generic();

    /// <summary>One spelling for comparing: a Mac may hand over an accent as a letter and a mark.</summary>
    public static string Key(string name) => Nfc(name).ToUpperInvariant();

    /// <summary>Windows takes names that are no text, which cannot be normalized. They stay as they are.</summary>
    public static string Nfc(string text)
    {
        try { return text.Normalize(NormalizationForm.FormC); }
        catch (ArgumentException) { return text; }
    }

    /// <summary>What follows the lecture's name in one of its files: ".md", ".fast.json".</summary>
    public static string Ending(string path, string stem) => Nfc(Path.GetFileName(path))[Nfc(stem).Length..];

    public static bool Same(string a, string b) => Key(a) == Key(b);

    public static bool HasDate(string stem) => Dated().IsMatch(stem);

    /// <summary>Its date, its time and the rest. In "2026-10-19 18.06 04", lecture 4 of the class 18.06, that is no time.</summary>
    public static (string Day, string? Time, string Name)? Parts(string stem, string? cls, ClassLists lists)
    {
        var m = Stem().Match(stem);
        if (!m.Success) return null;
        var day = m.Groups[1].Value;
        var time = m.Groups[2].Success ? m.Groups[2].Value + "." + m.Groups[3].Value : null;
        var rest = m.Groups[4].Value;
        if (time != null && cls != null && IsCodeNotTime(time, rest, cls, lists)) return (day, null, $"{time} {rest}".Trim());
        return (day, time, rest);
    }

    static bool IsCodeNotTime(string time, string rest, string cls, ClassLists lists)
    {
        var said = Key(rest);
        if (said.StartsWith(Key(cls), StringComparison.Ordinal) || said.StartsWith(time, StringComparison.Ordinal)) return false;
        if (time != cls && time != lists.CourseCode(cls)) return false;
        var title = rest.Split(" – ")[0].Trim();
        return !(title.Length > 0 && Generic().Match(title) is { Success: true } g && g.Length == title.Length);
    }

    /// <summary>The name without its date and start time.</summary>
    public static string Title(string stem, string? cls, ClassLists lists)
    {
        var title = Parts(stem, cls, lists) is { } p ? p.Name.Trim() : stem;
        return title.Length == 0 ? stem : title;
    }

    /// <summary>"2026-11-04T14:10:00", midnight for a date alone, null for a name without a date.</summary>
    public static DateTime? StartedAt(string stem, string? cls, ClassLists lists)
    {
        if (!HasDate(stem) || !DateTime.TryParseExact(stem[..10], "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var day))
            return null;
        if (Parts(stem, cls, lists) is { Time: { } time } && int.TryParse(time[..2], out var h) && int.TryParse(time[3..], out var m) && h < 24 && m < 60)
            return day.AddHours(h).AddMinutes(m);
        return day;
    }

    /// <summary>The folder it is in says the class, because moving it there is how somebody corrects it. In a folder
    /// without a word list, and directly in Transcripts, the JSON knows.</summary>
    public static string? ClassOf(IReadOnlyList<string> folders, string? said, ClassLists lists)
    {
        if (string.IsNullOrWhiteSpace(said)) said = null;
        if (folders.Count == 0 || said != null && folders.Any(f => Same(f, said))) return said;
        return folders.Reverse().FirstOrDefault(lists.Has) ?? said ?? folders[^1];
    }

    /// <summary>A name, cut where it has more letters than there is room for.</summary>
    public static string Fit(string stem, int longest)
    {
        if (stem.Length <= longest) return stem;
        var cut = char.IsHighSurrogate(stem[longest - 1]) ? longest - 1 : longest;
        return stem[..cut].TrimEnd();
    }
}

/// <summary>What the word lists say about classes. Read once per scan.</summary>
internal sealed class ClassLists
{
    public sealed record List(string Name, bool NoClass, string? Folder);

    readonly Dictionary<string, List> _lists = [];

    public static ClassLists Read(string vocab)
    {
        var lists = new ClassLists();
        try
        {
            if (!Directory.Exists(vocab)) return lists;
            foreach (var file in Directory.EnumerateFiles(vocab, "*.txt"))
            {
                var name = Path.GetFileNameWithoutExtension(file);
                if (name.StartsWith('.')) continue;
                string[] lines = [];
                try { lines = Files.ReadText(file).Split('\n'); }
                catch (Exception e) when (Files.IsBusy(e)) { }   // the name alone still says the class
                var folder = lines.Select(l => l.Trim()).FirstOrDefault(l => l.StartsWith("@folder:", StringComparison.OrdinalIgnoreCase))?[8..].Trim();
                lists._lists[LibraryNames.Key(name)] = new(LibraryNames.Nfc(name),
                    lines.Any(l => l.Trim().Equals("@noclass", StringComparison.OrdinalIgnoreCase)), string.IsNullOrEmpty(folder) ? null : Expand(folder));
            }
        }
        catch (Exception e) when (Files.IsBusy(e)) { }
        return lists;
    }

    static string Expand(string folder) => folder == "~" || folder.StartsWith("~/") || folder.StartsWith("~\\")
        ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), folder.Length > 2 ? folder[2..] : "")
        : folder;

    public bool Has(string name) => _lists.ContainsKey(LibraryNames.Key(name));

    public IEnumerable<string> Classes => _lists.Values.Where(l => !l.NoClass && !l.Name.StartsWith('_')).Select(l => l.Name);

    /// <summary>The course folder of @folder, when it is a full path on this PC.</summary>
    public string? CourseFolder(string? cls) =>
        cls != null && _lists.GetValueOrDefault(LibraryNames.Key(cls))?.Folder is { } f && Path.IsPathFullyQualified(f) ? f : null;

    public string? CourseCode(string cls)
    {
        if (!_lists.TryGetValue(LibraryNames.Key(cls), out var list)) return null;
        if (list.Folder is { } folder) return Path.GetFileName(Path.GetDirectoryName(folder.TrimEnd('/', '\\')));
        return list.NoClass ? null : cls;
    }

    /// <summary>`kind` in the JSON: class, one-off or unsorted.</summary>
    public string Kind(string? cls) => cls == null ? "unsorted" : CourseCode(cls) != null ? "class" : "one-off";
}
