// Google Calendar, read with the user's own Google client (app/google_calendar.swift). Lectern ships none: it reads the client
// file that Google gives for a project. The sign-in is in the browser, with PKCE and an answer to this PC. Lectern may only read
// calendars, and the sign-in is kept encrypted for this Windows user.
using System.Globalization;
using System.Net;
using System.Net.Http.Headers;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Lectern.Core;

/// <summary>What went wrong with Google, in words for the user. Again: the sign-in no longer counts.</summary>
public sealed class CalendarException(string message, bool again = false) : Exception(message)
{
    public bool Again => again;
}

/// <summary>One time an event takes place. Series: the event that repeats, or "".</summary>
internal sealed record CalendarItem(string CalendarId, string CalendarName, string Series, string Title, DateTimeOffset Start, DateTimeOffset? End, string Room, bool Primary);

public sealed class GoogleCalendar : IGoogleCalendar, IDisposable
{
    const string Scope = "https://www.googleapis.com/auth/calendar.readonly";
    const string AuthPage = "https://accounts.google.com/o/oauth2/v2/auth", TokenPage = "https://oauth2.googleapis.com/token";
    /// <summary>How far ahead classes are read: what the week on Schedule can show.</summary>
    const int DaysAhead = 60;
    static readonly TimeSpan SignInWaits = TimeSpan.FromMinutes(5);

    readonly LecternPaths _paths;
    readonly ISecretKeeper _secrets;
    readonly Schedule _schedule;
    readonly TimeProvider _clock;
    readonly Action<string> _browser;
    readonly HttpClient _http;
    readonly Lock _gate = new();
    readonly SemaphoreSlim _one = new(1, 1);
    readonly CancellationTokenSource _over = new();
    int _busy;
    DateTime? _read;
    string? _problem;

    /// <summary>Tests set these to a server of their own.</summary>
    public string Api { get; init; } = "https://www.googleapis.com/calendar/v3/";
    public string RevokePage { get; init; } = "https://oauth2.googleapis.com/revoke";

    public event Action? Changed;

    public GoogleCalendar(LecternPaths paths, ISecretKeeper secrets, Schedule schedule, Action<string> browser, TimeProvider? clock = null, HttpMessageHandler? transport = null)
    {
        (_paths, _secrets, _schedule, _browser, _clock) = (paths, secrets, schedule, browser, clock ?? TimeProvider.System);
        _http = new HttpClient(transport ?? new SocketsHttpHandler { AllowAutoRedirect = false, UseCookies = false, ConnectTimeout = TimeSpan.FromSeconds(20) }) { Timeout = TimeSpan.FromSeconds(30) };
        _http.DefaultRequestHeaders.UserAgent.Add(new ProductInfoHeaderValue("Lectern", null));
    }

    public void Dispose()
    {
        _over.Cancel();
        _http.Dispose();
    }

    string ClientFile => Path.Combine(_paths.Support, "google-oauth.keys.json");
    string TokenFile => Path.Combine(_paths.Support, "google-calendar-tokens.json");
    string PicksFile => Path.Combine(_paths.Support, "google-lectures.json");

    public CalendarStatus Status
    {
        get { lock (_gate) return new(Client() is not null, File.Exists(TokenFile), _busy > 0, _read, _problem); }
    }

    // MARK: the client and the sign-in

    sealed record GoogleClient(string Id, string Secret, string AuthUri, string TokenUri);

    GoogleClient? Client() => Files.ReadObject(ClientFile) is { } file ? Client(file) : null;

    static GoogleClient? Client(JsonObject file)
    {
        if ((file["installed"] ?? file["web"]) is not JsonObject said) return null;
        string Said(string name, string otherwise = "") => said[name] is JsonValue v && v.TryGetValue(out string? s) && s.Length > 0 ? s : otherwise;
        var client = new GoogleClient(Said("client_id"), Said("client_secret"), Said("auth_uri", AuthPage), Said("token_uri", TokenPage));
        return client.Id.Length > 0 && IsSafe(client.AuthUri) && IsSafe(client.TokenUri) ? client : null;
    }

    /// <summary>The file names the addresses the sign-in goes to. Only HTTPS, or a test on this PC.</summary>
    static bool IsSafe(string address) => Uri.TryCreate(address, UriKind.Absolute, out var uri)
        && (uri.Scheme == Uri.UriSchemeHttps && (uri.Host.EndsWith(".google.com", StringComparison.OrdinalIgnoreCase) || uri.Host.EndsWith(".googleapis.com", StringComparison.OrdinalIgnoreCase))
            || uri.Scheme == Uri.UriSchemeHttp && uri.IsLoopback);

