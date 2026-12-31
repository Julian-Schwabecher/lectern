using System.Diagnostics;
using System.Globalization;

namespace Lectern.Core;

/// <summary>
/// The engine reads along while a lecture is recorded, so the words are on the screen, and the draft is nearly done at Stop.
/// It is an extra: whatever goes wrong here, the recording goes its own way.
/// </summary>
public sealed class LiveDraft(LecternPaths paths, IChildProcesses children)
{
    readonly Lock _gate = new();
    Process? _worker;
    string? _wav;

    static string Cache(string wav) => RecordingFiles.Beside(wav, ".draft.json");
    static string StopFile(string wav) => RecordingFiles.Beside(wav, ".stop");

    public void Start(string wav, RecordingTicket ticket)
    {
        try
        {
            if (!File.Exists(paths.Python()) || !File.Exists(paths.Script())) return;
            var start = AgentRun.Python(paths, paths.Script(), Arguments(paths, wav, ticket));
            AgentRun.Prepare(start, "draft", paths);
            // Only the pass itself is the agent. This one sends nothing anywhere.
            start.Environment.Remove("LECTERN_AGENT");
            start.RedirectStandardOutput = start.RedirectStandardError = true;
            var worker = Process.Start(start)!;
            children.Adopt(worker);
            DataReceivedEventHandler log = (_, e) => { if (e.Data is { Length: > 0 } line) AgentRun.AppendLine(paths.LogFile(), line); };
            worker.OutputDataReceived += log;
            worker.ErrorDataReceived += log;
            worker.BeginOutputReadLine();
            worker.BeginErrorReadLine();
            try { worker.PriorityClass = ProcessPriorityClass.BelowNormal; } catch (Exception e) when (e is InvalidOperationException or System.ComponentModel.Win32Exception) { }
            lock (_gate) (_worker, _wav) = (worker, wav);
        }
        catch (Exception e) { Log.Write($"live draft: {e.Message}"); }
    }

    internal static IEnumerable<string> Arguments(LecternPaths paths, string wav, RecordingTicket ticket) =>
    [
        "--live", wav, "--cache", Cache(wav), "--stop-file", StopFile(wav), "--publish", Path.Combine(paths.Meetings, "live-draft.json"),
        "--title", ticket.Name == "Meeting" ? "Recording" : ticket.Name,
        "--started-at", ticket.StartedAt.UtcDateTime.ToString("yyyy-MM-ddTHH:mm:ssZ", CultureInfo.InvariantCulture),
        .. ticket.Event is null && !ticket.Named && ticket.Name != "Meeting" ? new[] { "--class", ticket.Name } : [],
    ];

    /// <summary>The recording has ended: the worker reads the rest and stops.</summary>
    public void Ending(string wav)
    {
        lock (_gate) if (_wav != wav) return;
        try { File.WriteAllBytes(StopFile(wav), []); } catch (Exception e) when (Files.IsBusy(e)) { }
    }

    /// <summary>The recording is in the Inbox. True when its draft follows, and `done` is called when the engine can take both.
    /// Without a worker that still reads there is nothing to wait for.</summary>
    public bool Hand(string wav, string dest, Action done)
    {
        Process worker;
        lock (_gate)
        {
            if (_wav != wav || _worker is not { } mine) { Clear(wav); return false; }
            (worker, _worker, _wav) = (mine, null, null);
        }
        var pending = RecordingFiles.Beside(dest, ".draft-pending");
        try { File.WriteAllBytes(pending, []); } catch (Exception e) when (Files.IsBusy(e)) { }
        Task.Run(() =>
        {
            try
            {
                var ended = worker.WaitForExit(TimeSpan.FromMinutes(3));
                if (!ended) { worker.Kill(entireProcessTree: true); worker.WaitForExit(5000); }
                if (ended && worker.ExitCode == 0 && File.Exists(Cache(wav)) && File.Exists(dest))
                    Files.Retry(() => File.Move(Cache(wav), Cache(dest), overwrite: true));
            }
            catch (Exception e) { Log.Write($"live draft: {e.Message}"); }
            finally
            {
                worker.Dispose();
                Clear(wav);
                try { File.Delete(pending); } catch (Exception e) when (Files.IsBusy(e)) { }
                done();
            }
        });
        return true;
    }

    /// <summary>Lectern ends, or the recording could not be saved: nobody waits for the draft.</summary>
    public void Drop()
    {
        Process? worker;
        string? wav;
        lock (_gate) (worker, wav, _worker, _wav) = (_worker, _wav, null, null);
        if (worker is null) return;
        try { worker.Kill(entireProcessTree: true); worker.WaitForExit(3000); } catch (Exception e) { Log.Write($"live draft: {e.Message}"); }
        worker.Dispose();
        Clear(wav!);
    }

    static void Clear(string wav)
    {
        foreach (var file in new[] { Cache(wav), StopFile(wav) })
            try { File.Delete(file); } catch (Exception e) when (Files.IsBusy(e)) { }
    }
}
