// Recordings are copied into the Inbox here. Other apps' exports are paired up by the engine's importer, as the
// Mac's transfer assistant does it: into a folder of their own first, so that the class can be chosen.
using System.Diagnostics;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Lectern.Core;

public sealed partial class Library
{
    /// <summary>What another app exports: transcripts, and zips of them.</summary>
    public static readonly IReadOnlySet<string> ExportExts = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
    {
        ".docx", ".doc", ".rtf", ".txt", ".md", ".srt", ".vtt", ".sbv", ".json", ".csv", ".zip",   // import_transfer.py
    };

    /// <summary>Tests replace these.</summary>
    internal Func<string, long?> FreeBytes = folder =>
    {
        try { return new DriveInfo(OperatingSystem.IsWindows() ? Path.GetPathRoot(folder)! : folder).AvailableFreeSpace; }
        catch (Exception e) when (e is ArgumentException || Files.IsBusy(e)) { return null; }   // a network folder may not say
    };
    internal Func<IReadOnlyList<string>, string, string>? RunImporter;

    /// <summary>Something new is in the Inbox: a draft pass can start.</summary>
    public event Action? Imported;

    public Task ImportAsync(IReadOnlyList<string> files, string? toClass) => Task.Run(() =>
    {
        var landed = 0;
        try { Import(files, toClass, ref landed); }
        finally
        {
            // Also when some of the files could not be taken: the others are there.
            if (landed > 0) Arrived();
        }
    });

    void Arrived()
    {
        try { Imported?.Invoke(); }
        catch (Exception e) { Log.Write($"library: {e}"); }
    }

    /// <summary>The engine takes a folder in the Inbox for the class of what is in it.</summary>
    string InboxFor(string? toClass)
    {
        var cls = string.IsNullOrWhiteSpace(toClass) ? null
            : _state.Classes.FirstOrDefault(c => LibraryNames.Same(c, toClass.Trim())) ?? Files.SafeName(toClass);
        return string.IsNullOrEmpty(cls) ? _paths.Inbox : Path.Combine(_paths.Inbox, cls);
    }

    void MakeRoom(string inbox, IEnumerable<string> paths)
    {
        var need = paths.SelectMany(LibraryChange.Inside).Sum(f => new FileInfo(f).Length);
        try { Directory.CreateDirectory(inbox); }
        catch (Exception e) when (Files.IsBusy(e))
        {
            throw new InvalidOperationException("The recordings folder can't be reached. Is its disk connected?", e);
        }
        if (FreeBytes(inbox) is { } free && free < need + 200_000_000)
            throw new InvalidOperationException("There is not enough room on this disk for these files.");
    }

    bool HasImporter => RunImporter != null || HasEngine;

    void Import(IReadOnlyList<string> files, string? toClass, ref int landed)
    {
        var inbox = InboxFor(toClass);
        List<string> recordings = [], exports = [], problems = [];
        foreach (var file in files)
        {
            if (Directory.Exists(file)) exports.Add(file);
            else if (!File.Exists(file)) problems.Add($"{Path.GetFileName(file)} is no longer there.");
            else if (RecordingExts.Contains(Path.GetExtension(file))) recordings.Add(file);
            else if (ExportExts.Contains(Path.GetExtension(file))) exports.Add(file);
            else problems.Add($"Lectern can't import {Path.GetFileName(file)}: it is no recording and no transcript.");
        }

        var all = recordings.Concat(exports).ToList();
        if (all.Count > 0) MakeRoom(inbox, all);

        if (exports.Count > 0 && !HasImporter)
        {
            problems.AddRange(exports.Select(e => $"Lectern's engine is not installed, so it can't read {Path.GetFileName(e)}."));
            exports = [];
        }
        // With an export in the lot, the recordings go to the importer too: it pairs them with their texts.
        if (exports.Count > 0) ImportExports([.. recordings, .. exports], inbox, problems, ref landed);
        else
            foreach (var recording in recordings)
            {
                try
                {
                    Copy(recording, inbox);
                    landed++;
                }
                catch (Exception e) when (Files.IsBusy(e))
                {
                    Log.Write($"could not import {recording}: {e.Message}");
                    problems.Add($"{Path.GetFileName(recording)} could not be copied into the Inbox.");
                }
            }
        if (problems.Count > 0) throw new InvalidOperationException(string.Join(" ", problems));
    }

