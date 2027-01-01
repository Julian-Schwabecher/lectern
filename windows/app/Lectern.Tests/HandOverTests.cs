// The cases of app/testbed/suites/handover.py that are about what goes into the files, not about the window.
using System.Text;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using Lectern.Core;
using Xunit;

namespace Lectern.Tests;

public sealed class HandOverTests : IDisposable
{
    readonly LibraryBox box = new();
    public void Dispose() => box.Dispose();

    static readonly string Rule = new('=', 60);

    /// <summary>A saved lecture, as the pipeline leaves it: Transcripts/name.json and .md.</summary>
    string Lecture(string name, string[] said, bool final = true, string? md = null, bool noMd = false, Action<JsonObject>? more = null)
    {
        var turns = said.Select((t, i) => (Who: i % 2 == 0 ? "Instructor" : "Student 1", At: 65 * i, Text: t)).ToList();
        var json = new JsonObject
        {
            ["engine"] = final ? "qwen3-asr" : "parakeet", ["duration"] = 65 * said.Length,
            ["turns"] = new JsonArray([.. turns.Select(t => new JsonObject { ["speaker"] = t.Who, ["start"] = t.At, ["end"] = t.At + 60, ["text"] = t.Text })]),
        };
        more?.Invoke(json);
        var path = box.Put($"Transcripts/{name}.json", json.ToJsonString());
        if (noMd) return path;
        var body = string.Join("\n\n", turns.Select(t => $"**{t.Who}** [{t.At / 60:00}:{t.At % 60:00}]: {t.Text}"));
        File.WriteAllText(path[..^5] + ".md", md ?? $"# {Path.GetFileName(name)}\n\n- Recorded file: `secret-name.m4a`\n- Speakers (1):\n"
            + $"  - **Instructor** (00:10 talking) — first said: “hello”\n\n---\n\n{body}\n");
        return path;
    }

    void Term()
    {
        box.Put("Vocab/Calculus.txt", "@match: Calc, MATH101\n");
        box.Put("Vocab/Physics.txt", "@match: PHYS110\n");
        Lecture("Calculus/2026-09-15 09.10 Calculus – Chain rule", ["The chain rule is next.", "Why is that?"], final: false);
        Lecture("Calculus/2026-09-08 09.10 Calculus – Limits", ["A limit is a promise.", "Is it kept?"]);
        Lecture("Calculus/2026-10-06 09.10 Calculus – Integrals", ["An integral adds up."]);
        Lecture("Physics/2026-09-09 09.10 Physics – Units", ["A metre is a metre."]);
    }

    sealed record Made(IReadOnlyList<HandOverRow> Rows, HashSet<string> Picked, Dictionary<string, HandOverText> Texts, IReadOnlyList<Lecture> All)
    {
        public IReadOnlyList<HandOverFile> Files(string cls = "Calculus", bool separate = false) => HandOver.Make(cls, Rows, Picked, Texts, separate);
        public void Pick(string title, bool on) { foreach (var r in Rows.Where(r => r.Title == title)) if (on) Picked.Add(r.Id); else Picked.Remove(r.Id); }
    }

    async Task<Made> Open(string cls = "Calculus")
    {
        var library = await box.Open();
        var rows = HandOver.Rows(library.Lectures, box.Paths, cls);
        var texts = rows.Where(r => r.Lecture is not null).ToDictionary(r => r.Id, r => HandOver.Text(r.Lecture!));
        return new(rows, [.. rows.Where(r => !r.Second).Select(r => r.Id)], texts, library.Lectures);
    }

    static string[] Between(string text, string start, string end) => text.Split(start)[1].Split(end)[0].Trim().Split('\n');
    static string[] Listed(string text) => Between(text, "In this file:\n", "\n\n");
    static string[] Missing(string text) => text.Contains("Not in this file") ? Between(text, "what was said there:\n", "\n\n") : [];

