// Another recordings folder was chosen: what still waits in the old one comes along, because no pass looks there any more.
// takeAlong in app/main.swift is the Mac's.
namespace Lectern.Core;

public interface IFolderMoves
{
    /// <summary>What could not be taken along yet, in a sentence, or null.</summary>
    string? Problem { get; }
    event Action? Changed;
}

public sealed partial record Services
{
    public IFolderMoves? FolderMoves { get; init; }
}

/// <summary>
/// Empties the Inbox and Failed of the folders that were in use before. Which those are is kept in a file, so a move goes on
/// after a restart, and when a disk is connected again. Lectures that are transcribed stay where they are.
/// </summary>
public sealed class FolderMoves : IFolderMoves
{
    const string JobEnd = ".lectern-import.json";   // an import of a transcript, with or without sound
    static readonly HashSet<string> Texts = new(StringComparer.OrdinalIgnoreCase)
    { ".docx", ".doc", ".rtf", ".txt", ".md", ".srt", ".vtt", ".sbv", ".json", ".csv" };   // as in import_transfer.py

    readonly LecternPaths _paths;
    readonly Func<string> _now;
    readonly Lock _gate = new();   // held for a whole move, so never asked for by the window
    static readonly Lock ListGate = new();
    /// <summary>Left in this run of Lectern. A recording or an import that had begun can still land there, so they are looked at until it ends.</summary>
    readonly HashSet<string> _fresh = new(StringComparer.OrdinalIgnoreCase);

    public string? Problem { get; private set; }
    public event Action? Changed;
    /// <summary>Tests replace it.</summary>
    internal Action<string, string> MoveFile = (from, to) => File.Move(from, to, overwrite: false);

    /// <summary>`now`: the recordings folder of Settings.</summary>
    public FolderMoves(LecternPaths paths, Func<string> now) => (_paths, _now) = (paths, now);

    static string ListOf(LecternPaths paths) => Path.Combine(paths.Support, "folders-before.json");

    static bool Same(string one, string other) => string.Equals(
        Path.TrimEndingDirectorySeparator(Path.GetFullPath(one)), Path.TrimEndingDirectorySeparator(Path.GetFullPath(other)), StringComparison.OrdinalIgnoreCase);

    public IReadOnlyList<string> Before => Files.ReadJson<List<string>>(ListOf(_paths))?.Where(f => !string.IsNullOrWhiteSpace(f)).ToList() ?? [];

    /// <summary>Notes that `old` is no longer in use. Before the change is saved, or a crash right after it would forget the folder.</summary>
    public static void Leave(LecternPaths paths, string old)
    {
        lock (ListGate)
        {
            var before = Files.ReadJson<List<string>>(ListOf(paths)) ?? [];
            if (!before.Any(f => Same(f, old))) Files.WriteJson(ListOf(paths), before.Append(old).ToList());
        }
    }

    /// <summary>Takes along what can be taken now. Returns how many recordings and imports came. Never throws.</summary>
    public int Run()
    {
        if (!_gate.TryEnter()) return 0;
        try
        {
            var before = Before;
            if (before.Count == 0) { Tell(null); return 0; }
            // A pass that began before the change is still at work in the old folder.
            if (Engine.Held(Path.Combine(_paths.Caches(), Engine.DraftLock)) || Engine.Held(Path.Combine(_paths.Caches(), Engine.NightLock))) return 0;
            var now = _now();
            var came = 0;
            string? problem = null;
            List<string> done = [];
            void Done(string old) { lock (_fresh) if (!_fresh.Contains(old)) done.Add(old); }
            foreach (var old in before)
            {
                if (Same(old, now)) continue;   // in use again, and kept for the next change
                int left;
                try
                {
                    if (!Directory.Exists(old))
                    {
                        // Thrown away, or on a disk that is not connected.
                        if (Directory.Exists(Path.GetPathRoot(Path.GetFullPath(old)))) Done(old);
                        else problem ??= $"Recordings may still wait in {old}, but its disk is not connected.";
                        continue;
                    }
                    (var moved, left) = Take(_paths with { Meetings = old }, _paths with { Meetings = now });
                    came += moved;
                }
                catch (Exception e) when (Files.IsBusy(e) || e is ArgumentException or NotSupportedException)
                {
                    Log.Write($"folder: {old} could not be emptied: {e.Message}");
                    problem ??= $"Lectern can't take along what waits in {old}: {e.Message}";
                    continue;
                }
                if (left > 0) problem ??= left == 1 ? $"1 recording is still in {old}. Lectern keeps trying to take it along." : $"{left} recordings are still in {old}. Lectern keeps trying to take them along.";
                else Done(old);
            }
            // Read again: another change can have been saved meanwhile.
            if (done.Count > 0) lock (ListGate) Files.WriteJson(ListOf(_paths), Before.Where(f => !done.Any(d => Same(d, f))).ToList());
            Tell(problem);
            return came;
        }
        catch (Exception e) { Log.Write($"folder: {e.Message}"); return 0; }   // a timer's exception would end the app
        finally { _gate.Exit(); }
    }

