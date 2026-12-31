using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using Lectern.Core;
using Xunit;

/// <summary>Google on this computer: the sign-in page, the tokens and two calendars, as Google answers.</summary>
sealed class FakeGoogleServer : IDisposable
{
    readonly HttpListener _listener = new();
    public string Address { get; }
    public List<(string Path, Dictionary<string, string> Said, string? Token)> Asked { get; } = [];
    public List<JsonObject> Main { get; set; } = [];
    public List<JsonObject> Club { get; set; } = [];
    public bool Refuses { get; set; }
    public string? Challenge { get; set; }
    public int Access { get; private set; }
    public string GivenScope { get; set; } = "https://www.googleapis.com/auth/calendar.readonly";

    public FakeGoogleServer()
    {
        using (var free = new TcpListener(IPAddress.Loopback, 0))
        {
            free.Start();
            Address = $"http://127.0.0.1:{((IPEndPoint)free.LocalEndpoint).Port}/";
        }
        _listener.Prefixes.Add(Address);
        _listener.Start();
        _ = Serve();
    }

    public void Dispose() => _listener.Close();

    async Task Serve()
    {
        try
        {
            while (true)
            {
                var ask = await _listener.GetContextAsync();
                using var reader = new StreamReader(ask.Request.InputStream);
                var said = Parse(ask.Request.HttpMethod == "POST" ? await reader.ReadToEndAsync() : ask.Request.Url!.Query.TrimStart('?'));
                var path = ask.Request.Url!.AbsolutePath;
                var token = ask.Request.Headers["Authorization"];
                lock (Asked) Asked.Add((path, said, token));
                var (status, answer) = Answer(path, said, token);
                var body = Encoding.UTF8.GetBytes(answer.ToJsonString());
                (ask.Response.StatusCode, ask.Response.ContentType) = (status, "application/json");
                await ask.Response.OutputStream.WriteAsync(body);
                ask.Response.Close();
            }
        }
        catch (Exception e) when (e is HttpListenerException or ObjectDisposedException) { }
    }

    (int, JsonObject) Answer(string path, Dictionary<string, string> said, string? token)
    {
        if (path == "/token")
        {
            if (Refuses) return (400, new() { ["error"] = "invalid_grant", ["error_description"] = "Token has been expired or revoked." });
            if (said["grant_type"] == "authorization_code"
                && (said["code"] != "the-code" || Convert.ToBase64String(SHA256.HashData(Encoding.ASCII.GetBytes(said["code_verifier"]))).Replace('+', '-').Replace('/', '_').TrimEnd('=') != Challenge))
                return (400, new() { ["error"] = "invalid_request", ["error_description"] = "wrong verifier" });
            var answer = new JsonObject { ["access_token"] = $"access-{++Access}", ["expires_in"] = 3600, ["scope"] = GivenScope };
            if (said["grant_type"] == "authorization_code") answer["refresh_token"] = "refresh-secret";
            return (200, answer);
        }
        if (path == "/revoke") return (200, []);
        if (token != $"Bearer access-{Access}") return (401, new() { ["error"] = new JsonObject { ["message"] = "Invalid Credentials" } });
        if (path == "/api/users/me/calendarList")
            return (200, new() { ["items"] = new JsonArray(new JsonObject { ["id"] = "main@example.com", ["summary"] = "Main", ["primary"] = true }, new JsonObject { ["id"] = "club #1", ["summary"] = "Club" }) });
        var items = Uri.UnescapeDataString(path).Contains("club #1") ? Club : Main;
        // One on each page, so that the pages are followed.
        var at = said.TryGetValue("pageToken", out var page) ? int.Parse(page) : 0;
        var one = new JsonObject { ["items"] = new JsonArray([.. items.Skip(at).Take(1).Select(i => i.DeepClone())]) };
        if (at + 1 < items.Count) one["nextPageToken"] = $"{at + 1}";
        return (200, one);
    }

