using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using Lectern.App.Main;
using Lectern.App.Pages;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App;

public static partial class UiTest
{
    private static readonly UiCase[] LibraryCases =
    [
        new("library", async s =>
        {
            s.Window.ShowLectures(null);
            await Stage.Settle();
            if (s.Small) return;
            var reader = s.All<Reader>().Single();
            await Opened(reader);
            s.Check(reader.Text!.Rows.Count > 5, "the newest lecture is open beside the list");
        }),
        new("reader-wide", async s =>
        {
            // Windows makes no window larger than GitHub's small screen, so the room comes from the closed menu.
            if (s.Small) return;
            await s.Press("Show or hide names (Ctrl+B)");
            await Squeeze(s);
            s.Check(s.Says("Chapters") && s.Says("Your marks") && s.Says("Questions"), "the contents are beside it");
            var contents = s.All<ListBox>().First(l => Stage.NameOf(l) == "Contents");
            contents.SelectedItem = contents.Items.OfType<ListBoxItem>().First(i => i.IsEnabled && Stage.NameOf(i).StartsWith("Didn't follow"));
            await Stage.Settle();
            s.Check(s.All<ReaderRowView>().Any(v => v.IsVisible && v.DataContext is ReaderRow { Kind: RowKind.Mark, Time: 1300 }), "a mark there leads to its place");
        }),
        new("library-empty", async s => { s.Window.ShowLectures(null); await Stage.Settle(); }, Empty: true),
        new("reader", async s =>
        {
            var reader = await Squeeze(s);
            s.Check(s.Says("Student 1"), "the speakers are there");
            var row = reader.Text!.Rows.First(r => r.Text.Contains("standard example"));
            s.Check(row.Text.Contains("x2 · sin(1/x)") || row.Text.Contains("x² · sin(1/x)"), "maths is notation: " + row.Text);
        }),
        new("reader-playing", async s =>
        {
            var reader = await Squeeze(s);
            var text = reader.Text!;
            // The middle of a word, as someone would click it.
            var first = s.All<WordText>().First(w => w.IsVisible);
            var word = first.WordAt(new(first.ActualWidth / 2, reader.TextSize));
            s.Check(word > 2, "a word is found under the pointer");
            reader.Hear(text.Rows[0].Words[word].Start);
            await Stage.Settle();
            var player = (FakePlayer)reader.Player!;
            s.Check(player.Playing && Math.Abs(player.Position - text.Rows[0].Words[word].Start) < 0.01, "a click plays from the word");
            s.Check(reader.SaidIn(text.Rows[0]) == word, "the word is lit up");
            player.Position = 36;
            await Task.Delay(120);
            await Stage.Settle();
            s.Check(reader.SaidIn(text.Rows[0]) == -1 && text.Rows.Any(r => reader.SaidIn(r) >= 0), "the light goes on with the voice");
            reader.Seek(20);
            s.Check(player.Position == 20 && player.Playing, "the line moves the voice");
            player.Position = 8.3;
            await Task.Delay(120);
        }),
        new("reader-end", async s => { var r = await Squeeze(s); r.Seek(2660); await Stage.Settle(); s.Check(s.Says("Deadline"), "the mark is in sight"); }),
        new("reader-notes", async s =>
        {
            await Squeeze(s);
            var tab = s.All<RadioButton>().First(b => b.IsVisible && (string)b.Content == "Notes");
            tab.IsChecked = true;
            await Stage.Settle();
            s.Check(s.Says("Key terms"), "the notes are shown");
        }),
        new("reader-find", async s =>
        {
            var reader = await Squeeze(s);
            reader.Find();
            await Stage.Settle();
            var box = s.All<TextBox>().First(b => b.IsVisible && Stage.NameOf(b) == "Find in this lecture");
            box.Text = "squeeze";
            Keyboard.Focus(box);
            box.Text = "sector";
            await Stage.Settle();
        }),
        new("reader-long", async s =>
        {
            // Two hours: open at once, few controls, and the far end drawn right.
            s.Window.ShowLectures("Philosophy");
            await Stage.Settle();
            var clock = Stopwatch.StartNew();
            s.Window.OpenLecture(s.Fakes.Library.Lectures.First(l => l.Duration.TotalMinutes > 120));
            var reader = s.All<Reader>().Single();
            for (var i = 0; i < 300 && !(reader.Text?.Transcript.Lecture.Duration.TotalMinutes > 120); i++) await Task.Delay(10);
            await Stage.Settle();
            var opened = clock.ElapsedMilliseconds;
            s.Check(reader.Text!.Rows.Count > 150, $"it is long: {reader.Text.Rows.Count} rows");
            s.Check(s.All<ReaderRowView>().Count() < 60, $"only the rows on screen are drawn, not {s.All<ReaderRowView>().Count()}");
            var scroll = Tree(s.All<ListBox>().First(l => Stage.NameOf(l) == "Transcript")).OfType<ScrollViewer>().First();
            clock.Restart();
            var worst = 0L;
            for (var i = 0; i < 40; i++)
            {
                var from = clock.ElapsedMilliseconds;
                scroll.ScrollToVerticalOffset(scroll.VerticalOffset + 300);
                scroll.UpdateLayout();
                worst = Math.Max(worst, clock.ElapsedMilliseconds - from);
            }
            Console.Error.WriteLine($"two hours: open {opened} ms, 40 steps of scrolling {clock.ElapsedMilliseconds} ms, worst {worst} ms");
            s.Check(opened < 3000, $"it opens quickly: {opened} ms");
            s.Check(clock.ElapsedMilliseconds < 4000, $"it scrolls smoothly: {clock.ElapsedMilliseconds} ms for 40 steps");
            reader.Seek(5400);
            await Stage.Settle();
            var at = reader.Text.RowAt(5400);
            s.Check(s.All<ReaderRowView>().Any(v => v.IsVisible && ReferenceEquals(v.DataContext, reader.Text.Rows[at])), "a jump lands on its row");
        }),
        new("search", async s =>
        {
            s.Window.OpenLecture(s.Fakes.Library.Lectures[0]);
            await Stage.Settle();
            var box = s.All<SearchBox>().Single();
            box.Set("midterm");
            for (var i = 0; i < 50 && !s.Says("1 lecture"); i++) await Task.Delay(20);
            await Stage.Settle();
            var list = s.All<LectureList>().Single();
            s.Check(list.Items.OfType<SearchHit>().Count() == 2, "both places are listed");
            if (s.Small) return;
            list.SelectedItem = list.Items.OfType<SearchHit>().Last();
            for (var i = 0; i < 50 && !s.Says("of 2"); i++) await Task.Delay(20);
            await Stage.Settle();
            s.Check(s.Says("2 of 2"), "the second one is the current match");
        }),
        new("search-nothing", async s => { s.Window.ShowLectures("Physics"); await Stage.Settle(); s.All<SearchBox>().Single().Set("photosynthesis"); await Task.Delay(100); await Stage.Settle(); s.Check(s.Says("No matches"), "it says so"); }),
        new("delete", async s =>
        {
            var reader = await Squeeze(s);
            reader.Toggle();
            var player = (FakePlayer)reader.Player!;
            _ = LectureMenu.Rename(s.Window, reader.Lecture!, reader.LetGo);
            await Stage.Settle();
            s.All<TextBox>().First(b => b.IsVisible && Stage.NameOf(b) == "Title").Text = "Squeezed";
            await s.Press("Rename");
            await Task.Delay(50);
            await Stage.Settle();
            s.Check(s.Fakes.Library.Done.Contains("rename Squeezed") && s.Says("Squeezed"), "it has its new name");
            s.Check(player.File is null, "the recording was let go of first");
            _ = LectureMenu.Delete(s.Window, reader.Lecture!, reader.LetGo);
        }),
    ];

    private static async Task Opened(Reader reader)
    {
        for (var i = 0; i < 200 && (reader.Text is null || reader.Text.Transcript.Lecture.Id != reader.Lecture?.Id); i++) await Task.Delay(10);
        await Stage.Settle();
    }

    private static async Task<Reader> Squeeze(Stage s)
    {
        s.Window.OpenLecture(s.Fakes.Library.Lectures.First(l => l.Title == "The squeeze theorem"));
        await Stage.Settle();
        var reader = s.All<Reader>().Single();
        await Opened(reader);
        return reader;
    }
}
