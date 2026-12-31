// What a sample lecture answers when somebody changes it, hands it over or imports another one.
using Lectern.Core;

namespace Lectern.App.Fakes;

public sealed partial class FakeLibrary
{
    /// <summary>The next edit is refused with these words.</summary>
    public string? Refuse { get; set; }
    /// <summary>What was changed by hand, by lecture.</summary>
    private readonly Dictionary<string, Func<Transcript, Transcript>> edits = [];
    private readonly Dictionary<string, IReadOnlyList<string>> decks = [];

    /// <summary>Puts something into a sample lecture that it does not have by itself.</summary>
    public void Change(Lecture lecture, Func<Transcript, Transcript> change)
    {
        var before = edits.GetValueOrDefault(lecture.Id);
        edits[lecture.Id] = before is null ? change : t => change(before(t));
    }

    private Transcript Edited(Lecture lecture)
    {
        var t = Sample.Transcript(lecture);
        t = t with { Id = lecture.Id, Turns = [.. t.Turns.Select((x, i) => x with { Index = i, Stored = x.Text })], Decks = decks.GetValueOrDefault(lecture.Id) ?? [] };
        return edits.TryGetValue(lecture.Id, out var change) ? change(t) : t;
    }

    private Task<EditAnswer> Edit(Transcript open, string what, Func<Transcript, Transcript> change)
    {
        if (Refuse is { } why) { Refuse = null; return Task.FromResult(new EditAnswer(why)); }
        Done.Add(what);
        Change(open.Lecture, change);
        return Task.FromResult(new EditAnswer((string?)null));
    }

    private static Transcript Turns(Transcript t, Func<Turn, bool> which, Func<Turn, Turn> change) => t with { Turns = [.. t.Turns.Select(x => which(x) ? change(x) : x)] };

    public Task<EditAnswer> CorrectAsync(Transcript open, Turn turn, string text) => Edit(open, $"correct {turn.Index}",
        t => Turns(t, x => x.Index == turn.Index, x => x with { Text = text, Stored = text, Was = (x.Was ?? x.Stored) is var was && was == text ? null : was }));

    public Task<EditAnswer> NameSpeakerAsync(Transcript open, Turn turn, string name, bool all) => Edit(open, $"name {turn.Own} {name}".Trim(),
        t => Turns(t, x => x.Own == turn.Own || all && x.Speaker == turn.Speaker, x => x with { Speaker = name == "" ? x.Own : name, Label = name == "" ? null : x.Own }));

    public Task<EditAnswer> ForgetUnplacedAsync(Transcript open, string kind) => Edit(open, $"forget {kind}",
        t => kind == "name" ? t with { UnplacedNames = [] } : t with { UnplacedTexts = [] });

    public IReadOnlyList<LectureFile> FilesOf(Lecture lecture) =>
    [
        new("Transcript", System.IO.Path.ChangeExtension(lecture.JsonPath, ".md")), new("Recording", lecture.AudioPath ?? ""),
        new("Notes", System.IO.Path.ChangeExtension(lecture.JsonPath, ".notes.md")), new("Subtitles", System.IO.Path.ChangeExtension(lecture.JsonPath, ".srt")), new("JSON", lecture.JsonPath),
    ];

    public Task AddSlidesAsync(Lecture lecture, IReadOnlyList<string> files)
    {
        Done.Add($"slides {files.Count}");
        decks[lecture.Id] = [.. decks.GetValueOrDefault(lecture.Id) ?? [], .. files.Select(f => System.IO.Path.GetFileName(f))];
        return Task.CompletedTask;
    }
    public Task RemoveSlidesAsync(Lecture lecture) { Done.Add("no slides"); decks.Remove(lecture.Id); return Task.CompletedTask; }
}

/// <summary>Every word is in the dictionary but those of the samples that a list is for.</summary>
public sealed class FakeSpelling : ISpelling
{
    public bool? Knows(string word, string language) => !word.Contains("squeez", StringComparison.OrdinalIgnoreCase) && !word.Contains("quee", StringComparison.OrdinalIgnoreCase);
    public IReadOnlyList<string> Languages => ["en"];
}
