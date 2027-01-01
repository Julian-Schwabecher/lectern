using System.Text.Json;
using System.Text.Json.Nodes;
using Lectern.Core;
using Xunit;

namespace Lectern.Tests;

public sealed class TransferTests : IDisposable
{
    readonly LibraryBox box = new();
    public void Dispose() => box.Dispose();

    // As the engine prints it: a pair, a recording alone, a text alone, two files that fit nowhere.
    static string Said(string tmp) => new JsonObject
    {
        ["source"] = "otter", ["source_label"] = "Otter.ai",
        ["lectures"] = new JsonArray(
            Row("a", "Limits", "2026-10-02", $"{tmp}/Limits.mp3", $"{tmp}/Limits.docx"),
            Row("b", "Rates", "2026-10-07", $"{tmp}/Rates.m4a", null),
            Row("c", "Seminar", "2026-10-09", null, $"{tmp}/Seminar.txt")),
        ["unmatched"] = new JsonArray(
            new JsonObject { ["path"] = $"{tmp}/other.vtt", ["name"] = "other.vtt", ["kind"] = "transcript" },
            new JsonObject { ["path"] = $"{tmp}/Chat.txt", ["name"] = "Chat.txt", ["kind"] = "other", ["why"] = "a chat, not what was said" }),
    }.ToJsonString();

    static JsonNode Row(string id, string title, string date, string? audio, string? transcript) => new JsonObject
    {
        ["id"] = id, ["title"] = title, ["date"] = date, ["source"] = "otter", ["source_label"] = "Otter.ai",
        ["audio"] = audio, ["transcript"] = transcript, ["summary"] = null, ["skip"] = false, ["text_only"] = audio is null,
    };

    static TransferPlan Plan(string tmp = "/tmp/lectern-import-1-abc/x") => TransferPlan.Parse(Said(tmp));
    static TransferLecture Lecture(TransferPlan plan, string id) => plan.Lectures.Single(l => l.Id == id);
    static string[] Names(IReadOnlyList<(string Name, string Path)> files) => [.. files.Select(f => f.Name)];

    [Fact]
    public void Reads_what_the_engine_prints()
    {
        var plan = Plan();

        Assert.Equal(("otter", "Otter.ai", 3, 2), (plan.Source, plan.SourceLabel, plan.Lectures.Count, plan.Unmatched.Count));
        Assert.True(Lecture(plan, "c").TextOnly);
        Assert.Null(Lecture(plan, "b").Transcript);
        Assert.False(Lecture(plan, "a").Picked);
        Assert.Equal(["Unmatched transcript", "Left out: a chat, not what was said"], plan.LeftOut.Select(l => l.Why));
        Assert.Throws<JsonException>(() => TransferPlan.Parse("Traceback (most recent call last):"));
        Assert.ThrowsAny<JsonException>(() => TransferPlan.Parse("{\"lectures\": ["));
        Assert.Throws<JsonException>(() => TransferPlan.Parse("{}"));
    }

    [Fact]
    public void A_picked_transcript_is_shown_at_its_recording_and_nowhere_else()
    {
        var plan = Plan();
        Assert.Equal(["other.vtt", "Seminar.txt"], Names(plan.Choices(Lecture(plan, "b"))));

        plan = plan.Pick(Lecture(plan, "b"), Lecture(plan, "c").Transcript);

        Assert.Equal(["a", "b"], plan.Shown.Select(l => l.Id));
        Assert.Equal(["other.vtt"], Names(plan.Choices(Lecture(plan, "a"))));

        plan = plan.Pick(Lecture(plan, "a"), null);

        Assert.Equal(["Limits.docx"], Names(plan.Taken));
        Assert.Equal(["other.vtt", "Limits.docx"], Names(plan.Choices(Lecture(plan, "b"))));
        Assert.Contains(("Limits.docx", "Left out: taken away from its recording"), plan.LeftOut);
    }

    [Fact]
    public void Another_look_keeps_what_was_skipped_and_picked()
    {
        var old = Plan();
        old = old.Pick(Lecture(old, "b"), Lecture(old, "c").Transcript);
        old = old.Skip(Lecture(old, "a"));

        // Unpacked somewhere else, and on Windows.
        var next = Plan(@"C:\Temp\lectern-import-1-zzz\x").Keep(old);

        Assert.True(Lecture(next, "a").Skip);
        Assert.False(Lecture(next, "a").Picked);
        Assert.Equal(["a", "b"], next.Shown.Select(l => l.Id));
        Assert.Equal("x/Limits.docx", TransferPlan.FileOf(@"C:\Temp\lectern-import-1-zzz\x\Limits.docx"));
        Assert.Equal("x/Limits.docx", TransferPlan.FileOf("/tmp/lectern-import-2-q/x/Limits.docx"));
    }

