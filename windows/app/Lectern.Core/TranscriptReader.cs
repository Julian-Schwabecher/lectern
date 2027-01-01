// Reads <name>.json (docs/FORMAT.md). Tolerant: a field that is not there, or is something else than expected,
// is left out. A file that is no whole JSON is another matter: somebody is writing it, and it is read again later.
using System.Buffers;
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

    /// <summary>The same for a reader that keeps none of the bytes: the array is used again for the next file. A semester
    /// of transcripts read one by one would else be hundreds of megabytes of new arrays.</summary>
    public static T Reading<T>(string path, Func<ReadOnlySpan<byte>, T> read)
    {
        using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, bufferSize: 0);
        var length = checked((int)file.Length);
        var bytes = ArrayPool<byte>.Shared.Rent(length);
        try { return read(bytes.AsSpan(0, file.ReadAtLeast(bytes.AsSpan(0, length), length, throwOnEndOfStream: false))); }
        finally { ArrayPool<byte>.Shared.Return(bytes); }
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

    static string Text(JsonElement o, string key) =>
        o.ValueKind == JsonValueKind.Object && o.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString()! : "";

    static string? Said(JsonElement o, string key) => Text(o, key) is { Length: > 0 } s ? s : null;

    static JsonElement Under(JsonElement o, string key) =>
        o.ValueKind == JsonValueKind.Object && o.TryGetProperty(key, out var v) ? v : default;

    static double? Number(JsonElement o, string key) =>
        o.ValueKind == JsonValueKind.Object && o.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.Number ? v.GetDouble() : null;

    /// <summary>The whole file, but for what is not in it: the notes and the slides' names. The turns are nearly all of it and
    /// are read token by token, as the search reads them. Of a name that is there twice the last one counts.</summary>
    public static Transcript Body(ReadOnlySpan<byte> bytes, Lecture lecture)
    {
        var reader = new Utf8JsonReader(bytes.StartsWith("\uFEFF"u8) ? bytes[3..] : bytes);
        if (!reader.Read()) throw new JsonException("empty");
        var turns = new List<Turn>();
        var starts = new List<double>();   // by place in the file, which is what slides and chapters point at
        var fields = new Dictionary<string, JsonElement>();
        if (reader.TokenType != JsonTokenType.StartObject) reader.Skip();
        else
        {
            var said = new List<(string Text, double Start, double? End)>();
            while (reader.Read() && reader.TokenType == JsonTokenType.PropertyName)
            {
                var name = reader.GetString()!;
                reader.Read();
                if (name == "turns")
                {
                    turns.Clear();
                    starts.Clear();
                    if (reader.TokenType != JsonTokenType.StartArray) reader.Skip();
                    else while (reader.Read() && reader.TokenType != JsonTokenType.EndArray) ReadTurn(ref reader, turns, starts, said);
                }
                else if (name is "marks" or "chapters" or "slides" or "unplaced_edits" or "id" or "language") fields[name] = JsonElement.ParseValue(ref reader);
                else reader.Skip();
            }
        }
        if (reader.Read()) throw new JsonException("not whole");
        IEnumerable<JsonElement> Listed(string key) => fields.TryGetValue(key, out var v) && v.ValueKind == JsonValueKind.Array ? v.EnumerateArray() : [];
        string? Given(string key) => fields.TryGetValue(key, out var v) && v.ValueKind == JsonValueKind.String && v.GetString() is { Length: > 0 } s ? s : null;

        double? At(JsonElement o) => Number(o, "turn") is { } i && i >= 0 && i < starts.Count ? starts[(int)i] : null;
        var marks = Listed("marks").Where(m => Text(m, "label").Length > 0)
            .Select(m => new TimedNote(Number(m, "t") ?? 0, Text(m, "label"))).OrderBy(m => m.Time).ToList();
        var chapters = Listed("chapters").Where(c => Text(c, "heading").Length > 0)
            .Select(c => new TimedNote(Number(c, "start") ?? At(c) ?? 0, Text(c, "heading"))).ToList();
        var slides = Listed("slides").Where(s => Text(s, "marker").Length > 0)
            .Select(s => new TimedNote(At(s) ?? 0, Text(s, "marker"))).ToList();
        var unplaced = Listed("unplaced_edits").ToList();
        return new(lecture, turns, marks, chapters, slides, null)
        {
            Id = Given("id"), Language = Given("language") ?? "en",
            UnplacedNames = unplaced.Where(e => Text(e, "do") == "name" && Said(e, "name") != null).Select(e => Text(e, "name")).ToList(),
            UnplacedTexts = unplaced.Where(e => Text(e, "do") == "text")
                .Select(e => new UnplacedText(Number(Under(e, "seen"), "start") ?? 0, Text(Under(e, "seen"), "text"), Text(e, "text"))).ToList(),
        };
    }

    /// <summary>The value the reader is at, when it is a text or a number; else it is passed over.</summary>
    static string TextAt(ref Utf8JsonReader reader)
    {
        var text = reader.TokenType == JsonTokenType.String ? reader.GetString()! : "";
        reader.Skip();
        return text;
    }

    static double? NumberAt(ref Utf8JsonReader reader)
    {
        double? number = reader.TokenType == JsonTokenType.Number ? reader.GetDouble() : null;
        reader.Skip();
        return number;
    }

    /// <summary>`said` is only lent, so that there is one list for all turns.</summary>
    static void ReadTurn(ref Utf8JsonReader reader, List<Turn> turns, List<double> starts, List<(string Text, double Start, double? End)> said)
    {
        if (reader.TokenType != JsonTokenType.StartObject)
        {
            reader.Skip();
            starts.Add(0);
            return;
        }
        double? start = null, end = null;
        string stored = "", speaker = "", label = "", was = "";
        var kept = false;
        said.Clear();
        while (reader.Read() && reader.TokenType == JsonTokenType.PropertyName)
        {
            if (reader.ValueTextEquals("words"u8))
            {
                reader.Read();
                said.Clear();
                if (reader.TokenType != JsonTokenType.StartArray) reader.Skip();
                else while (reader.Read() && reader.TokenType != JsonTokenType.EndArray) ReadWord(ref reader, said);
            }
            else if (reader.ValueTextEquals("start"u8)) { reader.Read(); start = NumberAt(ref reader); }
            else if (reader.ValueTextEquals("end"u8)) { reader.Read(); end = NumberAt(ref reader); }
            else if (reader.ValueTextEquals("text"u8)) { reader.Read(); stored = TextAt(ref reader); }
            else if (reader.ValueTextEquals("speaker"u8)) { reader.Read(); speaker = TextAt(ref reader); }
            else if (reader.ValueTextEquals("label"u8)) { reader.Read(); label = TextAt(ref reader); }
            else if (reader.ValueTextEquals("was"u8)) { reader.Read(); was = Text(JsonElement.ParseValue(ref reader), "text"); }
            else if (reader.ValueTextEquals("kept_draft"u8)) { reader.Read(); kept = reader.TokenType == JsonTokenType.True; reader.Skip(); }
            else { reader.Read(); reader.Skip(); }
        }
        var at = start ?? 0;
        starts.Add(at);
        var (text, unclear) = TurnText(stored, kept);
        if (text.Length == 0) return;
        var words = new List<Word>(said.Count);
        foreach (var w in said) words.Add(new(w.Text, w.Start, w.End ?? w.Start, unclear));
        turns.Add(new(speaker.Length == 0 ? "Speaker" : speaker, at, end ?? at, text, words)
        {
            Index = starts.Count - 1, Label = label.Length > 0 ? label : null, Stored = stored, Was = was.Length > 0 ? was : null,
        });
    }

    static void ReadWord(ref Utf8JsonReader reader, List<(string Text, double Start, double? End)> said)
    {
        if (reader.TokenType != JsonTokenType.StartObject) { reader.Skip(); return; }
        var text = "";
        double? start = null, end = null;
        while (reader.Read() && reader.TokenType == JsonTokenType.PropertyName)
        {
            if (reader.ValueTextEquals("text"u8)) { reader.Read(); text = TextAt(ref reader); }
            else if (reader.ValueTextEquals("start"u8)) { reader.Read(); start = NumberAt(ref reader); }
            else if (reader.ValueTextEquals("end"u8)) { reader.Read(); end = NumberAt(ref reader); }
            else { reader.Read(); reader.Skip(); }
        }
        text = text.Trim();
        if (text.Length > 0 && text != "[unclear]" && start is { } at) said.Add((text, at, end));
    }

    /// <summary>A turn the accurate model failed on keeps the draft's words and says so, as on the Mac.</summary>
    public static (string Text, bool Unclear) TurnText(string said, bool kept)
    {
        var text = said.Trim();
        if (text.StartsWith("[unclear]", StringComparison.Ordinal)) return (text, true);
        return kept && text.Length > 0 ? ("[unclear] " + text, true) : (text, false);
    }
}
