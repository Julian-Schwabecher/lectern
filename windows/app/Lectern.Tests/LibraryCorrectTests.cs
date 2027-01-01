using System.Diagnostics;
using System.Text.Json.Nodes;
using Lectern.Core;
using Xunit;

namespace Lectern.Tests;

/// <summary>Skipped where there is no python3 to run the engine with.</summary>
public sealed class PythonFactAttribute : FactAttribute
{
    public PythonFactAttribute()
    {
        if (OperatingSystem.IsWindows() || !File.Exists("/usr/bin/python3")) Skip = "needs python3";
    }
}

public sealed class LibraryCorrectTests : IDisposable
{
    readonly LibraryBox box = new();
    public void Dispose() => box.Dispose();

    string Written(string stem = "2026-10-05 09.00 Fourier")
    {
        var first = LibraryBox.Turn(1, "a wave has a period");
        first["was"] = new JsonObject { ["text"] = "a wave has a pyramid" };
        var second = LibraryBox.Turn(20, "why is that", "Alex");
        second["label"] = "Student 1";
        var path = box.Lecture(stem, "Waves", id: "one", turns: [first, LibraryBox.Turn(15, ""), second]);
        var data = LibraryBox.Read(path);
        data["language"] = "de";
        data["alternate_of"] = "other";
        data["quality"] = new JsonObject { ["rating"] = "fair" };
        data["unplaced_edits"] = JsonNode.Parse(
            """[{"do": "name", "name": "Sam", "spans": [[1, 2]]}, {"do": "text", "text": "a sine", "seen": {"start": 7, "text": "a sign"}}]""");
        File.WriteAllText(path, data.ToJsonString());
        return path;
    }

    [Fact]
    public async Task WhatTheFileSaysIsRead()
    {
        Written();
        var library = await box.Open();
        var lecture = library.Lectures.Single();
        Assert.True(lecture is { Second: true, Imported: false, Quality: "fair" });
        var open = library.Open(lecture);
        Assert.Equal(("one", "de"), (open.Id, open.Language));
        Assert.Equal([0, 2], open.Turns.Select(t => t.Index));
        Assert.Equal(("a wave has a period", "a wave has a pyramid", null), (open.Turns[0].Stored, open.Turns[0].Was, open.Turns[0].Label));
        Assert.Equal(("Alex", "Student 1", "Student 1"), (open.Turns[1].Speaker, open.Turns[1].Label, open.Turns[1].Own));
        Assert.Equal(["Sam"], open.UnplacedNames);
        Assert.Equal([new UnplacedText(7, "a sign", "a sine")], open.UnplacedTexts);
    }

    [Theory]
    [InlineData("""{"ok": false, "why": "changed"}""", "This transcript was written again while it was open. Close this, look at the new text and try again.")]
    [InlineData("""{"ok": false, "why": "gone"}""", "This lecture is no longer there.")]
    [InlineData("""{"ok": false, "why": "busy"}""", "Lectern is saving this lecture at the moment. Try again in a minute.")]
    [InlineData("""{"ok": false, "why": "refused", "say": "A paragraph needs at least one word."}""", "A paragraph needs at least one word.")]
    [InlineData("""{"ok": false, "why": "failed", "say": "No space left"}""", "Not saved: No space left")]
    [InlineData("", "Not saved: it broke")]
    [InlineData("""log line""" + "\n" + """{"ok": true, "path": "x"}""", null)]
    public async Task TheEngineSaysWhatBecameOfAnEdit(string output, string? problem)
    {
        Written();
        var library = await box.Open();
        JsonNode? sent = null;
        library.AskEngine = (_, input) =>
        {
            sent = JsonNode.Parse(input!);
            return new(output, output.Length == 0 ? "Traceback\nit broke\n" : "", 0);
        };
        var open = library.Open(library.Lectures.Single());

        var answer = await library.NameSpeakerAsync(open, open.Turns[1], "Kim", true);

        Assert.Equal(problem, answer.Problem);
        Assert.Equal("""{"do":"name","turn":2,"seen":{"start":20,"end":23,"speaker":"Alex","text":"why is that"},"name":"Kim","all":true,"id":"one"}""",
            sent!.ToJsonString());
    }

