// Restarting for a factory reset, and what an update wants of the window.
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Main;

public sealed partial class MainWindow
{
    public async Task<bool> RestartAfter(Action first)
    {
        if (!MayRestart) { Say("Lectern is recording or saving. Try again when that is done.", Tone.Warning); return false; }
        if (!await MayQuit() || !MayRestart) return false;
        first();
        Restart.Now();
        return true;
    }

    /// <summary>Only the real app calls this: from here on an update may end Lectern when nothing is in the way.</summary>
    public void FollowUpdates()
    {
        if (S.Updates is not { } updates) return;
        updates.Window = byItself => Dispatcher.Invoke(() => InTheWay(byItself), System.Windows.Threading.DispatcherPriority.Send, default, TimeSpan.FromSeconds(2));
        updates.Leave = () => Dispatcher.Invoke(() =>
        {
            // Something can have begun since it was asked.
            if (InTheWay(false) is not null || !MayRestart) return false;
            Ending = true;
            Close();
            System.Windows.Application.Current.Shutdown();
            return true;
        });
        updates.Changed += () => Dispatcher.BeginInvoke(() => TellUpdate(updates.Status));
    }

    internal string? InTheWay(bool byItself) =>
        Unsaved ? "Something you typed is not saved yet. Save or discard it, then Lectern installs the update."
        : dialogs.IsOpen || setup is not null ? "Lectern installs the update when the question in its window is answered."
        : byItself && IsVisible && WindowState != System.Windows.WindowState.Minimized ? "Lectern installs the update when its window is closed."
        : null;

    private string? told;
    /// <summary>Once for each version. In Settings it stays.</summary>
    internal void TellUpdate(UpdateStatus now)
    {
        if (now.Phase != UpdatePhase.Offered || now.Version == told) return;
        told = now.Version;
        if (Current != PageKey.Settings || !IsVisible) Say($"Lectern {now.Version} is available.", Tone.Info, "Show", () => Go(PageKey.Settings));
    }
}
