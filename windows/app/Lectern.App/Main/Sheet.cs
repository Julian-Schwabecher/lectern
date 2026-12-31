// A small page over the window with a title, a close button and buttons of its own. DialogHost's questions come on top.
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Main;

public sealed class SheetHost : Grid
{
    private IInputElement? before;
    private Func<Task<bool>>? may;
    private bool asking;
    public bool IsOpen => Children.Count > 0;

    public SheetHost()
    {
        Visibility = Visibility.Collapsed;
        Background = Theme.Brush(Theme.Rgb(0x66000000));
        KeyboardNavigation.SetTabNavigation(this, KeyboardNavigationMode.Cycle);
        KeyboardNavigation.SetControlTabNavigation(this, KeyboardNavigationMode.Cycle);
        KeyboardNavigation.SetDirectionalNavigation(this, KeyboardNavigationMode.Contained);
        // Not Preview: an open list or date takes Esc for itself first.
        KeyDown += (_, e) => { if (e.Key == Key.Escape && IsOpen) { e.Handled = true; _ = AskToClose(); } };
    }

    public void Show(string title, FrameworkElement form, double width, Func<Task<bool>>? mayClose)
    {
        if (!IsOpen) before = Keyboard.FocusedElement;
        Children.Clear();
        may = mayClose;
        var head = new Grid { ColumnDefinitions = { new(), new() { Width = GridLength.Auto } }, Margin = new(24, 16, 12, 8) };
        var name = Ui.Text(title, "LargeTitle");
        name.FontSize = 20;
        name.VerticalAlignment = VerticalAlignment.Center;
        head.Children.Add(name);
        head.Children.Add(Ui.IconButton(Icons.Close, "Close", () => _ = AskToClose()).At(1));
        var all = new Grid { RowDefinitions = { new() { Height = GridLength.Auto }, new() } };
        all.Children.Add(head);
        form.Margin = new(24, 0, 24, 20);
        all.Children.Add(form.At(0, 1));
        var box = new Border
        {
            Child = all, CornerRadius = new(8), BorderThickness = new(1), MaxWidth = width, Margin = new(24),
            VerticalAlignment = VerticalAlignment.Center,
        };
        box.SetResourceReference(Border.BackgroundProperty, "PaneSolidBrush");
        box.SetResourceReference(Border.BorderBrushProperty, "SurfaceStrokeColorDefaultBrush");
        AutomationProperties.SetName(box, title);
        Children.Add(box);
        Visibility = Visibility.Visible;
        Dispatcher.BeginInvoke(() => { if (Children.Contains(box) && !IsKeyboardFocusWithin) form.MoveFocus(new(FocusNavigationDirection.First)); }, DispatcherPriority.Input);
    }

    private async Task AskToClose()
    {
        if (asking) return;
        asking = true;
        try { if (may is null || await may()) Close(); }
        finally { asking = false; }
    }

    public void Close()
    {
        if (!IsOpen) return;
        Children.Clear();
        may = null;
        Visibility = Visibility.Collapsed;
        if (before is UIElement { IsVisible: true } back) back.Focus();
    }
}

public sealed partial class MainWindow
{
    private readonly SheetHost sheet = new();
    /// <summary>A question or a sheet is over the window, so keys and dropped files are not for the page under it.</summary>
    private bool Covered => dialogs.IsOpen || sheet.IsOpen;

    public void ShowSheet(string title, FrameworkElement form, double width = 640, Func<Task<bool>>? mayClose = null) => sheet.Show(title, form, width, mayClose);
    public void CloseSheet() => sheet.Close();
}