    [Fact]
    public async Task One_file_has_the_whole_class_oldest_first_with_the_Macs_words()
    {
        Term();
        var before = box.Listing();
        var file = Assert.Single((await Open()).Files());
        Assert.Equal("Calculus lectures 2026-09-08 to 2026-10-06.txt", file.Name);
        Assert.Equal(["1. 2026-09-08 09:10, Limits", "2. 2026-09-15 09:10, Chain rule, draft", "3. 2026-10-06 09:10, Integrals"], Listed(file.Text));
        Assert.Empty(Missing(file.Text));
        Assert.StartsWith("Lecture transcripts: Calculus\nSpeech recognition makes mistakes, so some words are wrong.\n", file.Text);
        Assert.Equal(string.Join("\n",
            Rule, "LECTURE 1 OF 3", "Class: Calculus", "Date: Tuesday 2026-09-08 09:10", "Title: Limits", Rule, "",
            "**Instructor** [00:00]: A limit is a promise.", "", "**Student 1** [01:05]: Is it kept?", "",
            Rule, "LECTURE 2 OF 3", "Class: Calculus", "Date: Tuesday 2026-09-15 09:10", "Title: Chain rule",
            "Transcript: a draft, with more mistakes than a final one", Rule, "",
            "**Instructor** [00:00]: The chain rule is next.", "", "**Student 1** [01:05]: Why is that?", "",
            Rule, "LECTURE 3 OF 3", "Class: Calculus", "Date: Tuesday 2026-10-06 09:10", "Title: Integrals", Rule, "",
            "**Instructor** [00:00]: An integral adds up.", ""), file.Text[file.Text.IndexOf(Rule, StringComparison.Ordinal)..]);
        Assert.DoesNotContain("secret-name", file.Text);
        Assert.DoesNotContain("metre", file.Text);
        Assert.DoesNotContain('\r', file.Text);
        Assert.Equal(before, box.Listing());
    }

    [Fact]
    public async Task The_list_does_not_read_again_what_the_library_has_read()
    {
        var path = Lecture("Calculus/2026-09-08 09.10 Calculus – Limits", ["A limit is a promise."], more: j => j["id"] = "limits");
        var library = await box.Open();
        library.Search("promise");   // what is read ahead is read by now
        using var held = new FileStream(path, FileMode.Open, FileAccess.ReadWrite, FileShare.None);
        Assert.Equal("limits", HandOver.Rows(library.Lectures, box.Paths, "Calculus").Single().Id);
    }

    [Fact]
    public async Task Picks_name_what_was_left_out_and_one_file_per_lecture()
    {
        Term();
        var made = await Open();
        made.Pick("Limits", false);
        var one = made.Files().Single().Text;
        Assert.Equal(["1. 2026-09-15 09:10, Chain rule, draft", "2. 2026-10-06 09:10, Integrals"], Listed(one));
        Assert.Equal(["- 2026-09-08 09:10, Limits: not picked"], Missing(one));
        Assert.DoesNotContain("promise", one);
        made.Pick("Limits", true);
        var each = made.Files(separate: true);
        Assert.Equal(["2026-09-08 09.10 Calculus – Limits.txt", "2026-09-15 09.10 Calculus – Chain rule.txt", "2026-10-06 09.10 Calculus – Integrals.txt"], each.Select(f => f.Name));
        Assert.Contains("Title: Limits", each[0].Text);
        Assert.DoesNotContain("chain", each[0].Text.ToLowerInvariant());
        Assert.EndsWith("names the slide that was up.\n", each[0].Text);
    }