    static HashSet<string> Names(string folder) =>
        Directory.EnumerateFileSystemEntries(folder).Select(f => LibraryNames.Key(Path.GetFileName(f))).ToHashSet();

    /// <summary>Under a hidden name until it is whole, then in one step: the engine takes what it sees.</summary>
    static void Copy(string source, string folder, string? called = null, Action<string>? beside = null)
    {
        var ext = Path.GetExtension(source);
        var stem = Files.SafeName(called ?? Path.GetFileNameWithoutExtension(source));
        stem = LibraryNames.Fit(stem.Length == 0 ? "Recording" : stem, LibraryNames.LongestStem);
        var part = Path.Combine(folder, $".lectern-{Guid.NewGuid():N}.part");
        string? ready = null, slot = null;
        try
        {
            using (var from = new FileStream(source, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            using (var to = new FileStream(part, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                from.CopyTo(to, 1 << 20);
                to.Flush(flushToDisk: true);
            }
            File.SetLastWriteTimeUtc(part, File.GetLastWriteTimeUtc(source));
            var taken = Names(folder);
            // Another recording of the same stem would share its marks and texts.
            bool Taken(string s) => RecordingExts.Any(e => taken.Contains(LibraryNames.Key(s + e))) || taken.Contains(LibraryNames.Key(s + ext + ".ready"));
            var free = stem;
            for (var n = 2; Taken(free); n++) free = $"{stem} ({n})";
            var target = Path.Combine(folder, free + ext);
            if (beside is not null)
            {
                slot = Path.ChangeExtension(target, SlotFile.Ending);
                beside(target);
            }
            ready = target + ".ready";   // it is whole: the engine need not wait for it to settle
            File.Create(ready).Dispose();
            Files.Retry(() => File.Move(part, target, overwrite: false));
        }
        catch
        {
            foreach (var left in new[] { part, ready, slot })
                try { if (left != null) File.Delete(left); }
                catch (Exception e) when (Files.IsBusy(e)) { }
            throw;
        }
    }

    /// <summary>The engine imports into a folder of its own, `read` gets its report, and what it staged lands in the Inbox.</summary>
    void Staged(string source, IReadOnlyList<string> arguments, string inbox, Action<JsonObject> read, ref int landed) =>
        Staged(source, arguments, inbox, read, new(), ref landed);

    /// <summary>`moved`: what got into the Inbox, by its staged name, also when this throws halfway.</summary>
    void Staged(string source, IReadOnlyList<string> arguments, string inbox, Action<JsonObject> read, Dictionary<string, string> moved, ref int landed)
    {
        var staging = Path.Combine(_paths.Meetings, $".import-{Guid.NewGuid():N}");
        try
        {
            Directory.CreateDirectory(staging);
            IReadOnlyList<string> all = ["--import-inbox", "--later", "--from", source, .. arguments];
            var said = RunImporter is { } run ? run(all, staging) : RunEngine(all, staging);
            var at = said.IndexOf('{');
            if (at < 0 || JsonNode.Parse(said[at..]) is not JsonObject report) throw new JsonException("no report");
            read(report);
            var staged = Path.Combine(staging, "Inbox");
            try { if (Directory.Exists(staged)) Land(staged, inbox, moved); }
            catch { TakeBack(report, moved); throw; }
            finally { landed += moved.Count; }
        }
        finally
        {
            try { Directory.Delete(staging, recursive: true); }
            catch (Exception e) when (Files.IsBusy(e)) { }
        }
    }

    void ImportExports(List<string> paths, string inbox, List<string> problems, ref int landed)
    {
        try
        {
            Staged("auto", paths, inbox, report =>
            {
                var chosen = paths.Select(p => LibraryNames.Key(Path.GetFileName(p))).ToHashSet();
                var before = problems.Count;
                foreach (var key in new[] { "failed", "skipped" })
                    foreach (var row in report[key] as JsonArray ?? [])
                        // The importer also lists what lay beside a chosen file. Only what was chosen is worth a word.
                        if (Said(row, "title") is { } title && (key == "failed" || chosen.Contains(LibraryNames.Key(title))))
                            problems.Add($"Lectern couldn't add {title}: {Said(row, "why")?.TrimEnd('.')}.");
                if ((report["landed"] as JsonArray)?.Count is not > 0 && problems.Count == before)
                    problems.Add($"Nothing in {string.Join(", ", paths.Select(Path.GetFileName))} could be imported.");
            }, ref landed);
        }
        catch (Exception e) when (e is JsonException or System.ComponentModel.Win32Exception || Files.IsBusy(e))
        {
            Log.Write($"import failed: {e.Message}");
            problems.Add("The import failed. The log says why.");
        }
    }

    const string ReadyEnd = ".ready", JobEnd = ".lectern-import.json";

    static string Numbered(string name, int n)
    {
        if (n == 1) return name;
        if (name.EndsWith(ReadyEnd)) return Numbered(name[..^ReadyEnd.Length], n) + ReadyEnd;
        var end = name.EndsWith(JobEnd) ? JobEnd : Path.GetExtension(name);
        return $"{name[..^end.Length]} ({n}){end}";
    }

    /// <summary>What the importer staged goes into the Inbox together: one number for all when a name is taken,
    /// as they find each other by name. The recordings last, as they are taken as soon as they are there.</summary>
    void Land(string staged, string inbox, Dictionary<string, string> moved)
    {
        var files = Directory.EnumerateFiles(staged).Select(f => Path.GetFileName(f)!)
            .OrderBy(n => RecordingExts.Contains(Path.GetExtension(n)) ? 3 : n.EndsWith(JobEnd) ? 2 : n.EndsWith(ReadyEnd) ? 1 : 0)
            .ThenBy(n => n, StringComparer.Ordinal).ToList();
        var taken = Names(inbox);
        var number = 1;
        while (files.Any(f => taken.Contains(LibraryNames.Key(Numbered(f, number))))) number++;
        foreach (var job in files.Where(f => f.EndsWith(JobEnd)))
        {
            var path = Path.Combine(staged, job);
            if (Files.ReadObject(path) is not { } data) continue;
            string Final(string p) => Path.Combine(inbox, Numbered(p.Split('/', '\\')[^1], number));
            foreach (var key in new[] { "transcript", "summary" })
                if (Said(data, key) is { } p) data[key] = Final(p);
            if (data["extras"] is JsonArray extras) data["extras"] = new JsonArray([.. extras.Select(p => (JsonNode)Final(p!.ToString()))]);
            Files.WriteWhole(path, data.ToJsonString(Written) + "\n");
        }
        foreach (var file in files)
        {
            var target = Path.Combine(inbox, Numbered(file, number));
            Files.Retry(() => MoveFile(Path.Combine(staged, file), target));
            moved[file] = target;
        }
    }

    /// <summary>Tests replace it.</summary>
    internal Action<string, string> MoveFile = (from, to) => File.Move(from, to, overwrite: false);

    /// <summary>The staged files of a lecture that the importer landed, without the sign that its recording is whole.</summary>
    static IReadOnlyList<string> FilesIn(JsonNode? row)
    {
        var files = (row?["files"] as JsonArray ?? []).Select(f => f?.ToString());
        return [.. files.Concat(new[] { "audio", "transcript", "summary", "job" }.Select(key => Said(row, key)?.Split('/', '\\')[^1])).OfType<string>().Distinct()];
    }

    static bool IsIn(JsonNode? row, Dictionary<string, string> moved) => FilesIn(row) is { Count: > 0 } files && files.All(moved.ContainsKey);

    /// <summary>A lecture that came only in part does not stay: the engine would not know its texts, and another try would
    /// put them there twice. They are copies, and the export still has them.</summary>
    static void TakeBack(JsonObject report, Dictionary<string, string> moved)
    {
        foreach (var row in report["landed"] as JsonArray ?? [])
        {
            if (IsIn(row, moved)) continue;
            foreach (var file in FilesIn(row).SelectMany(f => new[] { f, f + ReadyEnd }))
            {
                if (!moved.Remove(file, out var target)) continue;
                try { Files.Retry(() => File.Delete(target)); }
                catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"import: left behind: {target}: {e.Message}"); }
            }
        }
    }
}
