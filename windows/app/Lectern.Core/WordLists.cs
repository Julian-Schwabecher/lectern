// The word lists of Vocab\*.txt: which folder is a class, what a calendar may call it, and which are one-off events.
// The same files and rules as on the Mac, so a synced Meetings folder works on both.
using System.Text;
using System.Text.RegularExpressions;

namespace Lectern.Core;

/// <summary>A name that a calendar or a file may use for a class. Code is the first course code on its @match line, or "".</summary>
public sealed record Nickname(string Word, string ClassName, string Code, bool Tutorials);

/// <summary>A name of a one-off event and the folder it is filed in.</summary>
public sealed record EventName(string Word, string Name);

public sealed partial class WordLists
{
    /// <summary>How long what was read is trusted before the folder is looked at again.</summary>
    static readonly TimeSpan Fresh = TimeSpan.FromSeconds(5);

    readonly Lock _gate = new();
    readonly LecternPaths _paths;
    readonly TimeProvider _clock;
    Snapshot? _read;
    DateTimeOffset _looked;

    public WordLists(LecternPaths paths, TimeProvider? clock = null)
    {
        _paths = paths;
        _clock = clock ?? TimeProvider.System;
    }

    sealed record Snapshot(string Stamp, IReadOnlyList<Nickname> Nicknames, IReadOnlyDictionary<string, string> Classes,
        IReadOnlyList<EventName> Events, IReadOnlySet<string> ClassFolders, IReadOnlyDictionary<string, string> Files);

    /// <summary>Changes when a list was added, taken away or written.</summary>
    public string Stamp => Read().Stamp;

    /// <summary>The names of all lists, `_common` too.</summary>
    public IReadOnlyList<string> All() =>
        [.. Read().Files.Values.Select(f => Name(Path.GetFileNameWithoutExtension(f))).Order(StringComparer.CurrentCultureIgnoreCase)];

    /// <summary>The words of the classes' @match lines, longest first.</summary>
    public IReadOnlyList<Nickname> Nicknames() => Read().Nicknames;

    /// <summary>Course code to the class whose list names it.</summary>
    public IReadOnlyDictionary<string, string> Classes() => Read().Classes;

    /// <summary>One-off events, by every name their list gives them, longest first.</summary>
    public IReadOnlyList<EventName> Events() => Read().Events;

    public bool IsClassFolderName(string name) => Read().ClassFolders.Contains(Fold(name));

    /// <summary>The text of a list, or "" when there is none.</summary>
    public string ReadText(string name)
    {
        try { return Find(name) is { } file ? Files.ReadText(file) : ""; }
        catch (Exception e) when (Files.IsBusy(e)) { return ""; }
    }

    /// <summary>Saves a list the way it was typed. A name that no file can have is refused.</summary>
    public void Save(string name, string text)
    {
        if (!IsSafe(name)) throw new ArgumentException("A list's name can't hold / \\ : or other characters that a file name can't.");
        Files.WriteWhole(Find(name) ?? Path.Combine(_paths.Vocab, name + ".txt"), text);
        Forget();
    }

    /// <summary>The "@folder:" line of a list, the course folder its lectures are copied to.</summary>
    public string? Folder(string name) => Lines(ReadText(name)).Select(l => l.Trim())
        .Where(l => l.StartsWith("@folder:", StringComparison.OrdinalIgnoreCase))
        .Select(l => l["@folder:".Length..].Trim()).FirstOrDefault(p => p.Length > 0);

    /// <summary>The first recording of an event writes its list with @noclass, so later files with that name stay in its
    /// folder and a calendar can ask to record it.</summary>
    public void EnsureEvent(string name)
    {
        if (!IsSafe(name) || Find(name) is not null) return;
        Write(name, $"@noclass\n@match: {name}\n");
    }

    /// <summary>The first recording of a class on the timetable writes its list, or nothing says that the folder is a
    /// course. No comment in it: the engine takes the first one as the description of the class.
    /// True when there is none, because the lectures of this class are filed under another one.</summary>
    public bool EnsureClass(string name, string? course, IReadOnlyList<string> timetable)
    {
        if (!IsSafe(name) || IsClassFolderName(name) || Find(name) is not null) return false;
        List<string> words = [name];
        if (!string.IsNullOrEmpty(course) && !course.Contains(',') && Fold(course) != Fold(name)) words.Add(course);
        if (IsFiledElsewhere(words, timetable)) return true;
        Write(name, $"@match: {string.Join(", ", words)}\n");
        return false;
    }

