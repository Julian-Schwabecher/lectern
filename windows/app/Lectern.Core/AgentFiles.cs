using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Lectern.Core;

/// <summary>What the engine reads of Settings: one file for each agent, as the Mac's launch agents have them, and the
/// choice of models. Names in a file that Lectern does not manage stay, such as ACCURATE_HOST.</summary>
public static class AgentFiles
{
    public static string Draft(LecternPaths paths) => Path.Combine(paths.Agents(), "meeting-transcriber.json");
    public static string Nightly(LecternPaths paths) => Path.Combine(paths.Agents(), "meeting-transcriber.nightly.json");
    /// <summary>The watchdog's thresholds, in the same shape. It is only read.</summary>
    public static string Watchdog(LecternPaths paths) => Path.Combine(paths.Agents(), "meeting-transcriber.watchdog.json");
    /// <summary>The engine's own name for the choice of models.</summary>
    public static string ModelChoice(LecternPaths paths) => Path.Combine(paths.Support, "models.json");

    const string Env = "EnvironmentVariables";

    /// <summary>MEETINGS_DIR wins, as everywhere, then the folder of Settings.</summary>
    public static string MeetingsFolder(LecternPaths paths, Settings settings) =>
        Environment.GetEnvironmentVariable("MEETINGS_DIR") is not { Length: > 0 } && settings.MeetingsFolder is { Length: > 0 } chosen
            ? Path.GetFullPath(chosen) : paths.Meetings;

    public static void Write(LecternPaths paths, Settings settings)
    {
        var meetings = MeetingsFolder(paths, settings);
        Write(Draft(paths), settings, new()
        {
            ["MEETINGS_DIR"] = meetings,
            ["TRANSCRIBE_WHEN"] = settings.Draft switch { DraftWhen.Overnight => "overnight", DraftWhen.Plugged => "plugged", _ => "soon" },
            ["ONLY_ON_AC"] = settings.Draft == DraftWhen.Plugged ? "1" : "0",
            // For drafts that wait for the night.
            ["NIGHT_START"] = DraftNight(settings).From.ToString(CultureInfo.InvariantCulture),
            ["NIGHT_END"] = DraftNight(settings).To.ToString(CultureInfo.InvariantCulture),
        });
        Write(Nightly(paths), settings, new()
        {
            ["MEETINGS_DIR"] = meetings,
            ["NIGHT_START"] = settings.NightStart.ToString(CultureInfo.InvariantCulture),
            ["NIGHT_END"] = settings.NightEnd.ToString(CultureInfo.InvariantCulture),
        });
        WriteChoice(paths, settings);
    }

    /// <summary>The night hours. The same hour twice is never, which is for the accurate pass alone: a draft would wait for good.</summary>
    public static (int From, int To) DraftNight(Settings settings) =>
        settings.NightStart == settings.NightEnd ? (1, 7) : (settings.NightStart, settings.NightEnd);

    /// <summary>Changes these names and no other. "" takes a name out. `only`: just in these files.</summary>
    internal static void Change(LecternPaths paths, IReadOnlyDictionary<string, string> changes, IReadOnlyCollection<string>? only = null)
    {
        foreach (var file in changes.Keys.SelectMany(name => AdvancedSettings.FilesOf(name, paths)).Distinct().Where(f => only?.Contains(f) != false).ToList())
        {
            var root = ReadOrSetAside(file) ?? [];
            var variables = new JsonObject();
            foreach (var (name, value) in Variables(root)) variables[name] = value;
            foreach (var (name, value) in changes.Where(c => AdvancedSettings.FilesOf(c.Key, paths).Contains(file)))
                if (value.Length > 0) variables[name] = value;
                else variables.Remove(name);
            root[Env] = variables;
            Files.WriteWhole(file, root.ToJsonString(Files.Json) + "\n");
        }
    }

    static void Write(string file, Settings settings, Dictionary<string, string> managed)
    {
        // Nothing but a switch that is on says yes. These two words are what the engine looks for.
        managed["CLASSIFIER"] = settings.ClaudeSorts ? "haiku" : "rules";
        managed["NOTES"] = settings.ClaudeNotes ? "1" : "0";

        var root = ReadOrSetAside(file) ?? [];
        var variables = new JsonObject();
        foreach (var (name, value) in Variables(root)) variables[name] = value;
        foreach (var (name, value) in managed) variables[name] = value;
        if (!variables.ContainsKey("DIARIZER")) variables["DIARIZER"] = "pyannote";
        root[Env] = variables;
        Files.WriteWhole(file, root.ToJsonString(Files.Json) + "\n");
    }

    static void WriteChoice(LecternPaths paths, Settings settings)
    {
        var file = ModelChoice(paths);
        var choice = ReadOrSetAside(file) ?? [];
        // No draft model chosen yet: the engine has its own default.
        if (settings.DraftModel is { Length: > 0 } draft) choice["fast"] = draft;
        choice["accurate"] = settings.AccurateModel is { Length: > 0 } accurate ? accurate : "off";
        Files.WriteWhole(file, choice.ToJsonString(Files.Json) + "\n");
    }

    /// <summary>What an agent's file says, all as text. Empty without a file, null when it can't be read.</summary>
    public static IReadOnlyDictionary<string, string>? Read(string file)
    {
        try { return Parse(file) is { } root ? Variables(root).ToDictionary() : null; }
        catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException) { return new Dictionary<string, string>(); }
        catch (Exception e) when (e is JsonException || Files.IsBusy(e)) { return null; }
    }

    static IEnumerable<KeyValuePair<string, string>> Variables(JsonObject root) =>
        from pair in root[Env] as JsonObject ?? []
        where pair.Value is JsonValue
        select KeyValuePair.Create(pair.Key, pair.Value!.ToString());

    static JsonObject? Parse(string file) =>
        JsonNode.Parse(Files.ReadText(file), documentOptions: new() { AllowDuplicateProperties = false }) as JsonObject;

    /// <summary>The file as it is, or null when there is none. A broken one is renamed, not overwritten, so that what
    /// somebody typed into it is not lost. One that stays held by another program throws: it is not broken.</summary>
    internal static JsonObject? ReadOrSetAside(string file)
    {
        JsonObject? found = null;
        try
        {
            Files.Retry(() => found = Parse(file));
            if (found is not null) return found;
        }
        catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException) { return null; }
        catch (JsonException) { }
        SetAside(file);
        return null;
    }

    internal static void SetAside(string file)
    {
        var aside = $"{file}.{DateTime.Now:yyyyMMdd-HHmmss-fff}.broken";
        Files.Retry(() => File.Move(file, aside, overwrite: true));
        Log.Write($"{Path.GetFileName(file)} could not be read. It is kept as {Path.GetFileName(aside)}");
    }
}