    [Fact]
    public async Task AfterAnEditAllOfTheLectureIsReadAgain()
    {
        var path = Written();
        var library = await box.Open();
        library.AskEngine = (_, _) =>
        {
            // The same date and the same size, as the engine can leave it.
            var date = File.GetLastWriteTimeUtc(path);
            File.WriteAllText(path, File.ReadAllText(path).Replace("fair", "good"));
            File.SetLastWriteTimeUtc(path, date);
            return new($$"""{"ok": true, "path": {{JsonValue.Create(path).ToJsonString()}}}""", "", 0);
        };
        var open = library.Open(library.Lectures.Single());
        Assert.Null((await library.NameSpeakerAsync(open, open.Turns[1], "Kim", true)).Problem);
        Assert.Equal("good", library.Lectures.Single().Quality);
        Assert.Contains("good", File.ReadAllText(Path.Combine(box.Paths.Caches(), "lectern-heads.json")));
    }

    [Fact]
    public async Task AnEditNeverThrows()
    {
        Written();
        var library = await box.Open();
        library.AskEngine = (_, _) => throw new InvalidOperationException("Lectern's engine is not installed.");
        var answer = await library.ForgetUnplacedAsync(library.Open(library.Lectures.Single()), "name");
        Assert.Equal("Not saved: Lectern's engine is not installed.", answer.Problem);
    }

    [PythonFact]
    public async Task TheEngineCorrectsNamesAndForgets()
    {
        var path = Written();
        var library = await box.Open();
        var folder = new DirectoryInfo(AppContext.BaseDirectory);
        while (folder != null && !File.Exists(Path.Combine(folder.FullName, "engine", "transcribe_meetings.py"))) folder = folder.Parent;
        Assert.NotNull(folder);
        library.AskEngine = (arguments, input) =>
        {
            var start = new ProcessStartInfo("/usr/bin/python3") { RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true };
            // The engine is for Mac and Windows. On Linux, what it asks of a Mac has to be stood in for.
            start.ArgumentList.Add("-c");
            start.ArgumentList.Add("""
                import os, runpy, sys
                script = sys.argv[1]
                sys.path.insert(0, os.path.dirname(script))
                import osdep
                if not hasattr(os, "O_EXLOCK"):
                    os.O_EXLOCK = 0
                if not hasattr(os.stat_result, "st_flags"):
                    osdep.is_locked, osdep.file_flags = lambda path: False, lambda st: 0
                    osdep.to_disk = lambda f: f.flush()
                sys.argv = sys.argv[1:]
                runpy.run_path(script, run_name="__main__")
                """);
            start.ArgumentList.Add(Path.Combine(folder.FullName, "engine", "transcribe_meetings.py"));
            foreach (var argument in arguments) start.ArgumentList.Add(argument);
            // Nothing of this PC's own Lectern.
            start.Environment["HOME"] = box.Outside("home");
            start.Environment["MEETINGS_DIR"] = box.Paths.Meetings;
            start.Environment["LECTERN_SUPPORT"] = box.Paths.Support;
            start.Environment["CACHES_DIR"] = box.Outside("caches");
            start.Environment["PYTHONDONTWRITEBYTECODE"] = "1";
            using var engine = Process.Start(start)!;
            var errors = engine.StandardError.ReadToEndAsync();
            engine.StandardInput.Write(input);
            engine.StandardInput.Close();
            var output = engine.StandardOutput.ReadToEnd();
            engine.WaitForExit();
            return new(output, errors.Result, engine.ExitCode);
        };
        var changed = 0;
        library.Changed += () => changed++;
        Transcript Now() => library.Open(library.Lectures.Single());

        var open = Now();
        Assert.Null((await library.CorrectAsync(open, open.Turns[0], "a wave has one period")).Problem);
        // What was heard first stays the thing to go back to.
        Assert.Equal(("a wave has one period", "a wave has a pyramid"), (Now().Turns[0].Text, Now().Turns[0].Was)!);
        Assert.True(changed > 0);
        // What the page showed before is not there any more.
        Assert.StartsWith("This transcript was written again", (await library.NameSpeakerAsync(open, open.Turns[0], "Kim", false)).Problem);

        Assert.Null((await library.NameSpeakerAsync(Now(), Now().Turns[1], "Kim", false)).Problem);
        Assert.Equal(("Kim", "Student 1"), (Now().Turns[1].Speaker, Now().Turns[1].Label));
        Assert.Null((await library.NameSpeakerAsync(Now(), Now().Turns[1], "", false)).Problem);
        Assert.Equal(("Student 1", null), (Now().Turns[1].Speaker, Now().Turns[1].Label));
        Assert.Null((await library.CorrectAsync(Now(), Now().Turns[0], Now().Turns[0].Was!)).Problem);
        Assert.Null(Now().Turns[0].Was);
        Assert.Equal("a wave has a pyramid", Now().Turns[0].Text);

        Assert.Null((await library.ForgetUnplacedAsync(Now(), "name")).Problem);
        Assert.Empty(Now().UnplacedNames);
        Assert.Single(Now().UnplacedTexts);
    }
}
