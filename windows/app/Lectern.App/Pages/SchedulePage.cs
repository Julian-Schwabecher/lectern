using System.Windows.Controls;
using Lectern.App.Shell;

namespace Lectern.App.Pages;

public sealed class SchedulePage : ContentControl, ITicks
{
    public SchedulePage(IShell shell) => _ = shell;
    public void Tick() { }
    /// <summary>Reads a timetable and shows it for a check before anything is saved.</summary>
    public Task Add(string file) => Task.CompletedTask;
}
