// Rename, move and delete. Rename does what rename_lecture() of transcribe_meetings.py does, and a move what
// adopt() does when somebody moves a lecture to another class's folder, so that either computer can go on.
using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Lectern.Core;

public sealed partial class Library
{
    static readonly JsonSerializerOptions Written = new(Files.Json) { NewLine = "\n" };   // as the engine ends its lines
    static readonly UTF8Encoding Strict = new(encoderShouldEmitUTF8Identifier: false, throwOnInvalidBytes: true);
    static readonly string[] PublishExts = [".md", ".json", ".srt", ".notes.md", ".otter-summary.txt", ".import-summary.txt"];

    static byte[] Utf8(string text) => Encoding.UTF8.GetBytes(text);
    static byte[] Utf8(JsonNode json) => Utf8(json.ToJsonString(Written));

    void Edit(Lecture lecture, Action<Entry> work)
    {
        var changed = false;
        try
        {
            lock (_gate)
            {
                changed = Scan();
                var entry = Find(lecture) ?? throw new InvalidOperationException("This lecture is no longer there.");
                try { work(entry); }
                catch (Exception e) when (Files.IsBusy(e))
                {
                    throw new InvalidOperationException("A file of this lecture is open in another program or can't be written. Close it there and try again.", e);
                }
                finally { changed |= Scan(); }
            }
        }
        finally
        {
            if (changed) Raise();
        }
    }

    static string Stem(string path) => Path.GetFileName(path)[..^5];

    /// <summary>The files and slide folders of this lecture in its folder: all that are named "stem.something",
    /// without those of a lecture whose name begins with this one and a full stop.</summary>
    List<string> LectureFiles(Entry entry)
    {
        var folder = Path.GetDirectoryName(entry.Path)!;
        var own = LibraryNames.Key(entry.Stem) + ".";
        var longer = _state.Entries.Where(e => Path.GetDirectoryName(e.Path) == folder).Select(e => LibraryNames.Key(e.Stem) + ".")
            .Where(s => s != own && s.StartsWith(own, StringComparison.Ordinal)).ToList();
        return Directory.EnumerateFileSystemEntries(folder).Where(path =>
        {
            var name = LibraryNames.Key(Path.GetFileName(path));
            return name.StartsWith(own, StringComparison.Ordinal) && !longer.Any(l => name.StartsWith(l, StringComparison.Ordinal));
        }).ToList();
    }

    bool IsBelow(string path, string folder) =>
        path.StartsWith(Path.GetFullPath(folder) + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase);

    /// <summary>The recording with what lies beside it for it, when it is this lecture's to move or delete: inside
    /// Meetings, and no other lecture's. Null for one elsewhere, which is only ever read.</summary>
    (string Audio, List<string> Beside)? RecordingOf(Entry entry)
    {
        if (entry.Lecture.AudioPath is not { } audio || !IsBelow(audio, _paths.Meetings) || entry.Head.Audio is not { } said
            || !RecordingExts.Contains(Path.GetExtension(audio))) return null;
        if (_state.Entries.Any(o => o.Path != entry.Path && o.Lecture.AudioPath is { } other && LibraryNames.Same(other, audio))) return null;
        // Found by its name only: "New Recording 5" can be anybody's, so it has to be the one there is.
        if (Stored(said) != audio)
        {
            var name = Path.GetFileName(audio);
            if (Recordings(_paths.Processed)[LibraryNames.Key(name)].Count() != 1
                || _state.Entries.Any(o => o.Path != entry.Path && o.Head.Source is { } s && LibraryNames.Same(s, name))) return null;
        }
        var folder = Path.GetDirectoryName(audio)!;
        var all = Directory.EnumerateFileSystemEntries(folder).ToList();
        var recordings = all.Where(f => f != audio && RecordingExts.Contains(Path.GetExtension(f)) && File.Exists(f))
            .Select(f => LibraryNames.Key(Path.GetFileNameWithoutExtension(f))).ToList();
        var own = LibraryNames.Key(Path.GetFileNameWithoutExtension(audio));
        var ready = LibraryNames.Key(Path.GetFileName(audio) + ".ready");
        var beside = all.Where(path =>
        {
            var name = LibraryNames.Key(Path.GetFileName(path));
            if (path == audio) return false;
            if (name == ready) return true;
            return !recordings.Contains(own)   // "lecture.wav" beside "lecture.m4a" shares the marks and the rest
                && name.StartsWith(own + ".", StringComparison.Ordinal) && !RecordingExts.Contains(Path.GetExtension(path))
                && !recordings.Any(r => r.StartsWith(own + ".", StringComparison.Ordinal) && name.StartsWith(r + ".", StringComparison.Ordinal));
        }).ToList();
        return (audio, beside);
    }