    public static Dictionary<string, string> Parse(string query) => query.Split('&', StringSplitOptions.RemoveEmptyEntries).Select(p => p.Split('=', 2))
        .ToDictionary(p => Uri.UnescapeDataString(p[0]), p => Uri.UnescapeDataString(p[1].Replace('+', ' ')));

    public static JsonObject Event(string title, string start, string end, string? series = null, string room = "", string status = "confirmed") => new()
    {
        ["summary"] = title, ["status"] = status, ["location"] = room, ["recurringEventId"] = series,
        ["start"] = new JsonObject { ["dateTime"] = start }, ["end"] = new JsonObject { ["dateTime"] = end },
    };
}

public sealed class GoogleCalendarTests : IDisposable
{
    readonly ScheduleTestFolder _folder = new();
    readonly FakeGoogleServer _server = new();
    readonly ScheduleTestClock _clock = new(new(2026, 9, 16, 12, 0, 0));
    readonly Schedule _schedule;
    readonly GoogleCalendar _google;
    readonly HttpClient _browser = new();
    readonly Bin _bin = new();
    string? _opened;
    Func<string, Task>? _instead;

    public GoogleCalendarTests()
    {
        _schedule = new(_folder.Paths, _clock, bin: _bin);
        _google = New(_schedule);
        _folder.List("Calculus", "@match: Calc, MATH101\n");
        _server.Main =
        [
            FakeGoogleServer.Event("Calc", "2026-09-14T14:00:00-04:00", "2026-09-14T15:00:00-04:00", "calc", "Hall 1130"),
            FakeGoogleServer.Event("Calc", "2026-09-21T14:00:00-04:00", "2026-09-21T15:00:00-04:00", "calc", "Hall 1130"),
            FakeGoogleServer.Event("Dentist", "2026-09-22T09:00:00-04:00", "2026-09-22T10:00:00-04:00"),
            new() { ["summary"] = "Calc", ["status"] = "confirmed", ["start"] = new JsonObject { ["date"] = "2026-09-23" } },
        ];
        _server.Club = [FakeGoogleServer.Event("Wed group", "2026-09-23T18:00:00Z", "2026-09-23T19:30:00Z", "wed", "Annex")];
    }

    public void Dispose()
    {
        _google.Dispose();
        _server.Dispose();
        _browser.Dispose();
        _folder.Dispose();
    }

    sealed class Turned : ISecretKeeper
    {
        public byte[] Protect(byte[] plain) => [.. plain.Select(b => (byte)(b ^ 0x5A))];
        public byte[] Unprotect(byte[] kept) => Protect(kept);
    }

    GoogleCalendar New(Schedule schedule) => new(_folder.Paths, new Turned(), schedule, Browse, _clock) { Api = _server.Address + "api/", RevokePage = _server.Address + "revoke" };

    /// <summary>The person at Google's page says yes, and the browser goes back to Lectern.</summary>
    void Browse(string address)
    {
        _opened = address;
        var said = FakeGoogleServer.Parse(new Uri(address).Query.TrimStart('?'));
        _server.Challenge = said["code_challenge"];
        var back = said["redirect_uri"];
        _ = _instead is { } other ? other(back + "|" + said["state"]) : Task.Run(async () =>
        {
            Assert.Equal(HttpStatusCode.NotFound, (await _browser.GetAsync($"{back}/favicon.ico")).StatusCode);
            Assert.Equal(HttpStatusCode.NotFound, (await _browser.GetAsync($"{back}/?code=forged&state=wrong")).StatusCode);
            Assert.Contains("is connected", await _browser.GetStringAsync($"{back}/?state={said["state"]}&code=the-code"));
        });
    }

    string Client() => _folder.File("client.json", new JsonObject
    {
        ["installed"] = new JsonObject { ["client_id"] = "me.apps", ["client_secret"] = "hush", ["auth_uri"] = _server.Address + "auth", ["token_uri"] = _server.Address + "token" },
    }.ToJsonString());

