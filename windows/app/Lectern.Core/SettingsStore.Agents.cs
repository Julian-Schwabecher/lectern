using System.Text.Json.Nodes;

namespace Lectern.Core;

// The values that are only in the agents' files: the machine for the accurate pass and the advanced settings. The files are
// what counts, because they are what the engine reads and what somebody may have typed into. settings.json has a copy, for
// when they are gone, as after uninstalling. Not of the machine: where the sound goes is only what is set now.
public sealed partial class SettingsStore
{
    const string Copy = "agentValues";

    public string AgentValue(string name) =>
        AgentFiles.Read(AdvancedSettings.FilesOf(name, _paths)[0])?.GetValueOrDefault(name) ?? "";

    public void SaveAgentValues(IReadOnlyDictionary<string, string> changes)
    {
        if (changes.Count == 0) return;
        lock (_gate)
        {
            if (_unread) throw new IOException("Another program is using Lectern's settings. Try again in a moment.");
            AgentFiles.Change(_paths, changes);
            var file = _paths.SettingsFile();
            var root = AgentFiles.ReadOrSetAside(file) ?? [];
            var copy = root[Copy] as JsonObject ?? [];
            foreach (var (name, value) in changes)
                if (value.Length > 0) copy[name] = value;
                else copy.Remove(name);
            foreach (var name in copy.Select(p => p.Key).Where(n => !AdvancedSettings.Restorable.Contains(n)).ToList()) copy.Remove(name);
            root[Copy] = copy.DeepClone();
            Files.WriteWhole(file, root.ToJsonString(Files.Json) + "\n");
        }
        Changed?.Invoke(Current);
    }

    /// <summary>The agents' files as Settings has them. One that was not there, or could not be read, gets the values of
    /// the copy again; one that is there keeps its own.</summary>
    void WriteAgents(Settings settings)
    {
        string[] all = [AgentFiles.Draft(_paths), AgentFiles.Nightly(_paths), AgentFiles.Watchdog(_paths)];
        var gone = all.Where(f => !File.Exists(f) || AgentFiles.Read(f) is null).ToList();
        AgentFiles.Write(_paths, settings);
        if (gone.Count == 0 || Files.ReadObject(_paths.SettingsFile())?[Copy] is not JsonObject copy) return;
        var values = copy.Where(p => p.Value is JsonValue && AdvancedSettings.Restorable.Contains(p.Key)).ToDictionary(p => p.Key, p => p.Value!.ToString());
        if (values.Count > 0) AgentFiles.Change(_paths, values, gone);
    }
}