    void NotAtWork(Entry entry, IEnumerable<string> files)
    {
        List<string> names = [Path.GetFileName(entry.Path), entry.Stem];
        if (entry.Lecture.AudioPath is { } audio) names.Add(Path.GetFileName(audio));
        if (Engine.WorksOn(names, files.SelectMany(LibraryChange.Inside).ToList()))
            throw new InvalidOperationException("Lectern is working on this lecture just now. Try again when it has finished.");
    }

    /// <summary>A name in the folder that no other file has, with a number where one does.</summary>
    static string FreeStem(string folder, string stem, string oldStem, IReadOnlyList<string> files)
    {
        var taken = new HashSet<string>();
        if (Directory.Exists(folder))
        {
            var mine = files.ToHashSet(StringComparer.Ordinal);
            taken = Directory.EnumerateFileSystemEntries(folder).Where(f => !mine.Contains(f)).Select(f => LibraryNames.Key(Path.GetFileName(f))).ToHashSet();
        }
        var endings = files.Select(f => LibraryNames.Ending(f, oldStem)).Concat([".md", ".json", ".fast.json"]).ToList();
        var free = stem;
        for (var n = 2; endings.Any(end => taken.Contains(LibraryNames.Key(free + end))); n++) free = $"{stem} ({n})";
        return free;
    }

    static JsonObject ReadWhole(string path) =>
        Files.ReadObject(path) ?? throw new InvalidOperationException($"{Path.GetFileName(path)} can't be read just now. Try again in a moment.");

    /// <summary>A transcript's JSON under a new name (renamed()): the id stays, title, start and kind go by the name.</summary>
    void Renamed(JsonObject data, string stem, ClassLists lists)
    {
        if (data["id"] is null) return;
        var cls = data["class"] is JsonValue v && v.TryGetValue(out string? said) ? said : null;
        data["title"] = LibraryNames.Title(stem, cls, lists);
        data["started_at"] = LibraryNames.StartedAt(stem, cls, lists)?.ToString("yyyy-MM-dd'T'HH:mm:ss", CultureInfo.InvariantCulture);
        data["kind"] = lists.Kind(cls);
        var version = data["schema_version"] is JsonValue number && number.TryGetValue(out int n) ? n : 1;
        if (version <= 1) data["schema_version"] = 1;
        var status = data["status"] is JsonValue s && s.TryGetValue(out string? was) ? was : null;
        if (status is not ("draft" or "draft-only" or "accurate"))
            data["status"] = status = data["engine"]?.ToString() is "cohere-asr" or "qwen3-asr" or "cloud-asr" ? "accurate" : "draft";
        if (!data.ContainsKey("ready")) data["ready"] = status != "draft";
    }

    /// <summary>A Markdown file under the new name, with the old one replaced inside it too, as in its heading. The
    /// recording keeps its own. One that is no UTF-8 is only moved: rewriting it would lose its letters.</summary>
    static void Reword(LibraryChange change, string path, string target, string old, string stem)
    {
        string text;
        try { text = Strict.GetString(TranscriptReader.Bytes(path)); }
        catch (DecoderFallbackException)
        {
            change.Move(path, target);
            return;
        }
        var lines = text.Split('\n').Select(line => line.TrimStart('\uFEFF').StartsWith("- Recorded file:") ? line : line.Replace(old, stem));
        change.Write(target, Utf8(string.Join('\n', lines)));
        change.Remove(path);
    }