    async Task Connect()
    {
        _google.UseClient(Client());
        await _google.ConnectAsync().WaitAsync(TimeSpan.FromSeconds(20));
    }

    [Fact]
    public async Task ConnectsWithTheUsersOwnClientAndReadsTheClasses()
    {
        Assert.False(_google.Status.HasClient);
        await Assert.ThrowsAsync<CalendarException>(() => _google.ConnectAsync());
        Assert.Throws<CalendarException>(() => _google.UseClient(_folder.File("other.json", "{\"hello\": 1}")));
        Assert.Throws<CalendarException>(() => _google.UseClient(_folder.File("bad.json", """{"installed": {"client_id": "x", "token_uri": "https://example.com/token"}}""")));
        await Connect();

        Assert.True(_google.Status is { Connected: true, Problem: null, Busy: false });
        Assert.Contains("code_challenge_method=S256", _opened);
        Assert.DoesNotContain("hush", _opened);
        // Only the title that a word list has. All-day events and the rest of the calendar are no classes.
        Assert.Equal([new(2026, 9, 14, 14, 0, 0), new(2026, 9, 21, 14, 0, 0)], _schedule.Slots.Select(s => s.Start));
        Assert.Equal("Calculus", _schedule.Slots[0].ClassName);
        Assert.Equal("Google Calendar", _schedule.Source);
        Assert.True(_schedule.FollowsCalendar);
        Assert.True(File.Exists(Path.Combine(_folder.Paths.Support, "classes.json")));

        // The tokens can't be read in the file.
        foreach (var file in Directory.GetFiles(_folder.Paths.Support))
        {
            var text = await File.ReadAllTextAsync(file);
            Assert.DoesNotContain("refresh-secret", text);
            Assert.DoesNotContain("access-1", text);
        }
    }

    [Fact]
    public async Task ARepeatingEventBecomesALectureAndGoesAgain()
    {
        await Connect();
        var events = await _google.EventsAsync();
        Assert.Equal(["Calc Mon 14:00 Hall 1130", "Wed group Wed 14:00 Annex"], events.Select(e => $"{e.Title} {e.When} {e.Room}"));
        _google.Add(events[1], "Calculus");
        await _google.RefreshAsync();
        var slot = _schedule.Slots.Single(s => s.Start == new DateTime(2026, 9, 23, 14, 0, 0));
        Assert.Equal(("Calculus", "MATH101", "lecture", "Annex"), (slot.ClassName, slot.Course, slot.Kind, slot.Room));
        // The Mac reads the same file.
        Assert.Equal("wed", (string?)JsonNode.Parse(File.ReadAllText(Path.Combine(_folder.Paths.Support, "google-lectures.json")))![0]!["eventId"]);

        _google.Remove(_google.Lectures[0]);
        await _google.RefreshAsync();
        Assert.Equal(2, _schedule.Slots.Count);
    }

    [Fact]
    public async Task AMoveAndACancellationFollow()
    {
        await Connect();
        _server.Main[0]["status"] = "cancelled";
        _server.Main[1]["start"]!["dateTime"] = "2026-09-22T16:00:00-04:00";
        _server.Main[1]["end"]!["dateTime"] = "2026-09-22T17:00:00-04:00";
        var told = 0;
        _schedule.Changed += () => told++;
        await _google.RefreshAsync();
        Assert.Equal([new(2026, 9, 22, 16, 0, 0)], _schedule.Slots.Select(s => s.Start));
        Assert.True(told > 0);
    }

    [Fact]
    public async Task TheSignInIsRenewedAndItsEndIsSaid()
    {
        await Connect();
        _clock.Local = _clock.Local.AddHours(2);
        await _google.RefreshAsync();
        Assert.Null(_google.Status.Problem);
        Assert.Equal(2, _server.Access);
        Assert.Contains(_server.Asked, a => a.Path == "/token" && a.Said.GetValueOrDefault("refresh_token") == "refresh-secret");

        _server.Refuses = true;
        _clock.Local = _clock.Local.AddHours(2);
        await _google.RefreshAsync();
        Assert.Contains("Connect it again", _google.Status.Problem);
        Assert.Equal(2, _schedule.Slots.Count);   // what was read last stays

        // Without the internet the classes are there after a restart too.
        Assert.Equal(2, new Schedule(_folder.Paths, _clock).Slots.Count);
    }