    [Fact]
    public void The_pairings_name_a_transcript_only_when_it_was_picked()
    {
        var plan = Plan();
        plan = plan.Pick(Lecture(plan, "a"), null);
        plan = plan.Pick(Lecture(plan, "b"), "/e/other.vtt");
        plan = plan.Skip(Lecture(plan, "c"));

        var rows = (JsonArray)JsonNode.Parse(plan.Pairings())!["lectures"]!;

        Assert.True(((JsonObject)rows[0]!).ContainsKey("transcript"));
        Assert.Null(rows[0]!["transcript"]);
        Assert.Equal("/e/other.vtt", (string)rows[1]!["transcript"]!);
        Assert.False(((JsonObject)rows[2]!).ContainsKey("transcript"));
        Assert.True((bool)rows[2]!["skip"]!);
        Assert.Equal("Seminar", (string)rows[2]!["title"]!);
    }

    [Fact]
    public async Task Asks_for_a_preview_and_says_when_it_cannot_be_read()
    {
        var library = await box.Open();
        IReadOnlyList<string> asked = [];
        library.AskEngine = (arguments, _) => { asked = arguments; return new(Said("/e"), "", 0); };

        Assert.Equal(3, (await library.PreviewImportAsync(["/e/a", "/e/b"], "zoom")).Lectures.Count);
        Assert.Equal(["--preview-import", "--from", "zoom", "/e/a", "/e/b"], asked);

        foreach (var answer in new[] { new Library.EngineSaid("", "boom", 1), new Library.EngineSaid("not json", "", 0) })
        {
            library.AskEngine = (_, _) => answer;
            var error = await Assert.ThrowsAsync<InvalidOperationException>(() => library.PreviewImportAsync(["/e/a"], "auto"));
            Assert.Contains("could not be read", error.Message);
        }
    }

    [Fact]
    public async Task Imports_the_plan_into_the_class_and_says_what_failed()
    {
        var library = await box.Open();
        var told = 0;
        library.Imported += () => told++;
        var export = Directory.CreateDirectory(box.Outside("export")).FullName;
        IReadOnlyList<string> asked = [];
        string pairings = "", file = "";
        library.RunImporter = (arguments, meetings) =>
        {
            asked = arguments;
            file = arguments[arguments.ToList().IndexOf("--pairings") + 1];
            pairings = File.ReadAllText(file);
            var inbox = Directory.CreateDirectory(Path.Combine(meetings, "Inbox")).FullName;
            foreach (var name in new[] { "Rates.m4a", "Rates.m4a.ready" }) File.WriteAllText(Path.Combine(inbox, name), name);
            return """
                {"landed": [{"title": "Rates", "date": "2026-10-07", "transcript": null, "text_only": false}],
                 "skipped": [{"title": "Seminar", "why": "skipped"}],
                 "failed": [{"title": "Limits", "why": "could not be copied into the Inbox: in use"}]}
                """;
        };
        var plan = Plan();
        plan = plan.Skip(Lecture(plan, "c"));

        var report = await library.ImportPlanAsync([export], plan, "Algebra");

        Assert.Equal(["--import-inbox", "--later", "--from", "otter", "--pairings", file, export], asked);
        Assert.Contains("\"skip\":true", pairings);
        Assert.False(File.Exists(file));
        Assert.DoesNotContain(box.Paths.Meetings, file);
        Assert.Equal(["Rates: audio copied into the Inbox."], report.Landed);
        Assert.Equal(["b"], report.LandedIds);
        Assert.Equal([("Limits", "could not be copied into the Inbox: in use")], report.Failed);
        Assert.Equal([("Seminar", "skipped")], report.Skipped);
        Assert.True(File.Exists(box.At("Inbox/Algebra/Rates.m4a")));
        Assert.Equal(1, told);
        Assert.DoesNotContain(Directory.EnumerateDirectories(box.Paths.Meetings), d => Path.GetFileName(d).StartsWith('.'));
    }

    [Fact]
    public async Task Says_what_landed_when_the_rest_did_not_and_another_try_adds_only_that()
    {
        var library = await box.Open();
        var told = 0;
        library.Imported += () => told++;
        var export = Directory.CreateDirectory(box.Outside("export")).FullName;
        library.RunImporter = (arguments, meetings) =>
        {
            var rows = (JsonArray)JsonNode.Parse(File.ReadAllText(arguments[arguments.ToList().IndexOf("--pairings") + 1]))!["lectures"]!;
            var inbox = Directory.CreateDirectory(Path.Combine(meetings, "Inbox")).FullName;
            var landed = new JsonArray();
            foreach (var row in rows.Where(r => !(bool)r!["skip"]!))
            {
                // Two meetings of one name and day: only the id tells them apart.
                var name = "Weekly " + row!["id"];
                foreach (var end in new[] { ".m4a", ".m4a.ready", ".txt" }) File.WriteAllText(Path.Combine(inbox, name + end), name);
                landed.Add(new JsonObject { ["id"] = (string)row["id"]!, ["title"] = "Weekly", ["date"] = "2026-10-07", ["audio"] = $"{inbox}/{name}.m4a",
                    ["transcript"] = $"{inbox}/{name}.txt", ["text_only"] = false, ["files"] = new JsonArray(name + ".m4a", name + ".txt") });
            }
            return new JsonObject { ["landed"] = landed, ["skipped"] = new JsonArray(), ["failed"] = new JsonArray() }.ToJsonString();
        };
        var plan = Plan() with { Lectures = [.. Plan().Lectures.Where(l => l.Id != "c").Select(l => l with { Title = "Weekly", Date = "2026-10-07" })] };
        var move = library.MoveFile;
        library.MoveFile = (from, to) => { if (from.EndsWith("Weekly b.m4a")) throw new IOException("no room"); move(from, to); };

        var first = await library.ImportPlanAsync([export], plan, null);

        Assert.Equal(["Weekly: copied into the Inbox with its transcript."], first.Landed);
        Assert.Equal(["a"], first.LandedIds);
        Assert.Equal([("Weekly", "it could not be moved into the Inbox")], first.Failed);
        string[] Inbox() => [.. Directory.EnumerateFiles(box.At("Inbox")).Select(f => Path.GetFileName(f)).Order(StringComparer.Ordinal)];
        Assert.Equal(["Weekly a.m4a", "Weekly a.m4a.ready", "Weekly a.txt"], Inbox());
        Assert.Equal(1, told);

        library.MoveFile = move;
        foreach (var id in first.LandedIds) plan = plan.Skip(Lecture(plan, id));
        var second = await library.ImportPlanAsync([export], plan, null);

        Assert.Equal(["b"], second.LandedIds);
        Assert.Empty(second.Failed);
        Assert.Equal(["Weekly a.m4a", "Weekly a.m4a.ready", "Weekly a.txt", "Weekly b.m4a", "Weekly b.m4a.ready", "Weekly b.txt"], Inbox());
    }

