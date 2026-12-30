using Lectern.Windows;

namespace Lectern.App;

/// <summary>The start of Lectern.exe, with and without a window.</summary>
public static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
        string? After(string name) => Array.IndexOf(args, name) is >= 0 and var at && at + 1 < args.Length ? args[at + 1] : null;

        if (args.Contains("--uitest")) return UiTest.Run(After("--uitest") ?? ".");

        using var services = LecternServices.Create(After("--file-mic"));
        var app = new App();
        app.InitializeComponent();
        using var shell = new Shell(services.Services);
        // At sign-in only the tray icon comes, not the window.
        app.Startup += (_, _) => { if (!args.Contains("--background")) shell.Show(); };
        return app.Run();
    }
}
