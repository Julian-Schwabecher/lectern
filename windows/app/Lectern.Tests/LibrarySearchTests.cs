using System.Diagnostics;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Lectern.Core;
using Xunit;
using Xunit.Abstractions;

namespace Lectern.Tests;

public sealed class LibrarySearchTests(ITestOutputHelper output) : IDisposable
{
    readonly LibraryBox box = new();
    public void Dispose() => box.Dispose();

    [Fact]
    public async Task Every_word_in_the_lecture_or_its_title_whatever_the_case_and_accents()
    {
        box.Lecture("2026-10-05 09.00 Fourier", "Waves", id: "old",
            turns: [LibraryBox.Turn(10, "Schrödinger wrote the wave equation"), LibraryBox.Turn(100, "the equation again")]);
        box.Lecture("2026-10-06 09.00 Other", "Algebra", id: "new", turns: [LibraryBox.Turn(5, "an equation of a line")]);
        var library = await box.Open();

        var hits = library.Search("EQUATION");
        Assert.Equal(["new", "old", "old"], hits.Select(h => h.Lecture.Id));
        Assert.Equal([6.0, 14, 101], hits.Select(h => h.Time!.Value));

        var one = library.Search("schrodinger wave").Single();
        Assert.Equal((10.0, "Schrödinger wrote the wave equation"), (one.Time!.Value, one.Snippet));

        var titled = library.Search("fourier equation");
        Assert.Equal((null, "Fourier"), (titled[0].Time, titled[0].Snippet));
        Assert.Equal(3, titled.Count);

        Assert.Equal(12, library.Search("\"the wave\"").Single().Time);
        Assert.Empty(library.Search("\"equation wave\""));
        Assert.Empty(library.Search("equation nowhere"));
        Assert.Empty(library.Search("  "));
        Assert.Equal("new", library.Search("equation", "algebra").Single().Lecture.Id);
        Assert.Throws<OperationCanceledException>(() => library.Search("equation", null, new CancellationToken(true)));
    }

    [Theory]
    [InlineData("phys", "a b")]
    [InlineData("dec 21", "a")]
    [InlineData("december", "a b")]
    [InlineData("Monday", "a")]
    [InlineData("tue", "b")]
    [InlineData("2026-12-21", "a")]
    [InlineData("14:10", "a")]
    [InlineData("\"second recording\"", "b")]
    [InlineData("1", "")]
    [InlineData("hysics", "")]
    [InlineData("phys waves", "a")]
    public async Task A_lecture_is_found_by_its_class_and_date(string query, string found)
    {
        box.Lecture("2026-12-21 14.10 Waves", "Physics", id: "a");
        var path = box.Lecture("2026-12-22 10.00 Optics", "Physics", id: "b");
        var data = LibraryBox.Read(path);
        data["alternate_of"] = "something";
        File.WriteAllText(path, data.ToJsonString());
        var library = await box.Open();

        var hits = library.Search(query);
        Assert.Equal(found, string.Join(' ', hits.Select(h => h.Lecture.Id).Distinct().Order()));
        Assert.All(hits, h => Assert.Null(h.Time));
    }

    [Fact]
    public async Task A_changed_file_is_searched_as_it_is_now()
    {
        var path = box.Lecture("t", turns: [LibraryBox.Turn(1, "first words")]);
        var library = await box.Open();
        Assert.Single(library.Search("first"));

        await File.WriteAllTextAsync(path, """{"schema_version": 1, "turns": [{"start": 3, "text": "second words, and a longer file than before"}]}""");
        await library.RefreshAsync();

        Assert.Empty(library.Search("first"));
        Assert.Equal(3, library.Search("second").Single().Time);
    }

    /// <summary>The first word said and when, for a file with these turns.</summary>
    static IEnumerable<(double, string)> Found(string json, string term) =>
        TranscriptSearch.Read(Encoding.UTF8.GetBytes(json)).Hits([term], [Encoding.UTF8.GetBytes(term)]);

