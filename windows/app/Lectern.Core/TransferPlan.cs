// What an import would bring in, as import_transfer.py reads it and as somebody changes it in the import window.
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Lectern.Core;

public sealed record TransferLecture(string Id, string Title, string Date, string Source, string SourceLabel,
    string? Audio, string? Transcript, string? Summary, string Note, bool TextOnly)
{
    public bool Skip { get; init; }
    /// <summary>The transcript that was found for it, before another was picked by hand.</summary>
    public string? Found { get; init; }
    public bool Picked => Transcript != Found;
}

public sealed record TransferUnmatched(string Name, string Kind, string Path, string Why);

public sealed partial record TransferPlan(string Source, string SourceLabel, IReadOnlyList<TransferLecture> Lectures, IReadOnlyList<TransferUnmatched> Unmatched)
{
    /// <summary>The apps an export can be said to be from, as in transfer.swift.</summary>
    public static readonly IReadOnlyList<(string Id, string Label)> Sources =
    [
        ("auto", "Automatic"), ("otter", "Otter.ai"), ("descript", "Descript"), ("rev", "Rev"), ("fireflies", "Fireflies.ai"),
        ("notta", "Notta"), ("trint", "Trint"), ("sonix", "Sonix"), ("happy-scribe", "Happy Scribe"), ("temi", "Temi"),
        ("macwhisper", "MacWhisper"), ("word", "Microsoft Word"), ("onenote", "OneNote"), ("teams", "Microsoft Teams"),
        ("zoom", "Zoom"), ("meet", "Google Meet"), ("recorder", "Google Recorder"), ("grain", "Grain"), ("tldv", "tl;dv"), ("fathom", "Fathom"),
    ];

    public static string LabelOf(string id) => Sources.FirstOrDefault(s => s.Id == id).Label ?? id;

    public static string NameOf(string path) => path.Split('/', '\\')[^1];

    /// <summary>Which file of an export a path means. What is in a zip lies in another temporary folder after each look at it.</summary>
    public static string FileOf(string path)
    {
        var folder = Unpacked().Match(path);
        return folder.Success ? path[(folder.Index + folder.Length)..].Replace('\\', '/') : path;
    }

    [GeneratedRegex(@"[/\\]lectern-import-\d+-[^/\\]*[/\\]")]
    private static partial Regex Unpacked();

    /// <summary>The transcripts picked for a recording. They are shown there and nowhere else.</summary>
    public IReadOnlySet<string> Given => Lectures.Where(l => l.Picked && l.Transcript != null).Select(l => FileOf(l.Transcript!)).ToHashSet();

    /// <summary>The transcripts that were found for a recording and taken away from it, and no other has.</summary>
    public IReadOnlyList<(string Name, string Path)> Taken
    {
        get
        {
            var given = Given;
            return [.. Lectures.Where(l => l.Picked && l.Found != null && !given.Contains(FileOf(l.Found))).Select(l => (NameOf(l.Found!), l.Found!))];
        }
    }

    /// <summary>The transcripts a recording can be given: those that fit nowhere, those that would be a lecture without
    /// sound, and those taken away from a recording.</summary>
    public IReadOnlyList<(string Name, string Path)> Choices(TransferLecture lecture)
    {
        var given = Given;
        var all = Unmatched.Where(u => u.Kind == "transcript").Select(u => (u.Name, u.Path))
            .Concat(Lectures.Where(l => l.TextOnly && l.Transcript != null).Select(l => (NameOf(l.Transcript!), l.Transcript!)));
        return [.. all.Where(c => !given.Contains(FileOf(c.Item2))).Concat(Taken)];
    }

    /// <summary>The lectures that have a row: not one whose text was given to a recording.</summary>
    public IReadOnlyList<TransferLecture> Shown
    {
        get
        {
            var given = Given;
            return [.. Lectures.Where(l => !l.TextOnly || l.Transcript == null || !given.Contains(FileOf(l.Transcript)))];
        }
    }

