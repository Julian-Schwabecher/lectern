using System.Diagnostics;
using System.Windows;

namespace Lectern.App;

/// <summary>Ends Lectern and starts it again. Only one may run, so the new one starts when this process has let go of
/// everything.</summary>
public static class Restart
{
    public static Action? Instead { get; set; }

    public static void Now()
    {
        if (Instead is { } instead) { instead(); return; }
        if (Environment.ProcessPath is not { } exe) return;
        AppDomain.CurrentDomain.ProcessExit += (_, _) => Process.Start(new ProcessStartInfo(exe) { UseShellExecute = false })?.Dispose();
        Application.Current.Shutdown();
    }
}
