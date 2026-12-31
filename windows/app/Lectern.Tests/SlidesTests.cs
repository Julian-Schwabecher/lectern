using Lectern.Core;
using Xunit;

namespace Lectern.Tests;

/// <summary>Made-up decks: only their names and sizes count.</summary>
static class Deck
{
    public static string Make(string folder, string name, int bytes = 100)
    {
        Directory.CreateDirectory(folder);
        var path = Path.Combine(folder, name);
        File.WriteAllBytes(path, new byte[bytes]);
        return path;
    }
}

public sealed class LibrarySlidesTests : IDisposable
{
    readonly LibraryBox box = new();
    public void Dispose() => box.Dispose();

    readonly List<string> _asked = [];

    async Task<(Library, Lecture)> Open(bool recording = true, int code = 0, string said = "")
    {
        if (recording) box.Put("Processed/Waves/talk.m4a");
        box.Lecture("2026-10-05 09.00 Fourier", "Waves", audio: recording ? "Processed/Waves/talk.m4a" : null, id: "one");
        box.Put("Vocab/Waves.txt", "");
        box.Put("Vocab/Algebra.txt", "");
        var library = await box.Open();
        library.AskEngine = (arguments, _) =>
        {
            _asked.Add(string.Join(' ', arguments.Select(Path.GetFileName)));
            return new(said, "", code);
        };
        return (library, library.Lectures.Single());
    }

    string[] Under(string folder) => [.. Directory.EnumerateFiles(box.At(folder), "*", SearchOption.AllDirectories)
        .Select(f => Path.GetRelativePath(box.At(folder), f).Replace('\\', '/')).Order(StringComparer.Ordinal)];

    [Fact]
    public async Task SlidesGoBesideTheRecordingAsOnTheMac()
    {
        var (library, lecture) = await Open();
        var deck = Deck.Make(box.Outside("a"), "Week 1.pdf");
        new FileInfo(deck).IsReadOnly = true;
        await library.AddSlidesAsync(lecture, [deck]);
        new FileInfo(deck).IsReadOnly = false;
        // The same name again is the same deck; another file gets the next free name.
        await library.AddSlidesAsync(lecture, [Deck.Make(box.Outside("b"), "week 1.pdf", 5), Deck.Make(box.Outside("b"), "Extra.PPTX")]);

        Assert.Equal(["talk.m4a", "talk.slides.json", "talk.slides/Extra.PPTX", "talk.slides/Week 1.pdf"], Under("Processed/Waves"));
        Assert.Equal(100, new FileInfo(box.At("Processed/Waves/talk.slides/Week 1.pdf")).Length);
        var list = LibraryBox.Read(box.At("Processed/Waves/talk.slides.json"))["files"]!.AsArray();
        Assert.Equal(["Week 1.pdf", "Extra.PPTX"], list.Select(f => (string)f!["name"]!));
        Assert.Equal(["Week 1.pdf", "Extra.PPTX"], list.Select(f => (string)f!["stored"]!));
        Assert.Equal(["Week 1.pdf", "Extra.PPTX"], library.Open(lecture).Decks);
        Assert.Equal(["Transcript", "Recording", "JSON", "Week 1.pdf", "Extra.PPTX"], library.FilesOf(lecture).Select(f => f.Title));
        Assert.Equal("--slides 2026-10-05 09.00 Fourier.json", _asked[0]);
    }

    [Theory]
    [InlineData("notes.txt", 10, "notes.txt is not a PDF or PowerPoint file.")]
    [InlineData("big.pdf", 15 * 1024 * 1024 + 1, "big.pdf is larger than 15 MB.")]
    [InlineData("gone.pdf", -1, "Couldn't read gone.pdf.")]
    public async Task OneBadFileAddsNone(string name, int bytes, string problem)
    {
        var (library, lecture) = await Open();
        await library.AddSlidesAsync(lecture, [Deck.Make(box.Outside("a"), "first.pdf")]);
        var before = box.Listing();

        var bad = bytes < 0 ? box.Outside(name) : Deck.Make(box.Outside("a"), name, bytes);
        var e = await Assert.ThrowsAsync<InvalidOperationException>(() => library.AddSlidesAsync(lecture, [Deck.Make(box.Outside("a"), "good.pdf"), bad]));

        Assert.Equal(problem, e.Message);
        Assert.Equal(before, box.Listing());
    }

    [Fact]
    public async Task MarkersThatFailAreSaidAndTheSlidesStay()
    {
        var (library, lecture) = await Open(recording: false, code: 1,
            said: "2026-10-05 09:00:00 the accurate pass is running; try again when it has finished\n");
        var e = await Assert.ThrowsAsync<InvalidOperationException>(() => library.AddSlidesAsync(lecture, [Deck.Make(box.Outside("a"), "d.pdf")]));
        Assert.Equal("The slides are saved, but the slide markers could not be updated: the accurate pass is running; try again when it has finished", e.Message);
        Assert.True(File.Exists(box.At("Transcripts/Waves/2026-10-05 09.00 Fourier.slides/d.pdf")));
    }

