// Which recordings are on this PC, and which class each one is of: a port of app/missed.swift. A recording covers a
// class when its slot.json names that class, or when its start time and its name fit.
using System.Globalization;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Lectern.Core;

/// <summary>One recording or transcript. Starts are the times it could have begun: the one it says, and the one in its
/// name. Scheduled is the class time its slot.json names.</summary>
internal sealed record Recording(string File, DateTime? Start, List<string> Names, Dictionary<string, string> Sidecar,
    IReadOnlyList<DateTime> Starts, DateTime? Scheduled);

internal sealed class ScheduleRecordings(LecternPaths paths)
{
    /// <summary>A recording may start this long before its class, as with Record for class.</summary>
    public static readonly TimeSpan Lead = TimeSpan.FromMinutes(25);

    static readonly HashSet<string> Audio = new(StringComparer.OrdinalIgnoreCase)
    {
        ".m4a", ".mp3", ".wav", ".caf", ".aac", ".aiff", ".aif", ".flac", ".ogg", ".opus", ".webm", ".mp4", ".mov", ".3gp", ".amr", ".wma", ".mka", ".qta",
    };

    sealed record Read(DateTime Written, long Size, List<string> Names, Dictionary<string, string> Sidecar, string? Started, string Audio);

    /// <summary>A term of transcripts is hundreds of megabytes, so each is read once until it changes.</summary>
    readonly Dictionary<string, Read> _transcripts = [];

    public List<Recording> Scan(TimeZoneInfo local)
    {
        var found = new List<Recording>();
        var seen = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        void Add(Recording recording, bool transcript)
        {
            var key = Path.GetFullPath(recording.File);
            if (!seen.TryGetValue(key, out var i))
            {
                seen[key] = found.Count;
                found.Add(recording);
                return;
            }
            if (!transcript) return;
            // Its transcript also says which class it was sorted into.
            var old = found[i];
            found[i] = Make(old.File, recording.Start ?? old.Start, [.. old.Names, .. recording.Names],
                recording.Sidecar.Count == 0 ? old.Sidecar : recording.Sidecar, local);
        }

        foreach (var (folder, shelf) in ((string, string)[])[(paths.Inbox, "Inbox"), (paths.Processed, "Processed"), (paths.Failed, "Failed")])
        {
            foreach (var file in Walk(folder).Where(f => Audio.Contains(Path.GetExtension(f))))
            {
                var sidecar = Sidecar(file);
                List<string> names = [];
                if (sidecar.TryGetValue("class", out var c)) names.Add(c);
                if (sidecar.TryGetValue("course", out var k)) names.Add(k);
                var parent = Path.GetFileName(Path.GetDirectoryName(file))!;
                if (!parent.Equals(shelf, StringComparison.OrdinalIgnoreCase)) names.Add(parent);
                names.Add(Path.GetFileNameWithoutExtension(file));
                var start = Date(sidecar.GetValueOrDefault("scheduled_start"), local) ?? StartFromName(Path.GetFileName(file));
                Add(Make(file, start, names, sidecar, local), false);
            }
        }

        var read = new HashSet<string>();
        foreach (var file in Walk(paths.Transcripts))
        {
            var name = Path.GetFileName(file);
            if (!name.EndsWith(".json", StringComparison.OrdinalIgnoreCase) || name.EndsWith(".fast.json", StringComparison.OrdinalIgnoreCase)
                || name.EndsWith(".slot.json", StringComparison.OrdinalIgnoreCase) || name.Equals("index.json", StringComparison.OrdinalIgnoreCase)) continue;
            var parent = Path.GetDirectoryName(file)!;
            var folder = Path.GetFileName(parent);
            if (Path.GetFullPath(parent).Equals(Path.GetFullPath(paths.Transcripts), StringComparison.OrdinalIgnoreCase)) folder = "";
            if (Transcript(file, folder) is not { } t) continue;
            read.Add(file);
            var beside = Sidecar(Path.ChangeExtension(file, ".m4a"));
            var sidecar = t.Sidecar.Count > 0 ? t.Sidecar : beside;
            var audio = t.Audio.Length == 0 ? "" : Path.IsPathRooted(t.Audio) ? t.Audio : Path.Combine(paths.Meetings, t.Audio);
            var side = audio.Length == 0 ? [] : Sidecar(audio);
            if (sidecar.Count == 0) sidecar = side;
            List<string> names = [.. t.Names, .. beside.Values];
            var start = Date(sidecar.GetValueOrDefault("scheduled_start"), local) ?? Date(t.Started, local) ?? StartFromName(name);
            Add(Make(file, start, names, sidecar, local), true);
            if (audio.Length > 0 && File.Exists(audio))
                Add(Make(audio, start ?? StartFromName(Path.GetFileName(audio)), names, side.Count == 0 ? sidecar : side, local), true);
        }
        foreach (var gone in _transcripts.Keys.Where(k => !read.Contains(k)).ToList()) _transcripts.Remove(gone);
        return found;
    }