    [Fact]
    public async Task ATimetableComesFirstAndClearingStopsTheCalendar()
    {
        await Connect();
        _schedule.Save(await _schedule.ReadTextAsync("CHEM 102 Lecture TR 13:00-13:50 Hall 1130"));
        Assert.False(_schedule.FollowsCalendar);
        await _google.RefreshAsync();
        Assert.All(_schedule.Slots, s => Assert.Equal("CHEM102", s.Course));

        _schedule.UseCalendar(replace: true);
        Assert.All(_schedule.Slots, s => Assert.Equal("Calculus", s.ClassName));

        _schedule.Clear();
        _server.Main[0]["location"] = "Hall 2";
        await _google.RefreshAsync();
        Assert.Empty(_schedule.Slots);
        Assert.Empty(new Schedule(_folder.Paths, _clock).Slots);
        _schedule.UseCalendar();
        Assert.Equal(2, _schedule.Slots.Count);
    }

    sealed class Bin : IRecycleBin
    {
        public List<string> Had { get; } = [];
        public void Recycle(IReadOnlyList<string> files) { foreach (var file in files) { Had.Add(File.ReadAllText(file)); File.Delete(file); } }
    }

    [Fact]
    public async Task ATypedTimetableIsReplacedOnlyAfterAYesAndGoesToTheBin()
    {
        _schedule.Save([new("Seminar", DayOfWeek.Friday, new(9, 0), new(10, 0), null, "lecture", null, null)]);
        Assert.Null(_schedule.Source);
        // Yes, but there is nothing to replace it with yet.
        Assert.Throws<InvalidOperationException>(() => _schedule.UseCalendar(replace: true));
        await Connect();
        Assert.Throws<InvalidOperationException>(() => _schedule.UseCalendar());
        Assert.Equal("Seminar", new Schedule(_folder.Paths, _clock).Times.Single().Class);
        Assert.Empty(_bin.Had);

        _schedule.UseCalendar(replace: true);
        Assert.True(_schedule.FollowsCalendar);
        Assert.Contains("Seminar", _bin.Had.Single());
    }

    [Fact]
    public async Task DisconnectForgetsTheSignInHereAndAtGoogle()
    {
        await Connect();
        await _google.DisconnectAsync();
        Assert.True(_google.Status is { Connected: false, HasClient: true });
        Assert.Contains(_server.Asked, a => a.Path == "/revoke" && a.Said["token"] == "refresh-secret");
        Assert.Empty(_schedule.Slots);
        Assert.False(File.Exists(Path.Combine(_folder.Paths.Support, "google-calendar-tokens.json")));
        var asked = _server.Asked.Count;
        await _google.RefreshAsync();
        Assert.Equal(asked, _server.Asked.Count);
    }

    [Fact]
    public async Task ANoAtGoogleIsSaid()
    {
        _google.UseClient(Client());
        _instead = async at => { var (back, state) = (at.Split('|')[0], at.Split('|')[1]); await _browser.GetAsync($"{back}/?state={state}&error=access_denied"); };
        var no = await Assert.ThrowsAsync<CalendarException>(() => _google.ConnectAsync().WaitAsync(TimeSpan.FromSeconds(20)));
        Assert.Contains("cancelled", no.Message);
        _instead = null;
        _server.GivenScope = "openid";
        var box = await Assert.ThrowsAsync<CalendarException>(() => _google.ConnectAsync().WaitAsync(TimeSpan.FromSeconds(20)));
        Assert.Contains("ticked", box.Message);
        Assert.False(_google.Status.Connected);
    }
}
