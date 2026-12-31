using System.Text.Json;
using Lectern.Core;
using Lectern.Windows;
using Xunit;

/// <summary>The Mac's sample pictures and PDF, read by this Windows and turned into classes. Windows reads letters in its own way,
/// so a few classes may be missing, but none may be made up.</summary>
public sealed class TimetablePicturesTests
{
    sealed class At(DateTime day) : TimeProvider
    {
        public override DateTimeOffset GetUtcNow() => new DateTimeOffset(day.AddHours(1), LocalTimeZone.GetUtcOffset(day)).ToUniversalTime();
    }

    [OcrTheory]
    [InlineData("mock-grid-24h", 8, 0)]
    [InlineData("mock-grid-12h", 8, 0)]
    // Without Lectern's Python the page is drawn and read as a picture, which loses some of its times.
    [InlineData("mock-pdf", 2, 0)]
    [InlineData("found-civil", 14, 4)]
    [InlineData("found-uoft-fall", 24, 4)]
    [InlineData("found-uoft-2026", 24, 4)]
    public async Task APictureBecomesClasses(string id, int atLeast, int wrong)
    {
        var data = AppContext.BaseDirectory;
        while (!Directory.Exists(Path.Combine(data, "app", "testdata", "parser-db"))) data = Path.GetDirectoryName(data) ?? throw new DirectoryNotFoundException("app/testdata");
        data = Path.Combine(data, "app", "testdata", "parser-db");
        using var catalog = JsonDocument.Parse(File.ReadAllText(Path.Combine(data, "catalog.json")));
        var c = catalog.RootElement.GetProperty("cases").EnumerateArray().Single(c => c.GetProperty("id").GetString() == id);
        var root = Directory.CreateTempSubdirectory("lectern-pictures-").FullName;
        try
        {
            var paths = new LecternPaths(Path.Combine(root, "support"), Path.Combine(root, "meetings"), Path.Combine(root, "engine"));
            Directory.CreateDirectory(paths.Vocab);
            if (Path.Combine(data, "vocab", c.GetProperty("vocab").GetString()!, "Vocab") is var lists && Directory.Exists(lists))
                foreach (var list in Directory.GetFiles(lists)) File.Copy(list, Path.Combine(paths.Vocab, Path.GetFileName(list)));
            var day = DateTime.ParseExact(c.GetProperty("asOf").GetString()!, "yyyy-MM-dd", null);
            var schedule = new Schedule(paths, new At(day), new PageReader(paths, new ChildProcesses()));
            schedule.Save(await schedule.ReadAsync(Path.Combine(data, c.GetProperty("source").GetString()!)));
            var got = schedule.Slots.Where(s => s.Start >= day && s.Start < day.AddDays(14)).Select(s => s.Key).ToHashSet();
            var want = c.GetProperty("expect").EnumerateArray().Select(e => e.GetString()!).ToHashSet();
            Assert.True(got.Count(want.Contains) >= atLeast && got.Count(k => !want.Contains(k)) <= wrong,
                $"{got.Count(want.Contains)} of {want.Count}.\nMissing: {string.Join(", ", want.Except(got).Order())}\nMade up: {string.Join(", ", got.Except(want).Order())}");
        }
        finally { Directory.Delete(root, recursive: true); }
    }
}

sealed class OcrTheoryAttribute : TheoryAttribute
{
    public OcrTheoryAttribute() => Skip = new OcrFactAttribute().Skip;
}