    public void UseClient(string file)
    {
        JsonObject? read = null;
        if (new FileInfo(file) is { Exists: true, Length: < 100_000 }) read = Files.ReadObject(file);
        if (read is null || Client(read) is not { } client)
            throw new CalendarException($"{Path.GetFileName(file)} is no Google client. It is the .json file that Google Cloud offers for an OAuth client of the type Desktop app.");
        var other = Client() is { } had && had.Id != client.Id;
        Files.WriteWhole(ClientFile, read.ToJsonString(Files.Json) + "\n");
        // A sign-in belongs to the client it was made with.
        if (other) Forget();
        Tell();
    }

    sealed record Tokens(string Access, string Refresh, DateTimeOffset Until);

    Tokens? Kept()
    {
        try
        {
            if (Files.ReadObject(TokenFile)?["protected"]?.GetValue<string>() is not { Length: > 0 } kept) return null;
            return JsonSerializer.Deserialize<Tokens>(_secrets.Unprotect(Convert.FromBase64String(kept)));
        }
        catch (Exception e) when (e is FormatException or InvalidOperationException or CryptographicException or JsonException) { return null; }
    }

    void Keep(Tokens tokens) => Files.WriteWhole(TokenFile, new JsonObject { ["protected"] = Convert.ToBase64String(_secrets.Protect(JsonSerializer.SerializeToUtf8Bytes(tokens))) }.ToJsonString() + "\n");

    void Forget()
    {
        if (File.Exists(TokenFile)) Files.Retry(() => File.Delete(TokenFile));
        lock (_gate) (_read, _problem) = (null, null);
        _schedule.SetCalendar(null);
    }

    static string Url64(byte[] bytes) => Convert.ToBase64String(bytes).Replace('+', '-').Replace('/', '_').TrimEnd('=');

    public async Task ConnectAsync(CancellationToken stop = default)
    {
        var client = Client() ?? throw new CalendarException("Choose your Google client file first.");
        using var over = CancellationTokenSource.CreateLinkedTokenSource(stop, _over.Token);
        over.CancelAfter(SignInWaits);
        await Working(async () =>
        {
            var verifier = Url64(RandomNumberGenerator.GetBytes(32));
            var state = Url64(RandomNumberGenerator.GetBytes(16));
            var listener = new TcpListener(IPAddress.Loopback, 0);
            listener.Start();
            try
            {
                var back = $"http://127.0.0.1:{((IPEndPoint)listener.LocalEndpoint).Port}";
                _browser(client.AuthUri + "?" + Form(("client_id", client.Id), ("redirect_uri", back), ("response_type", "code"), ("scope", Scope), ("access_type", "offline"), ("prompt", "consent"),
                    ("state", state), ("code_challenge", Url64(SHA256.HashData(Encoding.ASCII.GetBytes(verifier)))), ("code_challenge_method", "S256")));
                string code;
                try { code = await Answer(listener, state, over.Token).ConfigureAwait(false); }
                catch (OperationCanceledException) when (!stop.IsCancellationRequested && !_over.IsCancellationRequested) { throw new CalendarException("Nobody finished the sign-in in the browser. Try again."); }
                var said = await Post(client.TokenUri, over.Token, ("client_id", client.Id), ("client_secret", client.Secret), ("code", code), ("code_verifier", verifier),
                    ("grant_type", "authorization_code"), ("redirect_uri", back)).ConfigureAwait(false);
                // The person can leave out the box for the calendar on Google's page.
                if (Text(said, "scope") is { Length: > 0 } scope && !scope.Split(' ').Contains(Scope))
                    throw new CalendarException("Google was not allowed to show Lectern your calendars. Connect again, and leave the box for your calendars ticked.");
                Keep(TokensOf(said, null) ?? throw new CalendarException("Google did not finish the sign-in."));
            }
            finally { listener.Stop(); }
        }).ConfigureAwait(false);
        await RefreshAsync(stop).ConfigureAwait(false);
    }

