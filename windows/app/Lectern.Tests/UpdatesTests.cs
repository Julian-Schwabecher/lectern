using System.Net;
using System.Security.Cryptography;
using System.Text.Json.Nodes;
using Lectern.Core;
using Xunit;

public class UpdatesTests : IDisposable
{
    readonly Place _place = new();
    readonly ECDsa _key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
    readonly Net _net = new();
    readonly Store _settings = new();
    readonly Host _host = new();
    readonly byte[] _installer = RandomNumberGenerator.GetBytes(300_000);
    Updates? _updates;

    public void Dispose() { _updates?.Dispose(); _key.Dispose(); _place.Dispose(); }

    string Public => Convert.ToBase64String(_key.ExportSubjectPublicKeyInfo());
    const string Releases = "https://github.com/Julian-Schwabecher/lectern/releases/download/windows-v";

    /// <summary>A feed as the release script writes it.</summary>
    JsonObject Feed(string version = "0.2.0", int minBuild = 19041, ECDsa? by = null)
    {
        var sha = Convert.ToHexStringLower(SHA256.HashData(_installer));
        var signed = System.Text.Encoding.UTF8.GetBytes($"lectern-windows-update\n1\n{version}\n{_installer.Length}\n{sha}\n{minBuild}\n");
        return new()
        {
            ["format"] = 1, ["version"] = version, ["published"] = "2027-01-05T10:00:00Z", ["url"] = $"{Releases}{version}/Lectern-Setup-{version}.exe",
            ["size"] = _installer.Length, ["sha256"] = sha, ["min_build"] = minBuild, ["notes"] = "- New",
            ["signature"] = Convert.ToBase64String((by ?? _key).SignData(signed, HashAlgorithmName.SHA256, DSASignatureFormat.Rfc3279DerSequence)),
        };
    }

    UpdateOffer? Read(JsonNode feed, params string[] keys) => UpdateFeed.Read(feed.ToJsonString(), keys.Length > 0 ? keys : [Public], new(0, 1, 0, 0), 26100);

    [Fact]
    public void ASignedNewerVersionIsOffered()
    {
        var offer = Read(Feed());
        Assert.Equal(("0.2.0", (long)_installer.Length, "- New"), (offer!.Version, offer.Size, offer.Notes));
    }

    [Theory]
    [InlineData("0.1.0")]
    [InlineData("0.0.9")]
    [InlineData("0.0.99")]
    public void AnOldFeedSentAgainIsNoOffer(string version) => Assert.Null(Read(Feed(version)));   // its signature is good

    [Fact]
    public void AnyOfTheKeysIsEnough()
    {
        using var other = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        var second = Convert.ToBase64String(other.ExportSubjectPublicKeyInfo());
        Assert.NotNull(Read(Feed(), second, Public));
        Assert.NotNull(Read(Feed(by: other), "no key", Public, second));
        Assert.Throws<InvalidDataException>(() => Read(Feed(by: other)));
        Assert.Throws<InvalidDataException>(() => UpdateFeed.Read(Feed().ToJsonString(), [], new(0, 1, 0), 26100));
    }

    [Fact]
    public void AnotherFormatOrAnOlderWindowsIsNoOffer()
    {
        var feed = Feed();
        feed["format"] = 2;
        Assert.Null(Read(feed));
        Assert.Null(Read(Feed(minBuild: 99999)));
        Assert.Null(Read(new JsonObject { ["format"] = 3 }));
    }

    [Theory]
    [InlineData("version", "0.3.0")]
    [InlineData("version", "0.2.0\n1")]
    [InlineData("sha256", "00")]
    [InlineData("signature", "AAAA")]
    [InlineData("signature", "not base64")]
    [InlineData("url", "http://github.com/Julian-Schwabecher/lectern/releases/download/windows-v0.2.0/a.exe")]
    [InlineData("url", "https://example.com/Lectern-Setup.exe")]
    [InlineData("url", "https://github.com/Julian-Schwabecher/lectern/releases/download/windows-v/../../../../../other/x.exe")]
    [InlineData("url", "https://github.com/Julian-Schwabecher/lectern/releases/download/windows-v%2e%2e/%2e%2e/x.exe")]
    [InlineData("url", null)]
    public void ChangedFeedsAreRefused(string field, string? value)
    {
        var feed = Feed();
        feed[field] = value;
        Assert.Throws<InvalidDataException>(() => Read(feed));
    }

    [Fact]
    public void ChangedNumbersAreRefused()
    {
        foreach (var field in new[] { "size", "min_build" })
        {
            var feed = Feed();
            feed[field] = 5;
            Assert.Throws<InvalidDataException>(() => Read(feed));
        }
        Assert.Throws<InvalidDataException>(() => UpdateFeed.Read("<html>", [Public], new(0, 1, 0), 26100));
        Assert.Throws<InvalidDataException>(() => UpdateFeed.Read("[]", [Public], new(0, 1, 0), 26100));
    }