    [Fact]
    public async Task Recordings_without_a_transcript_are_named_with_the_reason()
    {
        Term();
        Lecture("Calculus/2026-09-16 09.10 Calculus – Silent", [], md: "# Silent\n\n- Length: 0\n\n---\n\n");
        Lecture("Calculus/2026-09-18 09.10 Calculus – No md", ["Only the JSON says this.", "And this?"], noMd: true, more: j =>
        {
            j["marks"] = JsonNode.Parse("""[{"t": 30, "label": "this matters"}]""");
            j["chapters"] = JsonNode.Parse("""[{"turn": 1, "start": 65, "heading": "Questions"}]""");
            j["slides"] = JsonNode.Parse("""[{"turn": 1, "marker": "▸ Slides: Sums, p. 2"}]""");
            j["all_turns"] = JsonNode.Parse("""[{"speaker": "Student 9", "start": 0, "end": 1, "text": "a side remark"}]""");
        });
        Lecture("Calculus/2026-09-08 09.12 Calculus – Limits again", ["The same promise."], more: j => j["alternate_of"] = "2026-09-08 09.10 Calculus – Limits");
        foreach (var name in new[] { "Inbox/2026-10-07 09.10 Calculus", "Inbox/2026-10-08 09.10 Physics", "Inbox/Voice 12", "Failed/2026-10-09 09.10 rec" })
            box.Put(name + ".m4a", "sound");
        box.Put("Failed/2026-10-09 09.10 rec.slot.json", """{"class": "Calculus"}""");
        var before = box.Listing();
        var made = await Open();
        var text = made.Files().Single().Text;
        Assert.Equal(["1. 2026-09-08 09:10, Limits", "2. 2026-09-15 09:10, Chain rule, draft", "3. 2026-09-18 09:10, No md", "4. 2026-10-06 09:10, Integrals"], Listed(text));
        Assert.Equal(["- 2026-09-08 09:12, Limits again: not picked", "- 2026-09-16 09:10, Silent: no transcript. Its transcript has no words, or can't be read.",
            "- 2026-10-07, Calculus: no transcript. Not transcribed yet.", "- 2026-10-09, rec: no transcript. Transcribing failed.",
            "- no date, Voice 12: no transcript. Not transcribed yet. Its class is not known yet."], Missing(text));
        Assert.Contains("**Instructor** [00:00]: Only the JSON says this.\n\n## Questions\n\n**Mark** [00:30]: this matters\n\n*▸ Slides: Sums, p. 2*\n\n**Student 1** [01:05]: And this?", text);
        Assert.DoesNotContain("side remark", text);
        Assert.Equal("Wed Oct 7, 09:10", made.Rows.Single(r => r.Title == "Calculus").When);
        Assert.Equal(before, box.Listing());
    }

    [Fact]
    public async Task The_class_of_a_recording_comes_from_its_folder_and_imports_and_failed_imports_wait_too()
    {
        Term();
        box.Put("Inbox/Calculus/memo.m4a", "sound");
        box.Put("Inbox/2026-10-10 09.10 Calculus.lectern-import.json", "{}");
        box.Put("Failed/2026-10-11 09.10 MATH101.lectern-import.json", "{}");
        var rows = (await Open()).Rows;
        Assert.Equal(["Not imported yet.", "Transcribing failed.", "Not transcribed yet."], rows.Where(r => r.Lecture is null).Select(r => r.Problem));
        Assert.DoesNotContain((await Open("Physics")).Rows, r => r.Lecture is null);
    }

    static readonly string Top = "- Recorded file: `secret-name.m4a`\n- Length: 48:10  ·  Transcribed 2026-09-08 12:00\n- Audio quality: good (secret reason)\n"
        + "- Left out: 12 words from other speakers that were not questions (kept in the JSON as `all_turns`)\n- Speakers (1) — find/replace “Speaker N” to add names:\n"
        + "  - **Instructor** (00:10 talking) — first said: “secret words”";
    const string Line = "**Instructor** [00:00]: The kept words.";

    [Fact]
    public void Whatever_somebody_made_of_a_md_goes_along_without_the_facts_at_its_top()
    {
        (string Md, string Want)[] edits =
        [
            ($"# T\n\n{Top}\n\n---\n\nInstructor: The kept words.\n", "Instructor: The kept words."),
            ("My summary.\n\n---\n\nThe kept words.\n", "My summary.\n\nThe kept words."),
            ($"---\ntags: [x]\nsecret: yes\n---\n# T\n\n{Top}\n\n---\n\n{Line}\n", Line),
            ($"# T\n\n{Top}\n\n{Line}\n", Line),
            ($"# T\n\n{Top}\n\nAsk about this!\n\n--- \n\n{Line}\n\n---\n\nMore.\n", $"Ask about this!\n\n{Line}\n\n---\n\nMore."),
            ($"# T\n\n{Top}\n- Language: French\n\n---\n\n{Line}\n", Line),
            ($"# T\n\n{Top}\n- Second recording of this lecture; the clearer one is `secret.md`\n\n---\n\n## One\n\n{Line}\n", $"## One\n\n{Line}"),
            ($"# T\n\n## Mine\n\nAsk.\n\n{Top}\n\n---\n\n{Line}\n", $"## Mine\n\nAsk.\n\n{Line}"),
            ("---\n\nInstructor: The kept words.\n\n---\n\nMore.\n", "Instructor: The kept words.\n\n---\n\nMore."),
            ($"# T\n\n{Top}\n\n---\n\n{Line}\n\n{Line}\n".Replace("\n", "\r\n"), $"{Line}\n\n{Line}"),
        ];
        foreach (var (md, want) in edits) Assert.Equal(want, HandOver.Spoken(md));
    }

