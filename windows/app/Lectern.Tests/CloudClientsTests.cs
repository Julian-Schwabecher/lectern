using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json.Nodes;
using Lectern.Core;
using Xunit;

public sealed class CloudClientsTests : IDisposable
{
    private readonly string _support = Path.Combine(Path.GetTempPath(), "cloud" + Guid.NewGuid().ToString("N"));
    private string ClientsFile => Path.Combine(_support, "cloud-clients.json");
    private string KeysFile => Path.Combine(_support, "cloud-keys.json");

    public CloudClientsTests() => Directory.CreateDirectory(_support);
    public void Dispose() => Directory.Delete(_support, true);

    /// <summary>Not encryption: only so that a test sees whether a key went through it.</summary>
    private sealed class Turned : IKeyProtection
    {
        public string Protect(string key) => "kept:" + Convert.ToBase64String(Encoding.UTF8.GetBytes(key));
        public string? Unprotect(string text) =>
            text == "kept:other" ? null : text.StartsWith("kept:") ? Encoding.UTF8.GetString(Convert.FromBase64String(text[5..])) : text;
    }

    private CloudClients Open(TimeSpan? timeout = null) => new(new LecternPaths(_support, _support, _support), new Turned(), timeout);

    private static CloudClient Client(string kind = "openai", string address = "http://127.0.0.1:1/v1", string id = "c", string model = "whisper-1") =>
        new(id, "Made up", kind, address, model);

    /// <summary>A server on this PC that answers each request with what `answer` says, and keeps what was asked.</summary>
    private sealed class Server : IDisposable
    {
        private readonly TcpListener _listener = new(IPAddress.Loopback, 0);
        private readonly List<TcpClient> _open = [];
        public readonly List<(string Line, Dictionary<string, string> Headers)> Asked = [];
        public string Address => $"http://127.0.0.1:{((IPEndPoint)_listener.LocalEndpoint).Port}";

        public Server(Func<string, string?> answer)
        {
            _listener.Start();
            _ = Task.Run(async () =>
            {
                while (true)
                {
                    var client = await _listener.AcceptTcpClientAsync();
                    lock (_open) _open.Add(client);
                    var reader = new StreamReader(client.GetStream(), Encoding.ASCII);
                    var line = await reader.ReadLineAsync() ?? "";
                    var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                    while (await reader.ReadLineAsync() is { Length: > 0 } header)
                        headers[header[..header.IndexOf(':')]] = header[(header.IndexOf(':') + 1)..].Trim();
                    lock (Asked) Asked.Add((line, headers));
                    if (answer(line.Split(' ')[1]) is not { } said) continue;   // no answer at all
                    await client.GetStream().WriteAsync(Encoding.UTF8.GetBytes(said));
                    client.Close();
                }
            });
        }

        public static string Says(int status, string body = "{}", string? location = null) =>
            $"HTTP/1.1 {status} X\r\nContent-Length: {Encoding.UTF8.GetByteCount(body)}\r\nConnection: close\r\n"
            + (location is null ? "" : $"Location: {location}\r\n") + "\r\n" + body;

        public void Dispose()
        {
            _listener.Stop();
            lock (_open) foreach (var client in _open) client.Dispose();
        }
    }

    [Theory]
    [InlineData("openai", "/v1", "/v1/models", "Bearer made-up")]
    [InlineData("openai", "/openai/v1/", "/openai/v1/models", "Bearer made-up")]
    [InlineData("deepgram", "/v1", "/v1/projects", "Token made-up")]
    [InlineData("assemblyai", "", "/v2/transcript?limit=1", "made-up")]
    public async Task EachServiceIsAskedItsOwnWay(string kind, string path, string asked, string header)
    {
        using var server = new Server(_ => Server.Says(200));
        var result = await Open().CheckAsync(Client(kind, server.Address + path), " made-\r\nup​ ");
        Assert.Equal(("ok", "The key worked."), result);
        var request = Assert.Single(server.Asked);
        Assert.Equal($"GET {asked} HTTP/1.1", request.Line);
        Assert.Equal(header, request.Headers["Authorization"]);
        Assert.Equal("Lectern", request.Headers["User-Agent"]);
    }

