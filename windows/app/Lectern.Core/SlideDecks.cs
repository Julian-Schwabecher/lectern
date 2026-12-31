// The PDF and PowerPoint files of one recording: the folder "lecture.slides" and its list "lecture.slides.json" beside it,
// as app/slides.swift writes them, so that the engine and a Mac find them.
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Lectern.Core;

internal static class SlideDecks
{
    public const long MaxBytes = 15 * 1024 * 1024;

    sealed record Deck(string Name, string Stored);

    public static string ListOf(string anchor) => RecordingFiles.Beside(anchor, ".slides.json");
    public static string FolderOf(string anchor) => RecordingFiles.Beside(anchor, ".slides");

    /// <summary>A name with a path in it could lead anywhere.</summary>
    static bool IsName(string stored) => stored is not ("" or "." or "..") && stored.IndexOfAny(['/', '\\']) < 0 && !Path.IsPathRooted(stored);

    /// <summary>Null for a list that is there and can't be read.</summary>
    static List<Deck>? Read(string anchor)
    {
        var list = ListOf(anchor);
        if (!File.Exists(list)) return [];
        if (Files.ReadObject(list) is not { } root) return null;
        static string Said(JsonNode? item, string key) =>
            item is JsonObject o && o[key] is JsonValue v && v.TryGetValue(out string? s) ? s.Trim() : "";
        return (root["files"] as JsonArray ?? []).Select(item =>
        {
            var (name, stored) = (Said(item, "name"), Said(item, "stored"));
            return new Deck(name.Length > 0 ? name : stored, stored.Length > 0 ? stored : name);
        }).Where(d => d.Stored.Length > 0).ToList();
    }

    public static IReadOnlyList<string> Names(string anchor) => Read(anchor)?.Select(d => d.Name).ToList() ?? [];

    /// <summary>The decks of the list that are there.</summary>
    public static IReadOnlyList<(string Name, string Path)> Attached(string anchor) =>
        Read(anchor)?.Where(d => IsName(d.Stored)).Select(d => (d.Name, Path: Path.Combine(FolderOf(anchor), d.Stored)))
            .Where(d => File.Exists(d.Path)).ToList() ?? [];

    public static void Add(string anchor, IReadOnlyList<string> decks, Action<Action>? commit = null) =>
        Add(anchor, decks.Select(d => (d, Path.GetFileName(d))).ToList(), commit);