    public static Recording Make(string file, DateTime? start, List<string> names, Dictionary<string, string> sidecar, TimeZoneInfo local)
    {
        var stem = Path.GetFileNameWithoutExtension(file);
        // "2026-10-19 18.06 04" is lecture 4 of the class 18.06, and not one at 18:06.
        var clock = stem.Length >= 16 ? stem[11..16] : "";
        var isCode = clock.Length == 5 && clock[2] == '.' && names.Contains(clock) && HasCodeForTime(stem, clock);
        List<DateTime> starts = [];
        if (start is { } s) starts.Add(s);
        if (!isCode && StartFromName(Path.GetFileName(file)) is { } named) starts.Add(named);
        return new(file, start, names, sidecar, starts, Date(sidecar.GetValueOrDefault("scheduled_start"), local));
    }

    static bool HasCodeForTime(string stem, string clock)
    {
        var rest = stem.Length > 17 ? stem[17..].ToLowerInvariant() : "";
        if (rest.StartsWith(clock, StringComparison.Ordinal)) return false;
        var title = rest.Split(" – ")[0];
        return !Regex.IsMatch(title, @"^(?:meeting|one-off|one off|(?:new )?recording(?: \d+)?|\(\d+\)|university of\b.*|.*\bcampus(?: \d+)?|.*otter_ai.*)$");
    }

