using System.Globalization;
using System.Text.Json.Nodes;

namespace Lectern.Core;

/// <summary>The Mac's watchdog.sh: says when recordings get stuck. Look() is its --dry-run, Check() the check every 30
/// minutes. What the two can't read from files is passed in: the clock, since when the PC is awake, and the power.</summary>
public sealed class Watchdog(LecternPaths paths, Func<Settings> settings, IScheduledTasks tasks, Func<DateTimeOffset> clock,
    Func<DateTimeOffset> awakeSince, Func<bool> onBattery) : IHealth
{
    const int HungHours = 6;
    static readonly TimeSpan AskTasksEvery = TimeSpan.FromMinutes(15);

    readonly Lock _gate = new();
    /// <summary>pass -> when it last got somewhere, and how many checks have found it there.</summary>
    readonly Dictionary<string, (string Moved, int Still)> _at = [];
    readonly Dictionary<string, (bool? Works, DateTimeOffset Asked)> _tasks = [];
    DateTimeOffset _battery = DateTimeOffset.MinValue;   // when the draft task was last held back by the battery

    public IReadOnlyList<string> Problems { get; private set; } = [];
    public event Action? Changed;

    string StateFile => Path.Combine(paths.Caches(), "meeting-transcriber-watchdog.state");

    /// <summary>What is wrong right now. No notification, nothing kept.</summary>
    public void Look()
    {
        bool changed;
        lock (_gate)
        {
            Load();
            changed = Publish(Find(check: false));
        }
        if (changed) Changed?.Invoke();
    }

    /// <summary>One check. A problem must turn up on two in a row before it is due, then again at most every
    /// REPEAT_HOURS (a day for drafts). Returns the sentences that are due.</summary>
    public IReadOnlyList<string> Check()
    {
        var due = new List<string>();
        bool changed;
        lock (_gate)
        {
            if (!settings().SetUp) changed = Publish([]);
            else
            {
                var seen = Load();
                var found = Find(check: true);
                var now = clock().ToUnixTimeSeconds();
                var repeat = Threshold("REPEAT_HOURS", 6) * 3600;
                var kept = new Dictionary<string, (long First, long Last)>();
                foreach (var (key, text) in found)
                {
                    if (!seen.TryGetValue(key, out var had))
                    {
                        kept[key] = (now, 0);
                        Log.Write($"watchdog: seen, will notify if still there next check: {text}");
                        continue;
                    }
                    // That the transcriber is not installed is said once, and not again while it lasts.
                    var every = key == "engine" ? double.MaxValue : key == "drafts" ? 86400 : repeat;
                    if (had.Last == 0 || now - had.Last >= every)
                    {
                        due.Add(text);
                        had.Last = now;
                    }
                    kept[key] = had;
                }
                foreach (var key in seen.Keys.Where(k => !kept.ContainsKey(k))) Log.Write($"watchdog: cleared: {key}");
                Save(kept);
                if (due.Count > 0) Log.Write($"watchdog: notify: {string.Join(" ", due)}");
                changed = Publish(found);
            }
        }
        if (changed) Changed?.Invoke();
        return due;
    }

    bool Publish(List<(string Key, string Text)> found)
    {
        string[] texts = [.. found.Select(f => f.Text)];
        if (texts.SequenceEqual(Problems)) return false;
        Problems = texts;
        return true;
    }

    /// <summary>Fills `_at` from the state, and returns the problems seen so far.</summary>
    Dictionary<string, (long First, long Last)> Load()
    {
        var seen = new Dictionary<string, (long, long)>();
        _at.Clear();
        foreach (var line in Lines(StateFile))
        {
            var part = line.Split('\t');
            if (part.Length != 3) continue;
            if (part[0].StartsWith("at:")) _at[part[0][3..]] = (part[1], int.TryParse(part[2], out var n) ? n : 0);
            else if (long.TryParse(part[1], out var first) && long.TryParse(part[2], out var last)) seen[part[0]] = (first, last);
        }
        return seen;
    }

    void Save(Dictionary<string, (long First, long Last)> seen)
    {
        var lines = seen.Select(p => $"{p.Key}\t{p.Value.First}\t{p.Value.Last}")
            .Concat(_at.Select(p => $"at:{p.Key}\t{p.Value.Moved}\t{p.Value.Still}"));
        try { Files.WriteWhole(StateFile, string.Concat(lines.Select(l => l + "\n"))); }
        catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"watchdog: its state could not be written: {e.Message}"); }
    }

    // MARK: the rules

    List<(string Key, string Text)> Find(bool check)
    {
        var set = settings();
        if (!set.SetUp) return [];
        if (!File.Exists(paths.Python()) || !File.Exists(paths.Script()))
            return [("engine", "Lectern's transcriber is not installed, so nothing is transcribed. Install Lectern again.")];

        var found = new Dictionary<string, string>();
        var now = clock();
        var caches = paths.Caches();
        var fastRuns = Engine.Held(Path.Combine(caches, Engine.DraftLock));

        // 1. The scheduled tasks: there, and their last run ended well.
        var told = false;
        foreach (var (name, task, what) in new[] { ("draft", "Draft", "draft pass"), ("nightly", "Nightly", "accurate pass") })
        {
            if (Works(task, now, check) == false)
            {
                found[$"agent:{name}"] = $"The task for the {what} is missing or turned off in Task Scheduler."
                    + (told ? "" : " Quit Lectern from its icon by the clock and open it again.");
                told = true;
            }
            else if (Run(name) is { } run && Number(run, "ended") is > 0 && Number(run, "code") is { } code && code != 0)
                found[$"agent:{name}"] = $"The {what} failed (exit {code}). The log says why.";
        }

        // 2. The draft pass rewrites the status file after every run. Judge that only once the PC could run it for
        // longer than STALE_MINUTES: not right after a wake, nor on battery when drafts wait for power.
        var statusFile = Path.Combine(caches, "meeting-transcriber.status");
        var written = Modified(statusFile);
        var limit = Threshold("STALE_MINUTES", 60) * 60;
        if (set.OnlyOnPower && onBattery()) _battery = now;
        var since = awakeSince() > _battery ? awakeSince() : _battery;
        var seconds = now.ToUnixTimeSeconds();
        if (!fastRuns && (now - since).TotalSeconds > limit && seconds - written > limit)
        {
            if (written > 0) found["stale"] = $"The transcriber hasn't finished a run since {When(written)}.";
            // On a new PC the first run is still to come.
            else if (Modified(AgentFiles.Draft(paths)) is > 0 and var installed && seconds - installed > limit)
                found["stale"] = "The transcriber has never finished a run.";
        }

        // A pass at work is not late. But each of its steps is written down, and one that stands still for HungHours
        // won't end. The hours are counted in checks, two an hour while the PC is awake.
        var awake = (now - awakeSince()).TotalSeconds > 1500;
        var moved = Math.Max(written, Modified(Path.Combine(caches, "meeting-transcriber.job")));
        if (!fastRuns) Forget("fast", check);
        else if (Hung("fast", $"{moved}/{Began(Engine.DraftLock)}", awake, check))
            found["hung:fast"] = "The transcriber is stuck: it has done nothing "
                + (moved > 0 ? $"since {When(moved)}" : $"for {HungHours} hours") + ". Restart this PC to end that run.";

        var nightRuns = Engine.Held(Path.Combine(caches, Engine.NightLock));
        moved = Modified(Path.Combine(caches, "meeting-transcriber-nightly.job"));
        if (moved > 0 && nightRuns)
        {
            if (Hung("nightly", $"{moved}/", awake, check))
                found["hung:nightly"] = $"The accurate pass is stuck: it has done nothing since {When(moved)}. Restart this PC to end that run.";
        }
        else
        {
            Forget("nightly", check);
            // Between two lectures for a day.
            if (nightRuns && Began(Engine.NightLock) is > 0 and var began && seconds - began > 86400)
                found["hung:nightly"] = "The accurate pass is stuck: it has been running for more than a day. Restart this PC to end that run.";
        }

        // 3. and 4. From the status file: recordings the last run left in the Inbox that had already waited
        // STUCK_MINUTES by then, and drafts the accurate pass hasn't replaced in DRAFT_DAYS.
        int stuck = 0, oldDrafts = 0;
        long oldest = 0;
        var patience = Threshold("STUCK_MINUTES", 120) * 60;
        var draftDays = Threshold("DRAFT_DAYS", 3);
        string accurate = "", client = "";
        if (written > 0)
            foreach (var line in Lines(statusFile))
            {
                var part = line.Split(' ', 3);
                var rest = part.Length > 2 ? part[2] : "";
                var time = part.Length > 1 && long.TryParse(part[1], out var t) ? t : 0;
                switch (part[0])
                {
                    case "overnight":   // above the recordings. After a day and STUCK_MINUTES a whole night has gone by.
                        patience += 86400;
                        break;
                    case "inbox" when time > 0 && written - time > patience:
                        stuck++;
                        if (oldest == 0 || time < oldest) oldest = time;
                        break;
                    case "draft" when time > 0 && double.TryParse(rest.Split(' ')[0], CultureInfo.InvariantCulture, out var sound)
                        && sound >= 120 && seconds - time > draftDays * 86400:
                        oldDrafts++;
                        break;
                    case "accurate":
                        accurate = part.Length > 1 ? part[1] : "";
                        if (accurate == "on") client = rest;
                        break;
                    case "blocked":
                        found["blocked"] = line["blocked".Length..].Trim();
                        break;
                }
            }
        if (stuck > 0)
            found["inbox"] = $"{(stuck == 1 ? "1 recording has" : $"{stuck} recordings have")} waited in the Inbox since {When(oldest)}.";
        if (accurate == "off") oldDrafts = 0;
        if (oldDrafts > 0)
        {
            var days = draftDays.ToString(CultureInfo.InvariantCulture);
            var host = AgentFiles.Read(AgentFiles.Nightly(paths))?.GetValueOrDefault("ACCURATE_HOST") ?? "";
            var note = client.Length > 0 ? $"{client} has not done the accurate pass. Press Run now on the Activity page to see why."
                : host.Length > 0 ? $"{host} has not done the accurate pass. The log says why."
                : accurate == "waits" ? "the overnight model is not on this PC yet. Open Lectern to see why."
                : set.NightStart == set.NightEnd ? "the accurate pass runs only when you press Run now on the Activity page."
                : $"the accurate pass needs this PC awake{(set.OnlyOnPower ? " and on power" : "")} between {set.NightStart}:00 and {set.NightEnd}:00. If it had that, the log says what went wrong.";
            found["drafts"] = (oldDrafts == 1 ? "1 lecture is still a fast draft" : $"{oldDrafts} lectures are still fast drafts") + $" after {days} days: {note}";
        }

        // Causes first.
        return [.. found.OrderBy(p => p.Key switch { "stale" => 1, "inbox" => 2, "drafts" => 3, _ => 0 })
            .ThenBy(p => p.Key, StringComparer.Ordinal).Select(p => (p.Key, p.Value))];
    }

    bool Hung(string pass, string moved, bool awake, bool check)
    {
        var still = _at.TryGetValue(pass, out var at) && at.Moved == moved ? at.Still : 0;
        if (check) _at[pass] = (moved, still += awake ? 1 : 0);
        return still > HungHours * 2;
    }

    void Forget(string pass, bool check)
    {
        if (check) _at.Remove(pass);
    }

    bool? Works(string task, DateTimeOffset now, bool fresh)
    {
        if (!fresh && _tasks.TryGetValue(task, out var had) && now - had.Asked < AskTasksEvery) return had.Works;
        var works = tasks.Works(task);
        _tasks[task] = (works, now);
        return works;
    }

    /// <summary>When the run that has this lock took it, by its own word. A run that finds the lock taken writes nothing.</summary>
    long Began(string gate) =>
        long.TryParse(string.Concat(Lines(Path.Combine(paths.Caches(), Path.ChangeExtension(gate, ".began")))), NumberStyles.None, CultureInfo.InvariantCulture, out var at) ? at : 0;

    JsonObject? Run(string which) => Files.ReadObject(Path.Combine(paths.Caches(), $"agent-{which}.json"));

    static long? Number(JsonObject? of, string name) =>
        of?[name] is JsonValue value && value.TryGetValue<long>(out var number) ? number : null;

    /// <summary>From agents\meeting-transcriber.watchdog.json, or the default.</summary>
    double Threshold(string name, double otherwise) =>
        AgentFiles.Read(AgentFiles.Watchdog(paths))?.GetValueOrDefault(name) is { } text
            && double.TryParse(text, NumberStyles.AllowDecimalPoint, CultureInfo.InvariantCulture, out var value)
            && double.IsFinite(value) ? value : otherwise;

    /// <summary>Epoch seconds, or 0 when it is not there.</summary>
    static long Modified(string file) =>
        new FileInfo(file) is { Exists: true } info ? new DateTimeOffset(info.LastWriteTimeUtc).ToUnixTimeSeconds() : 0;

    static string When(long seconds) =>
        DateTimeOffset.FromUnixTimeSeconds(seconds).ToLocalTime().ToString("MMM dd HH:mm", CultureInfo.InvariantCulture);

    static string[] Lines(string file)
    {
        try { return Files.ReadText(file).Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries); }
        catch (Exception e) when (Files.IsBusy(e)) { return []; }
    }
}