    /// <summary>Somebody moved it to another class's folder by hand, and the JSON names the old class still (adopt()).</summary>
    static void Adopt(JsonObject data, string? cls, ClassLists lists)
    {
        var said = Said(data, "class");
        if (cls == null || said != null && LibraryNames.Same(said, cls) || said == null && !lists.Has(cls)) return;
        data["class"] = cls;
        if (data.ContainsKey("kind")) data["kind"] = lists.Kind(cls);
        if (data.ContainsKey("unsorted")) data["unsorted"] = false;
    }

    string Relative(string folder, string stem) => Path.GetRelativePath(_paths.Transcripts, Path.Combine(folder, stem)).Replace('\\', '/');

    /// <summary>The lecture's files as they were, to tell its course folder's own copies from corrected ones.</summary>
    static Dictionary<string, byte[]> Snapshot(string folder, string stem)
    {
        var were = new Dictionary<string, byte[]>();
        foreach (var ext in PublishExts)
        {
            var path = Path.Combine(folder, stem + ext);
            if (File.Exists(path)) were[ext] = TranscriptReader.Bytes(path);
        }
        return were;
    }

    public void Rename(Lecture lecture, string title) => Edit(lecture, entry =>
    {
        var lists = _state.Lists;
        var cls = entry.Lecture.Class;
        var old = entry.Stem;
        title = title.Trim();
        var safe = Files.SafeName(title);
        if (safe.Length == 0) throw new InvalidOperationException("Type a name for the lecture.");
        if (title == entry.Lecture.Title) return;
        var stem = safe;
        if (!LibraryNames.HasDate(safe))
        {
            var prefix = LibraryNames.Parts(old, cls, lists) is { } p ? (p.Time == null ? p.Day : $"{p.Day} {p.Time}")
                : LibraryNames.HasDate(old) ? old[..10] : null;
            if (prefix != null) stem = $"{prefix} {safe}";
        }
        stem = LibraryNames.Fit(stem, LibraryNames.LongestStem);
        if (stem.Normalize() == old.Normalize()) return;

        var folder = Path.GetDirectoryName(entry.Path)!;
        using var naming = Engine.Naming();
        var files = LectureFiles(entry);
        NotAtWork(entry, files);
        stem = FreeStem(folder, stem, old, files);
        var were = Snapshot(folder, old);
        var change = new LibraryChange();
        var said = entry.Head.Class;
        foreach (var path in files)
        {
            var end = LibraryNames.Ending(path, old);
            var target = Path.Combine(folder, stem + end);
            if (end == ".json" || end == ".fast.json" && Files.ReadObject(path) != null)
            {
                var data = ReadWhole(path);
                Adopt(data, cls, lists);
                Renamed(data, stem, lists);
                change.Write(target, Utf8(data));
                change.Remove(path);
            }
            else if (end.EndsWith(".md", StringComparison.OrdinalIgnoreCase) && File.Exists(path))
                Reword(change, path, target, old, stem);
            else change.Move(path, target);
        }
        Alternates(change, folder, old, stem);
        change.Commit();
        Refer(folder, old, folder, stem);
        var copied = said != null && _state.Lists.CourseFolder(said) != null ? said : cls;
        Publish(entry, copied, cls, folder, old, stem, were);
    });

    /// <summary>A second recording of this lecture names it.</summary>
    void Alternates(LibraryChange change, string folder, string old, string stem)
    {
        foreach (var other in _state.Entries.Where(e => Path.GetDirectoryName(e.Path) == folder && e.Head.AlternateOf == old && e.Stem != old))
        {
            var data = ReadWhole(other.Path);
            data["alternate_of"] = stem;
            change.Rewrite(other.Path, Utf8(data));
            var page = other.Path[..^5] + ".md";
            if (File.Exists(page))
                change.Rewrite(page, Utf8(Files.ReadText(page).Replace($"the clearer one is `{old}.md`", $"the clearer one is `{stem}.md`")));
        }
    }

