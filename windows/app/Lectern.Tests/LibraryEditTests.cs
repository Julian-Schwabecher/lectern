using System.Text.Json.Nodes;
using Lectern.Core;
using Xunit;

namespace Lectern.Tests;

public sealed class LibraryEditTests : IDisposable
{
    const string Old = "2026-10-05 09.00 Algebra";
    readonly LibraryBox box = new();
    public void Dispose() => box.Dispose();

    /// <summary>A lecture with every kind of file.</summary>
    string Full(string stem = Old, string cls = "Algebra")
    {
        var json = box.Lecture(stem, cls, $"Processed/{cls}/rec.m4a", "a");
        var data = LibraryBox.Read(json);
        data["from_the_future"] = new JsonObject { ["t"] = 0.1000000000000001 };
        File.WriteAllText(json, data.ToJsonString());
        File.Copy(json, json[..^5] + ".fast.json");
        foreach (var end in new[] { ".srt", ".fast.md", ".fast.srt", ".notes.md", ".otter.txt" })
            box.Put($"Transcripts/{cls}/{stem}{end}", end);
        foreach (var name in new[] { "rec.m4a", "rec.marks.json", "rec.slot.json", "rec.capture.json", "rec.slides.json", "rec.slides/deck.pdf", "rec.m4a.ready" })
            box.Put($"Processed/{cls}/{name}");
        return json;
    }

    [Fact]
    public async Task Rename_takes_all_files_and_what_names_them()
    {
        box.Put("Vocab/Algebra.txt", "group\n");
        Full();
        var second = box.Lecture("2026-10-05 09.00 Algebra (2)", "Algebra", id: "b");
        var data = LibraryBox.Read(second);
        data["alternate_of"] = Old;
        await File.WriteAllTextAsync(second, data.ToJsonString());
        box.Lecture(Old + ".more", "Algebra", id: "c");   // its name begins like this one's
        box.Put("Transcripts/index.json", $$"""{"note": "keep", "lectures": [{"stem": "{{Old}}", "json": "Algebra/{{Old}}.json", "extra": 1}]}""");
        box.Put("renames.json", $$"""{"Algebra/earlier": "Algebra/{{Old}}"}""");
        box.Put("notices.json", $$"""[{"lecture": "{{Old}}", "title": "quiz"}]""");
        var library = await box.Open();

        library.Rename(library.Lectures.Single(l => l.Id == "a"), "Rings: an introduction");

        const string New = "2026-10-05 09.00 Rings. an introduction";
        var folder = box.At("Transcripts/Algebra");
        var names = Directory.EnumerateFiles(folder).Select(f => Path.GetFileName(f)!).ToList();
        foreach (var end in new[] { ".json", ".fast.json", ".md", ".srt", ".fast.md", ".fast.srt", ".notes.md", ".otter.txt" })
            Assert.Contains(New + end, names);
        Assert.DoesNotContain(Old + ".json", names);
        Assert.DoesNotContain(names, n => n.StartsWith('.'));
        Assert.Contains(Old + ".more.json", names);

        var lecture = library.Lectures.Single(l => l.Id == "a");
        Assert.Equal("Rings. an introduction", lecture.Title);
        foreach (var file in new[] { ".json", ".fast.json" })
        {
            var json = LibraryBox.Read(Path.Combine(folder, New + file));
            Assert.Equal("Rings. an introduction", (string)json["title"]!);
            Assert.Equal("2026-10-05T09:00:00", (string)json["started_at"]!);
            Assert.Contains("0.1000000000000001", json["from_the_future"]!.ToJsonString());
        }
        var page = await File.ReadAllTextAsync(Path.Combine(folder, New + ".md"));
        Assert.Contains($"# {New}\n", page);
        Assert.Contains($"- Recorded file: `{Old}.m4a`", page);
        Assert.Equal(New, (string)LibraryBox.Read(second)["alternate_of"]!);
        var renames = LibraryBox.Read(box.At("renames.json"));
        Assert.Equal($"Algebra/{New}", (string)renames["Algebra/earlier"]!);
        Assert.Equal($"Algebra/{New}", (string)renames[$"Algebra/{Old}"]!);
        Assert.Contains(New, await File.ReadAllTextAsync(box.At("notices.json")));
        var row = LibraryBox.Read(box.At("Transcripts/index.json"))["lectures"]![0]!;
        Assert.Equal((New, $"Algebra/{New}.json", 1), ((string)row["stem"]!, (string)row["json"]!, (int)row["extra"]!));
        Assert.True(File.Exists(box.At("Processed/Algebra/rec.m4a")));
    }

    [Fact]
    public async Task Rename_never_takes_another_lectures_name()
    {
        box.Lecture("2026-10-05 09.00 One", id: "a");
        box.Lecture("2026-10-05 09.00 Two", id: "b");
        var library = await box.Open();

        library.Rename(library.Lectures.Single(l => l.Id == "a"), "Two");

        Assert.Equal("2026-10-05 09.00 Two (2)", Path.GetFileNameWithoutExtension(library.Lectures.Single(l => l.Id == "a").JsonPath));
        Assert.Equal("Two", library.Lectures.Single(l => l.Id == "b").Title);

        library.Rename(library.Lectures.Single(l => l.Id == "b"), "two");   // only the case
        Assert.Equal("two", library.Lectures.Single(l => l.Id == "b").Title);
    }