    /// <summary>The code that Google sends to this PC through the browser. Other requests, such as for an icon, get a no.</summary>
    static async Task<string> Answer(TcpListener listener, string state, CancellationToken stop)
    {
        while (true)
        {
            using var client = await listener.AcceptTcpClientAsync(stop).ConfigureAwait(false);
            using var patience = CancellationTokenSource.CreateLinkedTokenSource(stop);
            patience.CancelAfter(TimeSpan.FromSeconds(10));   // a browser can open a connection and say nothing on it
            try
            {
                using var stream = client.GetStream();
                var buffer = new byte[16_384];
                var length = 0;
                while (length < buffer.Length && !buffer.AsSpan(0, length).Contains((byte)'\n'))
                {
                    var got = await stream.ReadAsync(buffer.AsMemory(length), patience.Token).ConfigureAwait(false);
                    if (got == 0) break;
                    length += got;
                }
                var target = Encoding.ASCII.GetString(buffer, 0, length).Split('\n')[0].Split(' ') is ["GET", var asked, ..] ? asked : "";
                var said = target.StartsWith("/?") ? Query(target[2..]) : [];
                var mine = said.GetValueOrDefault("state") == state && (said.ContainsKey("code") || said.ContainsKey("error"));
                var words = !mine ? "Not found" : said.ContainsKey("code") ? "Google Calendar is connected. You can close this tab and go back to Lectern." : "Google Calendar was not connected. You can close this tab.";
                await stream.WriteAsync(Encoding.UTF8.GetBytes($"HTTP/1.1 {(mine ? "200 OK" : "404 Not Found")}\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: {Encoding.UTF8.GetByteCount(words)}\r\nConnection: close\r\n\r\n{words}"), patience.Token).ConfigureAwait(false);
                if (!mine) continue;
                return said.GetValueOrDefault("code") ?? throw new CalendarException("The sign-in was cancelled.");
            }
            catch (Exception e) when (e is IOException or SocketException || e is OperationCanceledException && !stop.IsCancellationRequested) { }
        }
    }

    static Dictionary<string, string> Query(string query)
    {
        var said = new Dictionary<string, string>();
        foreach (var part in query.Split('&'))
            if (part.Split('=', 2) is [var name, var value]) said[Uri.UnescapeDataString(name)] = Uri.UnescapeDataString(value.Replace('+', ' '));
        return said;
    }

    static string Form(params (string Name, string Value)[] fields) => string.Join("&", fields.Where(f => f.Value.Length > 0).Select(f => $"{f.Name}={Uri.EscapeDataString(f.Value)}"));

    static string? Text(JsonObject? from, string name) => from?[name] is JsonValue v && v.TryGetValue(out string? s) ? s : null;

    Tokens? TokensOf(JsonObject said, Tokens? had)
    {
        if (Text(said, "access_token") is not { Length: > 0 } access) return null;
        var seconds = said["expires_in"] is JsonValue v && v.TryGetValue(out double s) ? s : 3600;
        return new(access, Text(said, "refresh_token") is { Length: > 0 } fresh ? fresh : had?.Refresh ?? "", _clock.GetUtcNow().AddSeconds(seconds));
    }

    async Task<string> Access(CancellationToken stop)
    {
        var kept = Kept() ?? throw new CalendarException("Google Calendar is not connected.", again: true);
        if (kept.Until > _clock.GetUtcNow().AddMinutes(2)) return kept.Access;
        if (kept.Refresh.Length == 0 || Client() is not { } client) throw new CalendarException("Google no longer lets Lectern read your calendar. Connect it again.", again: true);
        var said = await Post(client.TokenUri, stop, ("client_id", client.Id), ("client_secret", client.Secret), ("refresh_token", kept.Refresh), ("grant_type", "refresh_token")).ConfigureAwait(false);
        var next = TokensOf(said, kept) ?? throw new CalendarException("Google gave no access. Try again later.");
        // Not after a disconnect in the meantime.
        lock (_gate) if (File.Exists(TokenFile)) Keep(next);
        return next.Access;
    }

    public async Task DisconnectAsync()
    {
        var kept = Kept();
        Forget();   // first here, also when Google can't be reached
        Tell();
        if (kept is null) return;
        try
        {
            using var form = new StringContent(Form(("token", kept.Refresh.Length > 0 ? kept.Refresh : kept.Access)), Encoding.ASCII, "application/x-www-form-urlencoded");
            using var _ = await _http.PostAsync(RevokePage, form).ConfigureAwait(false);
        }
        catch (Exception e) when (e is HttpRequestException or OperationCanceledException or ObjectDisposedException) { Log.Write("google calendar: the sign-in is forgotten here, but Google could not be told"); }
    }

    // MARK: asking Google. What it says about an error is shown, never the token or the address with it.