    [Fact]
    public async Task Other_encodings_are_read_and_a_changed_or_lost_md_is_noticed()
    {
        var latin = Lecture("Calculus/2026-09-09 09.10 Calculus – Latin", ["Old words."]);
        File.WriteAllBytes(latin[..^5] + ".md", [.. Encoding.Latin1.GetBytes($"# T\n\n---\n\n{Line} Café.\n")]);
        var wide = Lecture("Calculus/2026-09-10 09.10 Calculus – Wide", ["Old words."]);
        File.WriteAllText(wide[..^5] + ".md", $"# T\n\n{Top}\n\n---\n\n{Line}\n", Encoding.Unicode);
        var made = await Open();
        Assert.Equal([$"{Line} Café.", Line], made.Rows.Select(r => made.Texts[r.Id].Body));
        var lecture = made.Rows[1].Lecture!;
        File.WriteAllText(wide[..^5] + ".md", "Nothing\0here");
        Assert.Null(HandOver.Body(lecture));
        File.Delete(wide[..^5] + ".md");
        File.Delete(wide);
        var said = HandOver.Text(lecture);
        Assert.Equal("Its transcript is gone.", HandOver.Problem(made.Rows[1], said));
    }

    [Fact]
    public async Task A_renamed_lecture_keeps_its_id_and_a_copy_is_a_lecture_of_its_own()
    {
        Lecture("Calculus/2026-09-08 09.10 Calculus – Limits", ["About limits."], more: j => j["id"] = "id of Limits");
        foreach (var title in new[] { "Twin", "Its copy" }) Lecture($"Calculus/2026-09-11 09.10 Calculus – {title}", [title], more: j => j["id"] = "one id");
        var rows = (await Open()).Rows;
        Assert.Equal("id of Limits", rows[0].Id);
        Assert.Equal(2, rows.Skip(1).Select(r => r.Id).Distinct().Count());
        Assert.All(rows.Skip(1), r => Assert.Equal(r.File, r.Id));
    }

    [Fact]
    public async Task An_imported_transcript_is_no_draft()
    {
        Lecture("Calculus/2026-09-08 09.10 Calculus – Limits", ["Typed."], more: j => j["engine"] = "import");
        Lecture("Calculus/2026-09-08 09.12 Calculus – Again", ["Also."], more: j => (j["engine"], j["alternate_of"]) = ("import", "2026-09-08 09.10 Calculus – Limits"));
        Lecture("Calculus/2026-09-09 09.10 Calculus – Series", ["Heard."], final: false);
        var made = await Open();
        made.Pick("Again", true);
        var text = made.Files().Single().Text;
        Assert.Equal(["1. 2026-09-08 09:10, Limits, imported", "2. 2026-09-08 09:12, Again, imported, second recording", "3. 2026-09-09 09:10, Series, draft"], Listed(text));
        Assert.Single(Regex.Matches(text, "Transcript: a draft"));
        Assert.Equal(2, Regex.Matches(text, "Transcript: imported from another app").Count);
        Assert.Equal([false, false, true], made.Rows.Select(r => r.IsDraft));
    }

    [Fact]
    public async Task Odd_names_make_no_odd_file_name()
    {
        const string cls = "Économie ‘B’ 100% #1";
        Lecture($"{cls}/2026-09-01 09.10 {cls} – 微分積分 📐", ["Words."]);
        Lecture("2026-09-09 09.10 Coffee", ["No class here."]);
        var made = await Open(cls);
        Assert.Equal($"{cls} lectures 2026-09-01.txt", made.Files(cls).Single().Name);
        var unsorted = await Open("");
        Assert.Equal("Unsorted lectures 2026-09-09.txt", unsorted.Files("").Single().Name);
        Assert.Equal([cls, ""], HandOver.Classes(unsorted.All));
        Assert.Equal("A B 100%", HandOver.FileName(".. A?B\"  100%\u0007"));
        Assert.Equal("Lectures", HandOver.FileName("..."));
        var longName = HandOver.FileName(new string('x', 190) + new string('é', 30));
        Assert.True(Encoding.UTF8.GetByteCount(longName) <= 200);
        Assert.Equal("_CON", HandOver.FileName("CON"));
    }

