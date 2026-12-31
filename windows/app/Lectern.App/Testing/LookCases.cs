using System.Windows;
using System.Windows.Controls;
using Lectern.App.Main;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App;

public static partial class UiTest
{
    private static IEnumerable<UiCase> LookCases =>
    [
        new("settings-tray", async s =>
        {
            await Settings(s, "Notification area");
            s.Check(s.Says("Red dot while recording") && s.Says("Elapsed time while recording"), "both switches");
        }),
        new("settings-icon", async s =>
        {
            await Settings(s, "App icon");
            var graphite = s.All<RadioButton>().Single(b => Stage.NameOf(b) == "Graphite icon");
            graphite.IsChecked = true;
            await Stage.Settle();
            s.Check(s.Fakes.Settings.Current.IconColour == "graphite", "the colour is saved");
            s.Check(s.All<RadioButton>().Count(b => b.IsChecked == true) == 1, "one ring");
        }),
        new("tray-menu-editor", async s =>
        {
            await Settings(s, "Notification area");
            await s.Press("Arrange menu…");
            await s.Press("Move Record sound from an app up");
            s.Check(TrayMenu.Shown(s.Fakes.Settings.Current.TrayItems, false)[0] == TrayMenu.SystemAudio, "it moved up");
            await s.Press("Remove One-off recording");
            s.Check(!TrayMenu.Members(s.Fakes.Settings.Current.TrayItems).Contains(TrayMenu.OneOff), "it is off the menu");
        }),
        new("tray-menu", async s =>
        {
            var shown = new StackPanel { Margin = new(24) };
            List<string> Menu(string title, bool recording)
            {
                var items = Tray.Items(s.Window, recording).ToList();
                s.Check(items.FirstOrDefault() is not Separator && items.LastOrDefault() is not Separator, "no line at the ends");
                s.Check(!items.Zip(items.Skip(1)).Any(p => p is (Separator, Separator)), "never two lines");
                var words = items.Select(i => i is MenuItem m ? ((string)m.Header).Replace("__", "_") : "—").ToList();
                shown.Children.Add(Ui.Text(title, "SectionTitle"));
                shown.Children.Add(Ui.Text(string.Join("\n", words)));
                return words;
            }

            var idle = Menu("Idle", false);
            s.Check(idle.Contains("Record") && idle[^1] == "Quit", "the usual menu");
            s.Fakes.Settings.Set(x => x with { SetUp = false });
            s.Check(Menu("Setup unfinished", false)[0] == "Finish setting up Lectern…", "setup comes first");

            s.Fakes.Settings.Set(x => x with { SetUp = true });
            s.Fakes.Engine.Download = new(false, null, 0, "No connection.");
            s.Fakes.Settings.ShortcutProblem = "Another app has these keys.";
            Recording(s);
            await Stage.Settle();
            var recording = Menu("Recording with problems", true);
            s.Check(recording[0] == "Recording Programming, 42:17" && recording.Contains("Stop & save"), "the time, then stop");
            s.Check(recording.Count(w => w.StartsWith("⚠")) is >= 3 and <= 4, "a warning for each problem, at most four");

            var cover = new ScrollViewer { Content = shown, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
            cover.SetResourceReference(Control.BackgroundProperty, "PaneBrush");
            Grid.SetColumnSpan(cover, 2);
            ((Grid)s.Window.Content).Children.Add(cover);
        }),
    ];

    /// <summary>Settings, scrolled so that this section is at the top.</summary>
    private static async Task Settings(Stage s, string section)
    {
        s.Window.Go(PageKey.Settings);
        await Stage.Settle();
        var head = s.All<TextBlock>().First(t => t.Text == section);
        for (DependencyObject? up = head; up is not null; up = System.Windows.Media.VisualTreeHelper.GetParent(up))
            if (up is ScrollViewer scroll)
            {
                scroll.ScrollToVerticalOffset(scroll.VerticalOffset + head.TransformToAncestor(scroll).Transform(new()).Y - 8);
                break;
            }
        await Stage.Settle();
    }
}