    async Task<JsonObject> Post(string address, CancellationToken stop, params (string, string)[] fields)
    {
        using var ask = new HttpRequestMessage(HttpMethod.Post, address) { Content = new StringContent(Form(fields), Encoding.ASCII, "application/x-www-form-urlencoded") };
        return await Send(ask, stop).ConfigureAwait(false);
    }

    async Task<JsonObject> Send(HttpRequestMessage ask, CancellationToken stop)
    {
        try
        {
            using var answer = await _http.SendAsync(ask, stop).ConfigureAwait(false);
            JsonObject? said = null;
            try { said = JsonNode.Parse(await answer.Content.ReadAsStringAsync(stop).ConfigureAwait(false)) as JsonObject; }
            catch (JsonException) { }
            if (answer.IsSuccessStatusCode && said is not null) return said;
            if (Text(said, "error") == "invalid_grant" || answer.StatusCode == HttpStatusCode.Unauthorized)
                throw new CalendarException("Google no longer lets Lectern read your calendar. Connect it again.", again: true);
            var why = Text(said?["error"] as JsonObject, "message") ?? Text(said, "error_description") ?? Text(said, "error");
            throw new CalendarException(why is null ? $"Google Calendar did not answer as expected ({(int)answer.StatusCode})." : $"Google Calendar says: {(why.Length > 200 ? why[..200] + "…" : why)}");
        }
        catch (OperationCanceledException) when (!stop.IsCancellationRequested && !_over.IsCancellationRequested) { throw new CalendarException("Google Calendar did not answer in time."); }
        catch (Exception e) when (e is HttpRequestException or IOException) { throw new CalendarException("Google Calendar could not be reached. Check your internet connection."); }
    }

    async Task<List<JsonObject>> Pages(string path, string query, string access, CancellationToken stop)
    {
        List<JsonObject> all = [];
        var page = "";
        for (var n = 0; n < 40; n++)
        {
            using var ask = new HttpRequestMessage(HttpMethod.Get, Api + path + "?" + query + (page.Length > 0 ? "&pageToken=" + Uri.EscapeDataString(page) : ""));
            ask.Headers.Authorization = new("Bearer", access);
            var said = await Send(ask, stop).ConfigureAwait(false);
            all.AddRange((said["items"] as JsonArray ?? []).OfType<JsonObject>());
            page = Text(said, "nextPageToken") ?? "";
            if (page.Length == 0) return all;
        }
        // Part of a calendar would look like cancelled classes.
        throw new CalendarException("There are too many events in your Google calendars for Lectern.");
    }

