using System.Diagnostics;
using System.Text;
using System.Text.Json.Nodes;

namespace Lectern.Core;

/// <summary>`Lectern.exe --agent draft|nightly|nightly-now|night`: no window. Sets up what the engine is started with, runs one pass and
/// writes what it says into the log.</summary>
public static class AgentRun
{
    /// <summary>`stop` is for Lectern.exe --quit: the pass is ended, and its exit code comes back.</summary>
    public static int Run(string which, LecternPaths paths, IChildProcesses children, CancellationToken stop = default)
    {
        if (which == "night")   // the PC was woken: the drafts that waited for it, then the accurate pass
        {
            var draft = Run("draft", paths, children, stop);
            return stop.IsCancellationRequested ? draft : Run("nightly", paths, children, stop);
        }
        var now = which == "nightly-now";   // Run now: whatever the hour
        if (now) which = "nightly";
        if (which is not ("draft" or "nightly")) return 2;
        Log.File ??= paths.LogFile();
        if (!File.Exists(paths.Python()) || !File.Exists(paths.Script()))
        {
            NoteMissing(paths);
            return 0;
        }
        if (stop.IsCancellationRequested) return 0;

        var start = Python(paths, paths.Script(), now ? ["--nightly", "--force"] : which == "nightly" ? ["--nightly"] : []);
        Prepare(start, which, paths);
        start.Environment["LECTERN_AGENT"] = which;   // an agent's own run needs its yes to Claude on disk
        // What the watchdog reads of how this went. When a pass began it hears from the engine, which has the lock.
        int Ended(int code)
        {
            // One that --quit ended is no failure, and one that found another at work says nothing about that one.
            var another = code == 0 && Engine.Held(Path.Combine(paths.Caches(), which == "nightly" ? Engine.NightLock : Engine.DraftLock));
            if (!stop.IsCancellationRequested && !another) Note(which, paths, code);
            return code;
        }
        try
        {
            using var python = new Process { StartInfo = start };
            var gate = new Lock();
            void Append(object sender, DataReceivedEventArgs line)
            {
                if (line.Data is { } text) lock (gate) AppendLine(paths.LogFile(), text);
            }
            python.OutputDataReceived += Append;
            python.ErrorDataReceived += Append;
            python.Start();
            children.Adopt(python);
            python.BeginOutputReadLine();
            python.BeginErrorReadLine();
            try { python.WaitForExitAsync(stop).GetAwaiter().GetResult(); }
            catch (OperationCanceledException)
            {
                End(python);
                python.WaitForExit();
            }
            return Ended(python.ExitCode);
        }
        catch (System.ComponentModel.Win32Exception e)
        {
            Log.Write($"the transcriber could not be started: {e.Message}");
            return Ended(1);
        }
    }

    static string RunFile(string which, LecternPaths paths) => Path.Combine(paths.Caches(), $"agent-{which}.json");

    static void Note(string which, LecternPaths paths, int code)
    {
        var run = new JsonObject { ["ended"] = DateTimeOffset.Now.ToUnixTimeSeconds(), ["code"] = code };
        try { Files.WriteWhole(RunFile(which, paths), run.ToJsonString() + "\n"); }
        catch (Exception e) when (Files.IsBusy(e)) { }   // never fails a run
    }

    /// <summary>Ending the process is how every command of the engine is stopped: what it started ends with it, its locks
    /// go free, and the next run finishes what it was saving (windows/engine/README.md).</summary>
    internal static void End(Process python)
    {
        try { python.Kill(entireProcessTree: true); }
        catch (Exception e) when (e is InvalidOperationException or System.ComponentModel.Win32Exception or AggregateException)
        {
            Log.Write($"the transcriber could not be stopped: {e.Message}");
        }
    }

    /// <summary>Python on a script of the engine, with its output for us and no console window.</summary>
    internal static ProcessStartInfo Python(LecternPaths paths, string script, IEnumerable<string> arguments)
    {
        var start = new ProcessStartInfo(paths.Python())
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            WorkingDirectory = paths.Engine,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8,
        };
        // As a module of the folder it works in: Python has a compiled copy of those, and compiles a script anew at each start.
        start.ArgumentList.Add("-m" + Path.GetFileNameWithoutExtension(script));
        foreach (var argument in arguments) start.ArgumentList.Add(argument);
        return start;
    }

    /// <summary>This process's environment, the agent's file on top of it, and where everything is on top of that.</summary>
    internal static void Prepare(ProcessStartInfo start, string which, LecternPaths paths)
    {
        var env = start.Environment;
        var file = AgentFiles.Read(which == "nightly" ? AgentFiles.Nightly(paths) : AgentFiles.Draft(paths));
        foreach (var (name, value) in file ?? new Dictionary<string, string>()) env[name] = value;
        // Only the file can say yes, never a variable that happens to be set on this PC, nor a file that can't be read.
        env["CLASSIFIER"] = file?.GetValueOrDefault("CLASSIFIER") == "haiku" ? "haiku" : "rules";
        env["NOTES"] = file?.GetValueOrDefault("NOTES") == "1" ? "1" : "0";

        env["MEETINGS_DIR"] = Environment.GetEnvironmentVariable("MEETINGS_DIR") is not { Length: > 0 }
            && file?.GetValueOrDefault("MEETINGS_DIR") is { Length: > 0 } chosen ? chosen : paths.Meetings;
        env["LECTERN_SUPPORT"] = paths.Support;
        env["FFMPEG"] = paths.Tool("ffmpeg");
        env["FFPROBE"] = paths.Tool("ffprobe");
        if (File.Exists(paths.VenvPython())) env["VENV_PYTHON"] = paths.VenvPython();
        var path = env.TryGetValue("PATH", out var had) ? had : null;
        env["PATH"] = Path.Combine(paths.Runtime(), "bin") + (string.IsNullOrEmpty(path) ? "" : Path.PathSeparator + path);
        env["PYTHONUTF8"] = "1";
        env["PYTHONUNBUFFERED"] = "1";
        // Those of another Python on this PC would keep ours from starting, or give it other packages.
        env.Remove("PYTHONHOME");
        env.Remove("PYTHONPATH");
        env["PYTHONNOUSERSITE"] = "1";
        env["HF_HUB_DISABLE_TELEMETRY"] = "1";
        env.Remove("ANTHROPIC_API_KEY");   // Claude runs on the signed-in account, never on a key that bills
        env.Remove("LECTERN_AGENT");
    }

    /// <summary>The draft task runs every 10 minutes: once a day is enough to say that setup has not finished.</summary>
    static void NoteMissing(LecternPaths paths)
    {
        var marker = Path.Combine(paths.Support, "Logs", "runtime-missing");
        if (File.Exists(marker) && DateTime.UtcNow - File.GetLastWriteTimeUtc(marker) < TimeSpan.FromDays(1)) return;
        Log.Write("the transcriber is not installed yet, so nothing is transcribed");
        try { Files.WriteWhole(marker, ""); }
        catch (Exception e) when (Files.IsBusy(e)) { }
    }

    /// <summary>A line of the engine's, which has its own time on it. Both passes write to the one log.</summary>
    internal static void AppendLine(string log, string line)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(log)!);
            using var file = new FileStream(log, FileMode.Append, FileAccess.Write, FileShare.ReadWrite | FileShare.Delete);
            file.Write(Encoding.UTF8.GetBytes(line + "\n"));
        }
        catch (Exception e) when (Files.IsBusy(e)) { }
    }
}
