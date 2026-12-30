// The Classes and Activity pages.
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using Lectern.App.Pages;
using Lectern.App.Shell;
using Lectern.Core;

namespace Lectern.App.Testing;

public static partial class UiTest
{
    private static readonly UiCase[] ClassesCases =
    [
        new("classes", async s =>
        {
            await Classes(s);
            // A wide window picks the first class by itself; a narrow one shows the list.
            await Until(s, () => s.Small ? s.Says("Economics") : Shows(s, "Other names"), "the page is filled");
            s.Check(s.Small != Shows(s, "Other names"), "one column or two");
        }),
        new("classes-picked", async s =>
        {
            await PickClass(s, "Calculus");
            s.Check(Box(s, "Other names").Text == "Calc, MATH101", "the other names are read");
            s.Check(Box(s, "Course folder").Text == "~/School/MATH101/Lectures", "the folder is read");
        }),
        new("classes-words", async s =>
        {
            File.WriteAllText(ListOf(s, "Physics"), "@match: PHYS110\n" + string.Concat(Enumerable.Range(1, 30).Select(i => i % 3 == 0 ? $"term {i}: turm {i}, germ {i}\n" : $"term {i}\n")));
            await PickClass(s, "Physics");
            Box(s, "Find a word").Text = "germ 1";
            await ScrollDown(s);
            s.Check(s.Says("term 12") && !s.Says("term 9"), "the filter hides the rest");
        }),
        new("classes-word-open", async s =>
        {
            await PickClass(s, "Calculus");
            await s.Press("Edit Riemann");
            Box(s, "Right word of Riemann").Text = "Riemann sum";
            await ScrollDown(s);
            s.Check(Button(s, "Save").IsEnabled, "a change that is half typed can be saved");
        }),
        new("classes-word-wrong", async s =>
        {
            await PickClass(s, "Calculus");
            Box(s, "Right word").Text = "squeeze theorem";
            await s.Press("Add word");
            await ScrollDown(s);
            s.Check(s.Says("on the list already"), "a word twice is said");
        }),
        new("classes-saved", async s =>
        {
            RoundTrip(s);
            var file = ListOf(s, "Calculus");
            const string before = "# Mine\n@match: Calc\n\n# Names\nRiemann: remon\n  odd : line:  with colons\nsqueeze theorem\n\n# Later\n@remind: lectures\n";
            File.WriteAllText(file, before);
            await PickClass(s, "Calculus");
            s.Check(!Button(s, "Save").IsEnabled, "nothing to save yet");
            Box(s, "About this course").Text = "Limits";
            Box(s, "Right word").Text = "Cauchy";
            Box(s, "Misheard as").Text = "coshy,  koshi";
            await s.Press("Add word");
            await s.Press("Edit Riemann");
            Box(s, "How Riemann was misheard").Text = "remon, Raymond";
            await s.Press("Done");
            await s.Press("Remove squeeze theorem");
            await s.Press("Save");
            await Until(s, () => s.Says("Saved."), "saved");
            var after = File.ReadAllText(file);
            s.Check(after == "# Mine\n@match: Calc\n@about: Limits\n\n# Names\nRiemann: remon, Raymond\n  odd : line:  with colons\nCauchy: coshy, koshi\n\n# Later\n@remind: lectures\n",
                "only the edited lines changed: " + after.Replace("\n", "\\n"));
            s.Check(!Button(s, "Save").IsEnabled, "saved means no change");
        }),
        new("classes-text", async s =>
        {
            await PickClass(s, "Philosophy");
            await s.Press("As text");
            var box = Box(s, "Word list of Philosophy as text");
            s.Check(box.Text == File.ReadAllText(ListOf(s, "Philosophy")), "the whole file is shown");
            box.Text += "Kant\n";
            await Stage.Settle();
            s.Check(Button(s, "Save").IsEnabled, "typing is a change");
        }),
        new("classes-empty", async s =>
        {
            // The lists of the cases before lie in the same folder.
            if (Directory.Exists(s.Fakes.Services.Paths.Vocab)) Directory.Delete(s.Fakes.Services.Paths.Vocab, true);
            await Classes(s);
            s.Check(s.Says("No classes yet"), "it says there are none");
        }, Empty: true),
        new("classes-add", async s =>
        {
            await Classes(s);
            await s.Press("Add class…");
            await s.Press("Add");
            s.Check(s.Says("Type a name."), "a class needs a name");
        }),
        new("classes-unsaved", async s =>
        {
            await PickClass(s, "Calculus");
            Box(s, "About this course").Text = "Something else";
            await Leave();
            await s.Press("Cancel");
            s.Check(Box(s, "About this course").Text == "Something else", "Cancel keeps the change");
            await Leave();
            s.Check(s.Says("Discard your changes?"), "leaving asks");

            async Task Leave()
            {
                if (s.Small) await s.Press("All classes"); else await PickClass(s, "Physics", wait: false);
            }
        }),
        new("classes-changed-outside", async s =>
        {
            await PickClass(s, "Calculus");
            Box(s, "About this course").Text = "Mine";
            File.WriteAllText(ListOf(s, "Calculus"), "@about: Theirs\n");
            await s.Press("Save");
            await Until(s, () => s.Says("changed outside Lectern"), "it asks before replacing");
            s.Check(File.ReadAllText(ListOf(s, "Calculus")) == "@about: Theirs\n", "nothing is overwritten yet");
        }),
        new("classes-unreadable", async s =>
        {
            using var locked = new FileStream(ListOf(s, "Calculus"), FileMode.Open, FileAccess.Read, FileShare.None);
            await Classes(s);
            if (s.Small) await PickClass(s, "Calculus", wait: false);
            await Until(s, () => s.Says("could not be read"), "the error is said");
            s.Check(!Button(s, "As text").IsEnabled, "nothing to edit");
        }),

        new("activity", async s =>
        {
            await Activity(s);
            s.Check(s.Says("Rolling without slipping") && s.Says("62%") && s.Says("Accurate pass · "), "the jobs and how far they are");
        }),
        new("activity-bottom", async s =>
        {
            await Activity(s);
            await ScrollDown(s);
            s.Check(s.Says("Moved to Failed: The file has no sound in it."), "why it failed");
            s.Check(!Button(s, "Running…").IsEnabled, "no second accurate pass beside the first");
        }),
        new("activity-idle", async s =>
        {
            s.Fakes.Engine.Jobs = [];
            s.Fakes.Settings.Set(x => x with { AccurateModel = "off" });
            await Activity(s);
            s.Check(s.Says("Nothing is processing") && s.Says("Off: the draft is the transcript"), "idle and off");
            var before = Open.Instead;
            var opened = "";
            Open.Instead = x => opened = x;
            await s.Press("Report a problem…");
            Open.Instead = before;
            s.Check(opened == "https://github.com/Julian-Schwabecher/lectern/issues", "the issues are opened");
            await s.Press("Log");
            s.Check(s.Says("There is no log yet"), "no log is said");
        }),
        new("activity-downloading", async s =>
        {
            s.Fakes.Engine.Jobs = [];
            s.Fakes.Engine.Download = new(true, "Downloading Cohere Nano", 0.31, null);
            await Activity(s);
            var bar = s.All<ProgressBar>().Single(b => b.IsVisible);
            s.Fakes.Engine.Download = new(true, "Downloading Cohere Nano", 0.74, null);
            await Stage.Settle();
            s.Check(s.All<ProgressBar>().Single(b => b.IsVisible) == bar && bar.Value == 0.74 && s.Says("74%"), "the row is changed in place");
        }),
        new("activity-download-failed", async s =>
        {
            s.Fakes.Engine.Jobs = [];
            s.Fakes.Engine.Download = new(false, "Downloading Cohere Nano", 0.4, "The connection was lost.");
            await Activity(s);
            await s.Press("Try the download again");
            s.Check(s.Fakes.Engine.Done.Contains("download"), "the engine downloads again");
        }),
        new("activity-recording", async s =>
        {
            Recording(s);
            await Activity(s);
            s.Check(s.Says("Live draft") && s.Says("42:17"), "the recording is on the page");
        }),
        new("activity-retry", async s =>
        {
            await Activity(s);
            await s.Press("Try again: Guest talk 2026-10-09");
            s.Check(s.Fakes.Engine.Done.Contains("retry Guest talk 2026-10-09"), "the engine tries again");
            s.Check(!s.Says("Moved to Failed"), "it waits again");
            await ScrollDown(s);
        }),
        new("activity-run", async s =>
        {
            s.Fakes.Engine.Jobs = [new("Limits and continuity", JobStage.Waiting, null, "For the accurate pass, tonight after 1:00")];
            await Activity(s);
            await s.Press("Run now");
            s.Check(s.Fakes.Engine.Done.Contains("run") && s.Says("The accurate pass started."), "it runs and says so");
        }),
    ];

