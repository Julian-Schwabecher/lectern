using System.Windows.Controls;
using Lectern.App.Shell;

namespace Lectern.App.Pages;

public sealed class SettingsPage : ContentControl
{
    public SettingsPage(IShell shell) => _ = shell;
}