    [Fact]
    public void NotesAreWordsAndHttpsLinks()
    {
        var notes = UpdateFeed.Notes("# New <script>alert(1)</script>\n\n* **One** [a](https://a.example/x) and [b](javascript:alert) ![p](https://a.example/p.png)\n---\n[c](file:///C:/x) [d](https://me@a.example/)");
        Assert.True(notes[0].Heading);
        Assert.Equal("New alert(1)", notes[0].Parts[0].Text);
        Assert.True(notes[1].Bullet);
        Assert.Equal(["https://a.example/x", "https://a.example/p.png"], notes.SelectMany(n => n.Parts).Select(p => p.Link).OfType<string>());
        Assert.DoesNotContain(notes.SelectMany(n => n.Parts), p => p.Text.Contains('<') || p.Text.Contains("**"));
    }

    // MARK: the whole way

    Updates New(params string[] keys)
    {
        _updates = new(_place.Paths, _settings, _host, _net, keys.Length > 0 ? keys : [Public]);
        _updates.Window = _ => null;
        _updates.Leave = () => { _host.Left++; return true; };
        return _updates;
    }

    void Serve(JsonObject? feed = null, byte[]? file = null)
    {
        _net.Answers[UpdateFeed.Address] = () => new(HttpStatusCode.MovedPermanently) { Headers = { Location = new("https://lecternrecord.app/windows-update.json") } };
        _net.Answers["https://lecternrecord.app/windows-update.json"] = () => new(HttpStatusCode.OK) { Content = new StringContent((feed ?? Feed()).ToJsonString()) };
        _net.Answers[$"{Releases}0.2.0/Lectern-Setup-0.2.0.exe"] = () => new(HttpStatusCode.Found) { Headers = { Location = new("https://objects.example/file") } };
        _net.Answers["https://objects.example/file"] = () => new(HttpStatusCode.OK) { Content = new ByteArrayContent(file ?? _installer) };
    }

    [Fact]
    public async Task WithoutAKeyNobodyIsAsked()
    {
        Serve();
        _updates = new(_place.Paths, _settings, _host, _net);
        await _updates.TickAsync();
        await _updates.CheckAsync();
        Assert.Equal(UpdateFeed.PublicKeys.Length == 0, _net.Asked.Count == 0);
        Assert.Equal(UpdateFeed.PublicKeys.Length == 0, _updates.Status.Phase == UpdatePhase.None);
    }

    [Fact]
    public async Task NoFeedIsNoUpdateAndNoError()
    {
        var updates = New();
        await updates.CheckAsync();
        Assert.Equal((UpdatePhase.Idle, null), (updates.Status.Phase, updates.Status.Problem));
        Assert.NotNull(updates.Status.LastCheck);
    }

    [Fact]
    public async Task ARedirectAwayFromHttpsFails()
    {
        Serve();
        _net.Answers[UpdateFeed.Address] = () => new(HttpStatusCode.MovedPermanently) { Headers = { Location = new("http://lecternrecord.app/windows-update.json") } };
        _net.Answers["http://lecternrecord.app/windows-update.json"] = () => new(HttpStatusCode.OK) { Content = new StringContent(Feed().ToJsonString()) };
        var updates = New();
        await updates.CheckAsync();
        Assert.Equal(UpdatePhase.Idle, updates.Status.Phase);
        Assert.NotNull(updates.Status.Problem);
        Assert.DoesNotContain(_net.Asked, a => a.StartsWith("http:"));
    }

    [Fact]
    public async Task ItIsDownloadedCheckedAndStartedAfterTheEnd()
    {
        Serve();
        var updates = New();
        await updates.CheckAsync();
        Assert.Equal((UpdatePhase.Offered, "0.2.0"), (updates.Status.Phase, updates.Status.Version));
        Assert.DoesNotContain(_net.Asked, a => a.Contains("releases"));   // nobody said yes yet
        await updates.InstallAsync();
        Assert.Equal((UpdatePhase.Installing, 1), (updates.Status.Phase, _host.Left));
        Assert.Null(_host.Ran);
        _host.End!();
        Assert.EndsWith("Lectern-Setup-0.2.0.exe", _host.Ran);
        Assert.Contains("/VERYSILENT", _host.With);
        Assert.Contains("/startagain=window", _host.With);
    }

    [Fact]
    public async Task AnotherFileIsThrownAway()
    {
        var other = (byte[])_installer.Clone();
        other[^1] ^= 1;
        foreach (var file in new[] { other, _installer[..^1], [.. _installer, 0] })
        {
            Serve(file: file);
            var updates = New();
            await updates.CheckAsync();
            await updates.InstallAsync();
            Assert.Equal((UpdatePhase.Offered, 0), (updates.Status.Phase, _host.Left));
            Assert.NotNull(updates.Status.Problem);
            Assert.Empty(Directory.GetFiles(Path.Combine(_place.Paths.Support, "Updates")));
        }
    }

    [Fact]
    public async Task WithoutRoomNothingIsDownloaded()
    {
        Serve();
        _host.Room = _installer.Length * 3;
        var updates = New();
        await updates.CheckAsync();
        await updates.InstallAsync();
        Assert.Equal((UpdatePhase.Offered, 0), (updates.Status.Phase, _host.Left));
        Assert.Contains("free space", updates.Status.Problem);
        Assert.DoesNotContain(_net.Asked, a => a.Contains("releases"));
    }