    private static async Task Activity(Stage s)
    {
        s.Window.Go(PageKey.Activity);
        await Stage.Settle();
    }

    private static async Task Classes(Stage s)
    {
        s.Window.Go(PageKey.Classes);
        await Stage.Settle();
    }

    /// <summary>Lists are read beside the window, so a case waits for what it wants to see.</summary>
    private static async Task Until(Stage s, Func<bool> done, string what)
    {
        for (var i = 0; i < 100 && !done(); i++) await Task.Delay(30);
        await Stage.Settle();
        s.Check(done(), what);
    }

    private static async Task PickClass(Stage s, string cls, bool wait = true)
    {
        if (s.Window.Current != PageKey.Classes) await Classes(s);
        var list = s.All<ListBox>().First(l => Stage.NameOf(l) == "Classes");
        var item = list.Items.OfType<ListBoxItem>().First(i => (string)i.Tag == cls);
        // With one column a class opens with Enter or a click, not by moving to it.
        if (s.Small) item.RaiseEvent(new KeyEventArgs(Keyboard.PrimaryDevice, PresentationSource.FromVisual(item)!, 0, Key.Enter) { RoutedEvent = Keyboard.KeyDownEvent });
        else list.SelectedItem = item;
        await Stage.Settle();
        if (wait) await Until(s, () => Shows(s, "Other names") && s.All<TextBlock>().Any(t => t.IsVisible && t.Style is not null && t.Text == cls), $"{cls} is open");
    }

