using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Lectern.Core;

/// <summary>settings.json in the support folder, and what follows from it: the agents' files and the scheduled tasks.</summary>
public sealed partial class SettingsStore : ISettingsStore
{
    readonly LecternPaths _paths;
    readonly IScheduledTasks _tasks;
    readonly string _lecternExe;
    readonly Lock _gate = new();
    bool _unread;   // another program held settings.json when it was read: what is in Current is not the user's

    public Settings Current { get; private set; }
    public event Action<Settings>? Changed;
    public string? ShortcutProblem { get; set; }

    public SettingsStore(LecternPaths paths, IScheduledTasks tasks, string lecternExe)
    {
        (_paths, _tasks, _lecternExe) = (paths, tasks, lecternExe);
        Current = Load(paths.SettingsFile(), out var broken, out _unread);
        // Settings are there, only not to be read now. The setup must not start over, and recordings go where they belong.
        if (_unread) Current = Current with { SetUp = true, MeetingsFolder = FolderOfTheAgents(paths.Support) };
        // Settings now shows Claude as off, so the files the engine reads must say the same at once.
        if (broken) TryWriteAgents(Current);
    }

    /// <summary>The meetings folder of Settings, or "", for PathsOf.Resolve before there is a store.</summary>
    public static string ChosenMeetings(string support)
    {
        var file = Path.Combine(support, "settings.json");
        try
        {
            var text = "";
            Files.Retry(() => text = Files.ReadText(file));
            return JsonSerializer.Deserialize<Settings>(text, Files.Json)?.MeetingsFolder ?? "";
        }
        catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException or JsonException) { return ""; }
        catch (Exception e) when (Files.IsBusy(e)) { return FolderOfTheAgents(support); }
    }

    /// <summary>The meetings folder as it was last written for the engine, or "".</summary>
    static string FolderOfTheAgents(string support) =>
        AgentFiles.Read(Path.Combine(support, "agents", "meeting-transcriber.json"))?.GetValueOrDefault("MEETINGS_DIR") ?? "";

    /// <summary>Reads settings.json again if that failed at the start. False: it is still held.</summary>
    bool ReadAtLast()
    {
        if (!_unread) return true;
        var read = Load(_paths.SettingsFile(), out _, out _unread);
        if (!_unread) Current = read;
        return !_unread;
    }

    static Settings Load(string file, out bool broken, out bool held)
    {
        broken = held = false;
        try
        {
            Settings? read = null;
            Files.Retry(() => read = JsonSerializer.Deserialize<Settings>(Files.ReadText(file), Files.Json));
            if (read is not null)
                return read with
                {
                    MeetingsFolder = read.MeetingsFolder ?? "",
                    DraftModel = read.DraftModel ?? "",
                    AccurateModel = read.AccurateModel ?? "off",
                };
        }
        catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException) { return new(); }
        catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"settings.json is held by another program: {e.Message}"); held = true; return new(); }
        catch (JsonException) { }
        broken = true;
        try { AgentFiles.SetAside(file); }
        catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"settings.json could not be set aside: {e.Message}"); }
        return new();
    }

    /// <summary>Saves, and brings the agents' files and the tasks in line. Throws when one of them can't be written.</summary>
    public void Save(Settings settings)
    {
        var late = false;
        lock (_gate)
        {
            // Made from the defaults that stood in for the user's settings, so it would write those over them.
            if (_unread) late = ReadAtLast() ? true : throw new IOException("Another program is using Lectern's settings. Try again in a moment.");
            else WriteAll(settings);
        }
        if (late)
        {
            Changed?.Invoke(Current);
            throw new IOException("Lectern could only read your settings now. Look at them again, then make the change once more.");
        }
        Changed?.Invoke(settings);
        lock (_gate) UpdateTasks(Current, force: false);
    }

    void WriteAll(Settings settings)
    {
        try
        {
            // Before setup nobody has said which folder is Lectern's: another computer's recordings can wait in the usual one.
            var (before, after) = (AgentFiles.MeetingsFolder(_paths, Current), AgentFiles.MeetingsFolder(_paths, settings));
            if (Current.SetUp && !string.Equals(Path.TrimEndingDirectorySeparator(before), Path.TrimEndingDirectorySeparator(after), StringComparison.OrdinalIgnoreCase))
                FolderMoves.Leave(_paths, before);
            // The agents' files first: a switch that was just turned off must not stay on where the engine reads it.
            WriteAgents(settings);
            var file = _paths.SettingsFile();
            var root = AgentFiles.ReadOrSetAside(file) ?? [];
            foreach (var (name, value) in JsonSerializer.SerializeToNode(settings, Files.Json)!.AsObject())
            {
                // A name typed in another case would be read in place of ours.
                foreach (var old in root.Select(p => p.Key).Where(k => k.Equals(name, StringComparison.OrdinalIgnoreCase)).ToList())
                    root.Remove(old);
                root[name] = value?.DeepClone();
            }
            Files.WriteWhole(file, root.ToJsonString(Files.Json) + "\n");
            Current = settings;
        }
        catch
        {
            // Settings goes on showing the old ones, so the engine must not go by the new: Claude could be on there.
            TryWriteAgents(Current);
            throw;
        }
    }

    /// <summary>For the start of the app: writes the agents' files anew and registers every task, also one that somebody
    /// removed. Takes as long as a few runs of schtasks.</summary>
    public void Sync()
    {
        bool late;
        lock (_gate)
        {
            late = _unread;
            if (!ReadAtLast()) return;
            WriteAgents(Current);
            UpdateTasks(Current, force: true);
        }
        if (late) Changed?.Invoke(Current);
    }

    void TryWriteAgents(Settings settings)
    {
        try { WriteAgents(settings); }
        catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"the agents' files could not be written: {e.Message}"); }
    }

    /// <summary>Only a task whose XML changed is touched. What was registered is kept as a hash.</summary>
    void UpdateTasks(Settings settings, bool force)
    {
        var file = Path.Combine(_paths.Agents(), "tasks.json");
        var known = Files.ReadJson<Dictionary<string, string>>(file) ?? [];
        var wanted = new Dictionary<string, string?>
        {
            ["Draft"] = TaskXml.Draft(_lecternExe, settings),
            ["Nightly"] = TaskXml.Nightly(_lecternExe),
            ["Wake"] = TaskXml.Wake(_lecternExe, settings),
        };
        foreach (var (name, xml) in wanted)
        {
            var hash = xml is null ? "" : Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(xml)));
            var had = known.GetValueOrDefault(name);
            if (!force && (had == hash || had is null && xml is null)) continue;
            if (xml is null) _tasks.Remove(name);
            else _tasks.Register(name, xml);
            known[name] = hash;
            Files.WriteJson(file, known);   // after each, so that a task that fails is the only one tried again
        }
    }
}
