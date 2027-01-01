// The lectures of the Meetings folder, as the window lists, reads and searches them. The engine, a sync program and
// the user all change that folder while this runs, so what is in memory is only ever brought up to date by looking
// again: at once when Windows says that something changed, and every minute in case it did not say.
using System.Collections.Concurrent;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;

[assembly: InternalsVisibleTo("Lectern.Tests")]

namespace Lectern.Core;

public sealed partial class Library : ILibrary, IDisposable
{
    /// <summary>One transcript file as it was last read. Kept from scan to scan until the file changes.</summary>
    sealed class Content(string path, (DateTime, long, DateTime) stamp, TranscriptHead head)
    {
        public string Path { get; } = path;
        public (DateTime, long, DateTime) Stamp { get; } = stamp;
        public TranscriptHead Head { get; } = head;
        public volatile TranscriptSearch? Search;
        /// <summary>Read it again, whatever its stamp says.</summary>
        public volatile bool Stale;
        /// <summary>Another one each time the file is read, so that a read is a change.</summary>
        public long Read { get; } = Interlocked.Increment(ref _reads);
    }

    static long _reads;

    sealed record Entry(Content Content, Lecture Lecture, string Stem, string FoldedTitle, Heading Heading, DateTime Notes)
    {
        public string Path => Content.Path;
        public TranscriptHead Head => Content.Head;
    }

    sealed record State(IReadOnlyList<Entry> Entries, IReadOnlyList<Lecture> Lectures, IReadOnlyList<string> Classes, ClassLists Lists, string Signature);

    static readonly TimeSpan Settle = TimeSpan.FromMilliseconds(500), Slow = TimeSpan.FromMinutes(1);
    static readonly string[] Sidecars = [".fast.json", ".marks.json", ".slot.json", ".capture.json", ".draft.json", ".slides.json", ".lectern-import.json"];

    readonly LecternPaths _paths;
    string Heads => Path.Combine(_paths.Caches(), "lectern-heads.json");
    readonly IRecycleBin _bin;
    readonly IChildProcesses? _children;
    internal readonly LibraryEngine Engine;
    readonly Lock _gate = new(), _watching = new(), _nudging = new();
    readonly CancellationTokenSource _closed = new();
    readonly Timer _soon, _slow;
    FileSystemWatcher? _watcher;
    volatile State _state = new([], [], [], new ClassLists(), "");
    volatile bool _broken;
    long _since;
    int _retries, _warming;

    public Library(LecternPaths paths, IRecycleBin bin, IChildProcesses? children = null)
    {
        (_paths, _bin, _children) = (paths, bin, children);
        Engine = new(paths);
        _soon = new(_ => Look(rewatch: _broken));
        _slow = new(_ => Look(rewatch: true));
        Ready = Task.Run(() =>
        {
            TranscriptReader.Recall(Heads);
            Look(rewatch: true);
            try { _slow.Change(Slow, Slow); }
            catch (ObjectDisposedException) { }
        });
    }

    /// <summary>Done when the first scan is.</summary>
    public Task Ready { get; }

    /// <summary>Looks at the folder now: after a recording or a job, without waiting to be told.</summary>
    public Task RefreshAsync() => Task.Run(() => Look(rewatch: false));

    public IReadOnlyList<Lecture> Lectures => _state.Lectures;
    public IReadOnlyList<string> Classes => _state.Classes;
    public event Action? Changed;

    public void Dispose()
    {
        _closed.Cancel();
        _soon.Dispose();
        _slow.Dispose();
        lock (_watching)
        {
            _watcher?.Dispose();
            _watcher = null;
        }
    }

    // MARK: watching

    void Look(bool rewatch)
    {
        if (_closed.IsCancellationRequested) return;
        try
        {
            lock (_nudging) _since = 0;
            if (rewatch) Watch();
            bool changed;
            lock (_gate) changed = Scan();
            if (changed) Raise();
            TranscriptReader.Keep(Heads, _state.Entries.Select(e => e.Path));
            Warm();
        }
        catch (Exception e) { Log.Write($"library: {e}"); }   // a timer's thread must not take the app with it
    }

    void Raise()
    {
        try { Changed?.Invoke(); }
        catch (Exception e) { Log.Write($"library: {e}"); }
    }