    /// <summary>The settings changed: whatever is in the list now was in use in this run.</summary>
    public void Note()
    {
        lock (_fresh) _fresh.UnionWith(Before);
    }

    void Tell(string? problem)
    {
        if (Problem == problem) return;
        Problem = problem;
        Changed?.Invoke();
    }

    // MARK: one folder

    (int Moved, int Left) Take(LecternPaths old, LecternPaths now)
    {
        // Each with the recordings in it. Failed too: what is there is not transcribed, and Activity only lists the folder in use.
        List<(string From, string To)> folders = [(old.Inbox, now.Inbox), (old.Failed, now.Failed)];
        folders.AddRange(Folders(old.Inbox).Where(f => !IsSlides(f)).Select(f => (f, Path.Combine(now.Inbox, Path.GetFileName(f)))));
        if (folders.All(f => Waiting(f.From) == 0)) return (0, 0);
        TakeWordLists(old, now);
        var moved = 0;
        foreach (var (from, to) in folders) moved += Empty(from, to, old, now);
        return (moved, folders.Sum(f => Waiting(f.From)));
    }

    static bool IsSlides(string folder) => folder.EndsWith(".slides", StringComparison.OrdinalIgnoreCase);
    static bool IsHidden(string path) => Path.GetFileName(path).StartsWith('.');
    static bool IsSound(string file) => Engine.IsRecording(file);
    static bool IsJob(string file) => file.EndsWith(JobEnd, StringComparison.OrdinalIgnoreCase);
    static List<string> Folders(string folder) => Directory.Exists(folder) ? [.. Directory.GetDirectories(folder).Where(f => !IsHidden(f))] : [];
    static List<string> FilesOf(string folder) => Directory.Exists(folder) ? [.. Directory.GetFiles(folder).Where(f => !IsHidden(f))] : [];
    static int Waiting(string folder) => FilesOf(folder).Count(f => IsSound(f) || IsJob(f));

    int Empty(string from, string to, LecternPaths old, LecternPaths now)
    {
        var files = FilesOf(from);
        if (!files.Any(f => IsSound(f) || IsJob(f))) return 0;
        Directory.CreateDirectory(to);
        foreach (var part in Directory.GetFiles(to, ".lectern-move-*")) TryDelete(part);   // of a copy that was cut off

        var all = files.Concat(Folders(from).Where(IsSlides)).ToList();
        // The longest name first, so that what is beside "Calculus.2.m4a" is not taken for what is beside "Calculus.m4a".
        var stems = files.Where(IsSound).Select(f => Path.GetFileNameWithoutExtension(f)).Distinct(StringComparer.OrdinalIgnoreCase).OrderByDescending(s => s.Length).ToList();
        var groups = stems.ToDictionary(s => s, _ => new List<string>(), StringComparer.OrdinalIgnoreCase);
        List<string> loose = [];
        foreach (var file in all)
            if (stems.FirstOrDefault(s => Path.GetFileName(file).StartsWith(s + ".", StringComparison.OrdinalIgnoreCase)) is { } stem) groups[stem].Add(file);
            else loose.Add(file);

        // The texts of imports can have any name, so they are there before the job that reads them.
        var ready = true;
        foreach (var text in loose.Where(f => !IsJob(f) && Texts.Contains(Path.GetExtension(f)))) ready &= Move(text, Path.Combine(to, Path.GetFileName(text)));
        var moved = 0;
        foreach (var (stem, group) in groups)
        {
            if (!ready && group.Any(IsJob)) continue;
            if (MoveGroup(stem, group, from, to, old, now)) moved++;
        }
        if (ready) moved += loose.Where(IsJob).Count(job => Move(job, Path.Combine(to, Path.GetFileName(job))));
        return moved;
    }