    /// <summary>
    /// All of them or none. They are first copied under names that nobody reads, which can take long for a file from a
    /// cloud folder. Only the rest, which is quick, runs inside `commit`.
    /// </summary>
    static void Add(string anchor, IReadOnlyList<(string Source, string Name)> decks, Action<Action>? commit)
    {
        if (decks.Count == 0) throw new InvalidOperationException("No slide decks were added.");
        foreach (var (source, _) in decks)
        {
            var name = Path.GetFileName(source);
            if (Path.GetExtension(source).ToLowerInvariant() is not (".pdf" or ".pptx"))
                throw new InvalidOperationException($"{name} is not a PDF or PowerPoint file.");
            var file = new FileInfo(source);
            if (!file.Exists) throw new InvalidOperationException($"Couldn't read {name}.");
            if (file.Length > MaxBytes) throw new InvalidOperationException($"{name} is larger than 15 MB.");
        }
        var staged = new List<(string Part, string Name)>();
        try
        {
            foreach (var (source, name) in decks)
            {
                var part = Path.Combine(Path.GetDirectoryName(anchor)!, $".deck-{Guid.NewGuid():N}.part");
                staged.Add((part, name));
                try
                {
                    // Not File.Copy: it would take a read-only mark along, and the deck could never be removed.
                    using var from = new FileStream(source, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                    using var to = new FileStream(part, FileMode.CreateNew, FileAccess.Write);
                    from.CopyTo(to);
                    to.Flush(flushToDisk: true);
                }
                catch (Exception e) when (Files.IsBusy(e)) { throw new InvalidOperationException($"Couldn't copy {name}: {e.Message}", e); }
            }
            (commit ?? (work => work()))(() => Place(anchor, staged));
        }
        finally
        {
            foreach (var (part, _) in staged) TryDelete(part);
        }
    }

    static void Place(string anchor, List<(string Part, string Name)> staged)
    {
        var listed = Read(anchor) ?? throw new InvalidOperationException("The list of slides can't be read just now. Try again in a moment.");
        var folder = FolderOf(anchor);
        var made = !Directory.Exists(folder);
        var placed = new List<string>();
        try
        {
            Directory.CreateDirectory(folder);
            foreach (var (part, name) in staged)
            {
                var had = listed.FirstOrDefault(d => string.Equals(d.Name, name, StringComparison.OrdinalIgnoreCase));
                // There already. One that the list has and the folder does not is copied again.
                if (had != null && (!IsName(had.Stored) || File.Exists(Path.Combine(folder, had.Stored)))) continue;
                var stored = had?.Stored ?? Free(name, listed, folder);
                var path = Path.Combine(folder, stored);
                Files.Retry(() => File.Move(part, path));
                placed.Add(path);
                if (had == null) listed.Add(new(name, stored));
            }
            var list = new JsonObject
            {
                ["files"] = new JsonArray([.. listed.Select(d => new JsonObject { ["name"] = d.Name, ["stored"] = d.Stored })]),
            };
            Files.WriteWhole(ListOf(anchor), list.ToJsonString(Files.Json) + "\n");
        }
        catch (Exception e) when (Files.IsBusy(e))
        {
            foreach (var path in placed) TryDelete(path);
            if (made) TryDeleteEmpty(folder);
            throw new InvalidOperationException($"Couldn't add the slides: {e.Message}", e);
        }
    }

    /// <summary>A name Windows takes, that no other deck there has.</summary>
    static string Free(string name, List<Deck> listed, string folder)
    {
        var end = Path.GetExtension(name);
        var stem = LibraryNames.Fit(Files.SafeName(Path.GetFileNameWithoutExtension(name)), 120);
        if (stem.Length == 0) stem = "slides";
        var free = stem + end;
        for (var n = 2; listed.Any(d => string.Equals(d.Stored, free, StringComparison.OrdinalIgnoreCase))
                 || Path.Exists(Path.Combine(folder, free)); n++) free = $"{stem}-{n}{end}";
        return free;
    }

    /// <summary>
    /// Takes the decks of one recording to another name, also to another disk. False when they did not all get there:
    /// they are then still where they were. Never throws, because a recording is being saved around it.
    /// </summary>
    public static bool Move(string from, string to)
    {
        try
        {
            if (!File.Exists(ListOf(from))) return true;
            if (Read(from) == null) return false;
            var decks = Attached(from);
            if (decks.Count > 0) Add(to, decks.Select(d => (d.Path, d.Name)).ToList(), null);
            Discard(from);
            return true;
        }
        catch (Exception e)
        {
            Log.Write($"slides: could not move those of {Path.GetFileName(from)}: {e.Message}");
            return false;
        }
    }

    /// <summary>For Lectern's own work folder only: what is in a lecture goes to the Recycle Bin instead.</summary>
    public static void Discard(string anchor)
    {
        try { if (Directory.Exists(FolderOf(anchor))) Directory.Delete(FolderOf(anchor), recursive: true); }
        catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"slides: left behind: {e.Message}"); }
        try { Files.Retry(() => File.Delete(ListOf(anchor))); }
        catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"slides: left behind: {e.Message}"); }
    }

    static void TryDelete(string path)
    {
        try { File.Delete(path); } catch (Exception e) when (Files.IsBusy(e)) { }
    }

    public static void TryDeleteEmpty(string folder)
    {
        try { if (Directory.Exists(folder) && !Directory.EnumerateFileSystemEntries(folder).Any()) Directory.Delete(folder); }
        catch (Exception e) when (Files.IsBusy(e)) { }
    }
}