    void Write(string name, string text)
    {
        try
        {
            // Only a new file: a list that is there but could not be seen, as on a network folder, is the user's.
            Directory.CreateDirectory(_paths.Vocab);
            using var list = new FileStream(Path.Combine(_paths.Vocab, name + ".txt"), FileMode.CreateNew, FileAccess.Write);
            list.Write(new System.Text.UTF8Encoding(false).GetBytes(text));
        }
        catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"vocab: {name}.txt could not be written: {e.Message}"); }
        Forget();
    }

    /// <summary>Recordings with one of these names are in the folder of another class, which the engine chose by their
    /// time or words. A list for this name would give them a second class. Another class of the timetable is not that.</summary>
    bool IsFiledElsewhere(List<string> names, IReadOnlyList<string> timetable)
    {
        var others = names.Concat(timetable).Select(Fold).ToHashSet();
        var classes = Read().ClassFolders.Where(c => !others.Contains(c)).ToHashSet();
        var any = string.Join("|", names.Select(n => Regex.Escape(Name(n))));
        foreach (var shelf in (string[])[_paths.Processed, _paths.Transcripts])
        {
            foreach (var folder in Entries(shelf, directories: true))
            {
                var cls = Name(Path.GetFileName(folder));
                if (!classes.Contains(Fold(cls))) continue;
                // "2026-12-15 09.43 MATH101.m4a", and its transcript "2026-12-15 09.43 Calculus MATH101.md".
                var title = new Regex($@"^\d{{4}}-\d\d-\d\d \d\d\.\d\d ({Regex.Escape(cls)} )?({any})(?![A-Za-z0-9])", RegexOptions.IgnoreCase);
                if (Entries(folder, directories: false).Any(f => title.IsMatch(Name(Path.GetFileName(f))))) return true;
            }
        }
        return false;
    }

    static IEnumerable<string> Entries(string folder, bool directories)
    {
        try { return directories ? Directory.GetDirectories(folder) : Directory.GetFiles(folder); }
        catch (Exception e) when (Files.IsBusy(e)) { return []; }
    }

    /// <summary>The file of a list, whatever case and Unicode form its name has (a Mac writes é in two characters).</summary>
    string? Find(string name)
    {
        Forget();
        return Read().Files.GetValueOrDefault(Fold(name));
    }

    /// <summary>Looks at the folder again at the next question.</summary>
    public void Forget()
    {
        lock (_gate) _looked = default;
    }

    Snapshot Read()
    {
        lock (_gate)
        {
            var now = _clock.GetUtcNow();
            if (_read is not null && now - _looked < Fresh && now >= _looked) return _read;
            _looked = now;
            var found = new List<FileInfo>();
            try
            {
                found = [.. new DirectoryInfo(_paths.Vocab).EnumerateFiles("*.txt")
                    .Where(f => f.Extension.Equals(".txt", StringComparison.OrdinalIgnoreCase) && !f.Name.StartsWith('.'))
                    .OrderBy(f => f.Name, StringComparer.Ordinal)];
            }
            catch (Exception e) when (Files.IsBusy(e)) { }
            var stamp = string.Join("|", found.Select(f => $"{f.Name}:{f.LastWriteTimeUtc.Ticks}:{f.Length}"));
            if (_read?.Stamp == stamp) return _read;
            return _read = Parse(stamp, found);
        }
    }

    static Snapshot Parse(string stamp, List<FileInfo> found)
    {
        var nicknames = new List<Nickname>();
        var classes = new Dictionary<string, string>(StringComparer.Ordinal);
        var events = new List<EventName>();
        var folders = new HashSet<string>();
        var files = new Dictionary<string, string>();
        foreach (var file in found)
        {
            var name = Name(Path.GetFileNameWithoutExtension(file.Name));
            files.TryAdd(Fold(name), file.FullName);
            if (name.StartsWith('_')) continue;
            string text;
            try { text = Files.ReadText(file.FullName); }
            catch (Exception e) when (Files.IsBusy(e)) { continue; }
            var lines = Lines(text);
            var match = lines.FirstOrDefault(l => l.StartsWith("@match:", StringComparison.OrdinalIgnoreCase));
            var words = match is null ? [] : match["@match:".Length..].Split(',').Select(w => Name(w.Trim())).Where(w => w.Length > 0).ToList();
            if (lines.Any(l => l.Trim().Equals("@noclass", StringComparison.OrdinalIgnoreCase)))
            {
                foreach (var word in words.Prepend(name))
                    if (!events.Any(e => Fold(e.Word) == Fold(word) && e.Name == name)) events.Add(new(word, name));
                continue;
            }
            folders.Add(Fold(name));
            if (OneDigitCode().IsMatch(name)) classes.TryAdd(name.Replace(" ", ""), name);
            foreach (var written in words)
            {
                var t = written;
                // As it is written: "Calc 1" is a name, and no course CALC1.
                if (OneDigitCode().IsMatch(t) || NumberCode().IsMatch(t)) foreach (var code in (string[])[t, t.Replace(" ", "")]) classes[code] = name;
                if (Capitalised().IsMatch(t)) t = t.ToUpperInvariant();   // Math 101
                // A timetable's codes are read in one piece, so MATH 101 is found as MATH101 too.
                if (IsCourseCode(t)) foreach (var code in (string[])[t, t.Replace(" ", "")]) classes[code] = name;
            }
            if (match is null) continue;
            var first = words.FirstOrDefault(IsCourseCode) ?? "";
            var tutorials = lines.Any(l => l.StartsWith("@remind:", StringComparison.OrdinalIgnoreCase) && l.Contains("tutorial", StringComparison.OrdinalIgnoreCase));
            foreach (var word in words) nicknames.Add(new(word, name, first, tutorials));
        }
        foreach (var n in nicknames)
        {
            folders.Add(Fold(n.Word));
            folders.Add(Fold(n.ClassName));
            if (n.Code.Length > 0) folders.Add(Fold(n.Code));
        }
        return new(stamp, [.. nicknames.OrderByDescending(n => n.Word.Length)], classes,
            [.. events.OrderByDescending(e => e.Word.Length)], folders, files);
    }

    /// <summary>A file saved on Windows ends its lines with a return and a line feed, and can begin with a byte order mark.</summary>
    static string[] Lines(string text) => text.TrimStart('\uFEFF').Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries);

    static string Name(string s) => s.Normalize(NormalizationForm.FormC);

    /// <summary>How names are compared: Windows takes no notice of case, and a Mac writes accents apart.</summary>
    public static string Fold(string name) => name.Normalize(NormalizationForm.FormC).ToUpperInvariant();

    /// <summary>A name that can be a file and a folder as it is.</summary>
    public static bool IsSafe(string name) => name.Length is > 0 and < 150 && Files.SafeName(name) == name;

    /// <summary>A course code: letters then digits ("MATH101", "MATH 101", "CS110A").</summary>
    public static bool IsCourseCode(string t) => CourseCode().IsMatch(t);
    /// <summary>"MATH 1A". Also "WEEK 1": who asks has to rule those out.</summary>
    public static bool IsOneDigitCode(string t) => OneDigitCode().IsMatch(t);
    /// <summary>"18.06", "15-112".</summary>
    public static bool IsNumberCode(string t) => NumberCode().IsMatch(t);

    /// <summary>Names that Record for class can offer: not Canvas hubs, orientation modules or titles too long for a menu.</summary>
    public static bool IsRecordableClassName(string raw)
    {
        var name = raw.Trim();
        var lower = name.ToLowerInvariant();
        return name.Length is > 0 and < 100 && lower != "hub" && !lower.EndsWith(" hub") && !lower.Contains(" hub ")
            && !lower.Contains("orientation") && !lower.Contains("preparatory program") && !lower.Contains("education module");
    }

    [GeneratedRegex(@"^[A-Z]{2,5} ?\d{2,4}[A-Z]?\d?$")]
    private static partial Regex CourseCode();

    // "MATH 1A": many other words stand before one digit ("WEEK 1"), so who asks has to rule those out.
    [GeneratedRegex(@"^[A-Z]{2,8} ?[1-9][A-Z]{0,2}$")]
    private static partial Regex OneDigitCode();

    // "18.06", "21M.301", "6.S081", "15-112"
    [GeneratedRegex(@"^(?:[1-9]\d?[A-Z]{0,3}\.(?:\d{2,4}|[A-Z]{1,2}\d{2,3})[A-Z]{0,2}|\d{2}-\d{3}[A-Z]?)$")]
    private static partial Regex NumberCode();

    [GeneratedRegex("^[A-Z][a-z]")]
    private static partial Regex Capitalised();
}
