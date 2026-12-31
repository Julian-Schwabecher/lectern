// How the library keeps out of the engine's way: its locks (osdep.lock), the job it says it is on, and the saves
// it has still to finish.
using System.Text.Json;

namespace Lectern.Core;

internal sealed class LibraryEngine(LecternPaths paths)
{
    const long LockedByte = 0x40000000L << 32;   // the one byte osdep.lock() holds, far behind the end of any file

    /// <summary>Whether another process holds this lock file. Tests replace it.</summary>
    public Func<string, bool> Held = path =>
    {
        try
        {
            using var file = Open(path, FileMode.Open);
            if (!TryLock(file)) return true;
            Unlock(file);
            return false;
        }
        catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException) { return false; }
        catch (Exception e) when (Files.IsBusy(e)) { return true; }
    };

    static FileStream Open(string path, FileMode mode) =>
        new(path, mode, FileAccess.ReadWrite, FileShare.ReadWrite | FileShare.Delete);

    static bool TryLock(FileStream file)
    {
        if (!OperatingSystem.IsWindows() && !OperatingSystem.IsLinux()) return true;
        try { file.Lock(LockedByte, 1); return true; }
        catch (IOException) { return false; }
    }

    static void Unlock(FileStream file)
    {
        if (OperatingSystem.IsWindows() || OperatingSystem.IsLinux()) file.Unlock(LockedByte, 1);
    }

    /// <summary>Whether a pass is on a lecture with one of these names just now, or has a save of one of these
    /// files still to finish.</summary>
    public bool WorksOn(IReadOnlyCollection<string> names, IReadOnlyCollection<string> files)
    {
        var caches = paths.Caches();
        var said = names.Select(LibraryNames.Key).ToHashSet();
        foreach (var pass in new[] { "meeting-transcriber", "meeting-transcriber-nightly" })
        {
            if (!Held(Path.Combine(caches, pass + ".lock"))) continue;
            if (Files.ReadObject(Path.Combine(caches, pass + ".job")) is { } job && job["name"] is { } name
                && name.GetValueKind() == JsonValueKind.String && said.Contains(LibraryNames.Key(name.GetValue<string>())))
                return true;
        }
        var saves = Path.Combine(caches, "meeting-transcriber-saves");
        if (!Directory.Exists(saves)) return false;
        var mine = files.Select(LibraryNames.Key).ToHashSet();
        foreach (var plan in Directory.EnumerateFiles(saves))
        {
            try
            {
                var text = Files.ReadText(plan).ReplaceLineEndings("\n").Split('\n', 2);
                if (text.Length < 2 || !text[1].StartsWith("ready\n") || text[1].Contains("over")) continue;
                using var doc = JsonDocument.Parse(text[0]);
                if (doc.RootElement.GetProperty("moves").EnumerateArray().SelectMany(m => m.EnumerateArray())
                    .Any(p => p.ValueKind == JsonValueKind.String && mine.Contains(LibraryNames.Key(p.GetString()!)))) return true;
            }
            catch (Exception e) when (e is JsonException or KeyNotFoundException or InvalidOperationException || Files.IsBusy(e)) { }
        }
        return false;
    }

    sealed class Both(FileStream first, FileStream second) : IDisposable
    {
        public void Dispose() { second.Dispose(); first.Dispose(); }
    }

    /// <summary>The locks the engine holds while it changes a finished lecture (changing()), and from looking for a free name
    /// until a lecture has it (naming()). In this order, as there.</summary>
    public IDisposable Naming()
    {
        Directory.CreateDirectory(paths.Caches());
        var until = DateTime.UtcNow.AddSeconds(5);
        var edits = Wait("meeting-transcriber-edits.lock", until);
        try { return new Both(edits, Wait("meeting-transcriber-names.lock", until)); }
        catch { edits.Dispose(); throw; }
    }

    FileStream Wait(string name, DateTime until)
    {
        var file = Open(Path.Combine(paths.Caches(), name), FileMode.OpenOrCreate);
        while (!TryLock(file))
        {
            if (DateTime.UtcNow > until)
            {
                file.Dispose();
                throw new InvalidOperationException("Lectern is saving a lecture just now. Try again in a moment.");
            }
            Thread.Sleep(100);
        }
        return file;   // closing it lets go
    }
}
