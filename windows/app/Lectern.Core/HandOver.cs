// Hand over lectures: a class's transcripts in one text file, for the study tools students already use (Gemini Notebook,
// ChatGPT, Claude). The port of hand_over.swift: the same words in the same bytes. The transcripts are only read.
using System.Collections.Concurrent;
using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Lectern.Core;

/// <summary>A file for a study tool. Always .txt: every one of the tools takes that.</summary>
public sealed record HandOverFile(string Name, string Text, int Words);

/// <summary>A recording of the class with or without a transcript. Those without one are listed too, with the reason.</summary>
public sealed record HandOverRow
{
    /// <summary>The lecture's own id, which stays when Lectern renames it. The path of the file where there is none.</summary>
    public required string Id { get; init; }
    public required string File { get; init; }
    public required string Title { get; init; }
    public required string When { get; init; }
    public DateTime? Day { get; init; }
    /// <summary>The time it began, when something says it.</summary>
    public DateTime? Start { get; init; }
    /// <summary>Null for a recording that is not transcribed.</summary>
    public Lecture? Lecture { get; init; }
    /// <summary>From another app: no draft, and no final version follows.</summary>
    public bool Imported { get; init; }
    /// <summary>Another recording of a lecture that is listed too.</summary>
    public bool Second { get; init; }
    /// <summary>Why there is no transcript.</summary>
    public string Problem { get; init; } = "";
    /// <summary>The accurate pass may still correct it.</summary>
    public bool IsDraft => Lecture?.State == LectureState.Draft && !Imported;
}

/// <summary>What a lecture says. Body null: nothing to hand over. Gone: its files are not there.</summary>
public sealed record HandOverText(string? Body, int Words, bool Gone = false);

public static partial class HandOver
{
    /// <summary>Gemini Notebook takes 500,000 words in one source. It may count otherwise than Lectern, so a file stays well below.</summary>
    public const int MostWords = 400_000;
    public const string Guide = "https://lecternrecord.app/guide/study-tools.html";

    static readonly CultureInfo English = CultureInfo.InvariantCulture;
    static readonly UTF8Encoding Utf8 = new(encoderShouldEmitUTF8Identifier: false);

    // MARK: what a lecture says

    public static string Markdown(Lecture lecture) => Path.ChangeExtension(lecture.JsonPath, ".md");

    public static HandOverText Text(Lecture lecture)
    {
        var body = Body(lecture);
        return new(body, body is null ? 0 : Words(body), body is null && !File.Exists(Markdown(lecture)) && !File.Exists(lecture.JsonPath));
    }

    /// <summary>The transcript without the facts at its top. The .md counts, however somebody edited it. The JSON speaks only
    /// where the .md is not there or has no words. Null when there are none, or the .md can't be read: its corrections would be lost.</summary>
    public static string? Body(Lecture lecture)
    {
        var path = Markdown(lecture);
        if (!File.Exists(path)) return Turns(lecture.JsonPath);
        byte[] data;
        try { data = TranscriptReader.Bytes(path); }
        catch (Exception e) when (Files.IsBusy(e)) { return null; }
        var md = Decode(data);
        return md.Contains('\0') ? null : Spoken(md) ?? Turns(lecture.JsonPath);
    }

    static string Decode(byte[] data)
    {
        if (data is [0xFF, 0xFE, ..]) return Encoding.Unicode.GetString(data, 2, data.Length - 2);
        if (data is [0xFE, 0xFF, ..]) return Encoding.BigEndianUnicode.GetString(data, 2, data.Length - 2);
        try { return new UTF8Encoding(false, throwOnInvalidBytes: true).GetString(data); }
        catch (DecoderFallbackException) { }
        // An editor of old saves in the Windows code page. These five bytes are in none.
        if (data.Any(b => b is 0x81 or 0x8D or 0x8F or 0x90 or 0x9D)) return Encoding.UTF8.GetString(data);
        return CodePagesEncodingProvider.Instance.GetEncoding(1252)!.GetString(data);
    }

    /// <summary>The lines lecture_files in transcribe_meetings.py writes over the transcript.</summary>
    [GeneratedRegex(@"^\s*- (Recorded file: `|Length: \d|Audio quality: (good|fair|poor)|Language: |Left out: \d|Speakers \(\d|Fast draft \(|Accurate pass \(|Imported text; |Second recording of this lecture; |\*\*.+\*\* \(.* talking\) — first said: )")]
    private static partial Regex Fact();

