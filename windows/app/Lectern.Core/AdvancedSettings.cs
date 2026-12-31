using System.Globalization;

namespace Lectern.Core;

/// <summary>One value of the engine or the watchdog that somebody may want to tune. Options: one of these. Whole: a whole
/// number from Min to Max. A text when Max is 0 and there are no options.</summary>
public sealed record Knob(string Key, string Default, string Label, string Help, double Min = 0, double Max = 0, bool Whole = true,
    IReadOnlyList<string>? Options = null)
{
    public bool IsText => Options is null && Max == 0;

    /// <summary>"From 0 to 1." for the window.</summary>
    public string Limits => IsText || Options is not null ? "" : $"From {Say(Min)} to {Say(Max)}.";
    static string Say(double n) => n.ToString("0.##", CultureInfo.InvariantCulture);

    /// <summary>As the engine reads it: a comma is a decimal point where the user comes from.</summary>
    public string Clean(string typed) => IsText || Options is not null || Whole ? typed.Trim() : typed.Trim().Replace(',', '.');

    /// <summary>What is wrong with it, or null. Nothing typed is the default.</summary>
    public string? Problem(string typed)
    {
        var text = Clean(typed);
        if (text.Length == 0) return null;
        if (Options is not null) return Options.Contains(text) ? null : $"{Label}: one of {string.Join(", ", Options)}, please.";
        if (IsText) return text.Any(char.IsControl) ? $"{Label}: one line, please." : null;
        var style = Whole ? NumberStyles.None : NumberStyles.AllowDecimalPoint;
        if (!double.TryParse(text, style, CultureInfo.InvariantCulture, out var n) || !double.IsFinite(n)) return $"{Label}: a {(Whole ? "whole " : "")}number, please.";
        return n >= Min && n <= Max ? null : $"{Label}: from {Say(Min)} to {Say(Max)}, please.";
    }
}

/// <summary>The Mac's Advanced settings (app/advanced.swift), without what Windows' engine never reads: the choice of
/// speaker labels, FluidAudio's word match, and the Mac's own sentence embedding.</summary>
public static class AdvancedSettings
{
    public static readonly IReadOnlyList<(string Title, IReadOnlyList<Knob> Knobs)> Sections =
    [
        ("Transcription",
        [
            new("SETTLE_SECONDS", "60", "Wait for a file to finish (seconds)", "A file must be unchanged this long before it is transcribed, so a recording that is still being copied is left alone.", 0, 3600),
            new("SLIDE_TERMS", "0", "Slide words as hints", "1: the distinctive words of the matched slides are added to the accurate pass's hints.", Options: ["0", "1"]),
        ]),
        ("Sorting into classes",
        [
            new("CLASSIFY_MARGIN", "2.0", "Margin over the runner-up", "How clearly the best class must beat the next one before a recording is sorted by what was said.", 1, 100, Whole: false),
            new("CLASSIFY_MIN_SCORE", "0.8", "Least score", "The least a class must score at all before a recording is sorted into it.", 0, 100, Whole: false),
            new("CLASSIFY_BREADTH", "10", "Terms for a full score", "Different class terms that must be heard for a full score.", 1, 1000),
            new("TIMETABLE_WINDOW", "25", "Timetable window (minutes)", "Minutes either side of a start time that count as the same weekly slot.", 0, 720),
            new("TIMETABLE_MIN", "2", "Recordings to learn a slot", "Earlier recordings of a class needed in a weekly slot before the slot alone sorts a recording.", 1, 100),
        ]),
        ("Claude",
        [
            new("CLASSIFIER_MODEL", "haiku", "Sorting model", "The model Claude Code uses to sort. Settings, Privacy turns sorting on."),
            new("CLASSIFIER_MIN_CONFIDENCE", "0.7", "Least confidence", "Below this, Claude's answer counts as \"don't know\" and the recording stays unsorted.", 0, 1, Whole: false),
            new("CLASSIFIER_TIMEOUT", "90", "Sorting timeout (seconds)", "How long to wait for Claude before sorting with the timetable and word lists.", 5, 3600),
            new("NOTES_MODEL", "sonnet", "Notes model", "The model that writes study notes. Settings, Privacy turns notes on."),
            new("NOTES_PER_RUN", "4", "Notes per run", "How many lectures get notes in one run.", 0, 1000),
            new("NOTES_TIMEOUT", "420", "Notes timeout (seconds)", "How long one lecture's notes may take.", 30, 7200),
            new("CLAUDE_BIN", "", "Claude Code program", "Where claude.exe is. Empty: Lectern finds it."),
        ]),
        ("Watchdog",
        [
            new("STUCK_MINUTES", "120", "Stuck in the Inbox (minutes)", "How long a recording may wait in the Inbox before a notification.", 1, 100_000),
            new("STALE_MINUTES", "60", "Transcriber quiet (minutes)", "How long this PC may be awake without the draft pass finishing a run.", 15, 100_000),
            new("DRAFT_DAYS", "3", "Draft for too long (days)", "Days a lecture may stay a draft before a notification.", 1, 365),
            new("REPEAT_HOURS", "6", "Repeat after (hours)", "Hours between notifications about the same problem. About drafts: once a day.", 1, 720),
        ]),
    ];

    // The machine that does the accurate pass has rows of its own in Settings.
    public static readonly Knob Folder = new("ACCURATE_REMOTE_DIR", "meeting-asr", "Folder on the machine", "The folder under its home that holds venv and jobs.");
    public static readonly Knob Wait = new("ACCURATE_WAIT_MINUTES", "10", "Wait for results (minutes)", "How long one run keeps collecting what it sent before the next run takes over.", 0, 600);

    /// <summary>What may come back from the copy in settings.json: how the engine works, never what sends something off this PC.</summary>
    internal static readonly IReadOnlySet<string> Restorable =
        Sections.SelectMany(s => s.Knobs).Append(Folder).Append(Wait).Select(k => k.Key).ToHashSet();

    static readonly HashSet<string> Watchdog = ["STUCK_MINUTES", "STALE_MINUTES", "DRAFT_DAYS", "REPEAT_HOURS"];

    /// <summary>Whose file a name is in: the watchdog's, only the nightly agent's, or both passes'.</summary>
    internal static IReadOnlyList<string> FilesOf(string name, LecternPaths paths) =>
        Watchdog.Contains(name) ? [AgentFiles.Watchdog(paths)]
        : name.StartsWith("ACCURATE_", StringComparison.Ordinal) ? [AgentFiles.Nightly(paths)]
        : [AgentFiles.Draft(paths), AgentFiles.Nightly(paths)];
}
