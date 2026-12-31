using System.Windows.Controls;
using Lectern.App.Main;
using Lectern.Core;

namespace Lectern.App;

public static partial class UiTest
{
    private static IEnumerable<UiCase> HealthCases =>
    [
        new("health-today", async s =>
        {
            Trouble(s);
            await Stage.Settle();
            s.Check(s.Says("Needs attention") && s.Says("fast drafts"), "today says what is wrong");
            await s.Press("Activity");
            s.Check(s.Says("Needs attention"), "so does Activity");
            await s.Press("Open log");
            s.Check(s.Says("There is no log yet"), "its button opens the log");
        }),
        new("health-gone", async s =>
        {
            Trouble(s);
            await Stage.Settle();
            s.Fakes.Health.Problems = [];
            await Stage.Settle();
            s.Check(!s.Says("Needs attention"), "the card goes when all is well");
        }),
        new("health-steps", async s =>
        {
            s.Fakes.Engine.AccurateRan = Clock.Now.AddDays(-2);
            s.Fakes.Engine.Jobs =
            [
                Working(0.3, "Transcribing"),
                new("Limits and continuity", JobStage.Waiting, null, null) { Since = Clock.Now.AddMinutes(-12) },
                new("The squeeze theorem", JobStage.Accurate, null, "Waits for the accurate pass") { Since = Clock.Now.AddHours(-3) },
            ];
            s.Window.Go(PageKey.Activity);
            await Stage.Settle();
            s.Check(s.Says("2 of 4") && s.Says("Started 3 min ago") && s.Says("Labeling speakers"), "the steps of the pass");
            s.Check(s.Says("Arrived 12 min ago") && s.Says("Draft written 3 h ago") && s.Says("2 days ago"), "since when");
            var bar = s.All<ProgressBar>().Single(b => b.IsVisible);
            s.Fakes.Engine.Jobs = [Working(0.8, "Transcribing"), .. s.Fakes.Engine.Jobs.Skip(1)];
            await Stage.Settle();
            s.Check(s.All<ProgressBar>().Single(b => b.IsVisible) == bar && bar.Value == 0.8, "progress changes in place");
        }),
        new("health-metered", async s =>
        {
            s.Fakes.Engine.Jobs = [];
            s.Fakes.Engine.Download = new(false, null, 0.4, "Waits for a network that is not metered.") { Trouble = DownloadTrouble.Metered };
            s.Window.Go(PageKey.Activity);
            await Stage.Settle();
            await s.Press("Download now");
            s.Check(s.Fakes.Engine.Done.Contains("download"), "the engine downloads");
            s.Fakes.Engine.Download = new(true, "Downloading Cohere Nano", 0.5, null) { Left = "about 3 minutes left" };
            await Stage.Settle();
            s.Check(s.Says("about 3 minutes left"), "how long is left");
        }),
    ];

    private static Job Working(double progress, string what) => new("Rolling without slipping", JobStage.Draft, progress, what)
    {
        StepNames = "Preparing audio\nTranscribing\nLabeling speakers\nWriting the transcript", Step = 1, Since = Clock.Now.AddMinutes(-3),
    };

    private static void Trouble(Stage s) => s.Fakes.Health.Problems =
    [
        "The task for the draft pass is missing or turned off in Task Scheduler. Quit Lectern from its icon by the clock and open it again.",
        "2 lectures are still fast drafts after 3 days: the accurate pass needs this PC awake between 1:00 and 7:00. If it had that, the log says what went wrong.",
    ];
}