    [Fact]
    public void Words_count_each_Chinese_or_Japanese_character()
    {
        Assert.Equal(3, HandOver.Words(" one  two\nthree "));
        Assert.Equal(4, HandOver.Words("微分積分"));
        Assert.Equal(3, HandOver.Words("abかcd"));
        Assert.Equal(2, HandOver.Words("a\u00A0b"));
        Assert.Equal("1 h", HandOver.Length(TimeSpan.FromMinutes(60)));
        Assert.Equal("1 h 50 min", HandOver.Length(TimeSpan.FromMinutes(110)));
        Assert.Equal("", HandOver.Length(TimeSpan.Zero));
    }

    static List<(HandOverRow, string, int)> Sixty() => Enumerable.Range(0, 60).Select(i => (new HandOverRow
    {
        Id = $"{i}", File = $"{i}", Title = $"Part {i:00}", When = "", Day = new DateTime(2026, 9 + i / 25, 1 + i % 25),
    }, $"The end of {i:00}.", 10_000)).ToList();

    [Fact]
    public void A_long_class_is_split_between_lectures_and_saved_into_a_new_folder()
    {
        var files = HandOver.Make("Calculus", Sixty(), [], separate: false);
        Assert.Equal([1, 2], files.Select((_, i) => i + 1));
        Assert.Equal([1, 2], files.Select((f, i) => f.Name == $"Calculus lectures 2026-09-01 to 2026-11-10 (part {i + 1} of 2).txt" ? i + 1 : 0));
        Assert.All(files, f => Assert.True(f.Words <= HandOver.MostWords + 1000));
        Assert.Equal(Enumerable.Range(0, 60).Select(i => $"{i:00}"), files.SelectMany(f => Regex.Matches(f.Text, @"The end of (\d\d)")).Select(m => m.Groups[1].Value));
        Assert.Contains("This is part 2 of 2. The other lectures are in the other parts.", files[1].Text);
        var there = box.Outside("Calculus lectures");
        Directory.CreateDirectory(there);
        File.WriteAllText(Path.Combine(there, "mine.txt"), "mine");
        var made = HandOver.Save(files, there);
        Assert.Equal(there + " (2)", made);
        Assert.Equal(files.Select(f => f.Name).Order(), Directory.GetFiles(made).Select(Path.GetFileName).Order());
        Assert.Equal("mine", File.ReadAllText(Path.Combine(there, "mine.txt")));
    }

    [Fact]
    public void Saving_writes_UTF8_without_a_mark_and_not_into_Lecterns_folders()
    {
        HandOverFile[] files = [new("a.txt", "é\nb\n", 2)];
        var saved = HandOver.Save(files, box.Outside("out"));
        Assert.EndsWith("out.txt", saved);
        Assert.Equal(Encoding.UTF8.GetBytes("é\nb\n"), File.ReadAllBytes(saved));
        Assert.ThrowsAny<IOException>(() => HandOver.Save(files, box.Outside("nowhere/x.txt")));
        Assert.True(HandOver.BelongsToLectern(box.At("Inbox/x.txt"), box.Paths));
        Assert.True(HandOver.BelongsToLectern(box.At("Transcripts/Calculus/y.txt"), box.Paths));
        Assert.True(HandOver.BelongsToLectern(Path.Combine(box.Paths.Support, "y.txt"), box.Paths));
        Assert.False(HandOver.BelongsToLectern(box.Outside("y.txt"), box.Paths));
        Assert.False(HandOver.BelongsToLectern(box.At("y.txt"), box.Paths));
    }

    [Fact]
    public void Files_for_a_drag_are_real_and_old_ones_go_after_an_hour()
    {
        var shelf = box.Outside("shelf");
        var first = HandOver.Temporary([new("a.txt", "one", 1)], shelf).Single();
        Assert.Equal("one", File.ReadAllText(first));
        Directory.SetLastWriteTimeUtc(Path.GetDirectoryName(first)!, DateTime.UtcNow.AddHours(-2));
        var second = HandOver.Temporary([new("a.txt", "two", 1)], shelf).Single();
        Assert.False(File.Exists(first));
        Assert.True(File.Exists(second));
    }
}
