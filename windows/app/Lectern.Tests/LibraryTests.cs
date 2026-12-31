using System.Text;
using System.Text.Json.Nodes;
using Lectern.Core;
using Xunit;

namespace Lectern.Tests;

public sealed class LibraryTests : IDisposable
{
    readonly LibraryBox box = new();
    public void Dispose() => box.Dispose();

    [Fact]
    public async Task Lists_transcripts_newest_first_and_no_sidecars()
    {
        box.Lecture("2026-10-05 09.00 Algebra Groups", "Algebra", id: "a");
        box.Lecture("2026-10-19 14.10 Algebra – Rings", "Algebra", id: "b");
        box.Lecture("Loose talk", id: "c");
        foreach (var end in new[] { ".fast.json", ".marks.json", ".slot.json", ".capture.json", ".draft.json", ".slides.json" })
            box.Put("Transcripts/Algebra/2026-10-05 09.00 Algebra Groups" + end, """{"schema_version": 1, "turns": []}""");
        box.Put("Transcripts/index.json", """{"lectures": []}""");
        box.Put("Transcripts/.hidden.json", """{"turns": []}""");
        box.Put("Transcripts/other.json", """{"of": "another program"}""");
        box.Put("Transcripts/Loose talk.sync-conflict-20261001-1.json", """{"turns": []}""");
        box.Lecture("Loose talk 2", id: "c");   // iCloud's copy
        box.Put("Vocab/Biology.txt", "cell\n");
        box.Put("Vocab/Club.txt", "@noclass\n");
        box.Put("Vocab/_common.txt", "word\n");

        var library = await box.Open();

        Assert.Equal(["b", "a", "c"], library.Lectures.Select(l => l.Id));
        var newest = library.Lectures[0];
        Assert.Equal(("Algebra – Rings", "Algebra", new DateTime(2026, 10, 19, 14, 10, 0), LectureState.Draft),
            (newest.Title, newest.Class, newest.StartedAt, newest.State));
        Assert.Equal(120.5, newest.Duration.TotalSeconds);
        Assert.Null(library.Lectures[2].StartedAt);
        Assert.Equal(["Algebra", "Biology"], library.Classes);
    }

    [Fact]
    public async Task A_course_number_in_the_name_is_not_a_time()
    {
        box.Put("Vocab/18.06.txt", "vector\n");
        box.Lecture("2026-10-19 18.06 04", "18.06");

        var lecture = (await box.Open()).Lectures.Single();

        Assert.Equal("18.06 04", lecture.Title);
        Assert.Equal(new DateTime(2026, 10, 19), lecture.StartedAt);
    }

    [Fact]
    public async Task Half_written_file_keeps_the_last_whole_version()
    {
        var path = box.Lecture("2026-10-05 09.00 Talk", id: "a");
        box.Put("Transcripts/never whole.json", """{"schema_version": 1, "turns": [""");
        var library = await box.Open();
        var before = library.Lectures.Single();
        var changes = 0;
        library.Changed += () => changes++;

        await File.WriteAllTextAsync(path, """{"schema_version": 1, "id": "a", "duration": 900, "turns": [{"te""");
        await library.RefreshAsync();
        Assert.Equal(before, library.Lectures.Single());

        await File.WriteAllTextAsync(path, """{"schema_version": 1, "id": "a", "duration": 900, "turns": []}""");
        await library.RefreshAsync();
        Assert.Equal(900, library.Lectures.Single().Duration.TotalSeconds);
        Assert.True(changes >= 1);
    }

    [Fact]
    public async Task Changed_only_when_something_did()
    {
        box.Lecture("2026-10-05 09.00 Talk");
        var library = await box.Open();
        await Task.Delay(100);
        var changes = 0;
        library.Changed += () => Interlocked.Increment(ref changes);

        await library.RefreshAsync();
        Assert.Equal(0, changes);

        box.Put("Transcripts/2026-10-05 09.00 Talk.notes.md", "# Notes");
        await library.RefreshAsync();
        await Task.Delay(1200);   // the watcher's own look finds nothing new
        Assert.Equal(1, changes);
        Assert.Equal("# Notes", library.Open(library.Lectures[0]).NotesMarkdown);
    }

