// Recordings are copied into the Inbox here. Other apps' exports are paired up by the engine's importer, as the
// Mac's transfer assistant does it: into a folder of their own first, so that the class can be chosen.
using System.Diagnostics;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Lectern.Core;

public sealed partial class Library
{
    static readonly HashSet<string> ExportExts = new(StringComparer.OrdinalIgnoreCase)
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
            if (landed > 0)
                try { Imported?.Invoke(); }
                catch (Exception e) { Log.Write($"library: {e}"); }
        }
    });

    void Import(IReadOnlyList<string> files, string? toClass, ref int landed)
    {
        var cls = string.IsNullOrWhiteSpace(toClass) ? null
            : _state.Classes.FirstOrDefault(c => LibraryNames.Same(c, toClass.Trim())) ?? Files.SafeName(toClass);
        // The engine takes a folder in the Inbox for the class of what is in it.
        var inbox = string.IsNullOrEmpty(cls) ? _paths.Inbox : Path.Combine(_paths.Inbox, cls);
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
        if (all.Count > 0)
        {
            var need = all.SelectMany(LibraryChange.Inside).Sum(f => new FileInfo(f).Length);
            try { Directory.CreateDirectory(inbox); }
            catch (Exception e) when (Files.IsBusy(e))
            {
                throw new InvalidOperationException("The recordings folder can't be reached. Is its disk connected?", e);
            }
            if (FreeBytes(inbox) is { } free && free < need + 200_000_000)
                throw new InvalidOperationException("There is not enough room on this disk for these files.");
        }

        if (exports.Count > 0 && RunImporter == null && !(File.Exists(_paths.Python()) && File.Exists(_paths.Script())))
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
                slot = Path.ChangeExtension(target, ".slot.json");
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

    void ImportExports(List<string> paths, string inbox, List<string> problems, ref int landed)
    {
        var staging = Path.Combine(_paths.Meetings, $".import-{Guid.NewGuid():N}");
        try
        {
            Directory.CreateDirectory(staging);
            var said = (RunImporter ?? RunEngine)(["--import-inbox", "--later", "--from", "auto", .. paths], staging);
            var at = said.IndexOf('{');
            if (at < 0 || JsonNode.Parse(said[at..]) is not JsonObject report) throw new JsonException("no report");
            var chosen = paths.Select(p => LibraryNames.Key(Path.GetFileName(p))).ToHashSet();
            var before = problems.Count;
            foreach (var key in new[] { "failed", "skipped" })
                foreach (var row in report[key] as JsonArray ?? [])
                    // The importer also lists what lay beside a chosen file. Only what was chosen is worth a word.
                    if (Said(row, "title") is { } title && (key == "failed" || chosen.Contains(LibraryNames.Key(title))))
                        problems.Add($"Lectern couldn't add {title}: {Said(row, "why")?.TrimEnd('.')}.");
            if ((report["landed"] as JsonArray)?.Count is not > 0 && problems.Count == before)
                problems.Add($"Nothing in {string.Join(", ", paths.Select(Path.GetFileName))} could be imported.");
            var staged = Path.Combine(staging, "Inbox");
            if (Directory.Exists(staged)) Land(staged, inbox, ref landed);
        }
        catch (Exception e) when (e is JsonException or System.ComponentModel.Win32Exception || Files.IsBusy(e))
        {
            Log.Write($"import failed: {e.Message}");
            problems.Add("The import failed. The log says why.");
        }
        finally
        {
            try { Directory.Delete(staging, recursive: true); }
            catch (Exception e) when (Files.IsBusy(e)) { }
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
    static void Land(string staged, string inbox, ref int landed)
    {
        var files = Directory.EnumerateFiles(staged).Select(f => Path.GetFileName(f)!)
            .OrderBy(n => RecordingExts.Contains(Path.GetExtension(n)) ? 3 : n.EndsWith(JobEnd) ? 2 : n.EndsWith(ReadyEnd) ? 1 : 0).ToList();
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
            Files.Retry(() => File.Move(Path.Combine(staged, file), Path.Combine(inbox, Numbered(file, number)), overwrite: false));
            landed++;
        }
    }

    string RunEngine(IReadOnlyList<string> arguments, string meetings)
    {
        var start = new ProcessStartInfo(_paths.Python())
        {
            UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardOutput = true, RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8,
        };
        start.ArgumentList.Add(_paths.Script());
        foreach (var argument in arguments) start.ArgumentList.Add(argument);
        start.Environment["MEETINGS_DIR"] = meetings;
        start.Environment["LECTERN_SUPPORT"] = _paths.Support;
        start.Environment["PYTHONUTF8"] = "1";
        using var engine = Process.Start(start)!;
        _children?.Adopt(engine);
        var log = engine.StandardError.ReadToEndAsync();
        var said = engine.StandardOutput.ReadToEnd();
        engine.WaitForExit();
        foreach (var line in log.Result.Split('\n', StringSplitOptions.RemoveEmptyEntries)) Log.Write(line.TrimEnd());
        return said;
    }
}
