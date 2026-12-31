// What the menu of the notification area warns about, and the page where each can be mended.
using Lectern.Core;

namespace Lectern.App.Main;

public sealed partial class Tray
{
    /// <summary>The most pressing first.</summary>
    internal static IEnumerable<(string Text, PageKey Page)> Problems(IShell shell)
    {
        var s = shell.S;
        var status = s.Recorder.Status;
        if (status is { State: RecorderState.Starting or RecorderState.Recording or RecorderState.Saving, Warning: { } warning })
            yield return (Short(warning), PageKey.Today);
        var unsaved = s.Recorder.Unsaved.Count(u => u.Problem is not null);
        if (unsaved > 0) yield return (unsaved == 1 ? "1 recording could not be saved" : $"{unsaved} recordings could not be saved", PageKey.Today);
        var failed = s.Engine.Jobs.Count(j => j.Stage == JobStage.Failed);
        if (failed > 0) yield return (failed == 1 ? "1 recording failed" : $"{failed} recordings failed", PageKey.Activity);
        if (s.Health?.Problems.Count > 0) yield return ("Lectern needs attention", PageKey.Activity);
        if (MicrophoneAccess.State == Microphone.Denied) yield return ("Windows blocks the microphone", PageKey.Settings);
        if (s.Engine.Download is { Running: false, Error: not null }) yield return ("A download failed", PageKey.Settings);
        if (s.Settings.ShortcutProblem is not null) yield return ("The shortcut to record does not work", PageKey.Settings);
        if (s.Updates?.Status.Problem is not null) yield return ("Lectern could not update", PageKey.Settings);
    }

    /// <summary>A menu as wide as a paragraph helps nobody.</summary>
    private static string Short(string text) => text.Length > 60 ? text[..59].TrimEnd() + "…" : text;
}
