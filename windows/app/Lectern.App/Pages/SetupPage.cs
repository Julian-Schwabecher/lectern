// First-run setup, over the whole window, and the same again from Settings. Nothing is saved until the last of the five
// questions is answered; then the models download while the window says it can record already.
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using Lectern.App.Parts;
using Lectern.App.Main;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed partial class SetupPage : ContentControl
{
    private const int Questions = 5, Closing = Questions;
    private readonly IShell shell;
    private readonly bool first;
    private readonly ScrollViewer scroll = new() { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false };
    private readonly TextBlock count = Ui.Text("", "Quiet");
    private readonly Button notNow, back, next;
    private readonly List<(UIElement Element, Visibility Was)> under = [];
    private FrameworkElement? start;   // what has the focus when a step opens
    private Action? again;             // what the step reads again when the window comes back
    private Window? window;
    private int step;

    public event Action? Done;

    public SetupPage(IShell shell, bool first)
    {
        (this.shell, this.first) = (shell, first);
        Focusable = false;
        KeyboardNavigation.SetTabNavigation(this, KeyboardNavigationMode.Cycle);
        KeyboardNavigation.SetControlTabNavigation(this, KeyboardNavigationMode.Cycle);
        KeyboardNavigation.SetDirectionalNavigation(this, KeyboardNavigationMode.Contained);
        Choose();

        notNow = Ui.Button("Not now", Finish, "SubtleButton");
        back = Ui.Button("Back", () => Go(step - 1));
        next = Ui.Button("Continue", Forward, "AccentButtonStyle");
        next.IsDefault = true;
        back.MinWidth = next.MinWidth = 96;
        count.VerticalAlignment = VerticalAlignment.Center;
        var buttons = Ui.Across(8, notNow, back, next);
        buttons.HorizontalAlignment = HorizontalAlignment.Right;
        var foot = new Grid { MaxWidth = 608, Margin = new(24, 12, 24, 16), ColumnDefinitions = { new(), new() { Width = GridLength.Auto } } };
        foot.Children.Add(count);
        foot.Children.Add(buttons.At(1));

        var all = new Grid { RowDefinitions = { new(), new() { Height = GridLength.Auto }, new() { Height = GridLength.Auto } } };
        all.Children.Add(scroll);
        all.Children.Add(Ui.Line().At(0, 1));
        all.Children.Add(foot.At(0, 2));
        // The window's own colour can be see-through (Mica), so a solid one goes under it: the page below must not show.
        var colour = new Border { Child = all };
        colour.SetResourceReference(Border.BackgroundProperty, "WindowBackBrush");
        var solid = new Border { Child = colour };
        solid.SetResourceReference(Border.BackgroundProperty, "PaneSolidBrush");
        Content = solid;

        KeyDown += (_, e) =>
        {
            if (e.Key != Key.Escape || (first && step != Closing)) return;
            e.Handled = true;
            if (step == Closing) _ = Leave(); else Finish();
        };
        Loaded += (_, _) =>
        {
            Cover();
            window = Window.GetWindow(this);
            if (window is not null) window.Activated += OnActivated;
            FocusStart();
        };
        Unloaded += (_, _) =>
        {
            foreach (var (element, was) in under) element.Visibility = was;
            under.Clear();
            if (window is not null) window.Activated -= OnActivated;
        };
        this.Live(a => shell.S.Engine.Changed += a, a => shell.S.Engine.Changed -= a, () =>
        {
            if (step <= 2 && !(drafts.SequenceEqual(shell.S.Engine.DraftModels()) && accurates.SequenceEqual(shell.S.Engine.AccurateModels())))
            {
                ChooseModels();
                if (step == 2) Go(2);
            }
            FillClosing();
        });
        Go(0);
    }

    internal void Finish() => Done?.Invoke();

    private void OnActivated(object? sender, EventArgs e) => again?.Invoke();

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

    private void FocusStart() => Dispatcher.BeginInvoke(DispatcherPriority.Input, () => start?.Focus());

    private void Go(int to)
    {
        step = to;
        again = null;
        start = next;
        scroll.Content = to switch { 0 => Welcome(), 1 => Folder(), 2 => Models(), 3 => Starting(), 4 => ClassTimes(), _ => Ready() };
        scroll.ScrollToTop();
        count.Text = to == Closing ? "" : $"Step {to + 1} of {Questions}";
        notNow.Visibility = to == Closing ? Visibility.Collapsed : Visibility.Visible;
        back.Visibility = to is 0 or Closing ? Visibility.Collapsed : Visibility.Visible;
        next.Content = to == Closing ? first ? "Open Lectern" : "Done" : to == Closing - 1 && !first ? "Save" : "Continue";
        next.IsEnabled = to != 1 || folderFine;
        if (to == Closing) FillClosing();
        if (IsLoaded) FocusStart();
    }

    private void Forward()
    {
        if (step == Closing) _ = Leave();
        else if (step == Closing - 1) Save();
        else Go(step + 1);
    }

    private void Save()
    {
        var now = shell.S.Settings.Current;
        try
        {
            shell.S.Settings.Save(now with
            {
                MeetingsFolder = folder, DraftModel = draft, AccurateModel = accurate,
                WakeAtNight = accurate != "off" && wake, RunAtSignIn = atSignIn, SetUp = true,
                ClassTimes = classTimes, Reminders = Asks(now),
            });
        }
        catch (Exception e)
        {
            failure.Text = e.Message;
            failure.Visibility = Visibility.Visible;
            failure.Announce();
            failure.BringIntoView();
            return;
        }
        Go(Closing);
        _ = Download(pressed: false);   // nobody has said yes to gigabytes over a phone
    }
}
