// The documents of a class: where they lie, and their text through the engine's own readers (read_documents.py).
using System.Diagnostics;
using System.Text;
using System.Text.Json.Nodes;

namespace Lectern.Core;

public interface IDocumentReader
{
    /// <summary>The text of each file that has any, by its path. `at`: how many are done.</summary>
    Task<IReadOnlyDictionary<string, string>> ReadAsync(IReadOnlyList<string> files, Action<int>? at, CancellationToken stop);
}

/// <summary>python: another one than Lectern's own, for tests.</summary>
public sealed class EngineDocuments(LecternPaths paths, IChildProcesses? children = null, string? python = null) : IDocumentReader
{
    /// <summary>A file that keeps Python busy for longer is given up, with those behind it.</summary>
    static readonly TimeSpan Longest = TimeSpan.FromMinutes(3);

    /// <summary>One line of the reader's. Null: no text, or a line that is no good, which costs that one file and no other.</summary>
    static (string Path, string Text)? Said(string line)
    {
        try { return JsonNode.Parse(line) is JsonObject said && said["path"]?.GetValue<string>() is { } path && said["text"]?.GetValue<string>() is { } text ? (path, text) : null; }
        catch (Exception e) when (e is System.Text.Json.JsonException or InvalidOperationException or FormatException or ArgumentException)
        {
            Log.Write($"read_documents: a document was left out, because its text could not be taken over: {e.Message}");
            return null;
        }
    }

    public async Task<IReadOnlyDictionary<string, string>> ReadAsync(IReadOnlyList<string> files, Action<int>? at, CancellationToken stop)
    {
        var texts = new Dictionary<string, string>();
        if (files.Count == 0) return texts;
        if (!File.Exists(python ?? paths.Python())) throw new CanvasException("Lectern's Python is missing. Install Lectern again.");
        var start = AgentRun.Python(paths, Path.Combine(paths.Engine, "read_documents.py"), []);
        AgentRun.Prepare(start, "draft", paths);
        if (python is not null) start.FileName = python;
        start.RedirectStandardInput = true;
        start.StandardInputEncoding = new UTF8Encoding(false);
        using var engine = Process.Start(start) ?? throw new CanvasException("Lectern's Python did not start.");
        children?.Adopt(engine);
        using var over = CancellationTokenSource.CreateLinkedTokenSource(stop);
        try
        {
            var log = engine.StandardError.ReadToEndAsync(CancellationToken.None);
            await engine.StandardInput.WriteAsync(new JsonArray([.. files.Select(f => (JsonNode)f)]).ToJsonString()).ConfigureAwait(false);
            engine.StandardInput.Close();
            for (var done = 0; ; done++)
            {
                over.CancelAfter(Longest);
                if (await engine.StandardOutput.ReadLineAsync(over.Token).ConfigureAwait(false) is not { } line) break;
                if (Said(line) is var (path, text)) texts[path] = text;
                at?.Invoke(done + 1);
            }
            await engine.WaitForExitAsync(over.Token).ConfigureAwait(false);
            foreach (var line in (await log.ConfigureAwait(false)).Split('\n', StringSplitOptions.RemoveEmptyEntries)) Log.Write(line.TrimEnd());
            if (engine.ExitCode != 0) throw new CanvasException("The documents could not be read. The log says why.");
        }
        catch (OperationCanceledException) when (!stop.IsCancellationRequested) { Log.Write("read_documents: a document took too long, so the rest was left out"); }
        catch (IOException) { throw new CanvasException("The documents could not be read. The log says why."); }
        finally { AgentRun.End(engine); }
        return texts;
    }
}

internal static class CourseFolders
{
    public const long Largest = 15_000_000;
    const int MostLookedAt = 5000;

    public static string Canvas(string meetings, string cls) => Path.Combine(meetings, "Canvas", cls);

    /// <summary>"~/School" is below the user's folder, as on a Mac. Null: no full path, so it is of another computer.</summary>
    public static string? Expand(string folder)
    {
        folder = folder.Trim();
        if (folder == "~" || folder.StartsWith("~/") || folder.StartsWith("~\\"))
            folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), folder.Length > 2 ? folder[2..] : "");
        return Path.IsPathFullyQualified(folder) ? Path.GetFullPath(folder) : null;
    }

    public static bool IsSyllabus(string file) => Path.GetFileName(file).Contains("syllabus", StringComparison.OrdinalIgnoreCase);

    /// <summary>The documents in a folder and below, or the file itself.</summary>
    public static IReadOnlyList<string> Documents(string? folder, int most)
    {
        if (folder is null) return [];
        try
        {
            if (File.Exists(folder)) return CanvasNames.DocumentKind(folder) is null ? [] : [folder];
            if (!Directory.Exists(folder)) return [];
            // Not too deep: a junction can lead back up. OneDrive's files that are not here yet have the mark of one, and count.
            var all = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true, MaxRecursionDepth = 6, AttributesToSkip = FileAttributes.Hidden | FileAttributes.System };
            return [.. new DirectoryInfo(folder).EnumerateFiles("*", all).Take(MostLookedAt)
                .Where(f => !f.Name.StartsWith('.') && !f.Name.StartsWith("~$") && CanvasNames.DocumentKind(f.Name) is not null && f.Length <= Largest)
                .Select(f => f.FullName).Order(StringComparer.OrdinalIgnoreCase).Take(most)];
        }
        catch (Exception e) when (Files.IsBusy(e) || e is ArgumentException) { return []; }
    }

    public static string TextOf(string file, string text) => Path.GetExtension(file).ToLowerInvariant() is ".html" or ".htm" ? CanvasNames.StripHtml(text) : text;
}