    [Fact]
    public async Task RemovedSlidesGoToTheRecycleBinAndNoNameInTheListIsFollowed()
    {
        var (library, lecture) = await Open();
        await library.AddSlidesAsync(lecture, [Deck.Make(box.Outside("a"), "d.pdf")]);
        var other = box.Put("Processed/keep.pdf");
        File.WriteAllText(box.At("Processed/Waves/talk.slides.json"),
            """{"files": [{"name": "d.pdf", "stored": "d.pdf"}, {"name": "x.pdf", "stored": "../../keep.pdf"}]}""");
        Assert.DoesNotContain("x.pdf", library.FilesOf(lecture).Select(f => f.Title));

        await library.RemoveSlidesAsync(lecture);

        Assert.True(File.Exists(other));
        Assert.Equal(["talk.m4a"], Under("Processed/Waves"));
        Assert.False(Directory.Exists(box.At("Processed/Waves/talk.slides")));
        Assert.Equal(["talk.slides.json", "d.pdf"], box.Bin.Calls.Single().Select(Path.GetFileName));
        Assert.Empty(library.Open(lecture).Decks);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task DecksStayWithTheLectureThroughRenameMoveAndDelete(bool recording)
    {
        var (library, lecture) = await Open(recording);
        await library.AddSlidesAsync(lecture, [Deck.Make(box.Outside("a"), "d.pdf")]);

        library.Rename(lecture, "Transforms");
        Assert.Equal(["d.pdf"], library.Open(library.Lectures.Single()).Decks);
        library.Move(library.Lectures.Single(), "Algebra");
        lecture = library.Lectures.Single();
        Assert.Equal(["d.pdf"], library.Open(lecture).Decks);
        Assert.Contains("d.pdf", library.FilesOf(lecture).Select(f => f.Title));
        library.Delete(lecture);

        Assert.DoesNotContain(Directory.EnumerateFileSystemEntries(box.Paths.Meetings, "*", SearchOption.AllDirectories), p => p.Contains(".slides"));
        Assert.Contains(box.Bin.Calls.Last(), f => Path.GetFileName(f) == "d.pdf");
    }
}

public class RecorderSlidesTests : RecorderTestBase
{
    string Deck1(string name = "Week 1.pdf") => Deck.Make(Path.Combine(_place.Root, "decks"), name);

    [Fact]
    public async Task SlidesAddedWhileRecordingLandInTheInboxBeforeTheSignThatAllIsThere()
    {
        var r = New();
        await r.StartAsync(new("", null));
        _devices.Last.Say(1);
        var told = 0;
        r.Changed += _ => told++;
        await r.AddSlidesAsync([Deck1()]);
        Assert.Equal(["Week 1.pdf"], r.Slides);
        Assert.True(told > 0);

        var saved = await r.StopAsync();

        var stem = Path.GetFileNameWithoutExtension(saved!);
        Assert.Contains($"{stem}.slides/Week 1.pdf", _place.Inbox);
        Assert.Contains($"{stem}.slides.json", _place.Inbox);
        Assert.Empty(_place.Work);
        Assert.False(Directory.Exists(Path.Combine(_place.Paths.Work(), stem + ".slides")));
        Assert.Empty(Directory.EnumerateDirectories(_place.Paths.Work()));
        Assert.Empty(r.Slides);
        Assert.Null(r.Status.Warning);
        await Assert.ThrowsAsync<InvalidOperationException>(() => r.AddSlidesAsync([Deck1()]));
    }

    [Fact]
    public async Task SlidesThatFindNoRoomStayAndTheRecordingIsSaved()
    {
        var r = New();
        await r.StartAsync(new("", null));
        _devices.Last.Say(1);
        await r.AddSlidesAsync([Deck1()]);
        var wav = _place.Work.Single(f => f.EndsWith(".wav"));
        Directory.CreateDirectory(_place.Paths.Inbox);
        // A file where the folder of the slides would be.
        File.WriteAllText(Path.Combine(_place.Paths.Inbox, RecordingFiles.ReadTicket(wav)!.FileName + ".slides"), "");

        var saved = await r.StopAsync();

        Assert.True(File.Exists(saved));
        Assert.True(File.Exists(saved + ".ready"));
        Assert.StartsWith("There was no room for its slides: they are still in ", r.Status.Warning);
        Assert.True(File.Exists(Path.Combine(_place.Paths.Work(), Path.GetFileNameWithoutExtension(wav) + ".slides", "Week 1.pdf")));
        Assert.False(File.Exists(wav));
    }

    [Theory]
    [InlineData(1)]
    [InlineData(0)]
    public async Task ALeftoverTakesItsDecksAlongAndOneWithoutSoundThrowsThemAway(double seconds)
    {
        Directory.CreateDirectory(_place.Paths.Work());
        var wav = Path.Combine(_place.Paths.Work(), "meeting-left.wav");
        using (var writer = new SoundWriter(wav)) writer.Add(new short[(int)(seconds * Wav.Rate)]);
        SlideDecks.Add(wav, [Deck1()]);

        await New().SaveLeftoversAsync();

        Assert.Equal(seconds > 0, _place.Inbox.Any(f => f.EndsWith(".slides/Week 1.pdf")));
        Assert.Empty(_place.Work);
        Assert.Empty(Directory.EnumerateDirectories(_place.Paths.Work()));
    }
}
