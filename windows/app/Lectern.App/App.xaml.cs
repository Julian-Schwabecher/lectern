using System.Windows;
using System.Windows.Threading;
using Lectern.App.Shell;
using Lectern.Core;

namespace Lectern.App;

/// <summary>The app with a window. It stays in the notification area when the window closes, because a class can start
/// at any time; Quit in that menu ends it.</summary>
public partial class LecternApp : Application
{
    public MainWindow? Shell { get; private set; }
    private Tray? tray;

    /// <summary>Runs until Quit. <paramref name="hidden"/>: started at sign-in, so only the tray icon shows.</summary>
    public static int Run(Services services, IWindowExtras extras, bool hidden = false, Action<LecternApp>? ready = null)
    {
        var app = new LecternApp();
        app.InitializeComponent();
        Theme.Follow(app);
        app.Startup += (_, _) =>
        {
            app.Shell = new MainWindow(services, extras);
            app.tray = new Tray(app.Shell);
            if (!hidden || !services.Settings.Current.SetUp) app.Shell.Bring();
            ready?.Invoke(app);
        };
        // A page that fails must not take a running recording with it.
        app.DispatcherUnhandledException += (_, e) => e.Handled = app.Survive(e);
        app.Exit += (_, _) => app.tray?.Dispose();
        return app.Run();
    }

    private bool Survive(DispatcherUnhandledExceptionEventArgs e)
    {
        if (Shell is null) return false;
        Shell.Log(e.Exception);
        Shell.Say("Something went wrong in this window. A recording that is running goes on.", Tone.Warning);
        return true;
    }
}
