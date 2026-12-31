// The school's Canvas, several classes at once, lecture names, and what the page of a class has from documents.
using System.IO;
using System.Windows;
using System.Windows.Controls;
using Lectern.App.Fakes;
using Lectern.App.Main;
using Lectern.App.Pages;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App;

public static partial class UiTest
{
    private static readonly UiCase[] CanvasCases =
    [
        new("canvas", async s =>
        {
            await ToSettings(s);
            Scroll(s, "Canvas");
            s.Check(s.Says("asks your school’s Canvas") && s.Says("no recording and no transcript is sent"), "it says what is asked before it asks");
        }),
        new("canvas-refused", async s =>
        {
            await Connect(s, "wrong-token");
            await Until(s, () => s.Says("Invalid access token."), "why it was refused");
            s.Check(s.All<PasswordBox>().Single().Password == "wrong-token" && Box(s, "Canvas address").Text == FakeServices.CanvasAddress, "what was typed is still there");
            s.Check(!File.Exists(Path.Combine(s.Fakes.Services.Paths.Support, "canvas-token.json")), "a refused token is not kept");
            Scroll(s, "Canvas");
        }),
        new("canvas-connected", async s =>
        {
            await Connected(s);
            s.Check(s.Says("Sam Sample") && s.Says("PHYS110") && s.Says("Classical Mechanics") && s.Says("3 classes"), "who, and which classes");
            await s.Press("Hide the classes");
            s.Check(!s.Says("Classical Mechanics"), "the list closes");
            await s.Press("Show the classes");
            Scroll(s, "Canvas");
        }),
        new("canvas-working", async s =>
        {
            await Connected(s);
            s.Fakes.CanvasGate = new();
            await s.Press("Make word lists from Canvas");
            await Until(s, () => s.Says("(1 of 3)"), "what it is doing");
            s.Check(!Button(s, "Check classes").IsEnabled && !Button(s, "Disconnect…").IsEnabled, "one thing at a time");
            await ScrollDownTo(s, "Working");
        }),
        new("canvas-lists", async s =>
        {
            await Connected(s);
            await s.Press("Make word lists from Canvas");
            await Until(s, () => s.Says("PHYS110: 4 words."), "what came of it");
            s.Check(File.ReadAllText(ListOf(s, "PHYS110")).Contains("# from: syllabus\nRotational kinematics\nmoment of inertia\n# from: Canvas documents\nparallel axis theorem\n"), "the list has the words and where they are from");
            await PickClass(s, "PHYS110");
            await ScrollDown(s);
            s.Check(s.Says("From the syllabus and course files") && s.Says("From Canvas documents"), "the words are grouped");
        }),
        new("canvas-remove", async s =>
        {
            await Connected(s);
            await s.Press("Make word lists from Canvas");
            await Until(s, () => s.Says("PHYS110: 4 words."), "the lists are made");
            await s.Press("Remove PHYS110");
            s.Check(s.Says("go to the Recycle Bin"), "it says what is lost");
            await s.Press("Remove");
            await Until(s, () => s.Says("Removed PHYS110."), "it is removed");
            s.Check(!File.Exists(ListOf(s, "PHYS110")), "with its word list");
            await s.Press("Disconnect…");
        }),

        new("settings-classes", async s =>
        {
            await ToSettings(s);
            await s.Press("Add a class");
            await s.Press("Add a class");
            Box(s, "Name of class 1").Text = "Statistics";
            Box(s, "Other names of class 1").Text = "Stats, STAT200";
            Box(s, "Name of class 2").Text = "a/b";
            await s.Press("Make the word lists of these classes");
            Scroll(s, "Classes");
            s.Check(s.Says("can't be a class name") && !File.Exists(ListOf(s, "Statistics")), "a wrong name is said before anything is made");
            await s.Press("Remove class 2");
            await s.Press("Make the word lists of these classes");
            await Until(s, () => s.Says("Statistics: added."), "what came of it");
            s.Check(File.ReadAllText(ListOf(s, "Statistics")).Contains("@match: Stats, STAT200\n"), "the list has the other names");
            await s.Press("Add a class");
        }),
        new("setup-classes", async s =>
        {
            await FirstRun(s, folder: Path.Combine(s.Fakes.Services.Paths.Support, "Other"));
            await ToStep(s, 5);
            await s.Press("Continue");
            await s.Press("Add a class");
            Box(s, "Name of class 1").Text = "Statistics";
            await s.Press("Open Lectern");
            await Until(s, () => !s.All<SetupPage>().Any(), "Lectern opens");
            s.Check(File.Exists(Path.Combine(s.Fakes.Services.Paths.Support, "Other", "Vocab", "Statistics.txt")), "what was typed is made, in the folder that was chosen");
            s.Window.ShowSetup();
            await Stage.Settle();
            await ToStep(s, 5);
            await s.Press(s.All<Button>().Any(b => b.IsVisible && Stage.NameOf(b) == "Save") ? "Save" : "Continue");
            await s.Press("Add a class");
        }),

        new("setup-classes-not-saved", async s =>
        {
            var folder = Path.Combine(s.Fakes.Services.Paths.Support, "Other");
            await FirstRun(s, folder: folder);
            await ToStep(s, 5);
            await s.Press("Continue");
            Directory.CreateDirectory(folder);
            File.WriteAllText(Path.Combine(folder, "Vocab"), "");   // no word list can be written
            await s.Press("Add a class");
            Box(s, "Name of class 1").Text = "Statistics";
            Box(s, "Other names of class 1").Text = "Stats";
            await s.Press("Open Lectern");
            await Until(s, () => s.Says("Statistics: the word list could not be written"), "why it was not saved");
            s.Check(s.All<SetupPage>().Any() && Box(s, "Name of class 1").Text == "Statistics" && Box(s, "Other names of class 1").Text == "Stats", "what was typed is still there");
        }),
        new("settings-classes-taken", async s =>
        {
            await ToSettings(s);
            await s.Press("Add a class");
            await s.Press("Add a class");
            Box(s, "Name of class 1").Text = "Statistics";
            Box(s, "Name of class 2").Text = "Calculus";
            Box(s, "Other names of class 2").Text = "Analysis";
            await s.Press("Make the word lists of these classes");
            await Until(s, () => s.Says("Statistics: added.") && s.Says("Calculus: already has a word list"), "what came of each");
            s.Check(!Shows(s, "Name of class 1") && Box(s, "Other names of class 2").Text == "Analysis", "only the one that was not saved stays");
            Scroll(s, "Classes");
        }),

        new("settings-naming", async s =>
        {
            await ToSettings(s);
            Scroll(s, "Lecture names");
            s.Check(s.Says("2026-10-19 15.28 Calculus – Constant multiple rule"), "an example of the name there is now");
            var pick = s.All<ComboBox>().Single(b => Stage.NameOf(b) == "Naming scheme");
            pick.SelectedIndex = 1;
            await Stage.Settle();
            s.Check(s.Says("2026-10-19 MAT101 04"), "and of another one");
            s.Check(NamingScheme.Load(s.Fakes.Services.Paths).Preset == "course-number", "which is saved");
        }),
        new("settings-naming-editor", async s =>
        {
            await ToSettings(s);
            Scroll(s, "Lecture names");
            await s.Press("Edit the naming scheme");
            await s.Press("Remove Time");
            Box(s, "Text before Date").Text = "LEC: ";
            await Stage.Settle();
            s.Check(Box(s, "Text before Date").Text == "LEC  ", "a colon can be in no file name");
            await s.Press("Add Course code");
            s.Check(!s.All<Button>().Single(b => Stage.NameOf(b) == "Course code, already in the name").IsEnabled, "a field is there once");
            s.Check(s.Says("LEC  MAT101"), "the example follows: " + s.All<TextBlock>().FirstOrDefault(t => t.Text.StartsWith("LEC"))?.Text);
            s.Check(NamingScheme.Load(s.Fakes.Services.Paths).Preset == "current", "nothing is saved yet");
        }),
        new("settings-naming-saved", async s =>
        {
            await ToSettings(s);
            Scroll(s, "Lecture names");
            s.All<ComboBox>().Single(b => Stage.NameOf(b) == "Naming scheme").SelectedIndex = 3;
            await Stage.Settle();
            await Stage.Settle();
            await s.Press("Remove Content");
            await s.Press("Save");
            s.Check(NamingScheme.Load(s.Fakes.Services.Paths) is { Preset: "custom", Tokens: ["date", "text: ", "time", "text: ", "class", "text: – "] }, "the custom name is saved");
            s.Check(s.Says("2026-10-19 15.28 Calculus"), "and shown");
            Scroll(s, "Lecture names");
        }),

        new("classes-language", async s =>
        {
            await PickClass(s, "Calculus");
            var pick = s.All<ComboBox>().Single(b => Stage.NameOf(b) == "Language");
            s.Check(pick.Items.Count == 5 && s.Says("What the lectures are in."), "the languages of both models");
            pick.SelectedItem = pick.Items.OfType<ComboBoxItem>().Single(i => (string)i.Tag == "fr");
            await Stage.Settle();
            s.Check(s.Says("Left out, because Lectern only does it in English"), "what is left out");
            await s.Press("Save");
            await Until(s, () => s.Says("are transcribed in French"), "what that means");
            s.Check(File.ReadAllText(ListOf(s, "Calculus")).Contains("@language: fr\n"), "the line the engine reads");
            pick = s.All<ComboBox>().Single(b => Stage.NameOf(b) == "Language");
            pick.BringIntoView();
        }),
        new("classes-language-unknown", async s =>
        {
            File.WriteAllText(ListOf(s, "Physics"), "@language: sv\n");
            await PickClass(s, "Physics");
            s.Check(s.Says("Cohere Nano does not know Swedish"), "a language the draft model can't write");
            s.All<ComboBox>().Single(b => Stage.NameOf(b) == "Language").BringIntoView();
        }),
        new("classes-event", async s =>
        {
            await PickClass(s, "Economics");
            Switch(s, "Remind me of tutorials too").IsChecked = true;
            Switch(s, "This is not a class").IsChecked = true;
            Box(s, "Course files").Text = "~/School/ECON";
            await s.Press("Save");
            await Until(s, () => s.Says("Saved."), "saved");
            s.Check(File.ReadAllText(ListOf(s, "Economics")) == "@noclass\n@match: Econ\n@sources: ~/School/ECON\n@remind: lectures, tutorials\n\n", "the lines: " + File.ReadAllText(ListOf(s, "Economics")).Replace("\n", "\\n"));
            Switch(s, "This is not a class").BringIntoView();
        }),
        new("classes-refresh", async s =>
        {
            var folder = Path.Combine(s.Fakes.Services.Paths.Support, "Course");
            Directory.CreateDirectory(folder);
            File.WriteAllText(Path.Combine(folder, "syllabus.txt"), "Taylor polynomials\nrelated rates\n");
            File.WriteAllText(ListOf(s, "Calculus"), $"@match: Calc\n@sources: {folder}\n\nRiemann: remon\n");
            await PickClass(s, "Calculus");
            await Until(s, () => s.Says("1 course file"), "which documents there are");
            await s.Press("Refresh from documents");
            await Until(s, () => s.Says("Calculus: 2 new words."), "what came of it");
            Box(s, "Right word").Text = "Cauchy";
            await s.Press("Add word");
            await ScrollDown(s);
            s.Check(s.Says("Typed by hand") && s.Says("Taylor polynomials"), "by where they are from");
            await s.Press("Save");
            await Until(s, () => File.ReadAllText(ListOf(s, "Calculus")).Contains("Riemann: remon\nCauchy\n# from: syllabus\nTaylor polynomials\n"), "a typed word does not count as one of the documents");
        }),
        new("classes-icons", async s =>
        {
            s.Check(!ClassIcons.Missing.Any(), "this Windows has every icon: " + string.Join(", ", ClassIcons.Missing));
            ClassIcons.Set("Calculus", ClassIcons.Groups[0][0]);
            ClassIcons.Set("Physics", ClassIcons.Groups[1][0]);
            await PickClass(s, "Physics");
            s.Check(Stage.NameOf(Button(s, "Icon of Physics: Atom")) != "", "the button says which");
            var menu = ClassMenu.Of(s.Window, "Physics").Items.OfType<MenuItem>().Select(i => (string)i.Header).ToList();
            s.Check(menu is ["Record class", "Word list…", .., "Colour", "Icon"], "the menu of a class: " + string.Join(", ", menu));
        }),
        // Every icon at once, to look at.
        new("classes-all-icons", async s =>
        {
            var all = new WrapPanel { Width = 420 };
            foreach (var icon in ClassIcons.Groups.SelectMany(g => g))
                all.Children.Add(new StackPanel { Width = 100, Margin = new(0, 0, 0, 10), Children = { ClassIcons.Draw(icon, ClassColours.Of("Physics"), 22), Ui.Text(icon.Name, "Quiet") } });
            _ = s.Window.Show("Icons", all, "Done");
            await Stage.Settle();
        }),
        new("today-icons", async s =>
        {
            foreach (var (cls, n) in s.Fakes.Library.Classes.Take(4).Select((c, n) => (c, n))) ClassIcons.Set(cls, ClassIcons.Groups[n][^1]);
            await Stage.Settle();
            s.Check(s.Window.Current == PageKey.Today, "today, with icons in place of dots");
        }),
    ];

    private static async Task Connect(Stage s, string token)
    {
        await ToSettings(s);
        Box(s, "Canvas address").Text = FakeServices.CanvasAddress;
        s.All<PasswordBox>().Single().Password = token;
        await s.Press("Connect Canvas");
    }

    private static async Task Connected(Stage s)
    {
        await Connect(s, FakeServices.CanvasToken);
        await Until(s, () => s.Says("Connected. 3 classes."), "connected");
        Scroll(s, "Canvas");
    }

    private static async Task ScrollDownTo(Stage s, string row)
    {
        s.All<Row>().Last(r => r.Title == row).BringIntoView();
        await Stage.Settle();
    }
}