    /// <summary>Every time an event takes place, in all calendars.</summary>
    async Task<List<CalendarItem>> Items(DateTimeOffset from, DateTimeOffset to, CancellationToken stop)
    {
        var access = await Access(stop).ConfigureAwait(false);
        List<CalendarItem> found = [];
        static string At(DateTimeOffset t) => Uri.EscapeDataString(t.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture));
        foreach (var calendar in await Pages("users/me/calendarList", "maxResults=250", access, stop).ConfigureAwait(false))
        {
            if (Text(calendar, "id") is not { Length: > 0 } id) continue;
            // Its events can't be read, only when it is busy.
            if (Text(calendar, "accessRole") == "freeBusyReader") continue;
            var primary = calendar["primary"] is JsonValue p && p.TryGetValue(out bool yes) && yes;
            var name = Text(calendar, "summaryOverride") ?? Text(calendar, "summary") ?? "Google Calendar";
            foreach (var e in await Pages($"calendars/{Uri.EscapeDataString(id)}/events", $"singleEvents=true&orderBy=startTime&maxResults=250&timeMin={At(from)}&timeMax={At(to)}", access, stop).ConfigureAwait(false))
                if (Item(e, id, name, primary) is { } item) found.Add(item);
        }
        return found;
    }

    static CalendarItem? Item(JsonObject e, string calendar, string name, bool primary)
    {
        static DateTimeOffset? Time(JsonNode? at) => Text(at as JsonObject, "dateTime") is { } t && DateTimeOffset.TryParse(t, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var when) ? when : null;
        if (Text(e, "status") == "cancelled" || Text(e, "summary")?.Trim() is not { Length: > 0 } title || Time(e["start"]) is not { } start) return null;   // all day has a date only
        return new(calendar, name, Text(e, "recurringEventId") ?? "", title, start, Time(e["end"]), (Text(e, "location") ?? "").Trim(), primary);
    }

    // MARK: repeating events as lectures

    public IReadOnlyList<LecturePick> Lectures => Files.ReadJson<List<LecturePick>>(PicksFile)?.Where(p => p is { EventId: not null, ClassName: not null }).ToList() ?? [];

    public void Add(RepeatingEvent one, string cls) =>
        SavePicks([.. Lectures.Where(p => p.EventId != one.EventId || p.Source != "google"), new(one.EventId, one.CalendarId, one.Title, cls)]);

    public void Remove(LecturePick one) => SavePicks([.. Lectures.Where(p => p != one)]);

    void SavePicks(IReadOnlyList<LecturePick> picks)
    {
        Files.WriteJson(PicksFile, picks);
        Tell();
        _ = RefreshAsync();
    }

    public async Task<IReadOnlyList<RepeatingEvent>> EventsAsync(CancellationToken stop = default)
    {
        IReadOnlyList<RepeatingEvent> found = [];
        await Working(async () =>
        {
            var now = _clock.GetUtcNow();
            found = [.. (await Items(now, now.AddDays(56), stop).ConfigureAwait(false)).Where(i => i.Series.Length > 0)
                .GroupBy(i => (i.CalendarId, i.Series)).Select(g => g.MinBy(i => i.Start)!)
                .Select(i => new RepeatingEvent(i.Series, i.CalendarId, i.CalendarName, i.Title, Local(i.Start).ToString("ddd HH:mm", CultureInfo.InvariantCulture), i.Room))
                .OrderBy(e => e.Title, StringComparer.CurrentCultureIgnoreCase).ThenBy(e => e.When, StringComparer.Ordinal)];
        }).ConfigureAwait(false);
        return found;
    }

    DateTime Local(DateTimeOffset at) => TimeZoneInfo.ConvertTime(at, _clock.LocalTimeZone).DateTime;

    // MARK: the class times

    public async Task RefreshAsync(CancellationToken stop = default)
    {
        if (!File.Exists(TokenFile)) return;
        using var over = CancellationTokenSource.CreateLinkedTokenSource(stop, _over.Token);
        try
        {
            await Working(async () =>
            {
                var now = _clock.GetLocalNow();
                var first = new DateTime(now.Year, now.Month, 1).AddMonths(-1);
                var from = new DateTimeOffset(first, _clock.LocalTimeZone.GetUtcOffset(first));
                var items = await Items(from, now.AddDays(DaysAhead), over.Token).ConfigureAwait(false);
                var picks = Lectures.Where(p => p.Source == "google").ToList();
                // A timetable has the names, so its titles are read only in the main calendar. A chosen event can be in any.
                // As they are in the calendar now: what moved or was cancelled follows by itself.
                var times = items.Select(i => (Item: i, Pick: i.Series.Length == 0 ? null : picks.FirstOrDefault(p => p.EventId == i.Series)))
                    .Where(x => x.Pick is not null || x.Item.Primary)
                    .Select(x => new CalendarTime(Local(x.Item.Start), x.Item.End is { } end ? Local(end) : null, x.Item.Title, x.Item.Room, x.Pick?.ClassName, x.Pick?.Kind)).ToList();
                lock (_gate)
                {
                    if (!File.Exists(TokenFile)) return;   // disconnected in the meantime
                    (_read, _problem) = (now.DateTime, null);
                }
                _schedule.SetCalendar(times);
                Log.Write($"record-reminder: {times.Count} events read from Google Calendar");
            }).ConfigureAwait(false);
        }
        catch (OperationCanceledException) { }
        catch (Exception e) when (e is CalendarException || Files.IsBusy(e) || e is JsonException or CryptographicException or ObjectDisposedException)
        {
            // The class times that are here stay.
            lock (_gate) _problem = e is CalendarException ? e.Message : "The class times from Google Calendar could not be kept on this PC.";
            Log.Write($"record-reminder: could not read Google Calendar ({e.Message})");
            Tell();
        }
    }

    /// <summary>One thing at a time, and the window sees that something is going on.</summary>
    async Task Working(Func<Task> work)
    {
        lock (_gate) _busy++;
        Tell();
        try
        {
            await _one.WaitAsync(_over.Token).ConfigureAwait(false);
            try { await work().ConfigureAwait(false); }
            finally { _one.Release(); }
        }
        finally
        {
            lock (_gate) _busy--;
            Tell();
        }
    }

    void Tell() => Changed?.Invoke();
}
