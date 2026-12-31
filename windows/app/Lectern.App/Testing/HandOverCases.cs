using System.IO;
using System.Windows.Controls;
using Lectern.App.Fakes;
using Lectern.App.Pages;
using Lectern.Core;

namespace Lectern.App;

public static partial class UiTest
{
    /// <summary>Calculus has a final lecture, a draft and, in the Inbox, a recording without a transcript.</summary>
    private static async Task<HandOverForm> HandingOver(Stage s, Lecture? only = null)
    {
        HandOverForm.Read = lecture =>
        {
            var body = string.Join("\n\n", Sample.Transcript(lecture).Turns.Select(t => $"**{t.Speaker}** [{Format.Time(t.Start)}]: {t.Text}"));
            return new(body, HandOver.Words(body));
        };
        var inbox = s.Fakes.Services.Paths.Inbox;
        Directory.CreateDirectory(inbox);
        var recording = Path.Combine(inbox, $"{Clock.Today.AddDays(-2):yyyy-MM-dd} 14.10 Calculus.m4a");
        File.WriteAllText(recording, "sound");
        File.WriteAllText(Path.ChangeExtension(recording, ".slot.json"), """{"class": "Calculus"}""");
        s.Window.ShowLectures("Calculus");
        await Stage.Settle();
        s.Window.HandOver("Calculus", only);
        for (var i = 0; i < 250 && (!s.Says(" picked") || s.Says("Reading the transcripts")); i++) await Task.Delay(20);
        await Stage.Settle();
        return s.All<HandOverForm>().Single();
    }

    private static IEnumerable<UiCase> HandOverCases =>
    [
        new("hand-over", async s =>
        {
            await HandingOver(s);
            s.Check(s.Says("3 of 4 picked"), "every lecture is ticked, the recording cannot be");
            s.Check(s.Says("1 recording has no transcript and is left out."), "it says what is left out");
            s.Check(s.Says("1 picked lecture is a draft"), "and that there is a draft");
            s.Check(s.Says("No transcript. Not transcribed yet."), "with the reason in the list");
        }),
        new("hand-over-one", async s =>
        {
            await HandingOver(s, s.Fakes.Library.Lectures.First(l => l.Title == "The squeeze theorem"));
            s.Check(s.Says("1 of 4 picked"), "only that one is ticked");
        }),
        new("hand-over-each", async s =>
        {
            await HandingOver(s);
            s.All<ComboBox>().First(b => Stage.NameOf(b) == "Make").SelectedIndex = 1;
            await Stage.Settle();
            s.Check(s.Says("3 text files"), "one file per lecture");
        }),
        new("hand-over-saved", async s =>
        {
            var folder = Directory.CreateTempSubdirectory("lectern-hand-over-").FullName;
            var pick = HandOverForm.Pick;
            HandOverForm.Pick = (_, name, _) => Path.Combine(folder, name);
            try
            {
                s.Window.State.HandOverNoted = true;
                await HandingOver(s);
                await s.Press("Save…");
                for (var i = 0; i < 250 && !s.Says("Saved: "); i++) await Task.Delay(20);
                var file = Directory.GetFiles(folder, "*.txt").Single();
                s.Check(File.ReadAllText(file).Contains("LECTURE 3 OF 3"), "the three lectures are in the file");
            }
            finally
            {
                HandOverForm.Pick = pick;
                HandOverForm.Read = HandOver.Text;
                Directory.Delete(folder, true);
            }
        }),
    ];
}
