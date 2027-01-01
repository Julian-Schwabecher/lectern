using System.Diagnostics;
using System.Text.Json;
using System.Text.RegularExpressions;
using Lectern.Core;
using Xunit;

/// <summary>The Mac's timetables and what a person reads in each (app/testbed/suites/parser.py).</summary>
public sealed class TimetablesTests : IDisposable
{
    readonly ScheduleTestFolder _folder = new();
    public void Dispose() => _folder.Dispose();

    static string Database(params string[] below) => Path.Combine([ScheduleTestFolder.TestData, "parser-db", .. below]);
    static readonly DateTime Day = new(2026, 9, 14);
    static readonly Dictionary<char, string> Weekdays = new() { ['M'] = "Mon", ['T'] = "Tue", ['W'] = "Wed", ['R'] = "Thu", ['F'] = "Fri", ['S'] = "Sat", ['U'] = "Sun" };
    static readonly Regex Want = new(@"^([MTWRFSU]+) (\d+:\d\d)(?:-(\d+:\d\d))? (\S.*?)(?: (tutorial|event))?(?: \[(.*?)\])?(?: @ (.*))?$");

    sealed record Sample(string Title, string Text, string[] Want);

    static List<Sample> Samples(string name)
    {
        var text = File.ReadAllText(Database("lists", name + ".txt")).ReplaceLineEndings("\n");
        if (name == "lines")
            return [.. text.Split('\n').Where(l => l.Contains(" => ") && !l.StartsWith("# ")).Select(l => l.Split(" => ")).Select(p => (Line: string.Join(" => ", p[..^1]), Want: p[^1]))
                .Select(p => new Sample(p.Line, p.Line.Replace("<tab>", "\t"), p.Want.Split(" ; ")))];
        return [.. text.TrimEnd('\n').Split("\n=====\n").Skip(1).Select(block =>
        {
            var at = block.LastIndexOf("\n-----\n", StringComparison.Ordinal);
            var (shown, want) = (block[..at], block[(at + 7)..]);
            var title = "";
            if (shown.StartsWith("## ")) (title, shown) = shown.IndexOf('\n') is var end and >= 0 ? (shown[3..end], shown[(end + 1)..]) : (shown[3..], "");
            return new Sample(title.Length > 0 ? title : shown.Replace("\n", " / ")[..Math.Min(90, shown.Length)], shown, want.Split('\n'));
        })];
    }

    /// <summary>What is not so, or null. A room of "?" is not compared.</summary>
    static string? Wrong(Sample one, IReadOnlyList<Nickname> nicknames, IReadOnlyDictionary<string, string> classes)
    {
        TimetableText.zone = TimeZoneInfo.FindSystemTimeZoneById("America/Toronto");
        var have = new Dictionary<string, string>();
        foreach (var s in TimetableText.ParseUploadedSchedule(one.Text, Day, nicknames, classes))
            have[$"{s.Start:ddd HH:mm}-{s.End:HH:mm} {s.Course} {s.Kind} {(s.ClassName == s.Course ? "" : s.ClassName)}"] = s.Room;
        var want = new Dictionary<string, string>();
        foreach (var line in one.Want is ["-"] ? [] : one.Want)
        {
            var m = Want.Match(line);
            Assert.True(m.Success, line);
            foreach (var day in m.Groups[1].Value)
            {
                var kind = m.Groups[5].Value is { Length: > 0 } k ? k : "lecture";
                var end = m.Groups[3].Value is { Length: > 0 } e ? e.PadLeft(5, '0') : "";
                var key = $"{Weekdays[day]} {m.Groups[2].Value.PadLeft(5, '0')}-{end} {m.Groups[4].Value} {kind} {m.Groups[6].Value}";
                want[key] = m.Groups[7].Value is "?" ? have.GetValueOrDefault(key, "") : m.Groups[7].Value;
            }
        }
        string Said(Dictionary<string, string> of) => string.Join("; ", of.OrderBy(x => x.Key, StringComparer.Ordinal).Select(x => $"{x.Key} @ {x.Value}"));
        return Said(have) == Said(want) ? null : $"{one.Title}: read {Said(have)}, not {Said(want)}";
    }

    static readonly Dictionary<string, string> NoClasses = [];

    static void AllRight(IEnumerable<string?> wrong)
    {
        var all = wrong.OfType<string>().ToList();
        Assert.True(all.Count == 0, $"{all.Count} timetables are read wrong.\n{string.Join("\n", all.Take(8))}");
    }

    // A calendar goes to Ics.cs, not to this reader.
    static bool IsText(Sample s) => !s.Text.Contains("BEGIN:VEVENT");

    /// <summary>A dash in place of the word has to be as long as it is, or places behind it lie past the end of the line.</summary>
    [Theory]
    [InlineData("9:00 AM TILL 9:50 AM", "9:00 AM   -  9:50 AM")]
    [InlineData("10 until 11am till 12:00 untill 1pm", "10   -   11am   -  12:00   -    1pm")]
    public void ALineKeepsItsLength(string line, string want)
    {
        Assert.Equal(want, TimetableText.ColonTimes(line));
        Assert.Equal(line.Length, want.Length);
        Assert.Empty(TimetableText.ParseUploadedSchedule("9:00 AM TILL 9:50 AM", Day, [], NoClasses));
    }

    [Theory]
    [InlineData("lines", 200)]
    [InlineData("lists", 1000)]
    public void ReadsWhatAPersonReads(string name, int atLeast)
    {
        var samples = Samples(name).Where(IsText).ToList();
        Assert.True(samples.Count > atLeast, $"only {samples.Count} timetables");
        AllRight(samples.AsParallel().Select(s => Wrong(s, [], NoClasses)));
    }

