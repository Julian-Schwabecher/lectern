using System.Text.Json.Nodes;
using Lectern.Core;
using Xunit;

namespace Lectern.Tests;

public sealed class LibraryImportTests : IDisposable
{
    readonly LibraryBox box = new();
    public void Dispose() => box.Dispose();

    string Source(string name, string text = "sound")
    {
        var path = box.Outside(name);
        File.WriteAllText(path, text);
        File.SetLastWriteTimeUtc(path, new DateTime(2026, 9, 1, 8, 0, 0, DateTimeKind.Utc));
        return path;
    }

    IEnumerable<string> Inbox(string folder = "Inbox") =>
        Directory.EnumerateFiles(box.At(folder)).Select(f => Path.GetFileName(f)!).Order(StringComparer.Ordinal);

    [Fact]
    public async Task Copies_recordings_into_the_classes_folder_and_never_over_one()
    {
        var talk = Source("Talk.m4a");
        var library = await box.Open();

        await library.ImportAsync([talk], "Algebra");
        await library.ImportAsync([talk], "Algebra");

        Assert.Equal(["Talk (2).m4a", "Talk (2).m4a.ready", "Talk.m4a", "Talk.m4a.ready"], Inbox("Inbox/Algebra"));
        Assert.Equal(File.GetLastWriteTimeUtc(talk), File.GetLastWriteTimeUtc(box.At("Inbox/Algebra/Talk.m4a")));
        Assert.True(File.Exists(talk));
    }

    [Fact]
    public async Task Says_what_it_cannot_take_after_taking_the_rest()
    {
        var library = await box.Open();
        var told = 0;
        library.Imported += () => told++;

        await Assert.ThrowsAsync<InvalidOperationException>(() => library.ImportAsync([Source("cover.pdf")], null));
        Assert.Equal(0, told);
        var error = await Assert.ThrowsAsync<InvalidOperationException>(() =>
            library.ImportAsync([Source("plan.pdf"), Source("Talk.mp3"), Source("notes.vtt")], null));

        Assert.Contains("plan.pdf", error.Message);
        Assert.Contains("notes.vtt", error.Message);   // no engine here
        Assert.Equal(["Talk.mp3", "Talk.mp3.ready"], Inbox());
        Assert.Equal(1, told);
    }

    [Fact]
    public async Task Looks_for_room_first()
    {
        var library = await box.Open();
        library.FreeBytes = _ => 1000;

        await Assert.ThrowsAsync<InvalidOperationException>(() => library.ImportAsync([Source("Talk.m4a")], null));

        Assert.Empty(Inbox());
    }

    [Fact]
    public async Task What_the_importer_pairs_arrives_together_in_the_class()
    {
        var library = await box.Open();
        box.Put("Inbox/Algebra/Talk.m4a", "already here");
        IReadOnlyList<string> asked = [];
        library.RunImporter = (arguments, meetings) =>
        {
            asked = arguments;
            var inbox = Directory.CreateDirectory(Path.Combine(meetings, "Inbox")).FullName;
            foreach (var name in new[] { "Talk.m4a", "Talk.m4a.ready", "Talk.vtt" }) File.WriteAllText(Path.Combine(inbox, name), name);
            File.WriteAllText(Path.Combine(inbox, "Old.lectern-import.json"),
                new JsonObject { ["transcript"] = Path.Combine(inbox, "Talk.vtt"), ["extras"] = new JsonArray() }.ToJsonString());
            return """{"landed": [{"title": "Talk"}], "skipped": [{"title": "beside.txt", "why": "unmatched"}], "failed": []}""";
        };

        await library.ImportAsync([Source("Talk.m4a"), Source("Talk.vtt", "WEBVTT")], "Algebra");

        Assert.Equal(["--import-inbox", "--later", "--from", "auto"], asked.Take(4));
        Assert.Equal(["Old (2).lectern-import.json", "Talk (2).m4a", "Talk (2).m4a.ready", "Talk (2).vtt", "Talk.m4a"], Inbox("Inbox/Algebra"));
        Assert.Equal(box.At("Inbox/Algebra/Talk (2).vtt"), (string)LibraryBox.Read(box.At("Inbox/Algebra/Old (2).lectern-import.json"))["transcript"]!);
        Assert.DoesNotContain(Directory.EnumerateDirectories(box.Paths.Meetings), d => Path.GetFileName(d).StartsWith('.'));
    }
}