    [Fact]
    public async Task A_lecture_moved_by_hand_takes_the_folders_class_with_the_new_name()
    {
        box.Put("Vocab/Biology.txt", "cell\n");
        var json = box.Lecture(Old, "Algebra", id: "a");
        Directory.CreateDirectory(box.At("Transcripts/Biology"));
        File.Move(json, box.At($"Transcripts/Biology/{Old}.json"));
        await File.WriteAllBytesAsync(box.At($"Transcripts/Biology/{Old}.md"), [0xFF, 0xFE, 65, 0]);   // saved by Notepad
        File.Move(json[..^5] + ".md", box.At("elsewhere.md"));
        var library = await box.Open();

        library.Rename(library.Lectures.Single(), "Cells");

        var data = LibraryBox.Read(box.At("Transcripts/Biology/2026-10-05 09.00 Cells.json"));
        Assert.Equal(("Biology", "class"), ((string)data["class"]!, (string)data["kind"]!));
        Assert.Equal([0xFF, 0xFE, 65, 0], await File.ReadAllBytesAsync(box.At("Transcripts/Biology/2026-10-05 09.00 Cells.md")));
    }

    [Fact]
    public async Task A_stale_lecture_never_stands_for_another_one()
    {
        var path = box.Lecture("t", id: "a");
        var library = await box.Open();
        var stale = library.Lectures.Single();
        File.Delete(path);
        box.Lecture("t", id: "b");

        Assert.Throws<InvalidOperationException>(() => library.Delete(stale));
        Assert.Empty(box.Bin.Calls);
    }

    [Fact]
    public async Task Nothing_changes_when_a_file_is_held()
    {
        Full();
        var library = await box.Open();
        var lecture = library.Lectures.Single();
        var before = box.Listing();

        using (new FileStream(box.At($"Transcripts/Algebra/{Old}.srt"), FileMode.Open, FileAccess.Read, FileShare.None))
        {
            Assert.Contains("open in another program", Assert.Throws<InvalidOperationException>(() => library.Rename(lecture, "New")).Message);
            Assert.Throws<InvalidOperationException>(() => library.Move(lecture, "Biology"));
        }
        using (new FileStream(box.At("Processed/Algebra/rec.m4a"), FileMode.Open, FileAccess.Read, FileShare.None))
        {
            Assert.Throws<InvalidOperationException>(() => library.Move(lecture, "Biology"));
            Assert.Throws<InvalidOperationException>(() => library.Delete(lecture));
        }

        Assert.Equal(before, box.Listing());
        Assert.Empty(box.Bin.Calls);
    }

    [Fact]
    public async Task A_step_that_fails_takes_back_the_ones_before()
    {
        Full();
        Directory.CreateDirectory(box.At("Transcripts/Algebra/2026-10-05 09.00 New.srt"));
        var library = await box.Open();
        var before = box.Listing();
        var change = new LibraryChange();
        change.Write(box.At("Transcripts/Algebra/new.json"), [1]);
        change.Move(box.At($"Transcripts/Algebra/{Old}.md"), box.At("Transcripts/Algebra/new.md"));
        change.Move(box.At($"Transcripts/Algebra/{Old}.srt"), box.At("Transcripts/Algebra/2026-10-05 09.00 New.srt"));

        Assert.Throws<InvalidOperationException>(change.Commit);

        Assert.Equal(before, box.Listing());
    }

    [Fact]
    public async Task Move_takes_the_recording_along_and_back_out_again()
    {
        box.Put("Vocab/Biology.txt", "cell\n");
        var json = Full();
        var dated = new DateTime(2026, 10, 5, 12, 0, 0, DateTimeKind.Utc);
        File.SetLastWriteTimeUtc(json, dated);
        box.Put("Processed/Biology/rec.m4a", "another recording");
        var library = await box.Open();

        library.Move(library.Lectures.Single(), "biology");

        var moved = library.Lectures.Single();
        Assert.Equal("Biology", moved.Class);
        Assert.Equal(box.At("Processed/Biology/rec (2).m4a"), moved.AudioPath);
        var data = LibraryBox.Read(moved.JsonPath);
        Assert.Equal(("Biology", "class", "Processed/Biology/rec (2).m4a"), ((string)data["class"]!, (string)data["kind"]!, (string)data["audio"]!));
        Assert.Equal(dated, File.GetLastWriteTimeUtc(moved.JsonPath));
        foreach (var name in new[] { "rec (2).marks.json", "rec (2).slot.json", "rec (2).capture.json", "rec (2).slides.json", "rec (2).slides/deck.pdf", "rec (2).m4a.ready" })
            Assert.True(File.Exists(box.At("Processed/Biology/" + name)), name);
        Assert.Equal("another recording", await File.ReadAllTextAsync(box.At("Processed/Biology/rec.m4a")));
        Assert.Empty(Directory.EnumerateFiles(box.At("Transcripts/Algebra")));
        Assert.True(File.Exists(box.At($"Transcripts/Biology/{Old}.notes.md")));

        library.Move(moved, null);

        var loose = library.Lectures.Single();
        Assert.Null(loose.Class);
        Assert.Equal(box.At($"Transcripts/{Old}.json"), loose.JsonPath);
        Assert.Equal(box.At("Processed/rec (2).m4a"), loose.AudioPath);
        Assert.Equal("unsorted", (string)LibraryBox.Read(loose.JsonPath)["kind"]!);
    }

