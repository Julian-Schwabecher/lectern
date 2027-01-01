using System.Windows;
using System.Windows.Controls;
using Lectern.App.Main;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App;

// A recording while the window is not seen: no work for it then, all of it right when it comes back, and warnings in time.
public static partial class UiTest
{
    private static IEnumerable<UiCase> RecordingCases =>
    [
        new("today-recording-closed", s => Unseen(s, s.Window.Hide, s.Window.Show)),
        new("today-recording-minimized", s => Unseen(s, () => s.Window.WindowState = System.Windows.WindowState.Minimized, () => s.Window.WindowState = System.Windows.WindowState.Normal)),
        new("tray-recorder", async s =>
        {
            using var tray = new Tray(s.Window);
            void Is(RecorderState state, string? warning, string what) => s.Check(tray.Shows == (state, warning), what);
            await Hear(s, RecorderState.Starting, 0);
            await Hear(s, RecorderState.Recording, 1);
            Is(RecorderState.Recording, null, "it records");
            await Hear(s, RecorderState.Recording, 2, "Is it muted?");
            Is(RecorderState.Recording, "Is it muted?", "the warning");
            await Hear(s, RecorderState.Recording, 3);
            Is(RecorderState.Recording, null, "the warning is over");
            await Hear(s, RecorderState.Recording, 4, "Is it muted?");
            Is(RecorderState.Recording, "Is it muted?", "the same warning again");
            await Hear(s, RecorderState.Saving, 4);
            await Hear(s, RecorderState.Idle, 0);
            Is(RecorderState.Idle, null, "it is over");
        }),
    ];

    /// <summary>From another thread, as the recorder does it.</summary>
    private static async Task Hear(Stage s, RecorderState state, double seconds, string? warning = null, double level = 0.5)
    {
        await Task.Run(() => s.Fakes.Recorder.Set(new(state, "Physics", TimeSpan.FromSeconds(seconds), level, warning)));
        await Stage.Settle();
    }

    private static async Task Unseen(Stage s, Action leave, Action back)
    {
        var card = s.All<RecordingCard>().First();
        string Clock() => Tree(card).OfType<TextBlock>().First(t => Stage.NameOf(t) == "Recorded so far").Text;
        Notice Warning() => Tree(card).OfType<Notice>().First();
        await Hear(s, RecorderState.Recording, 10);
        s.Check(Clock() == "00:10", "the time");
        leave();
        await Stage.Settle();
        for (var i = 11; i < 15; i++) await Hear(s, RecorderState.Recording, i);
        s.Check(Clock() == "00:10", "no work while nobody sees it");
        await Hear(s, RecorderState.Recording, 15, "Is it muted?");
        s.Check(Warning().Text == "Is it muted?" && System.Windows.Automation.AutomationProperties.GetName(Warning()) == "Is it muted?", "the warning is announced at once");
        for (var i = 1; i <= 100; i++) { var level = i / 200.0; await Task.Run(() => s.Fakes.Recorder.Set(new(RecorderState.Recording, "Physics", TimeSpan.FromSeconds(100 + i), level, null))); }
        s.Fakes.Recorder.Marks.Add(new(150, "This matters"));
        back();
        s.Check(Clock() == "03:20", "the time is right at once, not with the next second");
        s.Check(Warning().Visibility == Visibility.Collapsed, "the warning is over");
        s.Check(Tree(card).OfType<TextBlock>().Any(t => t.Text.Contains("This matters") && t.Text.StartsWith("02:30")), "the mark");
        var levels = Tree(card).OfType<LevelMeter>().First().Levels;
        s.Check(levels.Count == LevelMeter.Bars && levels.SequenceEqual(Enumerable.Range(53, 48).Select(i => i / 200.0)), "the last seconds of sound: " + string.Join(" ", levels));
        await Stage.Settle();
        await Hear(s, RecorderState.Recording, 201);
        s.Check(Clock() == "03:21", "it goes on");
    }
}