    /// <summary>A recording with its marks, class, slides and the sign that it is whole. The sound goes last, as a pass can take it as soon as it is there.</summary>
    bool MoveGroup(string stem, List<string> group, string from, string to, LecternPaths old, LecternPaths now)
    {
        var sounds = group.Where(IsSound).ToList();
        // Lectern ended between a copy and the end of the move.
        foreach (var sound in sounds.ToList())
            if (Path.Combine(to, Path.GetFileName(sound)) is var there && File.Exists(there) && SameContent(sound, there) && TryDelete(sound)) sounds.Remove(sound);
        var beside = group.Where(f => !IsSound(f)).OrderBy(f => f.EndsWith(OriginFile.Ending, StringComparison.OrdinalIgnoreCase) ? 1 : 0).ToList();
        var name = stem;
        if (sounds.Count > 0)
            for (var n = 2; IsTaken(to, name, beside); n++)
            {
                if (beside.Any(IsJob)) return false;   // it names its files
                name = $"{stem} ({n})";
            }
        string Target(string file) => Path.Combine(to, name + Path.GetFileName(file)[stem.Length..]);

        TakeWordList(RecordingFiles.Beside(Path.Combine(from, stem + ".x"), SlotFile.Ending), old, now);
        List<string> went = [];
        var whole = true;
        foreach (var file in beside)
        {
            // One that is there is from a move that was cut off.
            if (Path.Exists(Target(file))) continue;
            if (Move(file, Target(file))) went.Add(file); else { whole = false; break; }
        }
        if (whole) foreach (var sound in sounds) if (!Move(sound, Target(sound))) { whole = false; break; }
        if (whole) return true;
        // No room, or another program has it open: it keeps its marks, class and slides, and all of it waits for the next time.
        if (sounds.Any(s => File.Exists(Target(s)))) return false;
        foreach (var file in went) Move(Target(file), file);
        return false;
    }

    /// <summary>A recording has this name there, or one from an iPhone or iPad is on its way to it.</summary>
    static bool IsTaken(string folder, string stem, List<string> beside) =>
        FilesOf(folder).Any(f => IsSound(f) && Path.GetFileNameWithoutExtension(f).Equals(stem, StringComparison.OrdinalIgnoreCase))
        || File.Exists(Path.Combine(folder, stem + OriginFile.Ending)) && beside.Any(f => f.EndsWith(OriginFile.Ending, StringComparison.OrdinalIgnoreCase));