    /// <summary>Made anew every minute as well: a network or sync folder stops telling without saying so, and a folder
    /// that went away and came back is another one to Windows.</summary>
    void Watch()
    {
        lock (_watching)
        {
            _watcher?.Dispose();
            _watcher = null;
            _broken = false;
            if (_closed.IsCancellationRequested || !Directory.Exists(_paths.Meetings)) return;
            try
            {
                var watcher = new FileSystemWatcher(_paths.Meetings)
                {
                    IncludeSubdirectories = true,
                    InternalBufferSize = 64 * 1024,
                    NotifyFilter = NotifyFilters.FileName | NotifyFilters.DirectoryName | NotifyFilters.LastWrite | NotifyFilters.Size,
                };
                FileSystemEventHandler told = (_, e) => Nudge(e.Name);
                watcher.Changed += told;
                watcher.Created += told;
                watcher.Deleted += told;
                watcher.Renamed += (_, e) => Nudge(e.Name);
                watcher.Error += (_, e) =>
                {
                    Log.Write($"library: watching the folder failed: {e.GetException().Message}");
                    _broken = true;
                    Nudge(null);
                };
                watcher.EnableRaisingEvents = true;
                _watcher = watcher;
            }
            catch (Exception e) when (e is ArgumentException || Files.IsBusy(e)) { Log.Write($"library: cannot watch {_paths.Meetings}: {e.Message}"); }
        }
    }

    /// <summary>Looks shortly after the last change, but does not wait for ever for a folder that never rests.</summary>
    void Nudge(string? name)
    {
        if (name != null && name.EndsWith(".part", StringComparison.OrdinalIgnoreCase)) return;
        lock (_nudging)
        {
            if (_since == 0) _since = Environment.TickCount64;
            try { _soon.Change(Environment.TickCount64 - _since > 3000 ? TimeSpan.Zero : Settle, Timeout.InfiniteTimeSpan); }
            catch (ObjectDisposedException) { }
        }
    }

    // MARK: scanning

    static bool IsTranscriptName(string name) =>
        name.EndsWith(".json", StringComparison.OrdinalIgnoreCase) && !name.StartsWith('.')
        && !Sidecars.Any(s => name.EndsWith(s, StringComparison.OrdinalIgnoreCase))
        && !name.Equals("index.json", StringComparison.OrdinalIgnoreCase)
        && !name.Contains(".sync-conflict-", StringComparison.OrdinalIgnoreCase)
        && !name.Contains("conflicted copy", StringComparison.OrdinalIgnoreCase);

    static bool IsHiddenFolder(string name) => name.StartsWith('.') || name.EndsWith(".slides", StringComparison.OrdinalIgnoreCase);

    static List<(FileInfo File, string[] Folders)> Walk(string root)
    {
        var found = new List<(FileInfo, string[])>();
        var all = new EnumerationOptions { IgnoreInaccessible = true, AttributesToSkip = 0 };
        var left = new Stack<(DirectoryInfo, string[])>();
        left.Push((new DirectoryInfo(root), []));
        while (left.TryPop(out var next))
        {
            var (folder, folders) = next;
            foreach (var item in folder.EnumerateFileSystemInfos("*", all))
            {
                if (item is DirectoryInfo sub)
                {
                    // Not for ever: a junction can lead back up.
                    if (!IsHiddenFolder(sub.Name) && folders.Length < 4) left.Push((sub, [.. folders, sub.Name]));
                }
                else if (IsTranscriptName(item.Name)) found.Add(((FileInfo)item, folders));
            }
        }
        return found;
    }