    public void Move(Lecture lecture, string? toClass) => Edit(lecture, entry =>
    {
        var lists = _state.Lists;
        string? cls = null;
        if (!string.IsNullOrWhiteSpace(toClass))
        {
            cls = _state.Classes.FirstOrDefault(c => LibraryNames.Same(c, toClass.Trim())) ?? Files.SafeName(toClass);
            if (cls.Length == 0) throw new InvalidOperationException("Type a name for the class.");
        }
        var from = Path.GetDirectoryName(entry.Path)!;
        var to = Path.GetFullPath(_paths.Transcripts);
        if (cls != null)
            to = (Directory.Exists(to) ? Directory.EnumerateDirectories(to).FirstOrDefault(d => LibraryNames.Same(Path.GetFileName(d), cls)) : null)
                ?? Path.Combine(to, cls);
        var same = LibraryNames.Same(from, to);
        var oldClass = entry.Lecture.Class;
        if (same && LibraryNames.Same(oldClass ?? "", cls ?? "")) return;

        using var naming = Engine.Naming();
        var old = entry.Stem;
        var files = LectureFiles(entry);
        var recording = RecordingOf(entry);
        NotAtWork(entry, recording is { } r ? [.. files, r.Audio, .. r.Beside] : files);
        var stem = same ? old : FreeStem(to, old, old, files);
        var were = Snapshot(from, old);
        var change = new LibraryChange();
        var audio = recording is { } found ? Refile(change, found.Audio, found.Beside, cls) : null;
        foreach (var path in files)
        {
            var end = LibraryNames.Ending(path, old);
            var target = Path.Combine(to, stem + end);
            if (end == ".json" || end == ".fast.json" && Files.ReadObject(path) != null)
            {
                var data = ReadWhole(path);
                data["class"] = cls;
                if (data.ContainsKey("kind")) data["kind"] = lists.Kind(cls);
                if (data.ContainsKey("unsorted")) data["unsorted"] = false;
                if (audio != null) data["audio"] = audio;
                if (stem != old) Renamed(data, stem, lists);
                var dated = File.GetLastWriteTimeUtc(path);   // the accurate pass takes drafts oldest first
                if (same) change.Rewrite(path, Utf8(data), dated);
                else
                {
                    change.Write(target, Utf8(data), dated);
                    change.Remove(path);
                }
            }
            else if (same) continue;
            else if (stem != old && end.EndsWith(".md", StringComparison.OrdinalIgnoreCase) && File.Exists(path))
                Reword(change, path, target, old, stem);
            else change.Move(path, target);
        }
        if (stem != old) Alternates(change, from, old, stem);
        change.Commit();
        Refer(from, old, to, stem);
        Publish(entry, oldClass, cls, from, old, stem, were, to);
    });

    /// <summary>The recording goes to Processed\class with what belongs to it, where the engine would have put it.
    /// Returns what the JSON now says, or null when the recording stays where it is.</summary>
    string? Refile(LibraryChange change, string audio, List<string> beside, string? cls)
    {
        if (!IsBelow(audio, _paths.Processed)) return null;
        var folder = Path.GetFullPath(cls == null ? _paths.Processed : Path.Combine(_paths.Processed, cls));
        if (LibraryNames.Same(folder, Path.GetDirectoryName(audio)!)) return null;
        var old = Path.GetFileNameWithoutExtension(audio);
        var taken = Directory.Exists(folder)
            ? Directory.EnumerateFileSystemEntries(folder).Select(f => Path.GetFileName(f)!).Select(LibraryNames.Key).ToList() : [];
        var stem = old;
        for (var n = 2; taken.Any(t => t.StartsWith(LibraryNames.Key(stem) + ".", StringComparison.Ordinal)); n++) stem = $"{old} ({n})";
        foreach (var path in beside) change.Move(path, Path.Combine(folder, stem + Path.GetFileName(path)[old.Length..]));
        var target = Path.Combine(folder, stem + Path.GetExtension(audio));
        change.Move(audio, target);
        return Path.GetRelativePath(_paths.Meetings, target).Replace('\\', '/');
    }

