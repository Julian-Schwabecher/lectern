// The cloud transcription services Lectern may send audio to: cloud-clients.json and, beside it, cloud-keys.json, which
// the engine (cloud_clients.py) reads at every pass. The Mac's formats, so only what is changed here changes in the files.
using System.Net;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Lectern.Core;

/// <summary>How a key is kept in the file.</summary>
public interface IKeyProtection
{
    string Protect(string key);
    /// <summary>The key again, also one that was never protected. Null when this user can't read it.</summary>
    string? Unprotect(string text);
}

/// <summary>A service that can be added. `Sent` says what goes where, before anything does.</summary>
public sealed record CloudPreset(string Id, string Title, string Kind, string BaseUrl, string Model, string Sent);

public sealed partial class CloudClients : ICloudClients
{
    public static readonly IReadOnlyList<CloudPreset> Presets =
    [
        new("openai", "OpenAI", "openai", "https://api.openai.com/v1", "gpt-transcribe",
            "Audio for an assigned pass goes to OpenAI. Speaker labels stay on this PC. For a draft, this PC also makes its own, because this model gives no times."),
        new("groq", "Groq", "openai", "https://api.groq.com/openai/v1", "whisper-large-v3",
            "Audio for an assigned pass goes to Groq. Speaker labels stay on this PC."),
        new("deepgram", "Deepgram", "deepgram", "https://api.deepgram.com/v1", "nova-3",
            "Audio for an assigned pass goes to Deepgram. Speaker labels stay on this PC."),
        new("assemblyai", "AssemblyAI", "assemblyai", "https://api.assemblyai.com", "best",
            "Audio for an assigned pass goes to AssemblyAI. Speaker labels stay on this PC."),
        new("custom", "Custom OpenAI-compatible", "openai", "", "whisper-1",
            "Audio for an assigned pass goes to the server you name. Speaker labels stay on this PC."),
    ];

    /// <summary>The service this client is of, by its address; a server of one's own otherwise.</summary>
    public static CloudPreset PresetOf(CloudClient client) =>
        Presets.FirstOrDefault(p => p.Id != "custom" && p.Kind == client.Kind && p.BaseUrl == client.BaseUrl) ?? Presets[^1];

    public static string NewId() => Guid.NewGuid().ToString("N")[..12];

    /// <summary>A key without what was pasted along with it, as in cloud_clients.clean_key.</summary>
    public static string CleanKey(string? key) => new([.. (key ?? "").Where(c => c is >= '!' and <= '~')]);

    /// <summary>Whether the client's model says when each word was said, as in cloud_clients.has_times.</summary>
    public static bool HasTimes(CloudClient client) =>
        (client.Kind is { Length: > 0 } kind ? kind : "openai") != "openai" || !TextOnly().IsMatch(client.Model.Trim());