    async Task Until(Func<bool> done)
    {
        for (var i = 0; i < 100 && !done(); i++) await Task.Delay(100);
        Assert.True(done());
    }

    [Fact]
    public async Task Follows_the_folder_without_being_asked()
    {
        var library = await box.Open();

        box.Lecture("2026-10-05 09.00 Talk", "Algebra");

        await Until(() => library.Lectures.Count == 1);
    }

    [Fact]
    public async Task A_folder_that_goes_and_comes_back_is_read_again()
    {
        box.Lecture("2026-10-05 09.00 Talk");
        var library = await box.Open();
        var away = box.Outside("away");

        Files.Retry(() => Directory.Move(box.Paths.Meetings, away));   // Windows: not while a text is read ahead
        await library.RefreshAsync();
        Assert.Empty(library.Lectures);

        Files.Retry(() => Directory.Move(away, box.Paths.Meetings));
        await library.RefreshAsync();
        Assert.Single(library.Lectures);
    }

    [Fact]
    public async Task Finds_the_recording_where_it_is()
    {
        var here = box.Put("Processed/Algebra/one.m4a");
        var moved = box.Put("Processed/Other/two.m4a");
        var nfd = box.Put("Processed/" + "Café.m4a".Normalize(NormalizationForm.FormD));
        var outside = box.Outside("three.m4a");
        await File.WriteAllTextAsync(outside, "x");
        box.Lecture("a", "Algebra", "Processed/Algebra/one.m4a", "a");
        box.Lecture("b", "Algebra", "/Users/someone/Meetings/Processed/two.m4a", "b");
        box.Lecture("c", null, "../three.m4a", "c");
        box.Lecture("d", null, "Processed/Café.m4a", "d");
        box.Lecture("e", null, "Processed/gone.m4a", "e");

        var audio = (await box.Open()).Lectures.ToDictionary(l => l.Id, l => l.AudioPath);

        Assert.Equal(here, audio["a"]);
        Assert.Equal(moved, audio["b"]);
        Assert.Equal(outside, audio["c"]);
        Assert.Equal(nfd, audio["d"]);
        Assert.Null(audio["e"]);
    }

    [Fact]
    public async Task A_transcript_that_did_not_change_is_not_read_again_at_the_next_start()
    {
        using var box = new LibraryBox();
        var known = box.Lecture("2026-11-04 14.10 Limits", "Calculus");
        var changed = box.Lecture("2026-11-05 14.10 Series", "Calculus");
        void Shelf(int version, string cls) => Files.WriteWhole(Path.Combine(box.Paths.Caches(), "lectern-heads.json"), new JsonObject
        {
            ["version"] = version,
            ["heads"] = new JsonArray([.. new[] { known, changed }.Select(path => new FileInfo(path)).Select(file => new JsonObject
            {
                ["path"] = file.FullName, ["written"] = file.LastWriteTimeUtc, ["made"] = file.CreationTimeUtc,
                ["size"] = file.Length + (file.FullName == changed ? 1 : 0),
                ["head"] = new JsonObject { ["id"] = file.Name, ["class"] = cls, ["duration"] = 7 },
            })]),
        }.ToJsonString());

        Shelf(version: 2, "Calculus");
        var library = await box.Open();
        Assert.Equal([120.5, 7], library.Lectures.Select(l => l.Duration.TotalSeconds));   // the later one first
        await library.RefreshAsync();
        var kept = LibraryBox.Read(Path.Combine(box.Paths.Caches(), "lectern-heads.json"));
        Assert.Equal([120.5, 7], kept["heads"]!.AsArray().Select(h => (double)h!["head"]!["duration"]!));
    }

    [Theory]
    [InlineData("{\"version\": 2, \"heads\": [nu")]
    [InlineData("{\"version\": 2, \"heads\": [null, {}]}")]
    [InlineData("{\"version\": 0, \"heads\": 5}")]
    [InlineData("[]")]
    public async Task What_was_kept_from_the_last_start_can_be_broken(string text)
    {
        using var box = new LibraryBox();
        box.Lecture("2026-11-04 14.10 Limits", "Calculus");
        Files.WriteWhole(Path.Combine(box.Paths.Caches(), "lectern-heads.json"), text);
        Assert.Equal(120.5, Assert.Single((await box.Open()).Lectures).Duration.TotalSeconds);
    }
}