    [GeneratedRegex(@"^\*\*.+?\*\* \[\d")]
    private static partial Regex TurnStart();

    [GeneratedRegex(@"^(\s.*|- .*|[\w -]+:.*)$")]
    private static partial Regex Property();

    static bool IsRule(string line)
    {
        var (from, to) = (0, line.Length);
        bool Blank(char c) => c == '\t' || char.GetUnicodeCategory(c) == UnicodeCategory.SpaceSeparator;
        while (from < to && Blank(line[from])) from++;
        while (to > from && Blank(line[to - 1])) to--;
        return line.AsSpan(from, to - from).SequenceEqual("---");
    }

    /// <summary>Only what Lectern put at the top goes, so a line of their own there stays, also when the --- under it is gone.</summary>
    public static string? Spoken(string md)
    {
        var lines = md.Replace("\r\n", "\n").Replace("\uFEFF", "").Split('\n').ToList();
        // Properties, as Obsidian puts them before everything else.
        if (IsRule(lines[0]) && lines.FindIndex(1, IsRule) is var end and > 0 && lines.Skip(1).Take(end - 1).All(l => Property().IsMatch(l)))
            lines.RemoveRange(0, end + 1);
        List<string> kept = [];
        var titled = false;
        var i = 0;
        while (i < lines.Count)
        {
            var line = lines[i];
            if (TurnStart().IsMatch(line)) break;   // the transcript starts here
            i++;
            if (IsRule(line)) break;
            if (!titled && line.StartsWith("# ", StringComparison.Ordinal)) { titled = true; continue; }
            if (!Fact().IsMatch(line)) kept.Add(line);
        }
        var body = string.Join("\n\n", new[] { string.Join("\n", kept), string.Join("\n", lines.Skip(i)) }.Select(s => s.Trim()).Where(s => s.Length > 0));
        return body.Length == 0 ? null : body;
    }

    /// <summary>The same lines as in the .md, for a lecture that has only its JSON.</summary>
    static string? Turns(string json)
    {
        try
        {
            var bytes = TranscriptReader.Bytes(json);
            using var doc = JsonDocument.Parse(bytes is [0xEF, 0xBB, 0xBF, ..] ? bytes.AsMemory(3) : bytes);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return null;
            IEnumerable<JsonElement> Items(string key) => root.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.Array
                ? v.EnumerateArray().Where(e => e.ValueKind == JsonValueKind.Object) : [];
            string? Said(JsonElement o, string key) => o.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;
            double? Number(JsonElement o, string key) => o.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.Number ? v.GetDouble() : null;
            Dictionary<int, string> ByTurn(string list, string key)
            {
                Dictionary<int, string> found = [];
                foreach (var o in Items(list))
                    if (Number(o, "turn") is { } n && n == Math.Floor(n) && Math.Abs(n) < int.MaxValue && Said(o, key) is { } text) found[(int)n] = text;
                return found;
            }
            var headings = ByTurn("chapters", "heading");
            var slides = ByTurn("slides", "marker");
            var marks = new Queue<(double T, string Label)>(Items("marks").Where(m => Said(m, "label") is not null)
                .Select(m => (Number(m, "t") ?? 0, Said(m, "label")!)).OrderBy(m => m.Item1));
            List<string> lines = [];
            var any = false;
            void Take(double until)
            {
                while (marks.TryPeek(out var m) && m.T < until) { lines.Add($"**Mark** [{Stamp(m.T)}]: {m.Label}"); marks.Dequeue(); }
            }
            var i = -1;
            var turns = root.TryGetProperty("turns", out var all) && all.ValueKind == JsonValueKind.Array ? all.EnumerateArray().ToList() : [];
            foreach (var turn in turns)
            {
                i++;
                if (turn.ValueKind != JsonValueKind.Object) continue;
                var text = (Said(turn, "text") ?? "").Trim();
                if (text.Length == 0) continue;
                var start = Number(turn, "start") ?? 0;
                if (headings.TryGetValue(i, out var heading)) lines.Add("## " + heading);
                Take(start);
                if (slides.TryGetValue(i, out var slide)) lines.Add($"*{slide}*");
                lines.Add($"**{Said(turn, "speaker") ?? "Speaker"}** [{Stamp(start)}]: {text}");
                any = true;
            }
            Take(double.PositiveInfinity);
            return any ? string.Join("\n\n", lines) : null;
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException || Files.IsBusy(e)) { return null; }
    }

