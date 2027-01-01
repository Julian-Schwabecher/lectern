using System.Windows;
using Lectern.App.Main;
using Lectern.Core;

namespace Lectern.App;

/// <summary>The one place where the main window and the tray icon are made. Program makes one Shell, on the UI thread,
/// after the services are there. Everything on screen starts from here.</summary>
public sealed class Shell : IDisposable
{
    readonly MainWindow _window;
    readonly Tray _tray;

    public Shell(Services services)
    {
        var app = Application.Current;
        // Today asks for it a moment from now. The first answer takes a look at every recording, so it is under way by then.
        Task.Run(() => services.Schedule.Missed);
        Theme.Follow(app);
        AppIcon.Shortcuts = true;   // the real app: its shortcuts take the chosen colour
        _window = new MainWindow(services);
        _tray = new Tray(_window);
        _window.FollowUpdates();
        services.Account?.Begin(new AccountLooks(app.Dispatcher, _window.State));
        // Program writes it to the log and keeps the recording going. Whoever sits in front of it should know too.
        app.DispatcherUnhandledException += (_, _) => _window.Say("Something went wrong in this window. A recording that is running goes on.", Tone.Warning);
    }

    /// <summary>At the start, unless Windows started Lectern at sign-in, and when Lectern is started a second time.
    /// A closed window is only hidden, so it comes back as it was.</summary>
    public void Show() => _window.Bring();

    /// <summary>Whether something typed in the window is not saved. On the UI thread.</summary>
    public bool Unsaved => _window.Unsaved;

    public void Dispose()
    {
        _tray.Dispose();
        _window.Leave();
    }
}
