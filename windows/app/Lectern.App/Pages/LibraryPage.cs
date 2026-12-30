using System.Windows.Controls;
using System.Windows.Input;
using Lectern.App.Parts;
using Lectern.App.Shell;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed class LibraryPage : ContentControl
{
    public string? Class { get; private set; }
    public LibraryPage(IShell shell) => _ = shell;
    public void Show(string? cls) => Class = cls;
    public void Open(Lecture lecture, double? at) { }
    public void Search(string query) { }
    public bool Find() => false;
    public bool OnKey(KeyEventArgs e) => false;
    public void Recolour() { }
}

public static class LectureRow
{
    public static Border Badge(LectureState state)
    {
        var (text, back, front) = state switch
        {
            LectureState.Draft => ("Draft", "SystemFillColorCautionBackgroundBrush", "SystemFillColorCautionBrush"),
            LectureState.Failed => ("Failed", "SystemFillColorCriticalBackgroundBrush", "SystemFillColorCriticalBrush"),
            _ => ("Final", "SystemFillColorSuccessBackgroundBrush", "SystemFillColorSuccessBrush"),
        };
        var badge = new Border { Child = Ui.Text(text, "Quiet", front) };
        badge.SetResourceReference(System.Windows.FrameworkElement.StyleProperty, "Badge");
        badge.SetResourceReference(Border.BackgroundProperty, back);
        return badge;
    }
}