    static string Stamp(double seconds)
    {
        var s = Math.Max(0, (long)Math.Floor(seconds));
        return s >= 3600 ? string.Create(English, $"{s / 3600}:{s / 60 % 60:00}:{s % 60:00}") : string.Create(English, $"{s / 60:00}:{s % 60:00}");
    }

    /// <summary>Words as a tool may count them. Chinese and Japanese have no spaces, so there each character counts.</summary>
    public static int Words(string text)
    {
        var count = 0;
        var inside = false;
        foreach (var c in text.EnumerateRunes())
        {
            var v = c.Value;
            if (v <= 0x20 || v > 0x7F && Rune.IsWhiteSpace(c)) { inside = false; continue; }
            if (v is >= 0x3040 and <= 0x30FF or >= 0x3400 and <= 0x9FFF) { count++; inside = false; continue; }
            if (!inside) { count++; inside = true; }
        }
        return count;
    }

    // MARK: which recordings

    /// <summary>Every class with a lecture, the unsorted ones ("") last.</summary>
    public static IReadOnlyList<string> Classes(IReadOnlyList<Lecture> lectures) =>
        [.. lectures.Select(l => l.Class ?? "").Distinct().OrderBy(c => c.Length == 0).ThenBy(c => c, Comparer<string>.Create(Natural))];

    static int Natural(string a, string b) => CultureInfo.InvariantCulture.CompareInfo.Compare(a, b, CompareOptions.IgnoreCase | CompareOptions.NumericOrdering);

    static readonly ConcurrentDictionary<string, ((DateTime, long) Stamp, TranscriptHead? Head)> Heads = new();

    static TranscriptHead? Head(string json)
    {
        try
        {
            var info = new FileInfo(json);
            if (!info.Exists) return null;
            var stamp = (info.LastWriteTimeUtc, info.Length);
            if (Heads.TryGetValue(json, out var had) && had.Stamp == stamp) return had.Head;
            var head = TranscriptReader.Head(TranscriptReader.Bytes(json));
            Heads[json] = (stamp, head);
            return head;
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException || Files.IsBusy(e)) { return null; }
    }

