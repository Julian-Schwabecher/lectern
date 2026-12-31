using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using Lectern.App.Main;
using Lectern.App.Pages;
using Lectern.Core;

namespace Lectern.App;

public static partial class UiTest
{
    private static IEnumerable<UiCase> TourCases =>
    [
        // Without class times, so with the button for them.
        new("tour-schedule", s => TourStill(s, Tour.Schedule, Tour.Still[Tour.Schedule]), Empty: true),
        new("tour-record", s => TourStill(s, Tour.Record, Tour.Still[Tour.Record])),
        new("tour-draft", s => TourStill(s, Tour.Draft, 1)),
        new("tour-filed", s => TourStill(s, Tour.Filed, 1)),
        new("tour-overnight", s => TourStill(s, Tour.Overnight, 1)),
        new("tour-record-running", s => TourStill(s, Tour.Record, 0.8)),
        new("tour-draft-mid", s => TourStill(s, Tour.Draft, 0.68)),
        new("tour-schedule-asks", s => TourStill(s, Tour.Schedule, 1)),
        new("tour-overnight-off", async s =>
        {
            s.Fakes.Settings.Set(x => x with { AccurateModel = "off" });
            await TourStill(s, Tour.Overnight, 1);
            s.Check(s.Says("This is off now"), "it says that there is no overnight version");
        }),
        new("tour-buttons", async s =>
        {
            s.Window.ShowTour();
            s.Window.ShowTour();
            await Stage.Settle();
            s.Check(s.All<TourPage>().Count() == 1, "one tour");
            s.Check(!s.All<NavigationPane>().Single().IsVisible, "the page underneath is hidden");
            s.Check(s.Says("Add your timetable") && !TourHas(s, "Back") && !TourHas(s, "Add your timetable…"), "class times are there: no button for them");
            for (var i = 1; i < Tour.Count; i++) await s.Press("Continue");
            s.Check(s.Says("overnight") && TourHas(s, "Done") && !TourHas(s, "Continue") && !TourHas(s, "Skip tour"), "the last scene");
            await s.Press("Back");
            s.Check(s.Says("Filed under its class"), "Back");
            await s.Press($"Step 2 of {Tour.Count}");
            s.Check(s.Says("Click Lectern's icon to record"), "a dot goes to its scene");
            await s.Press($"Step 5 of {Tour.Count}");
            await s.Press("Done");
            s.Check(!s.All<TourPage>().Any() && s.All<NavigationPane>().Single().IsVisible, "Done closes it");
            s.Window.ShowTour();
            await Stage.Settle();
            await s.Press("Skip tour");
            s.Check(!s.All<TourPage>().Any(), "Skip closes it");
            s.Window.ShowTour();
            await Stage.Settle();
            s.All<TourPage>().Single().RaiseEvent(new KeyEventArgs(Keyboard.PrimaryDevice, PresentationSource.FromVisual(s.Window)!, 0, Key.Escape) { RoutedEvent = UIElement.PreviewKeyDownEvent });
            await Stage.Settle();
            s.Check(!s.All<TourPage>().Any() && s.All<NavigationPane>().Single().IsVisible, "Esc closes it");
        }),
        new("tour-after-setup", async s =>
        {
            // The folder in use, so that no restart for another one follows.
            await FirstRun(s, folder: s.Fakes.Services.Paths.Meetings);
            s.Window.ShowTour();
            await Stage.Settle();
            s.Check(!s.All<TourPage>().Any(), "no tour over the setup");
            await ToStep(s, 5);
            await s.Press("Continue");
            await s.Press("Open Lectern");
            s.Check(!s.All<SetupPage>().Any() && s.All<TourPage>().Count() == 1, "the tour follows the first setup");
            s.Check(!s.All<NavigationPane>().Single().IsVisible, "the page underneath stays hidden");
            s.All<TourPage>().Single().Still(Tour.Schedule, Tour.Still[Tour.Schedule]);
            await Stage.Settle();
        }),
    ];

    private static async Task TourStill(Stage s, int scene, double progress)
    {
        s.Window.ShowTour();
        await Stage.Settle();
        s.All<TourPage>().Single().Still(scene, progress);
        await Stage.Settle();
        s.Check(s.All<TourStage>().Single().Scene == scene, "the scene");
    }

    private static bool TourHas(Stage s, string button) => s.All<System.Windows.Controls.Button>().Any(b => b.IsVisible && Stage.NameOf(b) == button);
}
