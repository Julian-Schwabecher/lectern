// Settings, Lectern account. The section itself is AccountSection, which shows and goes by itself.
namespace Lectern.App.Pages;

public sealed partial class SettingsPage
{
    partial void Account()
    {
        if (shell.S.Account is { } account) column.Children.Add(new AccountSection(shell, account));
    }
}