    /// <summary>Everything Lectern knows of the class, oldest first: its lectures, and recordings without a transcript yet. One
    /// whose class is not known yet is listed in every class, because it may be of this one.</summary>
    public static IReadOnlyList<HandOverRow> Rows(IReadOnlyList<Lecture> all, LecternPaths paths, string cls)
    {
        var lists = ClassLists.Read(paths.Vocab);
        var nicknames = new WordLists(paths).Nicknames();
        var lectures = all.Where(l => (l.Class ?? "") == cls).Select(l => (Lecture: l, Head: Head(l.JsonPath))).ToList();
        var ids = lectures.Select(x => x.Head?.Id).OfType<string>().CountBy(id => id).ToDictionary();
        var rows = lectures.Select(x =>
        {
            var (lecture, head) = x;
            var stem = Path.GetFileNameWithoutExtension(lecture.JsonPath);
            var (when, _) = Heading(stem, cls, lists, nicknames);
            return new HandOverRow
            {
                // A copy made in File Explorer has the id of the other one.
                Id = head?.Id is { } id && ids[id] == 1 ? id : lecture.JsonPath,
                File = lecture.JsonPath,
                Title = cls.Length == 0 ? lecture.Title : lecture.Title.StartsWith(cls + " – ", StringComparison.Ordinal) ? lecture.Title[(cls.Length + 3)..]
                    : LibraryNames.HasDate(stem) ? Topic(lecture.Title == stem ? "" : lecture.Title, cls, nicknames) : lecture.Title,
                When = when,
                Day = lecture.StartedAt,
                Start = lecture.StartedAt is { TimeOfDay.Ticks: > 0 } at ? at : null,
                Lecture = lecture,
                Imported = lecture.Imported || head?.Engine == "import",
                Second = lecture.Second || head?.AlternateOf is not null,
            };
        }).ToList();

        void Add(string name, string file, string state)
        {
            var known = ClassOf(file, name, nicknames);
            if (known is not null && known != cls) return;
            var stem = Path.GetFileNameWithoutExtension(file);
            var (when, title) = Heading(stem, known ?? "", lists, nicknames);
            rows.Add(new()
            {
                Id = file, File = file, Title = title, When = when, Day = LibraryNames.StartedAt(stem, known, lists),
                Problem = state + (known is null && cls.Length > 0 ? " Its class is not known yet." : ""),
            });
        }
        var inbox = Entries(paths.Inbox);
        var folders = inbox.Where(e => e.Folder && !e.Name.StartsWith('.')).Select(e => e.Name);
        var below = folders.SelectMany(f => Entries(Path.Combine(paths.Inbox, f)).Where(e => !e.Folder).Select(e => f + "/" + e.Name));
        var waiting = inbox.Where(e => !e.Folder).Select(e => e.Name).Concat(below)
            .Where(n => !n[(n.IndexOf('/') + 1)..].StartsWith('.')).Order(StringComparer.Ordinal).ToList();
        foreach (var name in waiting.Where(n => Library.RecordingExts.Contains(Path.GetExtension(n))))
            Add(name, Path.Combine([paths.Inbox, .. name.Split('/')]), "Not transcribed yet.");
        // Transcripts from another app that wait without a sound file, by the name Lectern noted for them.
        foreach (var name in waiting.Where(n => n.EndsWith(ImportJob, StringComparison.Ordinal)).Select(n => n[..^ImportJob.Length] + ".txt"))
            Add(name, Path.Combine([paths.Inbox, .. name.Split('/')]), "Not imported yet.");
        foreach (var name in Entries(paths.Failed).Where(e => !e.Folder && !e.Name.StartsWith('.')).Select(e => e.Name).Order(StringComparer.Ordinal))
        {
            var import = name.EndsWith(ImportJob, StringComparison.Ordinal);
            if (!import && !Library.RecordingExts.Contains(Path.GetExtension(name))) continue;
            var shown = import ? name[..^ImportJob.Length] : name;
            // "14.10 Calculus" has no ending, though it has a dot: without one here, the name would be cut there.
            if (import && Path.GetExtension(shown) is var end && (end.Length == 0 || end.Contains(' '))) shown += ".txt";
            Add(shown, Path.Combine(paths.Failed, shown), "Transcribing failed.");
        }
        return [.. rows.OrderBy(r => r.Day ?? DateTime.MaxValue).ThenBy(r => Path.GetFileName(r.File), Comparer<string>.Create(Natural))];
    }

    const string ImportJob = ".lectern-import.json";

    static List<(string Name, bool Folder)> Entries(string folder)
    {
        try
        {
            return Directory.Exists(folder)
                ? [.. new DirectoryInfo(folder).EnumerateFileSystemInfos().Select(e => (e.Name, e is DirectoryInfo))]
                : [];
        }
        catch (Exception e) when (Files.IsBusy(e)) { return []; }
    }

    /// <summary>The class a recording without a transcript will go to, where something says it: the recorder, its folder or its name.</summary>
    static string? ClassOf(string file, string name, IReadOnlyList<Nickname> nicknames)
    {
        var slot = Path.ChangeExtension(file, SlotFile.Ending);
        if (File.Exists(slot) && Files.ReadObject(slot)?[SlotFile.Key.Class] is System.Text.Json.Nodes.JsonValue v && v.TryGetValue(out string? said) && said.Trim().Length > 0)
            return said.Trim();
        var folder = name.Contains('/') ? name.Split('/')[0] : "";
        foreach (var text in new[] { folder, Path.GetFileNameWithoutExtension(file) }.Where(t => t.Length > 0))
        {
            var hits = nicknames.Where(n => ScheduleRecordings.TextNamesClass(text, [n.ClassName, n.Word])).Select(n => n.ClassName).Distinct().ToList();
            if (hits.Count == 1) return hits[0];
        }
        return null;
    }

    [GeneratedRegex(@"\bcampus( \d+)?$")]
    private static partial Regex Campus();

