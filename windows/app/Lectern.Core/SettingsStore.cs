using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Lectern.Core;

/// <summary>settings.json in the support folder, and what follows from it: the agents' files and the scheduled tasks.</summary>
public sealed class SettingsStore : ISettingsStore
{
    readonly LecternPaths _paths;
    readonly IScheduledTasks _tasks;
    readonly string _lecternExe;
    readonly Lock _gate = new();

    public Settings Current { get; private set; }
    public event Action<Settings>? Changed;
    public string? ShortcutProblem { get; set; }

    public SettingsStore(LecternPaths paths, IScheduledTasks tasks, string lecternExe)
    {
        (_paths, _tasks, _lecternExe) = (paths, tasks, lecternExe);
        Current = Load(paths.SettingsFile(), out var broken);
        // Settings now shows Claude as off, so the files the engine reads must say the same at once.
        if (broken) TryWriteAgents(Current);
    }

    /// <summary>The meetings folder of Settings, or "", for PathsOf.Resolve before there is a store.</summary>
    public static string ChosenMeetings(string support)
    {
        var file = Path.Combine(support, "settings.json");
        return Files.ReadJson<Settings>(file)?.MeetingsFolder ?? "";
    }

    static Settings Load(string file, out bool broken)
    {
        broken = false;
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
        catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"settings.json is held by another program: {e.Message}"); return new(); }
        catch (JsonException) { }
        broken = true;
        try { AgentFiles.SetAside(file); }
        catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"settings.json could not be set aside: {e.Message}"); }
        return new();
    }

    /// <summary>Saves, and brings the agents' files and the tasks in line. Throws when one of them can't be written.</summary>
    public void Save(Settings settings)
    {
        lock (_gate)
        {
            // The agents' files first: a switch that was just turned off must not stay on where the engine reads it.
            AgentFiles.Write(_paths, settings);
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
        Changed?.Invoke(settings);
        lock (_gate) UpdateTasks(Current, force: false);
    }

    /// <summary>For the start of the app: writes the agents' files anew and registers every task, also one that somebody
    /// removed. Takes as long as a few runs of schtasks.</summary>
    public void Sync()
    {
        lock (_gate)
        {
            AgentFiles.Write(_paths, Current);
            UpdateTasks(Current, force: true);
        }
    }

    void TryWriteAgents(Settings settings)
    {
        try { AgentFiles.Write(_paths, settings); }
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
