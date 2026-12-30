using System.Windows;
using Lectern.Core;

namespace Lectern.App.Shell;

public enum PageKey { Today, Schedule, Activity, Lectures, Classes, Settings }

/// <summary>What a page may ask of the window it is in. All of it on the window's own thread.</summary>
public interface IShell
{
    Services S { get; }
    IWindowExtras Extras { get; }
    App.WindowState State { get; }
    WordLists Words { get; }

    void Go(PageKey page);
    /// <summary>All lectures, those of one class, or with "" the unsorted ones.</summary>
    void ShowLectures(string? cls);
    void OpenLecture(Lecture lecture, double? at = null);
    /// <summary>The first-run setup again.</summary>
    void ShowSetup();

    /// <summary>One line at the bottom of the window. It goes away by itself, unless it has an action or is bad news.</summary>
    void Say(string message, Tone tone = Tone.Info, string? action = null, Action? act = null);
    /// <summary>A question in the window. True: the first button.</summary>
    Task<bool> Ask(string title, string text, string yes, bool danger = false);
    /// <summary>One line of text, or null after Cancel. `problem` says what is wrong with it, or null.</summary>
    Task<string?> AskText(string title, string label, string value, string yes, Func<string, string?>? problem = null);
    /// <summary>A form in the window. `check` runs on the first button: a text is shown and keeps the form open.</summary>
    Task<bool> Show(string title, FrameworkElement form, string yes, Func<string?>? check = null, string no = "Cancel");

    /// <summary>Starts to record. No class: the one on now, or named after what is said.</summary>
    Task Record(string? cls = null, AudioSource? source = null);
    Task Stop();
    void Mark(MarkKind kind);
    /// <summary>Recordings, exports and timetables, dropped or picked. Asks for the class of a recording.</summary>
    Task Import(IReadOnlyList<string> files, string? cls = null);
    /// <summary>Windows' file dialog. Empty after Cancel.</summary>
    IReadOnlyList<string> PickFiles(string title, bool timetable, bool several = true);
    string? PickFolder(string title, string? start = null);
}
