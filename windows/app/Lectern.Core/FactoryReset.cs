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
        "google-calendar-tokens.json", "google-lectures.json", "google-oauth.keys.json", "google-classes.json",
        "account.json", "account-key.json", "account-session.json", "account-sync.json",
        "schedule-upload.json", "classes.json", "past-classes.json", "class-list.json",
        Path.Combine("agents", "meeting-transcriber.json"), Path.Combine("agents", "meeting-transcriber.nightly.json"),
        Path.Combine("agents", "meeting-transcriber.watchdog.json"), Path.Combine("agents", "tasks.json"),
    ];

    /// <summary>Who spoke when in each draft's sound, which the engine keeps for the accurate pass (SPEAKERS_KEPT in transcribe_meetings.py).</summary>
    static readonly string Speakers = Path.Combine("Caches", "meeting-transcriber-speakers");

    /// <summary>Whether that folder is a link or a junction. What it leads to is not Lectern's to empty.</summary>
    static bool SpeakersElsewhere(string support) =>
        new DirectoryInfo(Path.Combine(support, Speakers)) is { Exists: true } folder && folder.Attributes.HasFlag(FileAttributes.ReparsePoint);

    /// <summary>Its files, or none where the folder can't be read: everything else is reset all the same.</summary>
    static string[] SpeakersIn(string support)
    {
        var folder = Path.Combine(support, Speakers);
        try { return Directory.Exists(folder) && !SpeakersElsewhere(support) ? [.. Directory.GetFiles(folder).Select(f => Path.Combine(Speakers, Path.GetFileName(f)))] : []; }
        catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"factory reset: {Speakers} stays: {e.Message}"); return []; }
    }

    sealed record Work(Settings? After, string? Was = null, Dictionary<string, string>? Left = null);

    static string Ticket(string support) => Path.Combine(support, "factory-reset.json");

    /// <summary>The settings after a reset: the defaults, the folder as it is, and models that fit this PC.</summary>
    public static Settings After(Settings now, IEnumerable<ModelChoice> drafts, IEnumerable<ModelChoice> accurates) => new()
    {
        MeetingsFolder = now.MeetingsFolder, SetUp = now.SetUp,
        DraftModel = drafts.FirstOrDefault(m => m.FitsThisPc)?.Id ?? "",
        AccurateModel = accurates.FirstOrDefault(m => m.FitsThisPc)?.Id ?? "off",
    };

    public static void Order(string support, Settings after) => Files.WriteJson(Ticket(support), new Work(after));

    /// <summary>Changes with every writing of the file. "" without one.</summary>
    static string Print(string file) => new FileInfo(file) is { Exists: true } f ? $"{f.Length} {f.LastWriteTimeUtc.Ticks}" : "";

    /// <summary>
    /// For the start of Lectern, once it is the only one and before it reads anything. True when it did reset. What may go is
    /// written down first, each file as it is now. So whatever cannot be done today is tried again at the next start, and
    /// nothing that was made since then is ever taken for the old one.
    /// </summary>
    public static bool Run(string support)
    {
        var ticket = Ticket(support);
        if (!File.Exists(ticket)) return false;
        string At(string name) => Path.Combine(support, name);
        try
        {
            if (Files.ReadJson<Work>(ticket) is not { After: { } after } work)
            {
                // Without the settings to begin with the folder of the recordings would be lost, so nothing happens.
                Log.Write("factory reset: what to begin with could not be read, so nothing was reset");
                Files.Retry(() => File.Delete(ticket));
                return false;
            }
            if (work.Left is null)
            {
                work = work with
                {
                    Was = Print(At("settings.json")),
                    Left = Goes.Concat(SpeakersIn(support)).Select(name => (name, print: Print(At(name)))).Where(f => f.print != "").ToDictionary(f => f.name, f => f.print),
                };
                Files.WriteJson(ticket, work);
            }
            var left = work.Left!;
            var reset = Print(At("settings.json")) == work.Was;
            if (reset) Files.WriteJson(At("settings.json"), after);
            foreach (var (name, print) in left.ToList())
                try
                {
                    // The folder may have become a link since its files were written down.
                    if (!(Path.GetDirectoryName(name) == Speakers && SpeakersElsewhere(support)))
                        Files.Retry(() => { if (Print(At(name)) == print) File.Delete(At(name)); });
                    left.Remove(name);
                }
                catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"factory reset: {name} stays for now: {e.Message}"); }
            if (left.Count == 0) Files.Retry(() => File.Delete(ticket));
            return reset;
        }
        catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"factory reset: {e.Message}"); return false; }
    }
}
