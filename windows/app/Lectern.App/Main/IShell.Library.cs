using System.Windows;
using Lectern.Core;

namespace Lectern.App.Main;

public partial interface IShell
{
    /// <summary>Something with its own buttons over the window, such as Hand over lectures. Questions can come on top of it.
    /// `mayClose` is asked before its close button or Esc closes it.</summary>
    void ShowSheet(string title, FrameworkElement form, double width = 640, Func<Task<bool>>? mayClose = null);
    void CloseSheet();
    /// <summary>Lectures of a class in one text file for a study tool. `only`: the lecture that is ticked.</summary>
    void HandOver(string? cls = null, Lecture? only = null);
    /// <summary>What another app's files and folders hold, to look at before it is imported.</summary>
    void ShowImport(IReadOnlyList<string> paths, string? cls = null);
}
