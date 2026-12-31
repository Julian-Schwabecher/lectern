// Asking the engine for one thing and waiting for its answer: an import, an edit, new slide markers.
using System.Diagnostics;
using System.Text;

namespace Lectern.Core;

public sealed partial class Library
{
    /// <summary>What it printed, what it wrote to its log, and its exit code.</summary>
    internal sealed record EngineSaid(string Output, string Errors, int Code);

    /// <summary>Tests replace it. The arguments, and what the engine reads from its standard input.</summary>
    internal Func<IReadOnlyList<string>, string?, EngineSaid>? AskEngine;

    bool HasEngine => AskEngine != null || File.Exists(_paths.Python()) && File.Exists(_paths.Script());

    EngineSaid Ask(IReadOnlyList<string> arguments, string? input = null, string? meetings = null)
    {
        if (AskEngine is { } ask) return ask(arguments, input);
        if (!HasEngine) throw new InvalidOperationException("Lectern's engine is not installed. Run Lectern's installer again.");
        var start = new ProcessStartInfo(_paths.Python())
        {
            UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardOutput = true, RedirectStandardError = true, RedirectStandardInput = input != null,
            StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8,
        };
        if (input != null) start.StandardInputEncoding = new UTF8Encoding(false);
        start.ArgumentList.Add(_paths.Script());
        foreach (var argument in arguments) start.ArgumentList.Add(argument);
        start.Environment["MEETINGS_DIR"] = meetings ?? _paths.Meetings;
        start.Environment["LECTERN_SUPPORT"] = _paths.Support;
        start.Environment["PYTHONUTF8"] = "1";
        using var engine = Process.Start(start)!;
        _children?.Adopt(engine);
        var log = engine.StandardError.ReadToEndAsync();
        if (input != null)
        {
            try { engine.StandardInput.Write(input); engine.StandardInput.Close(); }
            catch (IOException) { }   // it ended before it read all of it, and says why
        }
        var said = engine.StandardOutput.ReadToEnd();
        engine.WaitForExit();
        foreach (var line in log.Result.Split('\n', StringSplitOptions.RemoveEmptyEntries)) Log.Write(line.TrimEnd());
        return new(said, log.Result, engine.ExitCode);
    }

    string RunEngine(IReadOnlyList<string> arguments, string meetings) => Ask(arguments, null, meetings).Output;
}
