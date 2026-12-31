using System.IO;
using System.Windows.Controls;
using Lectern.App.Main;
using Lectern.App.Pages;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App;

public static partial class UiTest
{
    private const string SampleNotes = "## New\n\n- Recordings start faster, see [the guide](https://lecternrecord.app/guide/)\n- <b>Bold</b> words stay plain, and [this](http://example.com) is no link\n\nThank you for trying it.";

    private static IEnumerable<UiCase> AppCases =>
    [
        new("settings-sound", async s =>
        {
            s.Check(!new Settings().SoftenTyping, "nothing listens for keys by itself");
            await ToSettings(s);
            Scroll(s, "Sound");
            s.Check(s.Says("72%") && s.Says("Standard is enough for a lecture"), "the level and the quality");
            s.All<Slider>().Single(x => Stage.NameOf(x) == "Input volume").Value = 40;
            s.Check(s.Fakes.Recorder.InputVolume == 0.4, "the level is set");
            Switch(s, "Soften my typing").IsChecked = true;
            await Stage.Settle();
            s.Check(s.Fakes.Settings.Current.SoftenTyping && s.Says("never which"), "it is on, and says what is noted");
        }),
        new("settings-sound-no-level", async s =>
        {
            s.Fakes.Recorder.InputVolume = null;
            await ToSettings(s);
            Scroll(s, "Sound");
            s.Check(!s.All<Slider>().Single(x => Stage.NameOf(x) == "Input volume").IsEnabled, "a microphone without a level");
        }),
        new("settings-updates", async s =>
        {
            await ToSettings(s);
            Scroll(s, "Updates");
            s.Check(s.Says("Last checked today 09:05"), "when it asked last");
            await s.Press("Check for updates");
            s.Check(s.Fakes.Updates.Done.Contains("check"), "it asks");
        }),
        new("settings-update-offered", async s =>
        {
            await ToSettings(s);
            Scroll(s, "Updates");
            s.Fakes.Updates.Status = new(UpdatePhase.Offered, "0.2.0", SampleNotes, 171_000_000);
            await Stage.Settle();
            s.Check(s.Says("Lectern 0.2.0 is available") && s.Says("171 MB"), "what there is");
            await s.Press("Install");
            s.Check(s.Fakes.Updates.Done.Contains("install"), "it installs");
            s.Fakes.Updates.Status = new(UpdatePhase.Waiting, "0.2.0", SampleNotes, 171_000_000, 1, InTheWay: "Lectern installs the update when the recording is saved.");
            await Stage.Settle();
            s.Check(s.Says("when the recording is saved"), "it says what it waits for");
        }),
        new("settings-update-downloading", async s =>
        {
            await ToSettings(s);
            Scroll(s, "Updates");
            s.Fakes.Updates.Status = new(UpdatePhase.Downloading, "0.2.0", SampleNotes, 171_000_000, 0.37);
            await Stage.Settle();
            s.Check(s.Says("37% of 171 MB"), "how far it is");
        }),
        new("settings-update-notes", async s =>
        {
            await ToSettings(s);
            s.Fakes.Updates.Status = new(UpdatePhase.Offered, "0.2.0", SampleNotes, 171_000_000);
            await Stage.Settle();
            await s.Press("What's new");
            s.Check(s.Says("Bold words stay plain, and this is no link") && !s.Says("<b>"), "no HTML");
            var links = s.All<TextBlock>().SelectMany(t => t.Inlines.OfType<System.Windows.Documents.Hyperlink>()).ToList();
            s.Check(links.Count == 1, "one link, the one with https");
        }),
        new("update-in-the-way", async s =>
        {
            s.Check(s.Window.InTheWay(false) is null && s.Window.InTheWay(true) is not null, "by itself only when the window is closed");
            s.Window.TellUpdate(new(UpdatePhase.Offered, "0.2.0"));
            await Stage.Settle();
            s.Check(s.Says("Lectern 0.2.0 is available."), "the window says so once");
            _ = s.Window.AskText("Rename lecture", "Title", "The squeeze theorem", "Rename");
            await Stage.Settle();
            s.Check(s.Window.InTheWay(false) is not null, "not while someone types");
        }),
        new("settings-reset", async s =>
        {
            await ToSettings(s);
            Scroll(s, "Reset");
            var asked = false;
            Restart.Instead = () => asked = true;
            var ticket = Path.Combine(s.Fakes.Services.Paths.Support, "factory-reset.json");
            await s.Press("Factory reset…");
            s.Check(s.Says("Recordings, transcripts, word lists, downloaded models, and the recordings folder stay."), "what stays");
            await s.Press("Cancel");
            s.Check(!asked && !File.Exists(ticket), "Cancel resets nothing");
            await s.Press("Factory reset…");
            await s.Press("Reset");
            s.Check(asked && File.Exists(ticket), "it is written down, and Lectern starts again");
            Recording(s);
            await Stage.Settle();
            s.Check(!s.All<Button>().Single(b => Stage.NameOf(b) == "Factory reset…").IsEnabled, "not during a recording");
        }),
        new("settings-about", async s =>
        {
            await ToSettings(s);
            Scroll(s, "About");
            var opened = "";
            var before = Open.Instead;
            Open.Instead = link => opened = link;
            try
            {
                await s.Press("Report a problem");
                s.Check(opened == "https://github.com/Julian-Schwabecher/lectern/issues/new?template=problem-windows.yml&version=0.1.0&windows=Windows%2011%2025H2%20%2826200.1%29&pc=Made-up%20chip%2C%2016%20GB", opened);
                await s.Press("Suggest something");
                s.Check(opened.EndsWith("?template=idea.yml&version=0.1.0"), opened);
            }
            finally { Open.Instead = before; }
        }),
        new("reader-softened", async s =>
        {
            s.Window.S.Settings.Save(s.Window.S.Settings.Current with { PlaySoftened = true });
            var lecture = s.Fakes.Library.Lectures.First(l => l.AudioPath is not null);
            s.Window.OpenLecture(lecture);
            await Stage.Settle();
            var reader = s.All<Reader>().Single();
            reader.PretendCopy = @"C:\Sample\Support\Softened\copy.m4a";
            reader.Seek(600);
            reader.Toggle();
            s.Check((reader.Player as FakePlayer)?.File == reader.PretendCopy, "the copy plays");
            reader.SwitchCopy();
            s.Check((reader.Player as FakePlayer) is { Playing: true, Position: 600 } now && now.File == lecture.AudioPath, "the original goes on from there");
            reader.Toggle();
        }),
    ];
}