    public void Delete(Lecture lecture) => Edit(lecture, entry =>
    {
        var folder = Path.GetDirectoryName(entry.Path)!;
        var all = LectureFiles(entry);
        if (RecordingOf(entry) is { } recording) all.AddRange([recording.Audio, .. recording.Beside]);
        NotAtWork(entry, all);
        var files = all.SelectMany(LibraryChange.Inside).Distinct().ToList();
        // Lectern's own copies in the course folder go along. A corrected one stays: it is somebody's work.
        if (Course(entry, entry.Lecture.Class) is { } course)
            foreach (var (ext, bytes) in Snapshot(folder, entry.Stem))
            {
                var copy = Path.Combine(course, entry.Stem + ext);
                if (File.Exists(copy) && TranscriptReader.Bytes(copy).AsSpan().SequenceEqual(bytes)) files.Add(copy);
            }
        LibraryChange.Probe(files);
        try { _bin.Recycle(files); }
        catch (Exception e) when (e is not InvalidOperationException)
        {
            Log.Write($"could not delete {entry.Stem}: {e.Message}");
            throw new InvalidOperationException("The lecture could not be moved to the Recycle Bin. Close what has its files open and try again.", e);
        }
        foreach (var slides in all.Where(Directory.Exists))
            try
            {
                if (!Directory.EnumerateFiles(slides, "*", SearchOption.AllDirectories).Any()) Directory.Delete(slides, recursive: true);
            }
            catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"left behind: {slides}"); }
        Index(Relative(folder, entry.Stem), null, null);
    });

    // MARK: what else names a lecture

    /// <summary>Its class's course folder, unless another lecture's copies go by the same name there.</summary>
    string? Course(Entry entry, string? cls)
    {
        var course = _state.Lists.CourseFolder(cls);
        if (course == null || !Directory.Exists(course) || LibraryNames.Same(Path.GetFullPath(course), Path.GetFullPath(_paths.Transcripts))
            || IsBelow(Path.GetFullPath(course), _paths.Transcripts)) return null;
        return _state.Entries.Any(o => o.Path != entry.Path && LibraryNames.Same(o.Stem, entry.Stem) && LibraryNames.Same(o.Lecture.Class ?? "", cls ?? ""))
            ? null : course;
    }

    /// <summary>The copies in course folders. One that somebody corrected goes to Replaced, not away. The lecture
    /// itself is changed by now, so a course folder that fails only gets a line in the log.</summary>
    void Publish(Entry entry, string? oldClass, string? newClass, string from, string old, string stem,
        Dictionary<string, byte[]> were, string? to = null)
    {
        try
        {
            var stale = false;
            if (Course(entry, oldClass) is { } before)
                foreach (var ext in PublishExts)
                {
                    var copy = Path.Combine(before, old + ext);
                    if (!File.Exists(copy)) continue;
                    stale = true;
                    if (ext == ".json" || were.TryGetValue(ext, out var bytes) && TranscriptReader.Bytes(copy).AsSpan().SequenceEqual(bytes))
                        File.Delete(copy);
                    else KeepAside(copy, from, old, ext);
                }
            var after = _state.Lists.CourseFolder(newClass);
            var moved = !LibraryNames.Same(oldClass ?? "", newClass ?? "");
            if (after == null || entry.Head.AlternateOf != null || !(stale || moved) || IsBelow(Path.GetFullPath(after), _paths.Transcripts)) return;
            Directory.CreateDirectory(after);
            foreach (var ext in PublishExts)
            {
                var source = Path.Combine(to ?? from, stem + ext);
                if (!File.Exists(source)) continue;
                var copy = Path.Combine(after, stem + ext);
                var bytes = TranscriptReader.Bytes(source);
                if (File.Exists(copy))
                {
                    if (TranscriptReader.Bytes(copy).AsSpan().SequenceEqual(bytes)) continue;
                    KeepAside(copy, to ?? from, stem, ext);
                }
                var change = new LibraryChange();
                change.Write(copy, bytes);
                change.Commit();
            }
        }
        catch (Exception e) when (e is InvalidOperationException || Files.IsBusy(e))
        {
            Log.Write($"could not update the course folder for {stem}: {e.Message}");
        }
    }

    void KeepAside(string copy, string from, string stem, string ext)
    {
        var folder = Path.Combine(_paths.Meetings, "Replaced", Path.GetRelativePath(_paths.Transcripts, from));
        Directory.CreateDirectory(folder);
        var target = Path.Combine(folder, $"{stem} (course folder){ext}");
        for (var n = 2; File.Exists(target); n++) target = Path.Combine(folder, $"{stem} (course folder) ({n}){ext}");
        File.Move(copy, target);
    }

    static void Change(string path, Func<JsonNode?, JsonNode?> change)
    {
        try
        {
            JsonNode? data = null;
            if (File.Exists(path)) data = JsonNode.Parse(Files.ReadText(path));
            if (change(data) is { } changed) Files.WriteWhole(path, changed.ToJsonString(Written) + "\n");
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException or ArgumentException || Files.IsBusy(e))
        {
            Log.Write($"could not update {path}: {e.Message}");
        }
    }

    static string? Said(JsonNode? node, string key) =>
        node is JsonObject o && o[key] is JsonValue v && v.TryGetValue(out string? s) ? s : null;

    /// <summary>renames.json, notices.json, the reference clips, the engine's notes in Caches and index.json.</summary>
    void Refer(string fromFolder, string old, string toFolder, string stem)
    {
        string was = Relative(fromFolder, old), now = Relative(toFolder, stem);
        string oldJson = Path.Combine(fromFolder, old + ".json"), newJson = Path.Combine(toFolder, stem + ".json");
        Change(Path.Combine(_paths.Meetings, "renames.json"), data =>
        {
            if (was == now) return null;
            var names = data as JsonObject ?? [];
            foreach (var key in names.Where(p => p.Value?.ToString().Replace('\\', '/') == was).Select(p => p.Key).ToList()) names[key] = now;
            names[was] = now;
            names.Remove(now);   // back to an old name: that one leads nowhere else now
            return names;
        });

        void Each(string path, string key, string from, string to) => Change(path, data =>
        {
            var found = (data as JsonArray)?.Where(n => Said(n, key)?.Replace('\\', '/') == from).ToList();
            if (found is not { Count: > 0 }) return null;
            foreach (var n in found) n![key] = to;
            return data;
        });
        if (old != stem) Each(Path.Combine(_paths.Meetings, "notices.json"), "lecture", old, stem);
        Each(Path.Combine(_paths.Meetings, "Reference", "clips.json"), "lecture", was, now);

        bool Is(JsonNode? data, string key) => Said(data, key) is { } path && LibraryNames.Same(path, oldJson);
        Change(Path.Combine(_paths.Caches(), "meeting-transcriber.ready"), data =>
        {
            if (!Is(data, "transcript")) return null;
            data!["transcript"] = newJson;
            data["title"] = stem;
            return data;
        });
        var jobs = Path.Combine(_paths.Caches(), "meeting-transcriber-remote");
        if (Directory.Exists(jobs))
            foreach (var job in Directory.EnumerateFiles(jobs, "*.json"))
                Change(job, data =>
                {
                    if (!Is(data, "draft")) return null;
                    data!["draft"] = newJson;
                    return data;
                });
        Index(was, toFolder, stem);
    }

    /// <summary>The one line of this lecture in Transcripts/index.json. stem null: it is gone.</summary>
    void Index(string was, string? folder, string? stem) => Change(Path.Combine(_paths.Transcripts, "index.json"), data =>
    {
        if (data is not JsonObject root || root["lectures"] is not JsonArray rows) return null;
        var row = rows.FirstOrDefault(r => Said(r, "json")?.Replace('\\', '/') == was + ".json") as JsonObject;
        if (row == null) return null;
        var now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        if (stem == null || folder == null) rows.Remove(row);
        else
        {
            var relative = Relative(folder, stem);
            var cls = Said(Files.ReadObject(Path.Combine(folder, stem + ".json")), "class");
            row["stem"] = stem;
            row["class"] = cls;
            row["json"] = relative + ".json";
            foreach (var ext in new[] { "md", "srt" })
                row[ext] = File.Exists(Path.Combine(folder, $"{stem}.{ext}")) ? $"{relative}.{ext}" : null;
            row["unsorted"] = cls == null;
            row["updated"] = now;
        }
        root["updated"] = now;
        return root;
    });
}