    /// <summary>Hidden files and folders are left out, as everywhere.</summary>
    static IEnumerable<string> Walk(string folder)
    {
        var options = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true, AttributesToSkip = FileAttributes.Hidden | FileAttributes.System, MaxRecursionDepth = 8 };
        try
        {
            return Directory.Exists(folder)
                ? [.. Directory.EnumerateFiles(folder, "*", options).Where(f => !Path.GetRelativePath(folder, f).Split(Path.DirectorySeparatorChar).Any(p => p.StartsWith('.')))]
                : [];
        }
        catch (Exception e) when (Files.IsBusy(e)) { return []; }
    }

    static Dictionary<string, string> Sidecar(string audio)
    {
        var said = new Dictionary<string, string>();
        var file = Path.ChangeExtension(audio, ".slot.json");
        if (!File.Exists(file) || Files.ReadObject(file) is not { } obj) return said;
        foreach (var key in (string[])["class", "course", "kind", "room", "scheduled_start"])
            if (obj[key] is System.Text.Json.Nodes.JsonValue v && v.TryGetValue(out string? s) && s.Trim().Length > 0) said[key] = s.Trim();
        return said;
    }

    Read? Transcript(string file, string folder)
    {
        try
        {
            var info = new FileInfo(file);
            // OneDrive has it online only: its name and folder are enough, and to read it would download it.
            const FileAttributes recall = (FileAttributes)0x400000;
            if ((info.Attributes & (FileAttributes.Offline | recall)) != 0) return new(default, 0, folder.Length == 0 ? [] : [folder], [], null, "");
            if (_transcripts.TryGetValue(file, out var kept) && kept.Written == info.LastWriteTimeUtc && kept.Size == info.Length) return kept;
            using var stream = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var json = JsonDocument.Parse(stream);
            var root = json.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return null;
            string Text(string key) => root.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString()! : "";
            List<string> names = [];
            foreach (var name in (string[])[Text("class"), Text("course"), folder, Text("source")])
                if (name.Length > 0) names.Add(name);
            var sidecar = new Dictionary<string, string>();
            foreach (var (from, to) in ((string, string)[])[("class", "class"), ("course", "course"), ("meeting", "kind"), ("scheduled_start", "scheduled_start"), ("room", "room")])
                if (Text(from) is { Length: > 0 } value) sidecar[to] = value;
            if (!sidecar.ContainsKey("scheduled_start")) sidecar.Clear();
            var read = new Read(info.LastWriteTimeUtc, info.Length, names, sidecar, Text("started_at"), Text("audio"));
            return _transcripts[file] = read;
        }
        catch (Exception e) when (e is JsonException || Files.IsBusy(e)) { return null; }
    }

    /// <summary>A date with its offset, as the recorders write it, or a local time.</summary>
    public static DateTime? Date(string? text, TimeZoneInfo local)
    {
        text = text?.Trim();
        if (string.IsNullOrEmpty(text)) return null;
        var culture = CultureInfo.InvariantCulture;
        if (Regex.IsMatch(text, @"(?:Z|[+-]\d\d:?\d\d)$") && text.Contains('T')
            && DateTimeOffset.TryParse(text, culture, DateTimeStyles.None, out var there))
            return TimeZoneInfo.ConvertTime(there, local).DateTime;
        return DateTime.TryParseExact(text, ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH.mm"], culture, DateTimeStyles.None, out var here) ? here : null;
    }

    /// <summary>Start from a Lectern file name: "2026-11-04 14.10 Calculus".</summary>
    public static DateTime? StartFromName(string name)
    {
        var stem = Path.GetFileNameWithoutExtension(name);
        // "2026-10-19 15-112 04" is a lecture of the class 15-112, not one at 15:11.
        if (stem.Length < 16 || (stem.Length > 16 && char.IsDigit(stem[16]))) return null;
        return Date(stem[..16], TimeZoneInfo.Utc);
    }

    // MARK: matching

    static bool Same(string a, string b) => WordLists.Fold(a) == WordLists.Fold(b);

    public static bool SidecarMatches(Dictionary<string, string> sidecar, DateTime? scheduled, ClassSlot slot)
    {
        if (scheduled is not { } at || Math.Abs((at - slot.Start).TotalSeconds) >= 60) return false;
        var cls = sidecar.GetValueOrDefault("class", "");
        var course = sidecar.GetValueOrDefault("course", "");
        if (!((cls.Length > 0 && (Same(cls, slot.ClassName) || Same(cls, slot.Course))) || (course.Length > 0 && (Same(course, slot.Course) || Same(course, slot.ClassName))))) return false;
        return sidecar.GetValueOrDefault("kind", "") is var kind && (kind.Length == 0 || kind == slot.Kind);
    }

    public static bool LinesUp(DateTime start, ClassSlot slot) => start - slot.Start >= -Lead && start < slot.Close;

    /// <summary>`wanted`: the names that mean the class of the slot.</summary>
    public static bool Matches(Recording recording, ClassSlot slot, IReadOnlyList<string> wanted)
    {
        if (SidecarMatches(recording.Sidecar, recording.Scheduled, slot)) return true;
        // A slot.json for a time the timetable no longer has falls back to name and time. So does the kind "none".
        if (recording.Sidecar.GetValueOrDefault("kind", "") is var kind && kind.Length > 0 && kind != "none" && kind != slot.Kind) return false;
        if (!recording.Starts.Any(s => LinesUp(s, slot))) return false;
        var unnamed = recording.Sidecar.Count == 0 && recording.Names.Prepend(Path.GetFileName(recording.File)).All(SaysNoClass);
        return unnamed || NamesClass(recording, wanted);
    }

    /// <summary>"Meeting", "2026-11-04 13.57 Meeting.m4a" and "Unsorted" name no class.</summary>
    static bool SaysNoClass(string name)
    {
        var stem = Audio.Contains(Path.GetExtension(name)) || name.EndsWith(".json", StringComparison.OrdinalIgnoreCase) ? Path.GetFileNameWithoutExtension(name) : name;
        var title = StartFromName(stem + ".x") is null ? stem : stem[16..];
        return Regex.IsMatch(title.Trim(), @"^(meeting|unsorted)( \(\d+\))?$", RegexOptions.IgnoreCase);
    }

    static bool NamesClass(Recording recording, IReadOnlyList<string> wanted)
    {
        if (recording.Names.Any(n => wanted.Any(w => Same(n, w)))) return true;
        var hay = string.Join(" ", new[] { Path.GetFileNameWithoutExtension(recording.File), Path.GetFileName(Path.GetDirectoryName(recording.File)) ?? "" }.Concat(recording.Names));
        return TextNamesClass(hay, wanted);
    }

    /// <summary>A class name or @match word in a file or folder name. Short codes need a word boundary, and MATH1 and 18.06
    /// are looked for as `names_class` in the engine does: not in "MATH101", nor in the time a name begins with.</summary>
    internal static bool TextNamesClass(string text, IReadOnlyList<string> words)
    {
        var folded = WordLists.Fold(Regex.Replace(text, @"\s+", " "));
        foreach (var word in words)
        {
            var w = WordLists.Fold(word.Trim());
            if (w.Length == 0) continue;
            var oneDigit = Regex.IsMatch(w, "^[A-Z]{2,8} ?[1-9][A-Z]{0,2}$");
            var number = Regex.IsMatch(w, @"^(?:[1-9]\d?[A-Z]{0,3}\.(?:\d{2,4}|[A-Z]{1,2}\d{2,3})[A-Z]{0,2}|\d{2}-\d{3}[A-Z]?)$");
            if (oneDigit || number)
            {
                var untimed = Regex.Replace(folded, @"\b\d{4}-\d\d-\d\d \d\d\.\d\d(?!\.?\d)", " ");
                var name = Regex.Escape(w);
                if (oneDigit) name = Regex.Replace(name, @"^([A-Z]+)(?:\\ )?(?=[1-9])", "$1 ?");
                var end = oneDigit ? "(?![A-Z0-9])" : @"(?!\.?\d)";
                if (Regex.IsMatch(untimed, $"(?<![A-Z0-9]){name}{end}")) return true;
            }
            else if (w.Length <= 3)
            {
                if (Regex.IsMatch(folded, $@"\b{Regex.Escape(w)}\b")) return true;
            }
            else if (folded.Contains(w, StringComparison.Ordinal)) return true;
        }
        return false;
    }
}