    /// <summary>What a name says beyond its class, or the class.</summary>
    static string Topic(string rest, string cls, IReadOnlyList<Nickname> nicknames)
    {
        if (rest.StartsWith(cls, StringComparison.OrdinalIgnoreCase)) rest = rest[cls.Length..].Trim();
        var lower = rest.ToLowerInvariant();
        // Names from before the renames: the place Voice Memos saw, or another of the class's names.
        if (nicknames.Any(n => n.ClassName == cls && n.Word.Equals(rest, StringComparison.OrdinalIgnoreCase))
            || lower.StartsWith("university of", StringComparison.Ordinal) || lower.StartsWith("new recording", StringComparison.Ordinal) || Campus().IsMatch(lower)) rest = "";
        if (rest.StartsWith('–')) rest = rest[1..].Trim();
        return rest.Length == 0 ? cls : rest;
    }

    /// <summary>"Wed Nov 4, 17:14" and the title, as the Mac reads them from a file's name.</summary>
    static (string When, string Title) Heading(string stem, string cls, ClassLists lists, IReadOnlyList<Nickname> nicknames)
    {
        if (LibraryNames.Parts(stem, cls.Length == 0 ? null : cls, lists) is not { } parts
            || !DateTime.TryParseExact(parts.Day, "yyyy-MM-dd", English, DateTimeStyles.None, out var day)) return ("", stem);
        var when = day.ToString("ddd MMM d", English) + (parts.Time is { } time ? ", " + time.Replace('.', ':') : "");
        var rest = parts.Name.Trim();
        return (when, cls.Length == 0 ? rest.Length == 0 ? stem : rest : Topic(rest, cls, nicknames));
    }

    /// <summary>"48 min", or "1 h 50 min". Empty when the length is not known.</summary>
    public static string Length(TimeSpan length)
    {
        var seconds = length.TotalSeconds;
        if (seconds <= 0) return "";
        var minutes = (int)Math.Round(seconds / 60, MidpointRounding.AwayFromZero);
        if (minutes < 1) return $"{Math.Max(1, (int)Math.Round(seconds, MidpointRounding.AwayFromZero))} s";
        if (minutes < 60) return $"{minutes} min";
        return minutes % 60 == 0 ? $"{minutes / 60} h" : $"{minutes / 60} h {minutes % 60} min";
    }

    // MARK: the files

    public static string ClassName(string cls) => cls.Length == 0 ? "Unsorted" : cls;

    /// <summary>Why a recording has no words to hand over. Empty when it has, or is not read yet.</summary>
    public static string Problem(HandOverRow row, HandOverText? said) =>
        row.Lecture is null ? row.Problem
        : said is not { Body: null } ? ""
        : said.Gone ? "Its transcript is gone." : "Its transcript has no words, or can't be read.";

    /// <summary>The files for the rows in sight: the ticked ones that have words are in, the others are named.</summary>
    public static IReadOnlyList<HandOverFile> Make(string cls, IReadOnlyList<HandOverRow> shown, IReadOnlySet<string> picked,
        IReadOnlyDictionary<string, HandOverText> texts, bool separate)
    {
        List<(HandOverRow, string, int)> inside = [];
        List<(HandOverRow, string)> left = [];
        foreach (var row in shown)
        {
            var said = texts.GetValueOrDefault(row.Id);
            if (picked.Contains(row.Id) && row.Lecture is not null && said?.Body is { } body) inside.Add((row, body, said.Words));
            else left.Add((row, Problem(row, said) is { Length: > 0 } why ? "no transcript. " + why : "not picked"));
        }
        return Make(cls, inside, left, separate);
    }

    static string When(HandOverRow row) =>
        row.Day is not { } day ? "no date" : day.ToString("yyyy-MM-dd", English) + (row.Start?.ToString(" HH:mm", English) ?? "");

    static string Note(HandOverRow row) => (row.IsDraft ? ", draft" : "") + (row.Imported ? ", imported" : "") + (row.Second ? ", second recording" : "");

