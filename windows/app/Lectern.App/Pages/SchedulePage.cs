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
    public async Task<bool> MayLeave() => !Unsaved || await shell.Ask("Discard your changes?", "The class times you changed are not saved.", "Discard", true);
    public void Tick() { if (state.Draft is null) week.Fill(); }

    /// <summary>Reads a timetable and shows it for a check before anything is saved.</summary>
    public async Task Add(string file)
    {
        if (state.Draft is { Dirty: true } && !await shell.Ask("Discard your changes?", "The class times you changed are not saved.", "Discard", true)) return;
        var run = ++state.Run;
        var name = Path.GetFileName(file);
        (state.Draft, state.Failed, state.Reading) = (null, null, name);
        state.Show();
        try
        {
            // Off the window's thread, however the reader is made.
            var found = await Task.Run(() => shell.S.Schedule.ReadAsync(file));
            if (run != state.Run) return;
            if (found.Count == 0)
                state.Failed = ($"No class times were found in {name}", "Lectern reads .ics files, which most schools offer as a calendar download or export.");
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
        if (shell.PickFiles("Add timetable", true, false) is [var file, ..]) _ = Add(file);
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
