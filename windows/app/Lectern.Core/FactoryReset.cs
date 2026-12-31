namespace Lectern.Core;

/// <summary>
/// Settings → Factory reset… puts Lectern's choices back to how it comes. The window writes down the settings to begin with
/// and starts Lectern again; the next start does the work before anything has read the old files. So nothing that is still
/// running can write them back, and a power cut in the middle only means that it is done again.
/// </summary>
public static class FactoryReset
{
    /// <summary>What the question says before anything is reset.</summary>
    public const string Question = "Settings, models, naming, the notification area, class colours and Advanced settings go back to their defaults. "
        + "Your timetable, Canvas, cloud keys, and Lectern's Google Calendar sign-in are forgotten. "
        + "Recordings, transcripts, word lists, downloaded models, and the recordings folder stay. Lectern starts again afterwards.";

    /// <summary>What goes, by name, in the support folder. The names are the Mac's where both have the file. A folder that is
    /// not in this list stays, first of all Recording: what is in there was never saved.</summary>
    public static readonly string[] Goes =
    [
        "window.json", "updates.json", "asked.json", "Lectern.ico",
        "models.json", "naming.json", "cloud-clients.json", "cloud-keys.json", "canvas.json", "canvas-token", "canvas-token.json",
        "google-calendar-tokens.json", "google-lectures.json", "google-oauth.keys.json",
        "schedule-upload.json", "classes.json", "past-classes.json", "class-list.json",
        Path.Combine("agents", "meeting-transcriber.json"), Path.Combine("agents", "meeting-transcriber.nightly.json"),
        Path.Combine("agents", "meeting-transcriber.watchdog.json"), Path.Combine("agents", "tasks.json"),
    ];

    static string Ticket(string support) => Path.Combine(support, "factory-reset.json");

    /// <summary>The settings after a reset: the defaults, the folder as it is, and models that fit this PC.</summary>
    public static Settings After(Settings now, IEnumerable<ModelChoice> drafts, IEnumerable<ModelChoice> accurates) => new()
    {
        MeetingsFolder = now.MeetingsFolder, SetUp = now.SetUp,
        DraftModel = drafts.FirstOrDefault(m => m.FitsThisPc)?.Id ?? "",
        AccurateModel = accurates.FirstOrDefault(m => m.FitsThisPc)?.Id ?? "off",
    };

    public static void Order(string support, Settings after) => Files.WriteJson(Ticket(support), after);

    /// <summary>For the start of Lectern, once it is the only one and before it reads anything. True when it did reset.</summary>
    public static bool Run(string support)
    {
        var ticket = Ticket(support);
        if (!File.Exists(ticket)) return false;
        if (Files.ReadJson<Settings>(ticket) is not { } after)
        {
            // Without the settings to begin with the folder of the recordings would be lost, so nothing happens.
            Log.Write("factory reset: what to begin with could not be read, so nothing was reset");
            try { File.Delete(ticket); } catch (Exception e) when (Files.IsBusy(e)) { }
            return false;
        }
        var all = true;
        foreach (var name in Goes)
            try { Files.Retry(() => { if (File.Exists(Path.Combine(support, name))) File.Delete(Path.Combine(support, name)); }); }
            catch (Exception e) when (Files.IsBusy(e)) { all = false; Log.Write($"factory reset: {name} stays: {e.Message}"); }
        try
        {
            Files.Retry(() => File.Delete(Path.Combine(support, "settings.json")));
            Files.WriteJson(Path.Combine(support, "settings.json"), after);
            // Last. A file that somebody held is tried again at the next start.
            if (all) Files.Retry(() => File.Delete(ticket));
        }
        catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"factory reset: {e.Message}"); }
        return true;
    }
}