    [Theory]
    // Fields in any order, unknown ones with the same names inside, and names with escapes.
    [InlineData("""{"more": {"turns": [{"text": "wave"}]}, "turns": [{"words": [{"end": 2, "start": 1, "text": "the"}, {"text": "wave", "start": 2}], "was": {"text": "x", "start": 9}, "t\u0065xt": "the wave", "start": 1}]}""", 2, "the wave")]
    // Not a time for each word: the turn's own counts.
    [InlineData("""{"turns": [{"start": 7, "text": "the wave", "words": [{"text": "wave", "start": 8}]}]}""", 7, "the wave")]
    [InlineData("""{"turns": [{"start": 7, "text": "the wave", "words": {"start": 1}}]}""", 7, "the wave")]
    [InlineData("""{"turns": [{"start": 7, "text": "the wave", "words": [{"text": "the", "start": 7}, {"text": "wave", "start": "8"}]}]}""", 7, "the wave")]
    // The draft's words, said to be unclear.
    [InlineData("""{"turns": [{"start": 7, "text": "the wave", "kept_draft": true, "words": [{"text": "[unclear]", "start": 7}, {"text": "the", "start": 8}, {"text": "wave", "start": 9}]}]}""", 9, "[unclear] the wave")]
    // What is no turn, turns without text, spaces, a second list of turns.
    [InlineData("""\uFEFF{"turns": [3, null, ["wave"], {"text": 4}, {"text": " "}, {"start": null, "text": " the \n  wave "}], "id": "a"}""", 0, "the wave")]
    [InlineData("""{"turns": [{"start": 1, "text": "an old wave"}], "turns": [{"start": 2, "text": "wave"}]}""", 2, "wave")]
    public void Reads_any_file_that_is_whole(string json, double at, string text) =>
        Assert.Equal([(at, text)], Found(json.Replace("\\uFEFF", "\uFEFF"), "wave"));

    [Theory]
    [InlineData("")]
    [InlineData("""{"turns": [{"start": 1, "text": "wave"}""")]
    [InlineData("""{"turns": [{"start": 1, "text": "wave"}]""")]
    [InlineData("""{"turns": [{"start": 1, "text": "wave"}]} {""")]
    [InlineData("""{"turns": [{"start": 1, "text": "wave" "words": []}]}""")]
    public void A_file_that_is_not_whole_is_left_for_the_next_search(string json) =>
        Assert.ThrowsAny<JsonException>(() => TranscriptSearch.Read(Encoding.UTF8.GetBytes(json)));

    [Fact]
    public void JSON_that_is_no_transcript_says_nothing()
    {
        Assert.Empty(Found("[1, {}]", "wave"));
        Assert.Empty(Found("""{"turns": "wave"}""", "wave"));
    }

    [Fact]
    public async Task A_semester_is_searched_at_once()
    {
        string[] vocabulary = [.. Enumerable.Range(0, 4000).Select(i => $"w{i:x}" + new string('a', i % 7)), "the", "integral", "Zürich", "of"];
        var random = new Random(1);
        for (var l = 0; l < 400; l++)
        {
            var turns = new JsonObject[100];
            for (var t = 0; t < turns.Length; t++)
                turns[t] = LibraryBox.Turn(t * 40, string.Join(' ', Enumerable.Range(0, 100).Select(_ => vocabulary[random.Next(vocabulary.Length)])));
            if (l == 7) turns[60] = LibraryBox.Turn(2400, "a needle here");
            box.Lecture($"2026-{1 + l % 12:00}-{1 + l % 28:00} 09.00 Lecture {l}", $"Class{l % 5}", turns: turns);
        }
        var clock = Stopwatch.StartNew();
        var library = await box.Open();
        output.WriteLine($"scan: {clock.ElapsedMilliseconds} ms");
        clock.Restart();
        library.Search("needle");
        output.WriteLine($"first search, with the reading: {clock.ElapsedMilliseconds} ms");
        var before = GC.GetTotalMemory(forceFullCollection: true);

        foreach (var query in new[] { "needle", "nothingsaysthis", "integral zurich", "the", "\"of the\"" })
        {
            clock.Restart();
            var hits = library.Search(query);
            output.WriteLine($"search {query}: {clock.Elapsed.TotalMilliseconds:0} ms, {hits.Count} hits");
            Assert.True(clock.Elapsed < TimeSpan.FromSeconds(1));
        }
        Assert.Equal(2401, library.Search("needle").Single().Time);
        output.WriteLine($"managed memory with all texts: {before / 1_000_000} MB");
    }
}
