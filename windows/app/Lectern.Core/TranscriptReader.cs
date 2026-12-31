// Reads <name>.json (docs/FORMAT.md). Tolerant: a field that is not there, or is something else than expected,
// is left out. A file that is no whole JSON is another matter: somebody is writing it, and it is read again later.
using System.Collections.Concurrent;
using System.Text.Json;

namespace Lectern.Core;

/// <summary>What the list of lectures needs: everything but the turns, which are nearly all of the file.</summary>
internal sealed record TranscriptHead(string? Id, string? Class, string? Audio, string? Source, double Duration,
    string? Engine, string? Status, string? ScheduledStart, string? StartedAt, string? AlternateOf, string? Quality,
    string? Course = null, string? Meeting = null, string? Room = null, bool IsTranscript = true)
{
    public bool IsFinal => Engine is "cohere-asr" or "qwen3-asr" or "cloud-asr" || Status == "accurate";
}

internal static class TranscriptReader
{
    public static byte[] Bytes(string path)
    {
        using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        var bytes = new byte[file.Length];
        var read = 0;
        while (read < bytes.Length && file.Read(bytes, read, bytes.Length - read) is > 0 and var n) read += n;
        return read == bytes.Length ? bytes : bytes[..read];
    }

    static ReadOnlyMemory<byte> WithoutMark(byte[] bytes) =>
        bytes is [0xEF, 0xBB, 0xBF, ..] ? bytes.AsMemory(3) : bytes;

    sealed class Kept
    {
        public (DateTime, long, DateTime) Stamp;
        public TranscriptHead? Head;
    }

    static readonly ConcurrentDictionary<string, Kept> Heads = new();

    public static (DateTime, long, DateTime) Stamp(FileInfo file) => (file.LastWriteTimeUtc, file.Length, file.CreationTimeUtc);

    /// <summary>The head of any JSON object, or null. The list of lectures and the timetable both want it at the start,
    /// and a term of transcripts is hundreds of megabytes: whoever comes first reads the file, once until it changes.
    /// again: read it whatever its stamp says, because an edit keeps the file's date.</summary>
    public static TranscriptHead? Head(FileInfo file, bool again = false)
    {
        var stamp = Stamp(file);
        var kept = Heads.GetOrAdd(file.FullName, _ => new());
        lock (kept)
        {
            if (again || kept.Stamp != stamp)
            {
                (kept.Head, kept.Stamp) = (Fields(Bytes(file.FullName)), stamp);
                _toKeep = true;
            }
            return kept.Head;
        }
    }

    // The heads are also kept from one start to the next, or the window would wait for all of those files to be read.
    // What is there counts only for a file that has the same times and size still.

    sealed record Stored(string Path, DateTime Written, long Size, DateTime Made, TranscriptHead? Head);
    sealed record Shelf(int Version, IReadOnlyList<Stored> Heads);

    /// <summary>One more when a head has other fields, or gets them in another way.</summary>
    const int Version = 2;
    static volatile bool _toKeep;

    public static void Recall(string file)
    {
        if (Files.ReadJson<Shelf>(file) is not { Version: Version, Heads: { } heads }) return;
        foreach (var one in heads)
            if (one?.Path != null) Heads.TryAdd(one.Path, new() { Stamp = (one.Written, one.Size, one.Made), Head = one.Head });
    }

