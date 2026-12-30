// Changes to several files as one: all of them happen, or what was done is taken back. Nothing is written over
// another file, and new contents are whole on the disk before the first file moves.
namespace Lectern.Core;

internal sealed class LibraryChange
{
    readonly List<(string Target, byte[] Bytes, DateTime? Dated, bool Over)> _writes = [];
    readonly List<(string From, string To)> _moves = [];
    readonly List<string> _removes = [];

    /// <summary>A new file. It fails when something else has the name, unless that is removed by this change.</summary>
    public void Write(string target, byte[] bytes, DateTime? dated = null) => _writes.Add((target, bytes, dated, false));
    public void Rewrite(string target, byte[] bytes, DateTime? dated = null) => _writes.Add((target, bytes, dated, true));
    public void Move(string from, string to) => _moves.Add((from, to));
    public void Remove(string path) => _removes.Add(path);

    /// <summary>Throws when a player or another program has one of these open so that it cannot be moved or deleted.</summary>
    public static void Probe(IEnumerable<string> files)
    {
        foreach (var path in files)
        {
            try { Files.Retry(() => { using var _ = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.None); }); }
            catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException) { }
            catch (Exception e) when (Files.IsBusy(e))
            {
                throw new InvalidOperationException($"{Path.GetFileName(path)} is open in another program. Close it there and try again.");
            }
        }
    }

    public static IEnumerable<string> Inside(string path) =>
        Directory.Exists(path) ? Directory.EnumerateFiles(path, "*", SearchOption.AllDirectories) : [path];

    public void Commit()
    {
        var parts = new List<string>();
        var done = new Stack<(string From, string To)>();
        var old = new List<string>();
        static string Hidden(string path) => Path.Combine(Path.GetDirectoryName(path)!, $".lectern-{Guid.NewGuid():N}.part");
        void Rename(string from, string to)
        {
            Files.Retry(() =>
            {
                if (Directory.Exists(from)) Directory.Move(from, to);
                else File.Move(from, to, overwrite: false);
            });
            done.Push((from, to));
        }
        void Aside(string path)
        {
            var hidden = Hidden(path);
            Rename(path, hidden);
            old.Add(hidden);
        }

        try
        {
            foreach (var (target, bytes, dated, _) in _writes)
            {
                Directory.CreateDirectory(Path.GetDirectoryName(target)!);
                var part = Hidden(target);
                parts.Add(part);
                using (var file = new FileStream(part, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                {
                    file.Write(bytes);
                    file.Flush(flushToDisk: true);
                }
                if (dated is { } time) File.SetLastWriteTimeUtc(part, time);
            }
            Probe(_moves.Select(m => m.From).Concat(_removes).Concat(_writes.Select(w => w.Target)).SelectMany(Inside));

            // What a new file takes the place of goes aside first: rewritten in place, or a name that differs only in case.
            var targets = _writes.Select(w => w.Target).ToHashSet(StringComparer.OrdinalIgnoreCase);
            foreach (var path in _removes.Where(targets.Contains)) Aside(path);
            foreach (var (target, _, _, over) in _writes)
                if (over && File.Exists(target)) Aside(target);
            for (var i = 0; i < _writes.Count; i++) Rename(parts[i], _writes[i].Target);
            foreach (var (from, to) in _moves)
            {
                Directory.CreateDirectory(Path.GetDirectoryName(to)!);
                Rename(from, to);
            }
            foreach (var path in _removes.Where(p => !targets.Contains(p))) Aside(path);
        }
        catch (Exception e) when (Files.IsBusy(e) || e is InvalidOperationException)
        {
            while (done.TryPop(out var step))
            {
                try
                {
                    Files.Retry(() =>
                    {
                        if (Directory.Exists(step.To)) Directory.Move(step.To, step.From);
                        else File.Move(step.To, step.From, overwrite: false);
                    });
                }
                catch (Exception back) when (Files.IsBusy(back)) { Log.Write($"could not put {step.From} back from {step.To}: {back.Message}"); }
            }
            Delete(parts);
            if (e is InvalidOperationException) throw;
            Log.Write($"nothing changed: {e.Message}");
            throw new InvalidOperationException("A file of this lecture is in use or can't be written, so nothing was changed. Try again in a moment.", e);
        }
        Delete(old);
    }

    static void Delete(IEnumerable<string> files)
    {
        foreach (var path in files)
        {
            try { File.Delete(path); }
            catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"left behind: {path}"); }
        }
    }
}