    /// <summary>`picked` with their words, oldest first. `left` is what the person sees in the window and is not in the file, with the reason.</summary>
    public static IReadOnlyList<HandOverFile> Make(string cls, IReadOnlyList<(HandOverRow Row, string Body, int Words)> picked,
        IReadOnlyList<(HandOverRow Row, string Why)> left, bool separate)
    {
        var rule = new string('=', 60);
        var blocks = picked.Select((x, n) =>
        {
            List<string> lines = [rule, $"LECTURE {n + 1} OF {picked.Count}", "Class: " + ClassName(cls),
                "Date: " + (x.Row.Day is { } day ? day.ToString("dddd", English) + " " : "") + When(x.Row), "Title: " + x.Row.Title];
            if (x.Row.IsDraft) lines.Add("Transcript: a draft, with more mistakes than a final one");
            if (x.Row.Imported) lines.Add("Transcript: imported from another app");
            if (x.Row.Second) lines.Add("Second recording of a lecture that was recorded twice");
            lines.AddRange([rule, ""]);
            return (Text: string.Join("\n", [.. lines, x.Body, ""]), Words: Words(string.Join("\n", lines)) + x.Words);
        }).ToList();
        string[] about =
        [
            "Speech recognition makes mistakes, so some words are wrong.",
            "A time in brackets, such as [12:34], is the place in the recording of that lecture. Name the lecture's date and this time when you refer to something.",
            "\"Mark\" is a moment the student marked in class. \"▸ Slides\" names the slide that was up.",
        ];
        if (separate)
        {
            HashSet<string> taken = [];
            return [.. picked.Zip(blocks, (x, block) =>
            {
                var stem = x.Row.Lecture is { } l ? Path.GetFileNameWithoutExtension(l.JsonPath) : x.Row.Title;
                return new HandOverFile(Free(FileName(stem), taken), string.Join("\n", [block.Text, .. about]) + "\n", block.Words + Words(string.Join("\n", about)));
            })];
        }
        List<(int From, int To)> parts = [];
        var (from, sum) = (0, 0);
        for (var i = 0; i < blocks.Count; i++)
        {
            if (i > from && sum + blocks[i].Words > MostWords) { parts.Add((from, i)); (from, sum) = (i, 0); }
            sum += blocks[i].Words;
        }
        if (from < blocks.Count) parts.Add((from, blocks.Count));
        var days = picked.Select(x => x.Row.Day).OfType<DateTime>().Select(d => d.ToString("yyyy-MM-dd", English)).ToList();
        var span = days.Count == 0 ? "" : " " + days[0] + (days[^1] == days[0] ? "" : " to " + days[^1]);
        return [.. parts.Select((range, p) =>
        {
            var count = range.To - range.From;
            List<string> top = ["Lecture transcripts: " + ClassName(cls), .. about, ""];
            if (parts.Count > 1) top.Add($"This is part {p + 1} of {parts.Count}. The other lectures are in the other parts.");
            top.Add("In this file:");
            top.AddRange(Enumerable.Range(range.From, count).Select(i => $"{i + 1}. {When(picked[i].Row)}, {picked[i].Row.Title}{Note(picked[i].Row)}"));
            if (left.Count > 0)
            {
                top.AddRange(["", "Not in this file, so do not guess what was said there:"]);
                top.AddRange(left.Select(x => $"- {When(x.Row)}, {x.Row.Title}: {x.Why}"));
            }
            var text = string.Join("\n", [.. top, "", .. blocks.GetRange(range.From, count).Select(b => b.Text)]);
            var words = Words(string.Join("\n", top)) + blocks.GetRange(range.From, count).Sum(b => b.Words);
            var name = $"{ClassName(cls)} lectures{span}" + (parts.Count > 1 ? $" (part {p + 1} of {parts.Count})" : "");
            return new HandOverFile(FileName(name) + ".txt", text, words);
        })];
    }

    // MARK: on the disk

    /// <summary>A name every upload field and disk takes. Letters of other languages stay.</summary>
    public static string FileName(string raw)
    {
        var clean = new StringBuilder();
        foreach (var c in LibraryNames.Nfc(raw).EnumerateRunes())
        {
            var odd = c.Value < 128 && "/\\:*?\"<>|".Contains((char)c.Value)
                || Rune.GetUnicodeCategory(c) is UnicodeCategory.Control or UnicodeCategory.Format or UnicodeCategory.LineSeparator
                    or UnicodeCategory.ParagraphSeparator or UnicodeCategory.OtherNotAssigned;
            clean.Append(odd ? " " : c.ToString());
        }
        var name = string.Join(' ', clean.ToString().Split(' ', StringSplitOptions.RemoveEmptyEntries)).TrimStart('.', ' ');
        // The ending and a number still fit into the 255 bytes a name can have.
        while (Encoding.UTF8.GetByteCount(name) > 200) name = name[..StringInfo.ParseCombiningCharacters(name)[^1]];
        name = name.Trim();
        // Windows keeps a few names for its devices.
        if (name.Length > 0 && Files.SafeName(name.Split('.')[0]).StartsWith('_') && !name.StartsWith('_')) name = "_" + name;
        return name.Length == 0 ? "Lectures" : name;
    }

