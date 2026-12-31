using System.Windows.Controls;
using System.Windows.Input;
using Lectern.App.Main;
using Lectern.App.Pages;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App;

public static partial class UiTest
{
    private static CorrectionEditor Field(Stage s) => s.All<CorrectionEditor>().Single(e => e.IsVisible);

    /// <summary>Until the save, which goes off the window's thread, is on the page.</summary>
    private static async Task Saved(Stage s, Func<bool> done)
    {
        for (var i = 0; i < 150 && !done(); i++) await Task.Delay(20);
        await Stage.Settle();
        s.Check(done(), "it got there in three seconds");
    }

    private static readonly UiCase[] ReaderCases =
    [
        new("correct", async s =>
        {
            var reader = await Squeeze(s);
            reader.CorrectParagraph();
            await Stage.Settle();
            var field = Field(s);
            s.Check(field.Text == reader.Text!.Rows.First(r => r.Kind == RowKind.Text).Text, "the paragraph is in the field");
            field.Text += " And that is all.";
            await Stage.Settle();
            var page = s.All<LibraryPage>().Single();
            s.Check(s.Window.Unsaved && page.Unsaved, "the window knows that it is not saved");
        }),
        new("correct-refused", async s =>
        {
            var reader = await Squeeze(s);
            reader.CorrectParagraph();
            await Stage.Settle();
            Field(s).Text = "Something else.";
            s.Fakes.Library.Refuse = "Lectern is saving this lecture at the moment. Try again in a minute.";
            await s.Press("Save");
            await Saved(s, () => s.Says("Try again in a minute"));
            s.Check(Field(s).Text == "Something else.", "what was typed stays");
        }),
        new("correct-kept", async s =>
        {
            var reader = await Squeeze(s);
            var first = reader.Lecture!;
            reader.CorrectParagraph();
            await Stage.Settle();
            Field(s).Text = "Typed and not saved.";
            s.Window.OpenLecture(s.Fakes.Library.Lectures[0]);
            await Opened(reader);
            s.Check(!s.All<CorrectionEditor>().Any() && s.Window.Unsaved, "it is put aside for another lecture");
            s.Window.OpenLecture(first);
            await Opened(reader);
            s.Check(Field(s).Text == "Typed and not saved.", "and there again");
            var leave = s.Window.MayQuit();
            await Stage.Settle();
            s.Check(s.Says("Discard your corrections?"), "quitting asks");
            await s.Press("Cancel");
            s.Check(!await leave, "Cancel means no");
            await Saved(s, () => s.All<CorrectionEditor>().Any(e => e.IsVisible));
            s.Check(Field(s).Text == "Typed and not saved.", "and goes back to it");
        }),
        new("correct-away", async s =>
        {
            var reader = await Squeeze(s);
            reader.CorrectParagraph();
            await Stage.Settle();
            Field(s).Text = "Typed and not saved.";
            s.Fakes.Library.Clear();   // as when the disk with the Meetings folder is unplugged
            await Stage.Settle();
            var leave = s.Window.MayQuit();
            await Stage.Settle();
            s.Check(s.Says("Discard your corrections?") && s.Says("“The squeeze theorem”"), "quitting asks, with the title");
            await s.Press("Cancel");
            s.Check(!await leave && s.Window.Unsaved, "Cancel keeps what was typed");
            leave = s.Window.MayQuit();
            await Stage.Settle();
            await s.Press("Discard");
            s.Check(await leave && !s.Window.Unsaved, "Discard lets it go");
        }),
        new("correct-saved", async s =>
        {
            var reader = await Squeeze(s);
            var row = reader.Text!.Rows.First(r => r.Kind == RowKind.Text && r.Text.Contains("squeeze"));
            var before = row.From!.Stored;
            s.Fakes.Library.Change(reader.Lecture!, t => t with { Turns = [.. t.Turns.Select(x => x.Index == row.From.Index ? x with { Text = before.Replace("squeeze", "queese"), Stored = before.Replace("squeeze", "queese") } : x)] });
            _ = reader.Open(reader.Lecture! with { Quality = "good" });
            await Task.Delay(100);
            await Opened(reader);
            reader.Seek(row.Time);
            reader.CorrectParagraph();
            await Stage.Settle();
            Field(s).Text = Field(s).Text.Replace("queese", "squeeze");
            await Stage.Settle();
            await s.Press("Save");
            await Saved(s, () => s.Says("Corrected in the transcript"));
            s.Check(!s.Window.Unsaved, "nothing is left to save");
            s.Check(reader.Text!.Transcript.Turns.First(t => t.Index == row.From.Index).Stored == before, "the page has the new text");
            await s.Press("Undo");
            await Saved(s, () => s.Says("Put back in the transcript"));
            s.Check(reader.Text!.Transcript.Turns.First(t => t.Index == row.From.Index).Stored.Contains("queese"), "Undo puts the old text back");
            await Stage.Settle();
        }),
        new("correct-offer", async s =>
        {
            await Squeeze(s);
            // The card by itself: which words are offered is tested in the core.
            var card = new CorrectionCard(s.Fakes.Services.Paths, "Corrected in the transcript, the subtitles and the JSON.", () => { },
                [new("Calculus", "Lagrange", "la grunge") { Both = "Lagrange: la grunge", TermOnly = "Lagrange", Note = "Every “la grunge” in later Calculus lectures becomes “Lagrange”. Lectures you already have stay as they are." }], () => { });
            s.Window.ShowSheet("Correction", card);
            await Stage.Settle();
            await s.Press("Add");
            s.Check(s.Window.Words.Read("Calculus").Contains("Lagrange: la grunge"), "the line is in the word list");
            await s.Press("Take back");
            s.Check(!s.Window.Words.Read("Calculus").Contains("la grunge"), "and out of it again");
        }),
        new("name-speaker", async s =>
        {
            var reader = await Squeeze(s);
            var row = reader.Text!.Rows.First(r => r.Speaker == "Student 1");
            reader.NameSpeaker(row);
            await Stage.Settle();
            s.All<TextBox>().First(b => b.IsVisible && Stage.NameOf(b) == "Name").Text = "Robin";
            await s.Press("Save");
            await Saved(s, () => reader.Text!.Rows.Any(r => r.Speaker == "Robin"));
            s.Check(reader.Text!.Rows.First(r => r.Speaker == "Robin").Student && reader.Text.Questions.Count > 0, "a student with a name is still one");
            reader.NameSpeaker(reader.Text.Rows.First(r => r.Speaker == "Robin"));
            await Stage.Settle();
            s.Check(s.Says("use “Student 1” again"), "it says how to go back");
        }),
        new("unplaced", async s =>
        {
            var lecture = s.Fakes.Library.Lectures.First(l => l.Title == "The squeeze theorem");
            s.Fakes.Library.Change(lecture, t => t with { UnplacedNames = ["Robin", "Kim"], UnplacedTexts = [new(331, "the cosign of zero", "the cosine of zero"), new(672, "so compare", "compare")], Decks = ["week-07.pdf"] });
            var reader = await Squeeze(s);
            s.Check(s.Says("“Robin” and “Kim” are") && s.Says("“cosign” to “cosine”") && s.Says("Slides: week-07.pdf"), "all of it is said");
            await s.Press("Dismiss");
            await Saved(s, () => !s.Says("“Robin” and “Kim”"));
            s.Check(s.Says("“cosign” to “cosine”"), "the other notice stays");
        }),
        new("slides", async s =>
        {
            var reader = await Squeeze(s);
            await reader.AddSlides([@"C:\Sample\week-07.pdf", @"C:\Sample\week-08.pptx"]);
            await Stage.Settle();
            s.Check(s.Says("Slides: week-07.pdf, week-08.pptx"), "their names are under the title");
        }),
        new("marks", async s =>
        {
            var reader = await Squeeze(s);
            reader.StepMark(1);
            reader.StepMark(1);
            await Stage.Settle();
            s.Check(Math.Abs(s.All<Timeline>().First().Time - 1300) < 1, "the second mark");
            reader.StepMark(-1);
            await Stage.Settle();
            s.Check(Math.Abs(s.All<Timeline>().First().Time - 58) < 1, "and back to the first");
        }),
        new("second-recording", async s =>
        {
            var one = s.Fakes.Library.Lectures.First(l => l.Title == "The squeeze theorem");
            s.Fakes.Library.Add(one with { Id = "sample-second", Second = true, Quality = "fair" });
            s.Window.ShowLectures(null);
            await Stage.Settle();
            s.Check(s.Says("Second recording"), "the row says so");
        }),
        new("recording-slides", async s =>
        {
            _ = s.Fakes.Recorder.StartAsync(new("Calculus", null));
            await s.Fakes.Recorder.AddSlidesAsync([@"C:\Sample\week-07.pdf"]);
            s.Window.Go(PageKey.Today);
            await Task.Delay(50);
            await Stage.Settle();
            s.Check(s.Says("Slides: week-07.pdf") && s.Says("Add slides…"), "the card names them");
        }),
    ];
}
