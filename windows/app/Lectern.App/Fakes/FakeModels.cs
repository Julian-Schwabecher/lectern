using Lectern.Core;

namespace Lectern.App.Fakes;

public sealed partial class FakeServices
{
    public FakeCloud Cloud { get; } = new();
    public string? Claude { get; set; } = @"C:\claude.exe";
    /// <summary>What the test of the other machine says: null is all well.</summary>
    public string? Machine { get; set; }

    partial void AddModels(bool empty)
    {
        Services = Services with { Cloud = Cloud, ClaudeCode = () => Claude, TestGpuMachine = (_, _) => Task.FromResult(Machine) };
        AddHealth(empty);
        if (empty) Engine.Stored = [];
    }

    partial void AddHealth(bool empty);
}

public sealed partial class FakeSettings
{
    public Dictionary<string, string> Agents { get; } = [];
    public string AgentValue(string name) => Agents.GetValueOrDefault(name) ?? "";
    public void SaveAgentValues(IReadOnlyDictionary<string, string> changes)
    {
        foreach (var (name, value) in changes) if (value == "") Agents.Remove(name); else Agents[name] = value;
        Changed?.Invoke(Current);
    }
}

public sealed partial class FakeEngine
{
    public ThisPc Pc { get; set; } = new("AMD Ryzen 7 7840U with Radeon 780M Graphics", 8, 15.7, "NVIDIA GeForce RTX 4060 Laptop GPU", 8);
    public IReadOnlyList<ModelChoice> Needed => [.. DraftModels().Take(1), .. AccurateModels().Take(1)];
    public long NamerBytes => 410_000_000;
    public List<StoredModel> Stored { get; set; } =
    [
        new("hf:cohere2", "Cohere Transcribe 2.0", "Accurate pass", "In use", 4_300_000_000, false, true),
        new("draft:cohere-nano", "Cohere Nano", "Draft", "In use", 528_000_000, false, true),
        new("diarizer:pyannote", "Pyannote speaker labels", "Speaker labels", "In use", 33_000_000, false, true),
        new("draft:v2", "Parakeet v2", "Draft", "Unused", 730_000_000, true, true),
    ];

    public Task<ModelInventory> InventoryAsync() =>
        Task.FromResult(new ModelInventory(Stored.Sum(s => s.Bytes), Stored.Where(s => s.CanRemove && !s.InUse).Sum(s => s.Bytes), [.. Stored]));
    public Task<string?> RemoveModelAsync(string id) { Done.Add($"remove {id}"); Stored.RemoveAll(s => s.Id == id); return Task.FromResult<string?>(null); }
    public Task<string?> RemoveUnusedAsync() { Done.Add("remove unused"); Stored.RemoveAll(s => s.CanRemove && !s.InUse); return Task.FromResult<string?>(null); }
    public Task<string?> DownloadNamerAsync()
    {
        Done.Add("download names");
        Stored.Add(new("hf:namer", "Qwen3-0.6B", "Lecture naming", "In use", NamerBytes, true, true));
        return Task.FromResult<string?>(null);
    }
}
