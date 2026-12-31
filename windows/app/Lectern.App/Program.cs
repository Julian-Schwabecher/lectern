using Lectern.Core;
using Lectern.Windows;

namespace Lectern.App;

/// <summary>The start of Lectern.exe, with and without a window.</summary>
public static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
        bool Has(string name) => args.Contains(name);
        string? After(string name) => Array.IndexOf(args, name) is >= 0 and var at && at + 1 < args.Length && !args[at + 1].StartsWith("--") ? args[at + 1] : null;

        if (args is ["--terminal", .. var typed]) return Terminal.Run(typed);
        AppDomain.CurrentDomain.UnhandledException += (_, e) => Log.Write($"Lectern ended: {e.ExceptionObject}");
        if (Has("--uitest")) return UiTest.Run(After("--uitest") ?? ".");
        if (Has("--selftest-record")) return SelfTest.RecordUntilKilled(After("--file-mic")!);
        if (Has("--selftest")) return SelfTest.Run(After("--selftest"));
        if (Has("--quit")) return OneLectern.Quit(PathsOf.Support(), Has("--save"), TimeSpan.FromSeconds(85));
        if (Has("--agent")) return Agent(After("--agent") ?? "draft");
        return Window(After("--file-mic"), show: !Has("--background"), record: Has("--record"));
    }

    /// <summary>One pass of the engine, for Task Scheduler and after a recording.</summary>
    static int Agent(string which)
    {
        var paths = PathsOf.Resolve(SettingsStore.ChosenMeetings(PathsOf.Support()));
        Log.File = paths.LogFile();
        using var stop = new CancellationTokenSource();
        using var told = OneLectern.WhenAgentsStop(paths.Support, stop.Cancel);
        return AgentRun.Run(which, paths, new ChildProcesses(), stop.Token);
    }

    /// <summary>`--record` starts a recording at once, also in the Lectern that already runs.</summary>
    static int Window(string? fileMicrophone, bool show, bool record)
    {
        var support = PathsOf.Support();
        OneLectern? one = null;
        // The other one may just be ending. Then this one takes over.
        for (var tries = 0; tries < 20 && (one = OneLectern.Take(support)) is null; tries++)
            if (record ? OneLectern.Ask(support, "record", 500) == "recording" : !show || OneLectern.Ask(support, "show", 500) == "shown") return 0;
        if (one is null) return 1;
        Action? last = null;
        int code;
        using (one)
        {
            // Before anything has read the old settings.
            Log.File = PathsOf.Resolve(SettingsStore.ChosenMeetings(support)).LogFile();
            FactoryReset.Run(support);
            using var services = LecternServices.Create(new(fileMicrophone));
            var app = new App();
            app.InitializeComponent();
            // A mistake on a page must not end the recording behind it.
            app.DispatcherUnhandledException += (_, e) => { Log.Write($"window: {e.Exception}"); e.Handled = true; };
            using var shell = new Shell(services.Services);
            services.ShowWindow += () => app.Dispatcher.BeginInvoke(shell.Show);
            var terminal = new TerminalHost(services.Recorder, name => services.Services.Library.Classes.Contains(name) || services.Services.Schedule.Times.Any(t => t.Class == name));
            app.Startup += (_, _) =>
            {
                // At sign-in only the tray icon comes, not the window.
                if (show) shell.Show();
                if (record) _ = services.Recorder.StartAsync(new(null, null));
                one.Listen(asked =>
                {
                    if (asked == "show") { app.Dispatcher.BeginInvoke(shell.Show); return "shown"; }
                    if (asked == "record") { _ = services.Recorder.StartAsync(new(null, null)); return "recording"; }
                    if (asked.StartsWith("terminal ")) return terminal.Answer(asked["terminal ".Length..]);
                    if (asked == "quit" && services.Recorder.IsRecording) return "recording";
                    // Not for long: whoever asks waits a second, and a window that is stuck has nobody typing in it.
                    var typed = false;
                    try { app.Dispatcher.Invoke(() => typed = shell.Unsaved, System.Windows.Threading.DispatcherPriority.Send, default, TimeSpan.FromMilliseconds(600)); }
                    catch (TimeoutException) { }
                    if (typed) { app.Dispatcher.BeginInvoke(shell.Show); return "unsaved"; }
                    app.Dispatcher.BeginInvoke(() => app.Shutdown());   // the recording is saved on the way out
                    return "quitting";
                });
            };
            code = app.Run();
            last = services.AtTheEnd;
        }
        // Now nothing records any more, and another Lectern may run: an update's installer starts.
        if (last is null) return code;
        try { last(); }
        catch (Exception)
        {
            // It is in the log. Without an installer nobody else would start Lectern again.
            System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(Environment.ProcessPath!) { UseShellExecute = false })?.Dispose();
        }
        return code;
    }
}
