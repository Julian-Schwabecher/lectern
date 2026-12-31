using Lectern.Core;

namespace Lectern.App.Fakes;

/// <summary>Cloud clients that are only in memory. `Result` is what the next key check says.</summary>
public sealed class FakeCloud : ICloudClients
{
    private readonly List<CloudClient> clients = [];
    private readonly Dictionary<CloudRole, string> assigned = [];
    private readonly HashSet<string> keys = [];
    public (string Status, string Detail) Result { get; set; } = ("ok", "The key worked.");
    public IReadOnlyList<CloudClient> Clients => clients.ToList();
    public event Action? Changed;

    public CloudClient? Of(CloudRole role) => clients.FirstOrDefault(c => assigned.GetValueOrDefault(role) == c.Id);
    public bool HasKey(string id) => keys.Contains(id);
    public void Assign(CloudRole role, string? id)
    {
        if (id is null) assigned.Remove(role); else assigned[role] = id;
        Changed?.Invoke();
    }

    public async Task<(string Status, string Detail)> CheckAsync(CloudClient client, string? key)
    {
        await Task.Yield();
        return Result;
    }

    public void Save(CloudClient client, string? key)
    {
        var at = clients.FindIndex(c => c.Id == client.Id);
        if (at < 0) clients.Add(client); else clients[at] = client;
        if (key is { Length: > 0 }) keys.Add(client.Id);
        Changed?.Invoke();
    }

    public void Remove(string id)
    {
        clients.RemoveAll(c => c.Id == id);
        keys.Remove(id);
        foreach (var role in assigned.Where(a => a.Value == id).Select(a => a.Key).ToList()) assigned.Remove(role);
        Changed?.Invoke();
    }

    /// <summary>Some of each state, for pictures.</summary>
    public void Fill()
    {
        Save(new("a", "OpenAI", "openai", "https://api.openai.com/v1", "gpt-transcribe", "en", "ok", "The key worked."), "k");
        Save(new("b", "Deepgram", "deepgram", "https://api.deepgram.com/v1", "nova-3", "en", "unchecked", "The key check returned 403."), "k");
        Save(new("c", "A server with quite a long name for one row", "openai", "http://server.example:8000/v1", "whisper-large-v3"), null);
        Assign(CloudRole.Draft, "a");
    }
}