    [Fact]
    public void ReadsNamesFromTheWordLists()
    {
        Lists("names");
        var lists = new WordLists(_folder.Paths);
        AllRight(Samples("names").Where(IsText).Select(s => Wrong(s, lists.Nicknames(), lists.Classes())));
    }

    [Fact]
    public void KeepsItsClassesOnceTheyHaveWordLists() => AllRight(Samples("listed").AsParallel().Select(s =>
    {
        using var folder = new ScheduleTestFolder();
        var (first, rest) = s.Text.IndexOf('\n') is var end ? (s.Text[..end], s.Text[(end + 1)..]) : default;
        foreach (var one in first["word lists: ".Length..].Split("; "))
            if (one.Split(" = ", 2) is [var name, var match]) folder.List(name, $"@match: {match}\n");
        var lists = new WordLists(folder.Paths);
        return IsText(s) ? Wrong(s with { Text = rest }, lists.Nicknames(), lists.Classes()) : null;
    }));

    void Lists(string vocab)
    {
        if (Database("vocab", vocab, "Vocab") is var from && Directory.Exists(from))
            foreach (var list in Directory.GetFiles(from, "*.txt")) _folder.List(Path.GetFileNameWithoutExtension(list), File.ReadAllText(list));
    }

    public static TheoryData<string> Cases()
    {
        var data = new TheoryData<string>();
        using var catalog = JsonDocument.Parse(File.ReadAllText(Database("catalog.json")));
        foreach (var c in catalog.RootElement.GetProperty("cases").EnumerateArray())
            if (Path.GetExtension(c.GetProperty("source").GetString()) is ".txt" or ".csv" or ".json" or ".html" && !c.TryGetProperty("knownGap", out _)) data.Add(c.GetProperty("id").GetString()!);
        return data;
    }

    /// <summary>Through the whole of it: read, saved as the table, and expanded again.</summary>
    [Theory]
    [MemberData(nameof(Cases))]
    public async Task ReadsTheFilesAsTheMacDoes(string id)
    {
        using var catalog = JsonDocument.Parse(File.ReadAllText(Database("catalog.json")));
        var c = catalog.RootElement.GetProperty("cases").EnumerateArray().Single(c => c.GetProperty("id").GetString() == id);
        Lists(c.GetProperty("vocab").GetString()!);
        var asOf = DateTime.ParseExact(c.GetProperty("asOf").GetString()!, "yyyy-MM-dd", null);
        var want = c.TryGetProperty("expect", out var e) && e.ValueKind == JsonValueKind.Array ? e.EnumerateArray().Select(x => x.GetString()!).Order(StringComparer.Ordinal).ToList() : [];
        var schedule = new Schedule(_folder.Paths, new ScheduleTestClock(asOf));
        var file = Database(c.GetProperty("source").GetString()!);
        if (want.Count == 0)
        {
            await Assert.ThrowsAsync<NotSupportedException>(() => schedule.ReadAsync(file));
            return;
        }
        schedule.Save(await schedule.ReadAsync(file));
        List<string> Kept(Schedule s) => [.. s.Slots.Where(x => x.Start >= asOf && x.Start < asOf.AddDays(14)).Select(x => x.Key).Order(StringComparer.Ordinal)];
        Assert.Equal(want, Kept(schedule));
        // After a restart the same, from the file.
        Assert.Equal(want, Kept(new Schedule(_folder.Paths, new ScheduleTestClock(asOf))));
    }

    [Fact]
    public void LongAndOddFilesTakeSeconds()
    {
        var classes = "Course,Title,Days,Start Time,End Time,Room\n" + string.Concat(Enumerable.Range(0, 6).Select(i => $"MATH{100 + i},Calculus,MWF,{8 + i}:00,{8 + i}:50,Hall 1{i}0\n"));
        string[] words = ["Total", "Credits: 3", "Fall 2026", "Page"], signs = [".", ". ", "-", "_", "*", "/", ",", "1.", "1 ", "2026-", "2026 ", "Fall ", "a ", "A1 ", "Mon "];
        Dictionary<string, string> odd = new()
        {
            ["a thousand empty rows"] = classes + string.Concat(Enumerable.Repeat(",,,,,\n", 1000)),
            ["six hundred classes"] = string.Concat(Enumerable.Range(0, 600).Select(i => $"MATH {100 + i}\nSection 001\nMWF {8 + i % 9}:00 - {8 + i % 9}:50\nHall {i}\nStaff\n")),
            ["times in one longer line"] = string.Join(" ", Enumerable.Range(0, 5000).Select(i => $"{8 + i % 10}:{i % 60:00}")),
            ["lines of dots"] = "MATH 101 MWF 9:00-9:50\n" + string.Join("\n", words.SelectMany(w => signs.Select(s => $"{w} {string.Concat(Enumerable.Repeat(s, 60))} 100 points"))),
            ["a thousand lines like Topic 4"] = "MATH 101\nMWF 9:00 AM - 9:50 AM\n" + string.Concat(Enumerable.Range(0, 1000).Select(i => $"Topic {1 + i % 9}\n")) + "TR 11:00 AM - 12:15 PM\n",
            ["a thousand codes under a time"] = "MATH 101\nMWF 9:00 AM - 9:50 AM\n" + string.Concat(Enumerable.Range(0, 1000).Select(i => $"KIN {100 + i % 800}\n")),
        };
        foreach (var (what, text) in odd)
        {
            var clock = Stopwatch.StartNew();
            var read = TimetableText.ParseUploadedSchedule(text, Day, [], NoClasses);
            Assert.True(clock.Elapsed < TimeSpan.FromSeconds(20), $"{what} took {clock.Elapsed}");
            if (what == "a thousand empty rows") Assert.Equal(18, read.Where(s => s.Start < Day.AddDays(7)).Count());
        }
    }
}