    [Fact]
    public async Task AFileSwappedAfterTheDownloadIsNotStarted()
    {
        Serve();
        var updates = New();
        await updates.CheckAsync();
        await updates.InstallAsync();
        var file = Directory.GetFiles(Path.Combine(_place.Paths.Support, "Updates")).Single();
        File.WriteAllBytes(file, new byte[_installer.Length]);
        Assert.Throws<InvalidDataException>(_host.End!);
        Assert.Null(_host.Ran);
    }

    [Fact]
    public async Task ARecordingOrTypedWordsHoldItUp()
    {
        Serve();
        var updates = New();
        _host.Way = "recording";
        await updates.CheckAsync();
        await updates.InstallAsync();
        Assert.Equal((UpdatePhase.Waiting, "recording", 0), (updates.Status.Phase, updates.Status.InTheWay, _host.Left));
        _host.Way = null;
        updates.Window = _ => "typed";
        await updates.TickAsync();
        Assert.Equal(("typed", 0), (updates.Status.InTheWay, _host.Left));
        updates.Window = _ => null;
        updates.Leave = () => false;   // a recording began this very moment
        await updates.TickAsync();
        Assert.Equal((UpdatePhase.Waiting, null), (updates.Status.Phase, _host.End));
        updates.Leave = () => true;
        await updates.TickAsync();
        Assert.NotNull(_host.End);
    }

    [Fact]
    public async Task ByItselfOnlyWhenSettingsSaySoAndNeverTheSameTwice()
    {
        Serve();
        _settings.Current = new() { SetUp = true, CheckForUpdates = false };
        await New().TickAsync();
        Assert.Empty(_net.Asked);
        _settings.Current = new() { SetUp = true };
        await New().TickAsync();
        Assert.Equal((UpdatePhase.Offered, 0), (_updates!.Status.Phase, _host.Left));
        var asked = _net.Asked.Count;
        await _updates.TickAsync();
        Assert.Equal(asked, _net.Asked.Count);   // once a day
        _settings.Current = _settings.Current with { InstallUpdates = true };
        await _updates.TickAsync();
        Assert.Equal(1, _host.Left);
        _host.End!();
        Assert.Contains("/startagain=background", _host.With);

        // The installer failed: the same Lectern starts again.
        var again = New();
        Assert.Contains("0.2.0 could not be installed", again.Status.Problem);
        await again.CheckAsync();
        await again.TickAsync();
        Assert.Equal((UpdatePhase.Offered, 1), (again.Status.Phase, _host.Left));
        Assert.NotNull(again.Status.Problem);
        await again.InstallAsync();   // somebody asks for it
        Assert.Equal(2, _host.Left);
    }

    [Fact]
    public async Task AnUpdateThatSetupPutOffIsOfferedAgain()
    {
        Serve();
        _settings.Current = new() { SetUp = true, InstallUpdates = true };
        await New().TickAsync();
        _host.End!();
        // Lectern was opened again and records. It starts while Setup is still about to find that out.
        _host.Way = "recording";
        var again = New();
        Assert.NotNull(again.Status.Problem);
        File.WriteAllText(Path.Combine(_place.Paths.Support, "update-postponed"), "0.2.0");
        await again.TickAsync();
        Assert.Equal((UpdatePhase.Waiting, null, 1), (again.Status.Phase, again.Status.Problem, _host.Left));
        Assert.False(File.Exists(Path.Combine(_place.Paths.Support, "update-postponed")));
        _host.Way = null;
        await again.TickAsync();
        Assert.Equal(2, _host.Left);
    }

    sealed class Net : HttpMessageHandler
    {
        public readonly Dictionary<string, Func<HttpResponseMessage>> Answers = [];
        public readonly List<string> Asked = [];
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken stop)
        {
            var at = request.RequestUri!.AbsoluteUri;
            lock (Asked) Asked.Add(at);
            return Task.FromResult(Answers.TryGetValue(at, out var answer) ? answer() : new HttpResponseMessage(HttpStatusCode.NotFound));
        }
        protected override void Dispose(bool disposing) { }   // several in one test
    }

    sealed class Store : ISettingsStore
    {
        public Settings Current { get; set; } = new() { SetUp = true };
        public event Action<Settings>? Changed;
        public void Save(Settings settings) { Current = settings; Changed?.Invoke(settings); }
    }

    sealed class Host : IUpdateHost
    {
        public Version Ours => new(0, 1, 0, 0);
        public int WindowsBuild => 26100;
        public string? Way, Ran;
        public int Left;
        public long Room = 1_000_000_000;
        public long Free(string folder) => Room;
        public Action? End;
        public IReadOnlyList<string> With = [];
        public void MakePrivate(string folder) => Directory.CreateDirectory(folder);
        public string? InTheWay(bool byItself) => Way;
        public void AtTheEnd(Action? act) => End = act;
        public void Run(string installer, IReadOnlyList<string> arguments) => (Ran, With) = (installer, arguments);
    }
}