    [Fact]
    public async Task Course_folder_copies_follow_and_corrected_ones_are_kept()
    {
        var course = box.Outside("School/MATH101/Lectures");
        box.Put("Vocab/Algebra.txt", $"@folder: {course}\n");
        var json = box.Lecture(Old, "Algebra", id: "a");
        Directory.CreateDirectory(course);
        File.Copy(json, Path.Combine(course, Old + ".json"));
        await File.WriteAllTextAsync(Path.Combine(course, Old + ".md"), "corrected by hand");
        var library = await box.Open();

        library.Rename(library.Lectures.Single(), "Rings");

        const string New = "2026-10-05 09.00 Rings";
        Assert.Equal([New + ".json", New + ".md"], Directory.EnumerateFiles(course).Select(f => Path.GetFileName(f)!).Order(StringComparer.Ordinal));
        Assert.Equal("corrected by hand", await File.ReadAllTextAsync(box.At($"Replaced/Algebra/{Old} (course folder).md")));

        library.Delete(library.Lectures.Single());

        Assert.Empty(Directory.EnumerateFiles(course));
    }

    [Fact]
    public async Task Delete_recycles_everything_at_once()
    {
        Full();
        box.Put("Transcripts/index.json", $$"""{"lectures": [{"json": "Algebra/{{Old}}.json"}]}""");
        var library = await box.Open();

        library.Delete(library.Lectures.Single());

        Assert.Equal(15, box.Bin.Calls.Single().Count);
        Assert.Empty(library.Lectures);
        Assert.Empty(Directory.EnumerateFiles(box.At("Processed"), "*", SearchOption.AllDirectories));
        Assert.False(Directory.Exists(box.At("Processed/Algebra/rec.slides")));
        Assert.Empty(LibraryBox.Read(box.At("Transcripts/index.json"))["lectures"]!.AsArray());
    }

    [Fact]
    public async Task A_recording_that_is_not_only_this_lectures_stays()
    {
        var outside = box.Outside("mine.m4a");
        await File.WriteAllTextAsync(outside, "x");
        box.Put("Processed/shared.m4a");
        box.Lecture("a", audio: "../mine.m4a", id: "a");
        box.Lecture("b", audio: "Processed/shared.m4a", id: "b");
        box.Lecture("c", audio: "Processed/shared.m4a", id: "c");
        var library = await box.Open();

        library.Delete(library.Lectures.Single(l => l.Id == "a"));
        library.Delete(library.Lectures.Single(l => l.Id == "b"));

        Assert.True(File.Exists(outside));
        Assert.True(File.Exists(box.At("Processed/shared.m4a")));
    }

    [Fact]
    public async Task Refuses_a_lecture_the_engine_is_on()
    {
        Full();
        var library = await box.Open();
        var lecture = library.Lectures.Single();
        Directory.CreateDirectory(box.Paths.Caches());
        await File.WriteAllTextAsync(Path.Combine(box.Paths.Caches(), "meeting-transcriber-nightly.job"),
            $$"""{"kind": "accurate", "name": "{{Old}}.json"}""");
        var before = box.Listing();
        library.Engine.Held = path => path.EndsWith("nightly.lock");

        Assert.Contains("working on this lecture", Assert.Throws<InvalidOperationException>(() => library.Rename(lecture, "New")).Message);
        Assert.Throws<InvalidOperationException>(() => library.Move(lecture, null));
        Assert.Throws<InvalidOperationException>(() => library.Delete(lecture));
        Assert.Equal(before, box.Listing());

        library.Engine.Held = _ => false;   // what a stopped run left says nothing
        var saves = Path.Combine(box.Paths.Caches(), "meeting-transcriber-saves");
        Directory.CreateDirectory(saves);
        var plan = new JsonObject { ["parts"] = new JsonArray(), ["moves"] = new JsonArray(new JsonArray("x", lecture.JsonPath)) };
        await File.WriteAllTextAsync(Path.Combine(saves, "1"), plan.ToJsonString() + "\nready\n");
        Assert.Throws<InvalidOperationException>(() => library.Rename(lecture, "New"));
        File.Delete(Path.Combine(saves, "1"));
        library.Rename(lecture, "New");
    }
}