    [Fact]
    public async Task ARefusedKeyIsNotShownBack()
    {
        using var server = new Server(_ => Server.Says(401, "Incorrect API key: made-up-key"));
        var (status, detail) = await Open().CheckAsync(Client(address: server.Address), "made-up-key");
        Assert.Equal("refused", status);
        Assert.Equal("The server refused the key (401). Incorrect API key: •••", detail);
    }

    [Theory]
    [InlineData(403, "The key check returned 403.")]
    [InlineData(500, "The key check returned 500.")]
    [InlineData(404, "The server has no key-check page. The client was saved, but Lectern could not confirm the key.")]
    public async Task OtherAnswersLeaveItUnchecked(int code, string said)
    {
        using var server = new Server(_ => Server.Says(code));
        Assert.Equal(("unchecked", said), await Open().CheckAsync(Client(address: server.Address + "/v1"), "k"));
    }

    [Fact]
    public async Task ARedirectIsFollowedOnlyOnTheSameServer()
    {
        using var other = new Server(_ => Server.Says(200));
        using var server = new Server(path => path == "/a/models" ? Server.Says(307, location: "/b")
            : path == "/b" ? Server.Says(200) : Server.Says(302, location: other.Address + "/models"));
        Assert.Equal("ok", (await Open().CheckAsync(Client(address: server.Address + "/a"), "k")).Status);
        Assert.Equal(("unchecked", "The key check returned 302."), await Open().CheckAsync(Client(address: server.Address), "k"));
        Assert.Empty(other.Asked);
    }

    [Fact]
    public async Task NoAnswerAndNoServerAndNoAddress()
    {
        using var silent = new Server(_ => null);
        var clients = Open(TimeSpan.FromMilliseconds(300));
        Assert.Equal(("unchecked", "The key check timed out."), await clients.CheckAsync(Client(address: silent.Address), "k"));
        Assert.Equal("unchecked", (await clients.CheckAsync(Client(), "k")).Status);
        Assert.Equal(("unchecked", "The server address is not a valid URL."), await clients.CheckAsync(Client(address: "not an address"), "k"));
        Assert.Equal(("refused", "No API key was entered."), await clients.CheckAsync(Client(), " \n"));
        Assert.Equal("refused", (await clients.CheckAsync(Client(), null)).Status);
    }

    [Fact]
    public async Task TheSavedKeyIsCheckedAndNeverPlainInTheFile()
    {
        using var server = new Server(_ => Server.Says(200));
        var clients = Open();
        var changes = 0;
        clients.Changed += () => changes++;
        clients.Save(Client(address: server.Address), " made-up-key\n");
        Assert.Equal(1, changes);
        Assert.True(clients.HasKey("c"));
        Assert.DoesNotContain("made-up-key", File.ReadAllText(KeysFile));
        Assert.DoesNotContain("made-up-key", File.ReadAllText(ClientsFile));
        clients.Save(Client(address: server.Address) with { Name = "Renamed" }, null);
        Assert.Equal("ok", (await clients.CheckAsync(clients.Clients[0], null)).Status);
        Assert.Equal("Bearer made-up-key", server.Asked[0].Headers["Authorization"]);
    }

    [Fact]
    public void PlainKeysReadAndUnreadableOnesCountAsNone()
    {
        File.WriteAllText(KeysFile, """{"a": "typed-by-hand", "b": "kept:other"}""");
        var clients = Open();
        Assert.True(clients.HasKey("a"));
        Assert.False(clients.HasKey("b"));
        Assert.False(clients.HasKey("c"));
        clients.Save(Client(), "new");   // the others stay as they are
        var keys = JsonNode.Parse(File.ReadAllText(KeysFile))!;
        Assert.Equal("typed-by-hand", (string?)keys["a"]);
        Assert.Equal("kept:other", (string?)keys["b"]);
    }