    [Fact]
    public async Task Tries_nothing_without_room_or_files()
    {
        var library = await box.Open();
        library.RunImporter = (_, _) => throw new InvalidOperationException("asked");
        var export = Directory.CreateDirectory(box.Outside("export")).FullName;

        var gone = await Assert.ThrowsAsync<InvalidOperationException>(() => library.ImportPlanAsync([box.Outside("gone.zip")], Plan(), null));
        library.FreeBytes = _ => 1000;
        var full = await Assert.ThrowsAsync<InvalidOperationException>(() => library.ImportPlanAsync([export], Plan(), null));

        Assert.Contains("gone.zip", gone.Message);
        Assert.Contains("room", full.Message);
    }

    // The real engine, where there is a Python: that the arguments and the answers fit.
    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task The_real_engine_understands_it(bool zipped)
    {
        var script = AppContext.BaseDirectory;
        while (script != null && !File.Exists(Path.Combine(script, "engine", "transcribe_meetings.py"))) script = Path.GetDirectoryName(script);
        if (OperatingSystem.IsWindows() || script == null || !File.Exists("/usr/bin/python3")) return;
        var export = Directory.CreateDirectory(box.Outside("export")).FullName;
        File.WriteAllText(Path.Combine(export, "Calc.m4a"), "not really sound");
        File.WriteAllText(Path.Combine(export, "Calc_transcript.txt"), "Welcome to calculus.");
        File.WriteAllText(Path.Combine(Directory.CreateDirectory(Path.Combine(export, "Seminar")).FullName, "Seminar week 3.txt"), "Monday notes on related rates.");
        if (zipped)
        {
            System.IO.Compression.ZipFile.CreateFromDirectory(export, box.Outside("export.zip"));
            export = box.Outside("export.zip");
        }
        var library = await box.Open();
        string Python(IReadOnlyList<string> arguments, string meetings)
        {
            var start = new System.Diagnostics.ProcessStartInfo("/usr/bin/python3") { RedirectStandardOutput = true };
            start.ArgumentList.Add("-B");
            start.ArgumentList.Add(Path.Combine(script, "engine", "transcribe_meetings.py"));
            foreach (var a in arguments) start.ArgumentList.Add(a);
            (start.Environment["MEETINGS_DIR"], start.Environment["LECTERN_SUPPORT"]) = (meetings, box.Paths.Support);
            using var run = System.Diagnostics.Process.Start(start)!;
            var said = run.StandardOutput.ReadToEnd();
            run.WaitForExit();
            return said;
        }
        library.AskEngine = (arguments, _) => new(Python(arguments, box.Paths.Meetings), "", 0);
        library.RunImporter = Python;

        var plan = await library.PreviewImportAsync([export], "auto");
        var calc = plan.Lectures.Single(l => l.Audio != null);
        // A text that fit nowhere goes to the recording, and the one it had is taken away.
        plan = plan.Pick(calc, Assert.Single(plan.Choices(calc)).Path);
        var report = await library.ImportPlanAsync([export], plan, "Algebra");

        Assert.Empty(report.Failed);
        Assert.Equal([calc.Id], report.LandedIds);
        Assert.EndsWith("copied into the Inbox with its transcript.", Assert.Single(report.Landed));
        var there = Directory.EnumerateFiles(box.At("Inbox/Algebra")).ToList();
        Assert.Contains(there, f => f.EndsWith(".m4a"));
        Assert.Contains(there, f => f.EndsWith(".txt") && File.ReadAllText(f).StartsWith("Monday notes"));
        Assert.DoesNotContain(there, f => File.ReadAllText(f).StartsWith("Welcome"));
    }
}