    static string Free(string stem, HashSet<string> taken)
    {
        var name = stem + ".txt";
        for (var n = 2; !taken.Add(name.ToLowerInvariant()); n++) name = $"{stem} ({n}).txt";
        return name;
    }

    /// <summary>The folders Lectern works in. A text put there could be taken for the transcript of a recording.</summary>
    public static bool BelongsToLectern(string path, LecternPaths paths)
    {
        static string Real(string p)
        {
            var full = Path.GetFullPath(p);
            var real = Path.GetPathRoot(full)!;
            foreach (var part in full[real.Length..].Split([Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar], StringSplitOptions.RemoveEmptyEntries))
            {
                real = Path.Combine(real, part);
                try { if (Directory.ResolveLinkTarget(real, returnFinalTarget: true) is { } target) real = target.FullName; }
                catch (Exception e) when (Files.IsBusy(e)) { }
            }
            return real.ToLowerInvariant().TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar;
        }
        var whole = Real(path);
        return new[] { paths.Inbox, paths.Transcripts, paths.Processed, paths.Failed, paths.Vocab, paths.Support }
            .Any(own => whole.StartsWith(Real(own), StringComparison.Ordinal));
    }

    static string FreePath(string path)
    {
        var end = Path.GetExtension(path);
        if (end.Contains(' ')) end = "";   // "18.06 lectures" has no ending
        var stem = path[..^end.Length];
        var free = path;
        for (var n = 2; File.Exists(free) || Directory.Exists(free); n++) free = $"{stem} ({n}){end}";
        return free;
    }

    /// <summary>One file goes where the person said, several into a new folder of that name. Only a file whose replacement was
    /// confirmed in the dialog is replaced. Returns what was written.</summary>
    public static string Save(IReadOnlyList<HandOverFile> files, string picked)
    {
        if (files.Count == 1)
        {
            var dest = Path.GetExtension(picked).Equals(".txt", StringComparison.OrdinalIgnoreCase) ? picked : FreePath(picked + ".txt");
            if (!Directory.Exists(Path.GetDirectoryName(Path.GetFullPath(dest)))) throw new DirectoryNotFoundException("That folder is not there.");
            Files.WriteWhole(dest, files[0].Text);
            return dest;
        }
        var folder = FreePath(picked);
        Directory.CreateDirectory(folder);
        try { foreach (var file in files) File.WriteAllBytes(Path.Combine(folder, file.Name), Utf8.GetBytes(file.Text)); }
        catch
        {
            try { Directory.Delete(folder, recursive: true); }   // it was made just now
            catch (Exception e) when (Files.IsBusy(e)) { }
            throw;
        }
        return folder;
    }

    static string Shelf => Path.Combine(Path.GetTempPath(), "Lectern hand-over");

    /// <summary>Real files for a drag or the share sheet. Those of earlier hand-overs go after an hour, when nothing uploads
    /// them any more.</summary>
    public static IReadOnlyList<string> Temporary(IReadOnlyList<HandOverFile> files, string? shelf = null)
    {
        Tidy(shelf);
        var folder = Path.Combine(shelf ?? Shelf, Guid.NewGuid().ToString());
        Directory.CreateDirectory(folder);
        return [.. files.Select(file =>
        {
            var path = Path.Combine(folder, file.Name);
            File.WriteAllBytes(path, Utf8.GetBytes(file.Text));
            return path;
        })];
    }

    public static void Tidy(string? shelf = null)
    {
        try
        {
            if (!Directory.Exists(shelf ?? Shelf)) return;
            foreach (var old in Directory.GetDirectories(shelf ?? Shelf))
                // Written once, so the last write is when it was made.
                if (Directory.GetLastWriteTimeUtc(old) < DateTime.UtcNow.AddHours(-1))
                    try { Directory.Delete(old, recursive: true); }
                    catch (Exception e) when (Files.IsBusy(e)) { }
        }
        catch (Exception e) when (Files.IsBusy(e)) { }
    }
}