    /// <summary>The files that are left out, with why.</summary>
    public IReadOnlyList<(string Name, string Why)> LeftOut
    {
        get
        {
            var given = Given;
            return [.. Unmatched.Where(u => !given.Contains(FileOf(u.Path)))
                    .Select(u => (u.Name, u.Why.Length == 0 ? $"Unmatched {u.Kind}" : $"Left out: {u.Why}")),
                .. Taken.Select(t => (t.Name, "Left out: taken away from its recording"))];
        }
    }

    TransferPlan With(TransferLecture old, TransferLecture now) => this with { Lectures = [.. Lectures.Select(l => ReferenceEquals(l, old) ? now : l)] };

    /// <summary>Another transcript for a recording, or with null none.</summary>
    public TransferPlan Pick(TransferLecture lecture, string? path) => With(lecture, lecture with { Transcript = Same(lecture, path) });

    /// <summary>Skip it, or include it again.</summary>
    public TransferPlan Skip(TransferLecture lecture) => With(lecture, lecture with { Skip = !lecture.Skip });

    static string? Same(TransferLecture lecture, string? path) =>
        string.IsNullOrEmpty(path) ? null : lecture.Found != null && FileOf(lecture.Found) == FileOf(path) ? lecture.Found : path;

    /// <summary>What was skipped and picked stays so when the files are looked at again.</summary>
    public TransferPlan Keep(TransferPlan? old)
    {
        if (old == null) return this;
        var before = old.Lectures.ToLookup(l => l.Id);
        return this with
        {
            Lectures = [.. Lectures.Select(l => before[l.Id].FirstOrDefault() is not { } was ? l : l with
            {
                Skip = l.Skip || was.Skip,
                Transcript = was.Picked ? Same(l, was.Transcript) : l.Transcript,
            })],
        };
    }

    /// <summary>What the engine printed for a preview. Throws JsonException when it is something else.</summary>
    public static TransferPlan Parse(string said)
    {
        var at = said.IndexOf('{');
        if (at < 0 || JsonNode.Parse(said[at..]) is not JsonObject plan || plan["lectures"] is not JsonArray lectures)
            throw new JsonException("no plan");
        static string? Text(JsonObject row, string key) => row[key] is JsonValue v && v.TryGetValue(out string? s) && s.Length > 0 ? s : null;
        static bool Yes(JsonObject row, string key) => row[key] is JsonValue v && v.TryGetValue(out bool b) && b;
        var source = Text(plan, "source") ?? "auto";
        return new(source, Text(plan, "source_label") ?? LabelOf(source),
            [.. lectures.OfType<JsonObject>().Select(row =>
            {
                var from = Text(row, "source") ?? "auto";
                return new TransferLecture(Text(row, "id") ?? "", Text(row, "title") ?? "Lecture", Text(row, "date") ?? "", from,
                    Text(row, "source_label") ?? LabelOf(from), Text(row, "audio"), Text(row, "transcript"), Text(row, "summary"),
                    Text(row, "note") ?? "", Yes(row, "text_only")) { Skip = Yes(row, "skip"), Found = Text(row, "transcript") };
            })],
            [.. (plan["unmatched"] as JsonArray ?? []).OfType<JsonObject>().Select(row =>
                new TransferUnmatched(Text(row, "name") ?? "", Text(row, "kind") ?? "other", Text(row, "path") ?? "", Text(row, "why") ?? ""))]);
    }

    /// <summary>For --pairings: what was changed by hand. A transcript is named only when it was picked.</summary>
    public string Pairings() => new JsonObject
    {
        ["lectures"] = new JsonArray([.. Lectures.Select(l =>
        {
            var row = new JsonObject { ["id"] = l.Id, ["skip"] = l.Skip, ["title"] = l.Title };
            if (l.Picked) row["transcript"] = l.Transcript;
            return (JsonNode)row;
        })]),
    }.ToJsonString();
}

/// <summary>Landed: a line for each lecture that is in the Inbox. Failed: one for each that is not, with the reason.</summary>
public sealed record TransferReport(IReadOnlyList<string> Landed, IReadOnlyList<(string Title, string Why)> Failed, IReadOnlyList<(string Title, string Why)> Skipped)
{
    /// <summary>The plan's lectures that are in the Inbox now, so that another try leaves them out.</summary>
    public IReadOnlyList<string> LandedIds { get; init; } = [];
}
