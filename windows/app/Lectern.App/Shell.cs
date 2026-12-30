using Lectern.Core;

namespace Lectern.App;

/// <summary>The one place where the main window and the tray icon are made. Program makes one Shell, on the UI thread,
/// after the services are there. Everything on screen starts from here.</summary>
public sealed class Shell(Services services) : IDisposable
{
    MainWindow? _window;

    /// <summary>At the start, unless Windows started Lectern at sign-in, and when Lectern is started a second time.</summary>
    public void Show()
    {
        if (_window is null)
        {
            _window = new MainWindow { DataContext = services };
            _window.Closed += (_, _) => _window = null;
        }
        _window.Show();
        _window.Activate();
    }

    public void Dispose() => _window?.Close();
}