    private static bool Shows(Stage s, string field) => s.All<TextBox>().Any(t => t.IsVisible && Stage.NameOf(t) == field);
    private static TextBox Box(Stage s, string name) => s.All<TextBox>().FirstOrDefault(t => t.IsVisible && Stage.NameOf(t) == name) ?? throw new InvalidOperationException($"no field “{name}”");
    private static System.Windows.Controls.Primitives.ButtonBase Button(Stage s, string name) =>
        s.All<System.Windows.Controls.Primitives.ButtonBase>().FirstOrDefault(b => b.IsVisible && Stage.NameOf(b) == name) ?? throw new InvalidOperationException($"no button “{name}”");
    private static string ListOf(Stage s, string cls) => Path.Combine(s.Fakes.Services.Paths.Vocab, cls + ".txt");

    private static async Task ScrollDown(Stage s)
    {
        await Stage.Settle();
        foreach (var scroll in s.All<ScrollViewer>().Where(v => v.Content is StackPanel).ToList()) scroll.ScrollToEnd();
        await Stage.Settle();
    }

    /// <summary>Reading and writing a list without a change gives the same text, and a change touches one line.</summary>
    private static void RoundTrip(Stage s)
    {
        const string odd = "# head\r\n\r\n  @Match:  Calc ,MATH101\r\n@unknown: kept\r\n:no word\r\nÉtude:  a ,, b \r\n\r\n#trailing\r\nlast";
        var list = new WordListText(odd);
        s.Check(list.ToString() == odd, "a round trip changes nothing");
        list.SetMatch(list.Match);
        list.SetAbout("");
        s.Check(list.ToString() == odd, "setting what is there changes nothing");
        s.Check(list.Match == "Calc, MATH101" && list.Words.Select(w => w.Word).SequenceEqual(["Étude", "last"]), "it is read as the engine reads it");
        list.Change(0, "Étude", "c");
        s.Check(list.ToString() == odd.Replace("Étude:  a ,, b ", "Étude: c"), "one line is changed");
        list.Add("new", "");
        s.Check(list.ToString().EndsWith("last\r\nnew\r\n"), "a word is added after the last");
        var bare = new WordListText("");
        bare.SetFolder("C:\\Lectures");
        bare.SetMatch("M1");
        bare.SetAbout("About it");
        s.Check(bare.ToString() == "@match: M1\n@about: About it\n@folder: C:\\Lectures\n", "new lines have their order");
        s.Check(WordListText.Decode([0xEF, 0xBB, 0xBF, (byte)'a']) == "a" && WordListText.Decode([(byte)'a', 0xE9]) == "aé", "read as the engine reads");
    }
}
