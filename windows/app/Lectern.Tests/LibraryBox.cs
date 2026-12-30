// A Meetings folder of its own for each test, with made-up lectures.
using System.Text.Json.Nodes;
using Lectern.Core;

namespace Lectern.Tests;

sealed class FakeBin : IRecycleBin
{
    public List<IReadOnlyList<string>> Calls { get; } = [];
    public void Recycle(IReadOnlyList<string> files)
    {
        Calls.Add(files);
        foreach (var file in files) File.Delete(file);
    }
}

sealed class LibraryBox : IDisposable
{
    readonly string _root = Directory.CreateTempSubdirectory("lectern-library-").FullName;
    readonly List<Library> _open = [];
    public LecternPaths Paths { get; }
    public FakeBin Bin { get; } = new();

    public LibraryBox()
    {
        Paths = new(Path.Combine(_root, "support"), Path.Combine(_root, "Meetings"), Path.Combine(_root, "engine"));
        Directory.CreateDirectory(Paths.Transcripts);
    }

    public string Outside(string name) => Path.Combine(_root, name);

    public string At(string relative) => Path.Combine([Paths.Meetings, .. relative.Split('/')]);

    public string Put(string relative, string text = "x")
    {
        var path = At(relative);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, text);
        return path;
    }

    public static JsonObject Turn(double start, string text, string speaker = "Instructor")
    {
        var words = new JsonArray();
        var at = start;
        foreach (var word in text.Split(' ', StringSplitOptions.RemoveEmptyEntries))
        {
            words.Add(new JsonObject { ["text"] = word, ["start"] = at, ["end"] = at + 0.5 });
            at += 1;
        }
        return new() { ["speaker"] = speaker, ["start"] = start, ["end"] = at, ["text"] = text, ["words"] = words };
    }

    /// <summary>Puts Transcripts/[class/]stem.json and .md there and returns the JSON's path.</summary>
    public string Lecture(string stem, string? cls = null, string? audio = null, string? id = null, params JsonObject[] turns)
    {
        var folder = cls == null ? "Transcripts" : $"Transcripts/{cls}";
        var data = new JsonObject
        {
            ["schema_version"] = 1, ["status"] = "draft", ["ready"] = false, ["id"] = id ?? Guid.NewGuid().ToString(),
            ["title"] = stem, ["class"] = cls, ["kind"] = cls == null ? "unsorted" : "class", ["duration"] = 120.5, ["audio"] = audio,
            ["engine"] = "parakeet", ["turns"] = new JsonArray([.. turns.Length > 0 ? turns : [Turn(1, "hello there")]]),
        };
        Put($"{folder}/{stem}.md", $"# {stem}\n\n- Recorded file: `{stem}.m4a`\n- see {stem}\n");
        return Put($"{folder}/{stem}.json", data.ToJsonString());
    }

    public static JsonObject Read(string path) => (JsonObject)JsonNode.Parse(File.ReadAllText(path))!;

    public async Task<Library> Open()
    {
        var library = new Library(Paths, Bin);
        _open.Add(library);
        await library.Ready;
        return library;
    }

    /// <summary>Every file below Meetings, for "nothing changed".</summary>
    public string Listing() => string.Join('\n', Directory.EnumerateFiles(Paths.Meetings, "*", SearchOption.AllDirectories)
        .Order(StringComparer.Ordinal).Select(f => $"{Path.GetRelativePath(Paths.Meetings, f)} {new FileInfo(f).Length}"));

    public void Dispose()
    {
        foreach (var library in _open) library.Dispose();
        try { Directory.Delete(_root, recursive: true); }
        catch (Exception e) when (Files.IsBusy(e)) { }
    }
}