    /// <summary>A file or a folder, also to another disk. There it only gets its name when all of it has arrived.</summary>
    bool Move(string from, string to)
    {
        try
        {
            // Lectern ended after the copy, or it is another file with this name.
            if (Path.Exists(to)) return File.Exists(from) && SameContent(from, to) && TryDelete(from);
            if (OnOneDisk(from, to))
            {
                if (Directory.Exists(from)) Directory.Move(from, to); else Files.Retry(() => MoveFile(from, to));
                return true;
            }
            var part = Path.Combine(Path.GetDirectoryName(to)!, ".lectern-move-" + Path.GetFileName(to));
            try
            {
                if (Directory.Exists(from))
                {
                    if (Directory.Exists(part)) Directory.Delete(part, recursive: true);
                    Directory.CreateDirectory(part);
                    foreach (var file in Directory.GetFiles(from)) Copy(file, Path.Combine(part, Path.GetFileName(file)));
                    Directory.Move(part, to);
                    Directory.Delete(from, recursive: true);
                }
                else
                {
                    Copy(from, part);
                    Files.Retry(() => MoveFile(part, to));
                    Files.Retry(() => File.Delete(from));
                }
                return true;
            }
            catch { if (File.Exists(part)) TryDelete(part); throw; }
        }
        catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"folder: {Path.GetFileName(from)} could not be taken along: {e.Message}"); return false; }
    }

    /// <summary>Tests replace it. A folder in the path can be another disk, and then the move says so.</summary>
    internal Func<string, string, bool> OnOneDisk = (from, to) =>
        string.Equals(Path.GetPathRoot(Path.GetFullPath(from)), Path.GetPathRoot(Path.GetFullPath(to)), StringComparison.OrdinalIgnoreCase);

    static void Copy(string from, string to)
    {
        // Nobody may write to it meanwhile: one that still arrives waits for the next time.
        using (var source = new FileStream(from, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete))
        using (var copy = new FileStream(to, FileMode.Create, FileAccess.Write, FileShare.None))
        {
            source.CopyTo(copy);
            copy.Flush(flushToDisk: true);
        }
        File.SetLastWriteTimeUtc(to, File.GetLastWriteTimeUtc(from));   // the name of a recording can come from it
    }

    static bool SameContent(string one, string other)
    {
        try
        {
            using var a = new FileStream(one, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var b = new FileStream(other, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            if (a.Length != b.Length || a.Length == 0) return false;
            var (x, y) = (new byte[1 << 16], new byte[1 << 16]);
            while (a.ReadAtLeast(x, x.Length, throwOnEndOfStream: false) is var n and > 0)
                if (b.ReadAtLeast(y.AsSpan(0, n), n, throwOnEndOfStream: false) != n || !x.AsSpan(0, n).SequenceEqual(y.AsSpan(0, n))) return false;
            return true;
        }
        catch (Exception e) when (Files.IsBusy(e)) { return false; }
    }

    static bool TryDelete(string file)
    {
        try { Files.Retry(() => File.Delete(file)); return true; } catch (Exception e) when (Files.IsBusy(e)) { return false; }
    }

    // MARK: word lists

    /// <summary>A folder without word lists gets copies of the old one's, so classes keep their names.</summary>
    static void TakeWordLists(LecternPaths old, LecternPaths now)
    {
        static List<string> Lists(string folder) => [.. FilesOf(folder).Where(f => Path.GetExtension(f).Equals(".txt", StringComparison.OrdinalIgnoreCase))];
        if (Lists(now.Vocab).Count > 0) return;
        foreach (var list in Lists(old.Vocab)) CopyList(list, now);
    }

    /// <summary>The list of the class a recording is for, where the new folder has lists but none of that class. Without it the
    /// transcript would be in no class.</summary>
    static void TakeWordList(string slot, LecternPaths old, LecternPaths now)
    {
        static string? Said(System.Text.Json.Nodes.JsonObject o, string key) => o[key] is System.Text.Json.Nodes.JsonValue v && v.TryGetValue(out string? s) ? s : null;
        if (!File.Exists(slot) || Files.ReadObject(slot) is not { } said || Said(said, SlotFile.Key.Class) is not { Length: > 0 } cls || Files.SafeName(cls) != cls) return;
        var lists = new WordLists(now);
        if (lists.IsClassFolderName(cls) || Said(said, SlotFile.Key.Course) is { Length: > 0 } course && lists.IsClassFolderName(course)) return;
        if (FilesOf(old.Vocab).FirstOrDefault(f => WordLists.Fold(Path.GetFileName(f)) == WordLists.Fold(cls + ".txt")) is { } list) CopyList(list, now);
    }

    static void CopyList(string list, LecternPaths now)
    {
        try
        {
            var to = Path.Combine(now.Vocab, Path.GetFileName(list));
            if (!File.Exists(to)) Files.WriteWhole(to, File.ReadAllBytes(list));
        }
        catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"folder: {Path.GetFileName(list)} could not be copied: {e.Message}"); }
    }
}
