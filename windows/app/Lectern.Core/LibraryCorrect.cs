// Corrections, a lecture's files and its slides. An edit is saved by the engine (edit_lecture() in
// transcribe_meetings.py), so that the accurate pass keeps it.
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Lectern.Core;

public sealed partial class Library
{
    // MARK: corrections

    public Task<EditAnswer> CorrectAsync(Transcript open, Turn turn, string text)
    {
        var request = Request("text", turn);
        request["text"] = text;
        return SaveEdit(open, request);
    }

    public Task<EditAnswer> NameSpeakerAsync(Transcript open, Turn turn, string name, bool all)
    {
        var request = Request("name", turn);
        request["name"] = name;
        request["all"] = all;
        return SaveEdit(open, request);
    }

    public Task<EditAnswer> ForgetUnplacedAsync(Transcript open, string kind) =>
        SaveEdit(open, new JsonObject { ["do"] = "forget", ["kind"] = kind });

    /// <summary>With what the page showed there, so that nothing is changed that was written again in the meantime.</summary>
    static JsonObject Request(string kind, Turn turn) => new()
    {
        ["do"] = kind, ["turn"] = turn.Index,
        ["seen"] = new JsonObject { ["start"] = turn.Start, ["end"] = turn.End, ["speaker"] = turn.Speaker, ["text"] = turn.Stored },
    };

    Task<EditAnswer> SaveEdit(Transcript open, JsonObject request) => Task.Run(() =>
    {
        var paths = new List<string>();
        try
        {
            if (open.Id != null) request["id"] = open.Id;
            var path = Find(open.Lecture)?.Path ?? open.Lecture.JsonPath;
            paths.Add(path);
            var said = Ask(["--edit", path], request.ToJsonString());
            JsonObject? reply = null;
            try { reply = JsonNode.Parse(LastLine(said.Output) ?? "") as JsonObject; }
            catch (JsonException) { }
            if (Said(reply, "path") is { } now) paths.Add(now);
            if (reply?["ok"] is JsonValue ok && ok.TryGetValue(out bool saved) && saved) return new EditAnswer((string?)null);
            var why = Said(reply, "say");
            return new(Said(reply, "why") switch
            {
                "changed" => "This transcript was written again while it was open. Close this, look at the new text and try again.",
                "gone" => "This lecture is no longer there.",
                "busy" => "Lectern is saving this lecture at the moment. Try again in a minute.",
                "refused" => why ?? "That can't be saved.",
                _ => "Not saved: " + (why ?? LastLine(said.Errors) ?? "the engine gave no answer"),
            });
        }
        catch (Exception e)
        {
            Log.Write($"library: could not save an edit: {e}");
            return new($"Not saved: {e.Message}");
        }
        finally { Reread(paths); }
    });

    static string? LastLine(string text) => text.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).LastOrDefault();

    /// <summary>The engine keeps a file's date when it edits it, so that alone would not show the change.</summary>
    void Reread(IReadOnlyList<string> paths)
    {
        foreach (var entry in _state.Entries.Where(e => paths.Contains(e.Path))) entry.Content.Stale = true;
        Look(rewatch: false);
    }

    // MARK: files

    public IReadOnlyList<LectureFile> FilesOf(Lecture lecture)
    {
        var entry = Find(lecture);
        if (entry == null) return [];
        var stem = entry.Path[..^5];
        var files = new List<LectureFile>();
        void Add(string title, string path)
        {
            if (File.Exists(path)) files.Add(new(title, path));
        }
        Add("Transcript", stem + ".md");
        if (entry.Lecture.AudioPath is { } audio) Add("Recording", audio);
        else if (entry.Head.Audio is { } said && Path.GetDirectoryName(Stored(said)) is { } parent && Directory.Exists(parent))
            files.Add(new("Recording folder", parent));
        Add("Notes", stem + ".notes.md");
        Add("Subtitles", stem + ".srt");
        Add("JSON", entry.Path);
        foreach (var (_, path) in SlideDecks.Attached(Anchor(entry))) Add(Path.GetFileName(path), path);
        if (_state.Lists.CourseFolder(entry.Lecture.Class) is { } course) Add("Course copy", Path.Combine(course, entry.Stem + ".md"));
        return files;
    }

    // MARK: slides

    /// <summary>Its decks are beside the recording, or beside the transcript when there is none.</summary>
    static string Anchor(Entry entry) => entry.Lecture.AudioPath ?? entry.Path;

    public Task AddSlidesAsync(Lecture lecture, IReadOnlyList<string> decks) => Task.Run(() =>
    {
        Edit(lecture, entry => SlideDecks.Add(Anchor(entry), decks));
        Markers(lecture, "saved");
    });

    public Task RemoveSlidesAsync(Lecture lecture) => Task.Run(() =>
    {
        Edit(lecture, entry =>
        {
            // The list and all that is in the folder. No name in the list is followed anywhere else.
            var folder = SlideDecks.FolderOf(Anchor(entry));
            var files = new[] { SlideDecks.ListOf(Anchor(entry)) }.Where(File.Exists).ToList();
            if (Directory.Exists(folder)) files.AddRange(Directory.EnumerateFiles(folder, "*", SearchOption.AllDirectories));
            if (files.Count > 0)
            {
                LibraryChange.Probe(files);
                try { _bin.Recycle(files); }
                catch (Exception e) when (e is not InvalidOperationException)
                {
                    Log.Write($"could not remove the slides of {entry.Stem}: {e.Message}");
                    throw new InvalidOperationException("The slides could not be moved to the Recycle Bin. Close what has them open and try again.", e);
                }
            }
            SlideDecks.TryDeleteEmpty(folder);
        });
        Markers(lecture, "removed");
    });

    [GeneratedRegex(@"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2} ")]
    private static partial Regex LogStamp();

    /// <summary>Writes the slide markers into the transcript anew.</summary>
    void Markers(Lecture lecture, string done)
    {
        var path = Find(lecture)?.Path ?? lecture.JsonPath;
        string? why = null;
        try
        {
            var said = Ask(["--slides", path]);
            // The engine's log goes to its output.
            if (said.Code != 0) why = LogStamp().Replace(LastLine(said.Output) ?? LastLine(said.Errors) ?? "the engine gave no answer.", "");
        }
        catch (Exception e) { why = e.Message; }
        Reread([path]);
        if (why != null) throw new InvalidOperationException($"The slides are {done}, but the slide markers could not be updated: {why}");
    }
}
