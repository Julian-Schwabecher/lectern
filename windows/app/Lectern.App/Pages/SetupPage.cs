using System.Windows.Controls;
using Lectern.App.Shell;

namespace Lectern.App.Pages;

/// <summary>First-run setup, over the whole window, and the same again from Settings.</summary>
public sealed class SetupPage : ContentControl
{
    public event Action? Done;
    public SetupPage(IShell shell, bool first) => (_, _) = (shell, first);
    internal void Finish() => Done?.Invoke();
}