    /// <summary>Under _gate. True when something that shows has changed.</summary>
    bool Scan()
    {
        var before = _state;
        var lists = ClassLists.Read(_paths.Vocab);
        List<(FileInfo File, string[] Folders)> files = [];
        List<string> folders = [];
        try
        {
            if (Directory.Exists(_paths.Transcripts))
            {
                files = Walk(_paths.Transcripts);
                folders = Directory.EnumerateDirectories(_paths.Transcripts).Select(d => Path.GetFileName(d)).Where(n => !IsHiddenFolder(n)).ToList();
            }
        }
        catch (Exception e) when (Files.IsBusy(e)) { return false; }   // what was there stays until it can be listed

        var known = before.Entries.ToDictionary(e => e.Path, e => e.Content);
        var read = new ConcurrentBag<(Content Content, FileInfo File, string[] Folders)>();
        var again = false;
        Parallel.ForEach(files, new ParallelOptions { MaxDegreeOfParallelism = Math.Max(1, Environment.ProcessorCount / 2) }, found =>
        {
            var (file, parts) = found;
            var had = known.GetValueOrDefault(file.FullName);
            try
            {
                var stamp = TranscriptReader.Stamp(file);
                if (had is { Stale: false } && had.Stamp == stamp) read.Add((had, file, parts));
                else if (TranscriptReader.Head(file, again: had is { Stale: true }) is { IsTranscript: true } head)
                    read.Add((new(file.FullName, stamp, head), file, parts));
            }
            catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException) { }
            catch (Exception e) when (e is JsonException or InvalidOperationException || Files.IsBusy(e))
            {
                // Half written: the last whole version stands in for it, and it is read again soon.
                again = true;
                if (had != null) read.Add((had, file, parts));
            }
        });
        if (!again) _retries = 0;
        else if (_retries++ < 5)
        {
            try { _soon.Change(TimeSpan.FromSeconds(2), Timeout.InfiniteTimeSpan); }
            catch (ObjectDisposedException) { }
        }

        var processed = new Lazy<ILookup<string, string>>(() => Recordings(_paths.Processed));
        var entries = new List<Entry>();
        var ids = new Dictionary<string, List<(string Folder, string Stem)>>();
        // Shortest name first, so that a sync program's copy ("name 2", "name-PC") comes after what it copies.
        foreach (var (content, file, parts) in read.OrderBy(r => r.File.Name.Length).ThenBy(r => r.File.FullName, StringComparer.Ordinal))
        {
            var stem = file.Name[..^5];
            var head = content.Head;
            var relative = string.Join('/', [.. parts, stem]);
            var id = head.Id ?? relative;
            if (head.Id != null)
            {
                if (!ids.TryGetValue(head.Id, out var others)) ids[head.Id] = others = [];
                if (others.Any(o => o.Folder == file.DirectoryName && stem.StartsWith(o.Stem, StringComparison.OrdinalIgnoreCase))) continue;
                if (others.Count > 0) id = $"{head.Id}|{relative}";
                others.Add((file.DirectoryName!, stem));
            }
            var cls = LibraryNames.ClassOf(parts, head.Class, lists);
            var started = LibraryNames.StartedAt(stem, cls, lists);
            if (started is { TimeOfDay.Ticks: 0 })   // the name has the day alone
                started = new[] { head.ScheduledStart, head.StartedAt }.Select(s => Stated(s, started.Value)).FirstOrDefault(s => s != null) ?? started;
            var title = LibraryNames.Nfc(LibraryNames.Title(stem, cls, lists));
            var lecture = new Lecture(id, title, cls, started, TimeSpan.FromSeconds(head.Duration),
                head.IsFinal ? LectureState.Final : LectureState.Draft, content.Path, Audio(head, cls, processed))
            {
                Second = head.AlternateOf != null, Imported = head.Engine == "import", Quality = head.Quality,
            };
            var notes = new FileInfo(Notes(content.Path));
            entries.Add(new(content, lecture, stem, TranscriptSearch.Fold(title), Heading.Of(lecture), notes.Exists ? notes.LastWriteTimeUtc : default));
        }
        entries = [.. entries.OrderByDescending(e => e.Lecture.StartedAt ?? DateTime.MinValue)
            .ThenByDescending(e => e.Stem, StringComparer.OrdinalIgnoreCase).ThenBy(e => e.Path, StringComparer.Ordinal)];

