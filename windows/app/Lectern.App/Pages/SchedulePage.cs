// Schedule: the week, reading a timetable, and checking or changing the class times.
using System.IO;
using System.Runtime.CompilerServices;
using System.Windows.Controls;
using Lectern.App.Parts;
using Lectern.App.Main;
using Lectern.Core;

namespace Lectern.App.Pages;

/// <summary>What Schedule is in the middle of. It outlives the page: a new colour or theme makes every page again, and
/// times that are not saved yet must stay.</summary>
internal sealed class ScheduleState
{
    public ScheduleDraft? Draft;
    /// <summary>The Monday shown, or null for this week, also after midnight.</summary>
    public DateTime? Week;
    /// <summary>Counts the readings. Only the last one is shown.</summary>
    public int Run;
    public string? Reading;
    public (string Title, string Text)? Failed;
    /// <summary>The month and the day of the classes without a recording, once somebody chose one.</summary>
    public DateTime? MissedMonth, MissedDay;
    public Action Show = () => { };
}

public sealed class SchedulePage : ContentControl, ITicks, IKeepsChanges
{
    private static readonly ConditionalWeakTable<IShell, ScheduleState> states = [];
    private readonly IShell shell;
    private readonly ScheduleState state;
    private readonly ScheduleWeek week;

    public SchedulePage(IShell shell)
    {
        this.shell = shell;
        state = states.GetValue(shell, _ => new());
        state.Show = Show;
        Focusable = false;
        week = new(shell, state, PickTimetable, () => Edit());
        var s = shell.S;
        // The recorder speaks ten times a second; only a start or a stop changes the week.
        Action<RecorderStatus>? heard = null;
        var was = s.Recorder.Status.State;
        this.Live(
            a =>
            {
                heard = now => { if (now.State != was) { was = now.State; a(); } };
                s.Recorder.Changed += heard; s.Schedule.Changed += a; s.Library.Changed += a;
            },
            a => { s.Recorder.Changed -= heard; s.Schedule.Changed -= a; s.Library.Changed -= a; },
            Show);
    }

    public bool Unsaved => state.Draft is { Dirty: true };
    /// <summary>The class times are being checked or changed.</summary>
    public bool Editing => state.Draft is not null;
    public async Task<bool> MayLeave() => !Unsaved || await shell.Ask("Discard your changes?", "The class times you changed are not saved.", "Discard", true);
    public void Tick() { if (state.Draft is null) week.Fill(); }

    /// <summary>Scrolls to the classes without a recording, once the week is drawn.</summary>
    public void ShowMissed() => Dispatcher.BeginInvoke(week.ShowMissed, System.Windows.Threading.DispatcherPriority.Loaded);

    /// <summary>Reads a timetable and shows it for a check before anything is saved.</summary>
    public Task Add(string file) => Add(Path.GetFileName(file), () => shell.S.Schedule.ReadAsync(file));

    internal Task Add(CopiedTimetable copied) => Add(copied.Text is null ? "the pasted image" : "the pasted text", () => Read(shell, copied));

    internal static Task<IReadOnlyList<ClassTime>> Read(IShell shell, CopiedTimetable copied) => copied switch
    {
        { File: { } file } => shell.S.Schedule.ReadAsync(file),
        { Picture: { } picture } => shell.S.Schedule.ReadPictureAsync(picture),
        _ => shell.S.Schedule.ReadTextAsync(copied.Text ?? ""),
    };

    private async Task Add(string name, Func<Task<IReadOnlyList<ClassTime>>> read)
    {
        if (state.Draft is { Dirty: true } && !await shell.Ask("Discard your changes?", "The class times you changed are not saved.", "Discard", true)) return;
        var run = ++state.Run;
        (state.Draft, state.Failed, state.Reading) = (null, null, name);
        state.Show();
        try
        {
            // Off the window's thread, however the reader is made.
            var found = await Task.Run(read);
            if (run != state.Run) return;
            if (found.Count == 0)
                state.Failed = ($"No class times were found in {name}", "Lectern looks for a course code, such as MATH 101, or the name of a class, next to a start time.");
            else state.Draft = new(found, review: true);
        }
        catch (Exception e)
        {
            if (run != state.Run) return;
            state.Failed = ($"Lectern could not read {name}", e.Message);
        }
        state.Reading = null;
        state.Show();
    }

    private void PickTimetable()
    {
        if (!shell.FolderWaits() && shell.PickFiles("Add timetable", true, false) is [var file, ..]) _ = Add(file);
    }

    private void Edit()
    {
        state.Run++;
        (state.Reading, state.Failed, state.Draft) = (null, null, new(shell.S.Schedule.Times, review: false));
        Show();
    }

    private void Show()
    {
        if (state.Draft is not { } draft)
        {
            if (Content != week) Content = week;
            week.Fill();
        }
        else if ((Content as ScheduleEditor)?.Draft != draft) Content = new ScheduleEditor(shell, draft, Leave);
    }

    /// <summary>Back to the week. After a save it shows a week with classes in it.</summary>
    private void Leave(bool saved)
    {
        state.Draft = null;
        var monday = ScheduleWeek.Monday(Clock.Today);
        if (saved)   // a term that is still ahead: its first week
            state.Week = shell.S.Schedule.Between(monday, monday.AddDays(7)).Count == 0
                && shell.S.Schedule.Between(Clock.Now, Clock.Now.AddDays(200)).FirstOrDefault() is { } next ? ScheduleWeek.Monday(next.Start) : null;
        Show();
    }
}