    /// <summary>Writes the heads of these files, when one was read since the last time.</summary>
    public static void Keep(string file, IEnumerable<string> paths)
    {
        if (!_toKeep) return;
        _toKeep = false;
        var heads = new List<Stored>();
        foreach (var path in paths)
            if (Heads.TryGetValue(path, out var kept))
                lock (kept) heads.Add(new(path, kept.Stamp.Item1, kept.Stamp.Item2, kept.Stamp.Item3, kept.Head));
        try { Files.WriteJson(file, new Shelf(Version, heads)); }
        catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"library: {Path.GetFileName(file)} could not be written: {e.Message}"); }
    }

    /// <summary>Null for JSON that is no transcript. JsonException for a file that is not whole.</summary>
    public static TranscriptHead? Head(byte[] bytes) => Fields(bytes) is { IsTranscript: true } head ? head : null;

    static TranscriptHead? Fields(byte[] bytes)
    {
        var reader = new Utf8JsonReader(WithoutMark(bytes).Span);
        if (!reader.Read()) throw new JsonException("empty");
        if (reader.TokenType != JsonTokenType.StartObject) return null;
        var fields = new Dictionary<string, JsonElement>();
        var transcript = false;
        while (reader.Read() && reader.TokenType == JsonTokenType.PropertyName)
        {
            var name = reader.GetString()!;
            reader.Read();
            if (name is "turns" or "all_turns")
            {
                transcript |= name == "turns" && reader.TokenType == JsonTokenType.StartArray;
                reader.Skip();
            }
            else if (name is "schema_version" or "id" or "class" or "audio" or "source" or "duration" or "engine" or "status"
                     or "scheduled_start" or "started_at" or "alternate_of" or "quality" or "course" or "meeting" or "room")
            {
                transcript |= name == "schema_version";
                fields[name] = JsonElement.ParseValue(ref reader);
            }
            else reader.Skip();
        }
        if (reader.TokenType != JsonTokenType.EndObject || reader.Read()) throw new JsonException("not whole");
        string? Text(string key) => fields.TryGetValue(key, out var v) && v.ValueKind == JsonValueKind.String && v.GetString() is { Length: > 0 } s ? s : null;
        var duration = fields.TryGetValue("duration", out var d) && d.ValueKind == JsonValueKind.Number ? d.GetDouble() : 0;
        return new(Text("id"), Text("class"), Text("audio"), Text("source"), duration is >= 0 and < 1e7 ? duration : 0,
            Text("engine"), Text("status"), Text("scheduled_start"), Text("started_at"), Text("alternate_of"),
            fields.TryGetValue("quality", out var q) ? Said(q, "rating") : null, Text("course"), Text("meeting"), Text("room"), transcript);
    }

    static IEnumerable<JsonElement> Items(JsonElement root, string key) =>
        root.ValueKind == JsonValueKind.Object && root.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.Array
            ? v.EnumerateArray() : [];

    static string Text(JsonElement o, string key) =>
        o.ValueKind == JsonValueKind.Object && o.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString()! : "";

    static string? Said(JsonElement o, string key) => Text(o, key) is { Length: > 0 } s ? s : null;

    static JsonElement Under(JsonElement o, string key) =>
        o.ValueKind == JsonValueKind.Object && o.TryGetProperty(key, out var v) ? v : default;

    static double? Number(JsonElement o, string key) =>
        o.ValueKind == JsonValueKind.Object && o.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.Number ? v.GetDouble() : null;

    /// <summary>The whole file, but for what is not in it: the notes and the slides' names.</summary>
    public static Transcript Body(byte[] bytes, Lecture lecture)
    {
        using var doc = JsonDocument.Parse(WithoutMark(bytes));
        var root = doc.RootElement;
        var turns = new List<Turn>();
        var starts = new List<double>();   // by place in the file, which is what slides and chapters point at
        foreach (var raw in Items(root, "turns"))
        {
            var start = Number(raw, "start") ?? 0;
            starts.Add(start);
            var (text, unclear) = TurnText(raw);
            if (text.Length == 0) continue;
            var words = new List<Word>();
            foreach (var w in Items(raw, "words"))
            {
                var said = Text(w, "text").Trim();
                if (said.Length == 0 || said == "[unclear]" || Number(w, "start") is not { } at) continue;
                words.Add(new(said, at, Number(w, "end") ?? at, unclear));
            }
            var speaker = Text(raw, "speaker");
            turns.Add(new(speaker.Length == 0 ? "Speaker" : speaker, start, Number(raw, "end") ?? start, text, words)
            {
                Index = starts.Count - 1, Label = Said(raw, "label"), Stored = Text(raw, "text"), Was = Said(Under(raw, "was"), "text"),
            });
        }

        double? At(JsonElement o) => Number(o, "turn") is { } i && i >= 0 && i < starts.Count ? starts[(int)i] : null;
        var marks = Items(root, "marks").Where(m => Text(m, "label").Length > 0)
            .Select(m => new TimedNote(Number(m, "t") ?? 0, Text(m, "label"))).OrderBy(m => m.Time).ToList();
        var chapters = Items(root, "chapters").Where(c => Text(c, "heading").Length > 0)
            .Select(c => new TimedNote(Number(c, "start") ?? At(c) ?? 0, Text(c, "heading"))).ToList();
        var slides = Items(root, "slides").Where(s => Text(s, "marker").Length > 0)
            .Select(s => new TimedNote(At(s) ?? 0, Text(s, "marker"))).ToList();
        var unplaced = Items(root, "unplaced_edits").ToList();
        return new(lecture, turns, marks, chapters, slides, null)
        {
            Id = Said(root, "id"), Language = Said(root, "language") ?? "en",
            UnplacedNames = unplaced.Where(e => Text(e, "do") == "name" && Said(e, "name") != null).Select(e => Text(e, "name")).ToList(),
            UnplacedTexts = unplaced.Where(e => Text(e, "do") == "text")
                .Select(e => new UnplacedText(Number(Under(e, "seen"), "start") ?? 0, Text(Under(e, "seen"), "text"), Text(e, "text"))).ToList(),
        };
    }

    /// <summary>A turn the accurate model failed on keeps the draft's words and says so, as on the Mac.</summary>
    public static (string Text, bool Unclear) TurnText(JsonElement raw)
    {
        var text = Text(raw, "text").Trim();
        var kept = raw.ValueKind == JsonValueKind.Object && raw.TryGetProperty("kept_draft", out var k) && k.ValueKind == JsonValueKind.True;
        if (text.StartsWith("[unclear]", StringComparison.Ordinal)) return (text, true);
        return kept && text.Length > 0 ? ("[unclear] " + text, true) : (text, false);
    }
}