        var classes = folders.Concat(lists.Classes).Select(LibraryNames.Nfc)
            .DistinctBy(LibraryNames.Key).Order(StringComparer.CurrentCultureIgnoreCase).ToList();
        var signature = string.Join('\n', entries.Select(e =>
            $"{e.Lecture} {e.Content.Read} {e.Notes.Ticks}").Concat(classes));
        var changed = signature != before.Signature;
        _state = new(entries, changed ? entries.Select(e => e.Lecture).ToList() : before.Lectures, classes, lists, signature);
        return changed;
    }

    static DateTime? Stated(string? text, DateTime day) =>
        text is { Length: >= 16 } && DateTime.TryParse(text[..16], System.Globalization.CultureInfo.InvariantCulture, out var at)
        && at.Date == day && at.TimeOfDay > TimeSpan.Zero ? at : null;

    static string Notes(string json) => json[..^5] + ".notes.md";

    // MARK: recordings

    /// <summary>What is a recording: AUDIO_EXTS in transcribe_meetings.py.</summary>
    public static readonly IReadOnlySet<string> RecordingExts = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
    {
        ".m4a", ".mp3", ".wav", ".caf", ".aac", ".aiff", ".aif", ".flac", ".ogg",
        ".opus", ".webm", ".mp4", ".mov", ".3gp", ".amr", ".wma", ".mka", ".qta",
    };

    static ILookup<string, string> Recordings(string folder)
    {
        try
        {
            if (Directory.Exists(folder))
                return Directory.EnumerateFiles(folder, "*", new EnumerationOptions { RecurseSubdirectories = true })
                    .Where(f => RecordingExts.Contains(Path.GetExtension(f))).ToLookup(f => LibraryNames.Key(Path.GetFileName(f)));
        }
        catch (Exception e) when (Files.IsBusy(e)) { }
        return Array.Empty<string>().ToLookup(f => f);
    }

    /// <summary>Where the JSON says the recording is: below Meetings with "/" (from either system), or a full path.</summary>
    string? Stored(string audio)
    {
        try
        {
            if (Path.IsPathFullyQualified(audio)) return Path.GetFullPath(audio);
            if (Path.IsPathRooted(audio)) return null;   // "/Users/…" of a Mac is nowhere on this PC
            return Path.GetFullPath(Path.Combine([_paths.Meetings, .. audio.Split('/', '\\')]));
        }
        catch (ArgumentException) { return null; }
    }

    /// <summary>There, or a file of the same name in Processed when it was moved.</summary>
    string? Audio(TranscriptHead head, string? cls, Lazy<ILookup<string, string>> processed)
    {
        if (head.Audio is not { } said) return null;
        if (Stored(said) is { } path && File.Exists(path)) return path;
        foreach (var name in new[] { said.Split('/', '\\')[^1], head.Source })
        {
            if (name == null) continue;
            var found = processed.Value[LibraryNames.Key(name)].Order(StringComparer.Ordinal).ToList();
            if (found.Count > 0)
                return found.FirstOrDefault(f => cls != null && LibraryNames.Same(Path.GetFileName(Path.GetDirectoryName(f))!, cls)) ?? found[0];
        }
        return null;
    }

    // MARK: reading

    /// <summary>By its id, which stays through renames. Another lecture that has its old path now is not it, unless
    /// the id was only that path, as for a transcript from before there were ids.</summary>
    Entry? Find(Lecture lecture) =>
        _state.Entries.FirstOrDefault(e => e.Path == lecture.JsonPath && e.Lecture.Id == lecture.Id)
        ?? _state.Entries.FirstOrDefault(e => e.Lecture.Id == lecture.Id)
        ?? _state.Entries.FirstOrDefault(e => e.Path == lecture.JsonPath && lecture.Id.EndsWith(e.Stem, StringComparison.Ordinal));

    public Transcript Open(Lecture lecture)
    {
        var entry = Find(lecture);
        var path = entry?.Path ?? lecture.JsonPath;
        for (var tries = 1; ; tries++)
        {
            try
            {
                var read = TranscriptReader.Reading(path, bytes => TranscriptReader.Body(bytes, entry?.Lecture ?? lecture));
                string? notes = null;
                try { if (File.Exists(Notes(path))) notes = Files.ReadText(Notes(path)); }
                catch (Exception e) when (Files.IsBusy(e)) { }
                return read with { NotesMarkdown = notes, Decks = SlideDecks.Names(entry != null ? Anchor(entry) : lecture.AudioPath ?? path) };
            }
            catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException)
            {
                throw new InvalidOperationException("This lecture is no longer there.", e);
            }
            catch (Exception e) when (e is JsonException || Files.IsBusy(e))
            {
                if (tries == 5) throw new InvalidOperationException("This lecture can't be read just now. Try again in a moment.", e);
                Thread.Sleep(100 * tries);
            }
        }
    }

    // MARK: search

    /// <summary>What else a lecture is found by, folded: its class, its day and time, and that it is a second recording.
    /// The words stand between spaces.</summary>
    readonly record struct Heading(string Names, string Date)
    {
        public static Heading Of(Lecture lecture)
        {
            var date = "";
            if (lecture.StartedAt is { } at)
            {
                var english = System.Globalization.CultureInfo.InvariantCulture;
                date = at.ToString("dddd MMMM d yyyy yyyy-MM-dd", english) + (at.TimeOfDay > TimeSpan.Zero ? at.ToString(" HH:mm", english) : "");
            }
            var names = lecture.Class + (lecture.Second ? " second recording" : "");
            return new($" {TranscriptSearch.Fold(names)} ", $" {TranscriptSearch.Fold(date)} ");
        }

        /// <summary>By the beginning of a word, so that "phys" and "dec" do. A bare number of the date has to be all
        /// of one: "1" is not to find every lecture of the afternoon.</summary>
        public bool Has(string term) =>
            Names.Contains(" " + term, StringComparison.Ordinal)
            || Date.Contains(term.All(char.IsAsciiDigit) ? $" {term} " : " " + term, StringComparison.Ordinal);
    }

    static void Load(Content content)
    {
        if (content.Search != null) return;
        try { content.Search = TranscriptReader.Reading(content.Path, TranscriptSearch.Read); }
        catch (Exception e) when (e is JsonException or InvalidOperationException || Files.IsBusy(e)) { }   // read at the next search
    }

    /// <summary>Reads the texts ahead of the first search, one after the other so that nobody notices.</summary>
    void Warm()
    {
        if (Interlocked.Exchange(ref _warming, 1) == 1) return;
        Task.Run(() =>
        {
            try
            {
                foreach (var entry in _state.Entries)
                {
                    if (_closed.IsCancellationRequested) return;
                    Load(entry.Content);
                }
            }
            catch (Exception e) { Log.Write($"library: {e}"); }
            finally { Volatile.Write(ref _warming, 0); }
        });
    }

    /// <summary>inClass "" is the unsorted ones.</summary>
    public IReadOnlyList<SearchHit> Search(string query, string? inClass = null, CancellationToken stop = default)
    {
        var terms = TranscriptSearch.Terms(query);
        if (terms.Count == 0) return [];
        var bytes = terms.Select(Encoding.UTF8.GetBytes).ToList();
        Ready.Wait(stop);
        var entries = _state.Entries.Where(e => inClass == null || LibraryNames.Same(e.Lecture.Class ?? "", inClass)).ToList();
        var unread = entries.Where(e => e.Content.Search == null).ToList();
        if (unread.Count > 0)
            Parallel.ForEach(unread, new ParallelOptions { CancellationToken = stop, MaxDegreeOfParallelism = Math.Max(1, Environment.ProcessorCount / 2) },
                e => Load(e.Content));

        var hits = new List<SearchHit>();
        foreach (var entry in entries)
        {
            stop.ThrowIfCancellationRequested();
            var text = entry.Content.Search;
            var all = true;
            for (var i = 0; all && i < terms.Count; i++)
                all = entry.FoldedTitle.Contains(terms[i], StringComparison.Ordinal) || entry.Heading.Has(terms[i]) || text?.Has(bytes[i]) == true;
            if (!all) continue;
            var before = hits.Count;
            if (terms.Any(t => entry.FoldedTitle.Contains(t, StringComparison.Ordinal))) hits.Add(new(entry.Lecture, null, entry.Lecture.Title));
            if (text != null) hits.AddRange(text.Hits(terms, bytes).Select(h => new SearchHit(entry.Lecture, h.Time, h.Snippet)));
            if (hits.Count == before) hits.Add(new(entry.Lecture, null, entry.Lecture.Title));   // found by its heading alone
        }
        return hits;
    }
}
