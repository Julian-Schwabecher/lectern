using System.Windows.Controls;
using Lectern.App.Main;
using Lectern.App.Parts;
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
        new("health-many", async s =>
        {
            Job Wait(string name) => new(name, JobStage.Waiting, null, null) { Since = Clock.Now.AddMinutes(-12) };
            Job[] rest = [Wait("Limits and continuity"), Wait("The chain rule"), new("Torque.m4a", JobStage.Failed, null, "No sound in it.")];
            s.Fakes.Engine.Jobs = [Working(0.3, "Transcribing"), .. rest];
            s.Window.Go(PageKey.Activity);
            await Stage.Settle();
            Row Named(string title) => s.All<Row>().Single(r => r.IsVisible && r.Title == title);
            var (waits, broken) = (Named("The chain rule"), Named("Torque.m4a"));
            s.Fakes.Engine.Jobs = [Working(0, "Labeling speakers") with { Step = 2 }, .. rest.Take(2), rest[2] with { Detail = "The disk is full." }];
            await Stage.Settle();
            s.Check(s.Says("3 of 4") && Named("The chain rule") == waits && Named("Torque.m4a") == broken, "a step leaves the other rows alone");
            s.Check(s.Says("Moved to Failed: The disk is full."), "and they still say what is new");
            s.Fakes.Engine.Jobs = [Working(0, "Labeling speakers") with { Step = 2 }, rest[1], rest[2]];
            await Stage.Settle();
            s.Check(!s.Says("Limits and continuity") && s.Says("The chain rule") && s.Says("Torque.m4a"), "one that is done goes");
            s.Fakes.Recorder.Set(new(RecorderState.Recording, "Physics", TimeSpan.FromSeconds(61.2), 0.2, null));
            await Stage.Settle();
            s.Check(s.Says("01:01"), "the recording shows up");
            s.Fakes.Recorder.Set(s.Fakes.Recorder.Status with { Elapsed = TimeSpan.FromSeconds(62.1), Level = 0.4 });
            await Stage.Settle();
            s.Check(s.Says("01:02"), "its time goes on");
            s.Fakes.Recorder.Set(new(RecorderState.Idle, null, TimeSpan.Zero, 0, null));
            await Stage.Settle();
            s.Check(!s.Says("Live draft"), "and it goes at the end");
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