    [Fact]
    public void WhatLecternDoesNotKnowSurvivesEveryChange()
    {
        File.WriteAllText(ClientsFile, """
            {"draft": "gone", "accurate": "a", "future": [1], "clients": [
              {"id": "a", "name": "A", "kind": "openai", "base_url": "https://x.example/v1", "model": "m", "language": "de", "extra": {"n": 1}},
              {"name": "no id"}]}
            """);
        var clients = Open();
        Assert.Null(clients.Of(CloudRole.Draft));   // that client is not there
        Assert.Equal("a", clients.Of(CloudRole.Accurate)!.Id);
        Assert.Equal("de", Assert.Single(clients.Clients).Language);
        clients.Save(clients.Clients[0] with { Name = "B", Check = "ok", CheckDetail = "The key worked." }, null);
        clients.Assign(CloudRole.Draft, "a");
        clients.Save(Client(id: "b"), "k");
        clients.Assign(CloudRole.Accurate, "nobody");
        clients.Remove("b");
        var file = JsonNode.Parse(File.ReadAllText(ClientsFile))!;
        Assert.Equal("[1]", file["future"]!.ToJsonString());
        Assert.Equal("a", (string?)file["draft"]);
        Assert.Null(file["accurate"]);
        var first = file["clients"]![0]!;
        Assert.Equal(1, (int)first["extra"]!["n"]!);
        Assert.Equal("B", (string?)first["name"]);
        Assert.Equal("https://x.example/v1", (string?)first["base_url"]);
        Assert.Equal("The key worked.", (string?)first["check_detail"]);
        Assert.Equal(2, file["clients"]!.AsArray().Count);
    }

    [Fact]
    public void RemovingTakesTheKeyAndTheAssignmentAlong()
    {
        var clients = Open();
        clients.Save(Client(), "k");
        clients.Assign(CloudRole.Draft, "c");
        clients.Remove("c");
        Assert.Empty(clients.Clients);
        Assert.Null(clients.Of(CloudRole.Draft));
        Assert.False(clients.HasKey("c"));
        Assert.Null(JsonNode.Parse(File.ReadAllText(ClientsFile))!["draft"]);
    }

    [Theory]
    [InlineData("{half")]
    [InlineData("[1]")]
    [InlineData("""{"clients": "typed wrong"}""")]
    public void ABrokenFileIsSetAsideAndNeverWrittenOver(string broken)
    {
        File.WriteAllText(ClientsFile, broken);
        var clients = Open();
        Assert.Empty(clients.Clients);
        clients.Save(Client(), null);
        var aside = Assert.Single(Directory.GetFiles(_support, "cloud-clients.json.*.broken"));
        Assert.Equal(broken, File.ReadAllText(aside));
    }

    [Fact]
    public void AHeldFileIsNotLost()
    {
        var clients = Open();
        clients.Save(Client(), "k");
        Assert.Single(clients.Clients);
        var before = File.ReadAllText(ClientsFile);
        // A folder in its place can't be read, as a file that another program holds.
        File.Delete(ClientsFile);
        Directory.CreateDirectory(ClientsFile);
        Assert.Single(clients.Clients);   // what was there last
        Assert.ThrowsAny<Exception>(() => clients.Save(Client(id: "d"), "k2"));
        Assert.False(clients.HasKey("d"));
        Directory.Delete(ClientsFile);
        File.WriteAllText(ClientsFile, before);
        Assert.Single(clients.Clients);
    }

    [Fact]
    public void OnlyOpenAIsOwnWhisperIsMoved()
    {
        File.WriteAllText(ClientsFile, """
            {"clients": [
              {"id": "a", "kind": "openai", "base_url": "https://API.openai.com/v1/", "model": "whisper-1", "x": true},
              {"id": "b", "kind": "openai", "base_url": "https://whisper.example/v1", "model": "whisper-1"}]}
            """);
        Assert.Equal(["gpt-transcribe", "whisper-1"], Open().Clients.Select(c => c.Model));
        Assert.True((bool)JsonNode.Parse(File.ReadAllText(ClientsFile))!["clients"]![0]!["x"]!);
    }

    [Fact]
    public void TimesPresetsAndAddresses()
    {
        Assert.False(CloudClients.HasTimes(Client(model: "gpt-transcribe")));
        Assert.False(CloudClients.HasTimes(Client(model: " openai/GPT-4o-mini-transcribe")));
        Assert.True(CloudClients.HasTimes(Client()));
        Assert.True(CloudClients.HasTimes(Client("deepgram", model: "gpt-transcribe")));
        Assert.Equal("groq", CloudClients.PresetOf(Client(address: "https://api.groq.com/openai/v1")).Id);
        Assert.Equal("custom", CloudClients.PresetOf(Client()).Id);
        Assert.Matches("^[0-9a-f]{12}$", CloudClients.NewId());
        Assert.True(CloudClients.Unencrypted("http://server.example/v1"));
        Assert.False(CloudClients.Unencrypted("http://localhost:8000/v1"));
        Assert.False(CloudClients.Unencrypted("https://server.example/v1"));
    }
}
