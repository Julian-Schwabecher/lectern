// The words of the walkthrough "How Lectern works": five scenes that follow one lecture, MATH101 on Thursday at 14:00,
// as app/tour.swift has them. A scene only says what is true on this PC.
namespace Lectern.Core;

/// <summary>What the words depend on.</summary>
public sealed record TourFacts
{
    /// <summary>How far into a class the reminder comes.</summary>
    public int Minutes { get; init; } = (int)RecordReminder.DefaultAfter.TotalMinutes;
    /// <summary>Lectern has class times already.</summary>
    public bool HasClasses { get; init; }
    /// <summary>A timetable can also be a picture or a PDF, not only an .ics file.</summary>
    public bool Pictures { get; init; } = true;
    public bool Reminders { get; init; } = true;
    public bool OnlyOnPower { get; init; }
    /// <summary>An accurate model is chosen, so there is an overnight version.</summary>
    public bool Overnight { get; init; } = true;
    /// <summary>With another model than the draft's. The same one gets no more of the words right.</summary>
    public bool Better { get; init; } = true;
    public int NightStart { get; init; } = 1;
    public int NightEnd { get; init; } = 7;
    public bool Wake { get; init; }

    public static TourFacts From(Settings s, bool hasClasses) => new()
    {
        HasClasses = hasClasses, Reminders = s.Reminders, Minutes = s.ReminderMinutes, OnlyOnPower = s.OnlyOnPower,
        Overnight = s.AccurateModel is not ("" or "off"),
        // Without a choice the draft is the engine's default.
        Better = s.AccurateModel != (s.DraftModel == "" ? "cohere-nano" : s.DraftModel),
        NightStart = s.NightStart, NightEnd = s.NightEnd, Wake = s.WakeAtNight,
    };
}

/// <summary>`Picture` is what a screen reader says for the drawing.</summary>
public sealed record TourCopy(string Title, string Detail, string Picture);

public static class Tour
{
    public const int Schedule = 0, Record = 1, Draft = 2, Filed = 3, Overnight = 4, Count = 5;
    /// <summary>How long each scene plays, in seconds.</summary>
    public static readonly double[] Seconds = [6, 7, 2.9, 2.9, 3.5];
    /// <summary>The one moment that says the most, for when Windows' animation effects are off.</summary>
    public static readonly double[] Still = [0.33, 0.33, 1, 1, 1];

    public static TourCopy Of(int scene, TourFacts facts) => scene switch
    {
        Schedule => Timetable(facts),
        Record => new(
            "Click Lectern's icon to record",
            "Click Lectern's icon at the right end of the taskbar, then Record. Windows may hide it behind the ^ arrow; drag it out to keep it in view. "
                + "The Record button at the top of the window and Ctrl+R do the same. Try it once before your first class. "
                + "While you record, Lectern keeps the PC from falling asleep by itself. Closing the lid usually puts it to sleep, which stops and saves the recording. "
                + "Check that your instructor allows recording.",
            "Click Lectern's icon at the right end of the taskbar, then Record. A red dot and the time show that MATH101 is being recorded."),
        Draft => new(
            facts.OnlyOnPower ? "First a draft" : "A draft a few minutes after class",
            "After class, click Lectern's icon and choose Stop & save. Lectern writes out the lecture on this PC and marks who spoke. "
                + "No transcription service gets the audio. The draft is in Lectern, under Lectures."
                + (facts.OnlyOnPower ? " It waits until this PC is plugged in, because Only when plugged in is on in Settings." : ""),
            "A recording becomes a draft on this PC. Speaker 1 and Speaker 2 each have a line."),
        Filed => new(
            "Filed under its class",
            "With your timetable, Lectern knows which class is on. The lecture is named after it and goes into that class's folder. A recording it can't place stays unsorted.",
            "Thursday at 14:00 is MATH101 in the timetable, so the draft goes into the MATH101 folder."),
        _ => Night(facts),
    };

    private static TourCopy Timetable(TourFacts facts)
    {
        var into = facts.Minutes == 0 ? "when a class starts" : $"{facts.Minutes} minutes into a class";
        var asks = facts.Reminders
            ? $"If you are using this PC {into} and haven't started recording, Lectern asks."
            : $"With Remind me to record on in Settings, Lectern can also ask {into}.";
        var detail = facts.HasClasses
            ? (facts.Pictures ? "A screenshot or a PDF of your timetable, or its .ics file, gives Lectern your lectures." : "Lectern has your class times.")
                + $" {asks} Change them on the Schedule page."
            : (facts.Pictures
                ? "Add a screenshot or a PDF of your timetable, or its .ics file. Lectern finds your lectures."
                : "Add your timetable's .ics file, or type the times in on the Schedule page. Lectern then knows your lectures.")
                + $" {asks} You can also add it later, on the Schedule page.";
        var from = facts.Pictures ? "A timetable screenshot, PDF or .ics file" : "A timetable's .ics file";
        var picture = $"{from} becomes a week of classes. "
            + (!facts.Reminders ? "MATH101 is on Thursday at 14:00."
                : (facts.Minutes == 0 ? "When MATH101 starts" : $"{facts.Minutes} minutes into MATH101") + ", a Windows notification asks whether to record it.");
        return new("Add your timetable", detail, picture);
    }

    private static TourCopy Night(TourFacts facts)
    {
        const string unclear = " Where it can't make out a sentence, it keeps the draft's words and marks them [unclear].";
        var again = "listens to the recording again" + (facts.Better ? " and corrects the draft." : ".");
        if (!facts.Overnight) return new(
            "Overnight, if you turn it on",
            "At night, while this PC is awake and plugged in, Lectern can listen to the recording again and correct the draft." + unclear
                + " This is off now: choose a model for the Accurate version in Settings, under Transcription.",
            "Overnight, which is off now, the word dozen would be corrected to doesn't and one sentence marked unclear.");
        var title = facts.Better ? "A more accurate version overnight" : "A second look overnight";
        var detail = facts.NightStart == facts.NightEnd
            ? $"Lectern {again}{unclear} No night hours are set in Settings, so this happens only when you press Run now on Activity."
            : $"Between {facts.NightStart}:00 and {facts.NightEnd}:00, while this PC is awake and plugged in, Lectern {again}{unclear}"
                + (facts.Wake ? " It wakes this PC for that, if Windows allows it." : "");
        return new(title, detail, "At night, dozen is corrected to doesn't, and one sentence is marked unclear.");
    }
}
