// A row of a class without a recording takes one that is dropped on it.
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using Lectern.App.Main;
using Lectern.Core;

namespace Lectern.App.Parts;

public static class ClassDrop
{
    private static readonly DependencyProperty TakesProperty = DependencyProperty.RegisterAttached("Takes", typeof(bool), typeof(ClassDrop), new(false));

    public static Border On(FrameworkElement row, Session session, IShell shell)
    {
        var box = new Border { Child = row, Background = Brushes.Transparent, AllowDrop = true };
        box.SetValue(TakesProperty, true);
        void Mark(bool over)
        {
            if (over) box.SetResourceReference(Border.BackgroundProperty, "SubtleFillColorSecondaryBrush");
            else box.Background = Brushes.Transparent;
        }
        box.DragEnter += (_, e) => Mark(File(e) is not null);
        box.DragLeave += (_, _) => Mark(false);
        // Only one file, and a recording: anything else is for the window.
        box.Drop += (_, e) =>
        {
            Mark(false);
            if (File(e) is not { } file) return;
            e.Handled = true;
            // The program the file comes from waits until this returns.
            box.Dispatcher.BeginInvoke(() => _ = shell.AddRecording(session, file));
        };
        return box;
    }

    private static string? File(DragEventArgs e) => e.Data.GetData(DataFormats.FileDrop) is string[] { Length: 1 } files && !Schedule.CanRead(files[0]) && !Directory.Exists(files[0]) ? files[0] : null;

    public static bool AnyIn(DependencyObject top)
    {
        if (top is Border { IsVisible: true } && (bool)top.GetValue(TakesProperty)) return true;
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(top); i++)
            if (AnyIn(VisualTreeHelper.GetChild(top, i))) return true;
        return false;
    }
}
