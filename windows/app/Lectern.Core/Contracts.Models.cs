// Models, cloud clients, the machine that does the accurate pass, and whether all of it works.
using System.Text.Json.Serialization;

namespace Lectern.Core;

public enum DraftWhen { Soon, Plugged, Overnight }

public sealed partial record Settings
{
    /// <summary>Drafts wait for the night hours. Beside OnlyOnPower, so that settings from before mean what they did.</summary>
    public bool DraftAtNight { get; init; }

    [JsonIgnore] public DraftWhen Draft => DraftAtNight ? DraftWhen.Overnight : OnlyOnPower ? DraftWhen.Plugged : DraftWhen.Soon;
}

public partial interface ISettingsStore
{
    /// <summary>What the agents' files say under a name that is no property of Settings: ACCURATE_HOST and what is in
    /// AdvancedSettings. "" when it is not there, and then the engine has its own default.</summary>
    string AgentValue(string name) => "";
    /// <summary>Changes these names in the files and leaves every other one as it is. "" takes a name out.</summary>
    void SaveAgentValues(IReadOnlyDictionary<string, string> changes) { }
}

public sealed partial record Job
{
    /// <summary>What this pass does with it, one after the other, and which of them is on. Empty for one that waits.</summary>
    [JsonIgnore] public IReadOnlyList<string> Steps => StepNames.Split('\n', StringSplitOptions.RemoveEmptyEntries);
    /// <summary>As one text, so that two equal jobs are equal.</summary>
    public string StepNames { get; init; } = "";
    public int Step { get; init; }
    /// <summary>When its work began, or when a recording that waits arrived.</summary>
    public DateTime? Since { get; init; }
}

public sealed partial record ModelChoice
{
    /// <summary>How many languages it writes. 1 is English.</summary>
    public int Languages { get; init; } = 1;
    /// <summary>What it takes while it runs: of this PC's memory, or of the graphics card's when OnCard.</summary>
    public double MemoryGb { get; init; }
    public bool OnCard { get; init; }
    public bool Recommended { get; init; }
    /// <summary>Why this PC can't run it, or "".</summary>
    public string WhyNot { get; init; } = "";
}

public enum DownloadTrouble { None, Network, Metered, Disk, Gone, Other }

public sealed partial record DownloadStatus
{
    /// <summary>What Error is about. It is tried again by itself, except that Metered waits for another network.</summary>
    public DownloadTrouble Trouble { get; init; }
    /// <summary>"about 3 minutes left", or null while that can't be told.</summary>
    public string? Left { get; init; }
}

public sealed record StoredModel(string Id, string Name, string Role, string Status, long Bytes, bool CanRemove, bool Complete)
{
    public bool InUse => Status == "In use";
}

public sealed record ModelInventory(long TotalBytes, long UnusedBytes, IReadOnlyList<StoredModel> Items, string? Problem = null);

/// <summary>Card is the graphics card as Windows names it, or null. NvidiaGb is its memory when Lectern can use it.</summary>
public sealed record ThisPc(string Processor, int Cores, double MemoryGb, string? Card, double? NvidiaGb);

public partial interface IEngine
{
    ThisPc Pc => new("", 0, 0, null, null);
    /// <summary>What the chosen passes run on this PC. A pass that a cloud client or another machine does needs no model here.</summary>
    IReadOnlyList<ModelChoice> Needed => [];
    /// <summary>Like DownloadAsync, but what only the night needs waits for a network that is not metered. For whoever did not
    /// press a button for it.</summary>
    Task DownloadSoonAsync() => DownloadAsync();
    /// <summary>When the accurate pass last did something, or null.</summary>
    DateTime? AccurateRan => null;

    Task<ModelInventory> InventoryAsync() => Task.FromResult(new ModelInventory(0, 0, []));
    /// <summary>Null when it is gone, or why not.</summary>
    Task<string?> RemoveModelAsync(string id) => Task.FromResult<string?>(null);
    Task<string?> RemoveUnusedAsync() => Task.FromResult<string?>(null);
    /// <summary>The model that names lectures. It is optional, and nothing fetches it by itself.</summary>
    Task<string?> DownloadNamerAsync() => Task.FromResult<string?>(null);
    /// <summary>What it takes to download, 0 when this Lectern has none.</summary>
    long NamerBytes => 0;
}

/// <summary>One connection to a transcription service. In cloud-clients.json, as on the Mac.</summary>
public sealed record CloudClient(string Id, string Name, string Kind, string BaseUrl, string Model, string Language = "en",
    string? Check = null, string? CheckDetail = null)
{
    public bool Ready => Check == "ok";
}

public enum CloudRole { Draft, Accurate }

public interface ICloudClients
{
    IReadOnlyList<CloudClient> Clients { get; }
    event Action? Changed;
    /// <summary>The client that does this pass, or null: this PC does it.</summary>
    CloudClient? Of(CloudRole role);
    void Assign(CloudRole role, string? id);
    bool HasKey(string id);
    /// <summary>Asks the service whether the key works, without sending any sound. `key` null: the one that is saved.</summary>
    Task<(string Status, string Detail)> CheckAsync(CloudClient client, string? key);
    /// <summary>Adds or replaces it. `key` null leaves the saved one.</summary>
    void Save(CloudClient client, string? key);
    /// <summary>With its key. A pass that it did goes back to this PC.</summary>
    void Remove(string id);
}

/// <summary>What the watchdog finds. Empty is all good.</summary>
public interface IHealth
{
    IReadOnlyList<string> Problems { get; }
    event Action? Changed;
}

public sealed partial record Services
{
    public ICloudClients? Cloud { get; init; }
    public IHealth? Health { get; init; }
    /// <summary>The Claude Code CLI on this PC, or null when it is not there.</summary>
    public Func<string?> ClaudeCode { get; init; } = () => null;
    /// <summary>Whether the machine for the accurate pass answers and has what it needs: null, or what is missing.</summary>
    public Func<string, string, Task<string?>>? TestGpuMachine { get; init; }
}