    [GeneratedRegex(@"^(?:.*/)?gpt-.*transcribe", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex TextOnly();

    /// <summary>Key and sound would cross a network that anyone on the way can read.</summary>
    public static bool Unencrypted(string address) =>
        Uri.TryCreate(address.Trim(), UriKind.Absolute, out var uri) && uri.Scheme == Uri.UriSchemeHttp && !uri.IsLoopback;

    /// <summary>https://api.openai.com/v1, also with a slash at the end or capitals in the host.</summary>
    static bool IsOpenAI(string address) =>
        Uri.TryCreate(address.Trim(), UriKind.Absolute, out var uri) && uri.Scheme == Uri.UriSchemeHttps
        && uri.Host == "api.openai.com" && uri.Port == 443 && uri.AbsolutePath.TrimEnd('/') == "/v1";

    private readonly string _clients, _keys;
    private readonly IKeyProtection _protection;
    private readonly TimeSpan _timeout;
    private readonly Lock _gate = new();
    private Store _last = new([], null, null);
    public event Action? Changed;

    public CloudClients(LecternPaths paths, IKeyProtection protection, TimeSpan? timeout = null)
    {
        (_clients, _keys) = (Path.Combine(paths.Support, "cloud-clients.json"), Path.Combine(paths.Support, "cloud-keys.json"));
        (_protection, _timeout) = (protection, timeout ?? TimeSpan.FromSeconds(20));
        MoveOldModels();
    }

    sealed record Store(IReadOnlyList<CloudClient> Clients, string? Draft, string? Accurate);

    public IReadOnlyList<CloudClient> Clients => Read().Clients;

    public CloudClient? Of(CloudRole role)
    {
        var store = Read();
        var id = role == CloudRole.Draft ? store.Draft : store.Accurate;
        return store.Clients.FirstOrDefault(c => c.Id == id);
    }

    public bool HasKey(string id)
    {
        lock (_gate)
        {
            try { return SavedKey(id) != ""; }
            catch (Exception e) when (Files.IsBusy(e)) { return false; }
        }
    }

    /// <summary>What is in the file, or what was last, while another program holds it. A change then throws instead.</summary>
    Store Read()
    {
        lock (_gate)
        {
            try { _last = Decode(Load()); }
            catch (Exception e) when (Files.IsBusy(e)) { }
            return _last;
        }
    }

    static Store Decode(JsonObject root)
    {
        var clients = Entries(root).Where(c => Text(c, "id") is { Length: > 0 }).Select(c => new CloudClient(
            Text(c, "id")!, Text(c, "name") ?? "", Text(c, "kind") is { Length: > 0 } kind ? kind : "openai", Text(c, "base_url") ?? "",
            Text(c, "model") ?? "", Text(c, "language") ?? "en", Text(c, "check"), Text(c, "check_detail"))).ToList();
        string? Assigned(string role) => Text(root, role) is { } id && clients.Any(c => c.Id == id) ? id : null;
        return new(clients, Assigned("draft"), Assigned("accurate"));
    }

    static string? Text(JsonObject from, string name) => from[name] is JsonValue value && value.TryGetValue(out string? text) ? text : null;

    static IEnumerable<JsonObject> Entries(JsonObject root) => (root["clients"] as JsonArray ?? []).OfType<JsonObject>();

    /// <summary>The clients file as it is. A broken one is set aside; one that is held throws.</summary>
    JsonObject Load()
    {
        var root = AgentFiles.ReadOrSetAside(_clients) ?? [];
        if (root["clients"] is null or JsonArray) return root;
        AgentFiles.SetAside(_clients);
        return [];
    }

    static void Write(string file, JsonObject root) => Files.WriteWhole(file, root.ToJsonString(Files.Json) + "\n");

    string SavedKey(string id) =>
        AgentFiles.ReadOrSetAside(_keys) is { } keys && Text(keys, id) is { Length: > 0 } kept ? CleanKey(_protection.Unprotect(kept)) : "";

    public void Assign(CloudRole role, string? id)
    {
        lock (_gate)
        {
            var root = Load();
            var name = role == CloudRole.Draft ? "draft" : "accurate";
            if (id is not null && Entries(root).Any(c => Text(c, "id") == id)) root[name] = id;
            else root.Remove(name);
            Write(_clients, root);
        }
        Changed?.Invoke();
    }

    public void Save(CloudClient client, string? key)
    {
        lock (_gate)
        {
            var root = Load();   // before the key is written, so that a file that is held changes nothing
            // The key first: a client is never there with the key of another.
            if (CleanKey(key) is { Length: > 0 } clean)
            {
                var keys = AgentFiles.ReadOrSetAside(_keys) ?? [];
                keys[client.Id] = _protection.Protect(clean);
                Write(_keys, keys);
            }
            if (root["clients"] is not JsonArray all) root["clients"] = all = [];
            var entry = all.OfType<JsonObject>().FirstOrDefault(c => Text(c, "id") == client.Id);
            if (entry is null) all.Add((JsonNode)(entry = []));
            foreach (var (name, value) in new (string, string?)[]
                {
                    ("id", client.Id), ("name", client.Name), ("kind", client.Kind), ("base_url", client.BaseUrl),
                    ("model", client.Model), ("language", client.Language), ("check", client.Check), ("check_detail", client.CheckDetail),
                })
                if (value is null) entry.Remove(name);
                else entry[name] = value;
            Write(_clients, root);
        }
        Changed?.Invoke();
    }

    public void Remove(string id)
    {
        lock (_gate)
        {
            var root = Load();
            var keys = AgentFiles.ReadOrSetAside(_keys);
            if (keys?.Remove(id) == true) Write(_keys, keys);
            if (root["clients"] is JsonArray all)
                foreach (var entry in all.OfType<JsonObject>().Where(c => Text(c, "id") == id).ToList()) all.Remove(entry);
            foreach (var role in (string[])["draft", "accurate"])
                if (Text(root, role) == id) root.Remove(role);
            Write(_clients, root);
        }
        Changed?.Invoke();
    }

    /// <summary>OpenAI shuts whisper-1 down on February 26, 2027, so a client saved with it there gets the model that
    /// replaces it. Another server can go by that name for its own model, and keeps it.</summary>
    void MoveOldModels()
    {
        try
        {
            lock (_gate)
            {
                var root = Load();
                var old = Entries(root).Where(c => Text(c, "model") == "whisper-1" && Text(c, "kind") == "openai"
                    && IsOpenAI(Text(c, "base_url") ?? "")).ToList();
                if (old.Count == 0) return;
                foreach (var entry in old) entry["model"] = "gpt-transcribe";
                Write(_clients, root);
            }
        }
        catch (Exception e) when (Files.IsBusy(e)) { }   // the next start does it
    }

    // MARK: the key check

    private static readonly HttpClient Http = new(new SocketsHttpHandler { AllowAutoRedirect = false, UseCookies = false })
    {
        Timeout = Timeout.InfiniteTimeSpan,   // each check has its own limit
    };

    static string CheckAddress(CloudClient client) => client.BaseUrl.TrimEnd('/') + client.Kind switch
    {
        "deepgram" => "/projects",
        "assemblyai" => "/v2/transcript?limit=1",
        _ => "/models",
    };

    /// <summary>As cloud_clients.check_key: only the list of what there is, never sound.</summary>
    public async Task<(string Status, string Detail)> CheckAsync(CloudClient client, string? key)
    {
        string secret;
        try
        {
            lock (_gate) secret = key is null ? SavedKey(client.Id) : CleanKey(key);
        }
        catch (Exception e) when (Files.IsBusy(e)) { return ("unchecked", "The saved key can't be read right now."); }
        if (secret == "") return ("refused", "No API key was entered.");
        if (!Uri.TryCreate(CheckAddress(client), UriKind.Absolute, out var uri) || uri.Scheme is not ("http" or "https"))
            return ("unchecked", "The server address is not a valid URL.");
        string Hidden(string text) => text.Replace(secret, "•••");
        var header = client.Kind switch { "deepgram" => $"Token {secret}", "assemblyai" => secret, _ => $"Bearer {secret}" };
        using var limit = new CancellationTokenSource(_timeout);
        try
        {
            for (var moved = 0; ; moved++)
            {
                using var request = new HttpRequestMessage(HttpMethod.Get, uri);
                request.Headers.TryAddWithoutValidation("User-Agent", "Lectern");
                request.Headers.TryAddWithoutValidation("Authorization", header);
                using var response = await Http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, limit.Token).ConfigureAwait(false);
                var code = (int)response.StatusCode;
                // Only within the same server: the key would go to the other one.
                if (moved < 10 && code is 301 or 302 or 303 or 307 or 308 && response.Headers.Location is { } location
                    && new Uri(uri, location) is var next && next.Scheme == uri.Scheme && next.Authority == uri.Authority)
                {
                    uri = next;
                    continue;
                }
                if (code is >= 200 and < 300) return ("ok", "The key worked.");
                // With 403 the key may still transcribe, and only not list what there is.
                if (code == (int)HttpStatusCode.Unauthorized)
                {
                    var said = Hidden(await Start(response, limit.Token).ConfigureAwait(false)).Trim();
                    if (said == "") said = Hidden(response.ReasonPhrase ?? "");
                    return ("refused", $"The server refused the key ({code}). {said[..Math.Min(said.Length, 300)]}");
                }
                if (code == (int)HttpStatusCode.NotFound && !Presets.Any(p => p.BaseUrl != "" && client.BaseUrl.StartsWith(p.BaseUrl, StringComparison.Ordinal)))
                    return ("unchecked", "The server has no key-check page. The client was saved, but Lectern could not confirm the key.");
                return ("unchecked", $"The key check returned {code}.");
            }
        }
        catch (OperationCanceledException) { return ("unchecked", "The key check timed out."); }
        catch (Exception e) when (e is HttpRequestException or IOException or UriFormatException)
        {
            return ("unchecked", Hidden(e.InnerException?.Message ?? e.Message));
        }
    }

    /// <summary>The first few thousand bytes of an answer: a server's error page can be any size.</summary>
    static async Task<string> Start(HttpResponseMessage response, CancellationToken stop)
    {
        using var stream = await response.Content.ReadAsStreamAsync(stop).ConfigureAwait(false);
        var buffer = new byte[4096];
        var got = await stream.ReadAtLeastAsync(buffer, buffer.Length, throwOnEndOfStream: false, stop).ConfigureAwait(false);
        return Encoding.UTF8.GetString(buffer, 0, got);
    }
}
