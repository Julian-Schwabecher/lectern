// The walkthrough "How Lectern works", over the whole window as the setup is: one picture, what it shows, and the way
// through. It plays after the first setup and again from Settings.
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Shapes;
using System.Windows.Threading;
using Lectern.App.Main;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed class TourPage : ContentControl
{
    private readonly TourFacts facts;
    private readonly TourStage stage = new() { HorizontalAlignment = HorizontalAlignment.Center, Margin = new(24, 16, 24, 0), ToolTip = "Click to play it again." };
    private readonly TextBlock title = Ui.Text("", "LargeTitle"), detail = Ui.Text("", "Body", "TextFillColorSecondaryBrush");
    private readonly Button add, skip, back, next;
    private readonly Button[] dots = new Button[Tour.Count];
    private readonly ScrollViewer scroll = new() { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false };
    private readonly List<(UIElement Element, Visibility Was)> under = [];
    private int scene;

    public event Action? Done;

    public TourPage(IShell shell)
    {
        facts = TourFacts.From(shell.S.Settings.Current, shell.S.Schedule.Times.Count > 0);
        stage.Facts = facts;
        Focusable = false;
        KeyboardNavigation.SetTabNavigation(this, KeyboardNavigationMode.Cycle);
        KeyboardNavigation.SetControlTabNavigation(this, KeyboardNavigationMode.Cycle);
        KeyboardNavigation.SetDirectionalNavigation(this, KeyboardNavigationMode.Contained);

        // A real timetable right from the first picture. Not where there are class times already.
        add = Ui.Button("Add your timetable…", () =>
        {
            Finish();
            if (shell.PickFiles("Add your timetable", timetable: true, several: false) is { Count: > 0 } files) _ = shell.Import(files);
        });
        add.HorizontalAlignment = HorizontalAlignment.Left;
        add.Margin = new(0, 16, 0, 0);
        title.Margin = new(0, 0, 0, 8);
        AutomationProperties.SetLiveSetting(title, AutomationLiveSetting.Polite);
        AutomationProperties.SetLiveSetting(stage, AutomationLiveSetting.Polite);
        scroll.Content = new StackPanel { MaxWidth = 608, Margin = new(24, 16, 24, 16), Children = { title, detail, add } };

        skip = Ui.Button("Skip tour", Finish, "SubtleButton");
        back = Ui.Button("Back", () => Go(scene - 1));
        next = Ui.Button("Continue", () => { if (scene == Tour.Count - 1) Finish(); else Go(scene + 1); }, "AccentButtonStyle");
        next.IsDefault = true;
        back.MinWidth = next.MinWidth = 96;
        var row = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        for (var i = 0; i < Tour.Count; i++)
        {
            var at = i;
            var dot = Ui.IconButton("", $"Step {i + 1} of {Tour.Count}", () => Go(at));
            dot.ToolTip = null;
            dot.Width = 24;
            dot.Content = new Rectangle { Height = 6, RadiusX = 3, RadiusY = 3 };
            row.Children.Add(dots[i] = dot);
        }
        var buttons = Ui.Across(8, skip, back, next);
        buttons.HorizontalAlignment = HorizontalAlignment.Right;
        var foot = new Grid { MaxWidth = 608, Margin = new(24, 12, 24, 16), ColumnDefinitions = { new(), new() { Width = GridLength.Auto } } };
        foot.Children.Add(row);
        foot.Children.Add(buttons.At(1));

        var all = new Grid { RowDefinitions = { new() { Height = GridLength.Auto }, new(), new() { Height = GridLength.Auto }, new() { Height = GridLength.Auto } } };
        all.Children.Add(stage);
        all.Children.Add(scroll.At(0, 1));
        all.Children.Add(Ui.Line().At(0, 2));
        all.Children.Add(foot.At(0, 3));
        stage.MaxWidth = 608;
        // In a small window the picture gives way to the words.
        SizeChanged += (_, e) => stage.MaxHeight = Math.Max(120, e.NewSize.Height * 0.48);
        // The window's own colour can be see-through (Mica), so a solid one goes under it, as in the setup.
        var colour = new Border { Child = all };
        colour.SetResourceReference(Border.BackgroundProperty, "WindowBackBrush");
        var solid = new Border { Child = colour };
        solid.SetResourceReference(Border.BackgroundProperty, "PaneSolidBrush");
        Content = solid;

        // Before the focused button would move the focus with the arrows.
        PreviewKeyDown += (_, e) =>
        {
            if (e.Key is Key.Left or Key.Right) Go(scene + (e.Key == Key.Left ? -1 : 1));
            else if (e.Key == Key.Escape) Finish();
            else return;
            e.Handled = true;
        };
        Loaded += (_, _) =>
        {
            Cover();
            Dispatcher.BeginInvoke(DispatcherPriority.Input, () => next.Focus());
        };
        Unloaded += (_, _) =>
        {
            foreach (var (element, was) in under) element.Visibility = was;
            under.Clear();
        };
        Go(0);
    }

    internal void Finish() => Done?.Invoke();

    /// <summary>A scene that holds still, for the tests' pictures.</summary>
    internal void Still(int to, double progress)
    {
        Go(to);
        stage.Seek(to, progress);
    }

    /// <summary>What is under this page is hidden, so neither Tab nor a screen reader reaches it.</summary>
    private void Cover()
    {
        if (under.Count > 0 || Parent is not Panel panel) return;
        foreach (UIElement element in panel.Children)
        {
            if (element == this) break;
            under.Add((element, element.Visibility));
            element.Visibility = Visibility.Hidden;
        }
    }

    /// <summary>The first and the last scene stop there: what comes next is a choice, not a page turn.</summary>
    private void Go(int to)
    {
        if (to < 0 || to >= Tour.Count) return;
        scene = to;
        var copy = Tour.Of(to, facts);
        title.Text = copy.Title;
        detail.Text = copy.Detail;
        AutomationProperties.SetName(stage, copy.Picture);
        add.Visibility = to == Tour.Schedule && !facts.HasClasses ? Visibility.Visible : Visibility.Collapsed;
        var last = to == Tour.Count - 1;
        skip.Visibility = last ? Visibility.Collapsed : Visibility.Visible;
        back.Visibility = to == 0 ? Visibility.Collapsed : Visibility.Visible;
        next.Content = last ? "Done" : "Continue";
        for (var i = 0; i < dots.Length; i++)
        {
            var dot = (Rectangle)dots[i].Content;
            dot.Width = i == to ? 18 : 6;
            dot.SetResourceReference(Shape.FillProperty, i == to ? "TextFillColorPrimaryBrush" : "TextFillColorTertiaryBrush");
            AutomationProperties.SetItemStatus(dots[i], i == to ? "Current" : "");
        }
        // The focus must not be left on a button that has gone.
        if (IsLoaded && Keyboard.FocusedElement is Button { IsVisible: false }) next.Focus();
        scroll.ScrollToTop();
        stage.Play(to);
        foreach (var said in new FrameworkElement[] { title, stage })
            UIElementAutomationPeer.CreatePeerForElement(said)?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
    }
}
