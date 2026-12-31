// The optional Lectern account: the calls to the server and the sign-in. See Contracts.Account.cs and research_notes/accounts/protocol.md.
// The sign-in is Supabase Auth's: https://supabase.com/docs/reference/self-hosting-auth
//
// Nothing here logs, and no error says more than a number and a sentence written here: not the address of a person, a code, a
// token or what the server answered.
using System.Net;
using System.Net.Http.Headers;
using System.Security.Authentication;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Lectern.Core;

public sealed class AccountClient : IAccountServer, IDisposable
{
    /// <summary>RenewAt: a little before the access token runs out.</summary>
    sealed record Session(string Access, string Refresh, DateTimeOffset RenewAt, AccountPerson Person)
    {
        public override string ToString() => "Session";
    }

    readonly Uri _base;
    readonly string _appKey;
    readonly IAccountSecrets _secrets;
    readonly HttpClient _wire;
    readonly double _patience;
    readonly Lock _gate = new();

    Session? _session;
    bool _loaded;     // whether _session is what the file has
    bool _unsaved;    // the newest tokens could not be written, so try again
    int _turn;        // counts sign-ins and sign-outs: an answer for an earlier one no longer counts
    Task<Session>? _renewing;

    /// <summary>Throws when the address isn't one to send a sign-in to. `patience`: seconds without any sign of the server.</summary>
    public AccountClient(AccountConfig config, IAccountSecrets secrets, double patience = 30)
    {
        Uri.TryCreate(config.Url, UriKind.Absolute, out var url);
        if (url is null || url.Host == "" || url.Scheme != "https" && !(url.Scheme == "http" && (url.Host is "127.0.0.1" or "localhost")))
            throw new AccountException(AccountProblem.Other, "The address of the account server has to begin with https.");
        if (url.UserInfo != "" || url.Query != "" || url.Fragment != "")
            throw new AccountException(AccountProblem.Other, "The address of the account server has more in it than an address.");
        _base = url.AbsoluteUri.EndsWith('/') ? url : new(url.AbsoluteUri + "/");
        (_appKey, _secrets, _patience) = (config.AppKey, secrets, patience);
        _wire = new(new SocketsHttpHandler
        {
            AllowAutoRedirect = false,   // none of the calls has one, and the next address would get the token
            UseCookies = false,
            Credentials = null,
            ConnectTimeout = TimeSpan.FromSeconds(patience),
            PooledConnectionLifetime = TimeSpan.FromMinutes(5),
            SslOptions = new() { EnabledSslProtocols = SslProtocols.Tls12 | SslProtocols.Tls13 },
        }) { Timeout = Timeout.InfiniteTimeSpan };
    }

    public void Dispose() => _wire.Dispose();

    static AccountException Unreadable() => new(AccountProblem.Other, "The account server gave an answer that Lectern doesn't understand.");

    public AccountPerson? Person() { lock (_gate) return Current()?.Person; }

    // MARK: signing in

    public async Task AskForCodeAsync(string email, CancellationToken stop = default)
    {
        var answer = await Send("auth/v1/otp", new() { ["email"] = email.Trim(), ["create_user"] = true }, stop: stop);
        if (answer.Status == 200) return;
        throw answer.Reason switch
        {
            "validation_failed" or "email_address_invalid" => new(AccountProblem.Other, "The server doesn't take this email address."),
            "otp_disabled" or "signup_disabled" or "email_provider_disabled" or "email_address_not_authorized" => new(AccountProblem.NotAllowed),
            _ => answer.SignInError,
        };
    }

    public async Task SignInAsync(string email, string code, CancellationToken stop = default)
    {
        var typed = code.Where(c => !char.IsWhiteSpace(c) && c != '-').ToList();
        if (typed.Count != 6 || typed.Any(c => !char.IsDigit(c))) throw new AccountException(AccountProblem.WrongCode);
        var token = string.Concat(typed.Select(c => (int)char.GetNumericValue(c)));
        int mine;
        lock (_gate) mine = _turn;
        var answer = await Send("auth/v1/verify", new() { ["type"] = "email", ["email"] = email.Trim(), ["token"] = token }, stop: stop);
        if (answer.Status != 200)
            throw answer.Reason is "wrong_code" or "otp_expired" or "validation_failed" ? new(AccountProblem.WrongCode) : answer.SignInError;
        var made = SessionOf(answer, null);
        lock (_gate)
        {
            if (mine != _turn) throw new AccountException(AccountProblem.SignedOut);   // signed out, or in again, meanwhile
            // Without the file the person would be signed out at the next start, and not know why.
            _secrets.Write(AccountSecret.Session, JsonSerializer.SerializeToUtf8Bytes(made));
            _turn++;
            (_session, _loaded, _unsaved, _renewing) = (made, true, false, null);
        }
    }

    public async Task SignOutAsync()
    {
        Session? old = null;
        Task<Session>? underway;
        lock (_gate)
        {
            _turn++;
            try { old = Current(); } catch (AccountException) { }
            underway = _renewing;
            Forget();
        }
        // Telling the server is a courtesy: offline, the tokens are gone from this PC all the same.
        if (underway is not null) try { old = await underway; } catch (AccountException) { }
        if (old is null) return;
        try
        {
            // "local": the other computers stay signed in.
            async Task<bool> Leave(string access) => (await Send("auth/v1/logout?scope=local", [], access, 10)).Status is not (401 or 403);
            if (old.RenewAt > DateTimeOffset.UtcNow && await Leave(old.Access)) return;
            // The access token has run out, and the server wants one that counts.
            var answer = await Send("auth/v1/token?grant_type=refresh_token", new() { ["refresh_token"] = old.Refresh }, patience: 10);
            if (answer.Status == 200) await Leave(SessionOf(answer, old).Access);
        }
        catch (AccountException) { }
    }

    /// <summary>With the lock held.</summary>
    void Forget()
    {
        (_session, _loaded, _unsaved, _renewing) = (null, true, false, null);
        try { _secrets.Remove(AccountSecret.Session); } catch (AccountException) { }
    }

    // MARK: tokens

    /// <summary>With the lock held.</summary>
    Session? Current()
    {
        if (!_loaded) (_session, _loaded) = (Read(), true);
        return _session;
    }

    /// <summary>One that can't be read as a session is none: signing in again replaces it.</summary>
    Session? Read()
    {
        if (_secrets.Read(AccountSecret.Session) is not { } kept) return null;
        try { return JsonSerializer.Deserialize<Session>(kept) is { Access: not null, Refresh: not null, Person: { Id: not null, Email: not null } } read ? read : null; }
        catch (JsonException) { return null; }
    }

    /// <summary>An access token that should still count. `refused`: one the server has just turned down.</summary>
    async Task<string> Access(string? refused, CancellationToken stop)
    {
        Task<Session> task;
        lock (_gate)
        {
            var now = Current() ?? throw new AccountException(AccountProblem.SignedOut);
            if (_unsaved) Save(now);
            if (now.Access != refused && now.RenewAt > DateTimeOffset.UtcNow) return now.Access;
            // A refresh token counts once, so everyone who needs a new one waits for the same call. It is a task of its own:
            // when the one who began it is cancelled, the others still get their answer.
            task = _renewing ??= Renew(now, _turn);
        }
        return (await task.WaitAsync(stop)).Access;
    }

    /// <summary>When the app quits between the server's answer and Save, the file still has the old refresh token. The server takes the
    /// one directly before the newest and hands out the newest again, so nothing is lost. That is also why a new one is saved
    /// before it is used.</summary>
    async Task<Session> Renew(Session old, int mine)
    {
        await Task.Yield();   // not with the lock held
        try
        {
            var answer = await Send("auth/v1/token?grant_type=refresh_token", new() { ["refresh_token"] = old.Refresh });
            if (answer.Status == 200)
            {
                var made = SessionOf(answer, old);
                lock (_gate)
                    if (mine == _turn)
                    {
                        _session = made;
                        Save(made);
                    }
                return made;
            }
            // Otherwise the sign-in itself was not judged. The tokens stay.
            if (answer.Reason is not ("refresh_token_not_found" or "refresh_token_already_used" or "session_not_found" or "session_expired"
                or "user_banned" or "user_not_found" or "bad_jwt" or "validation_failed" or "invalid_grant")) throw answer.SignInError;
            lock (_gate)
            {
                if (mine != _turn) throw new AccountException(AccountProblem.SignedOut);
                // Another copy of Lectern may have been faster.
                Session? other = null;
                try { other = Read(); } catch (AccountException) { }
                if (other is not null && other.Refresh != old.Refresh && other.Person == old.Person) return _session = other;
                Forget();
            }
            throw new AccountException(AccountProblem.SignedOut);
        }
        finally { lock (_gate) if (mine == _turn) _renewing = null; }
    }

    /// <summary>With the lock held.</summary>
    void Save(Session made)
    {
        try { _secrets.Write(AccountSecret.Session, JsonSerializer.SerializeToUtf8Bytes(made)); _unsaved = false; }
        catch (AccountException) { _unsaved = true; }
    }

    static Session SessionOf(Answer answer, Session? old)
    {
        var said = answer.Json();
        try
        {
            string access = said["access_token"]?.GetValue<string>() ?? "", refresh = said["refresh_token"]?.GetValue<string>() ?? "";
            var user = said["user"];
            var id = user?["id"]?.GetValue<string>() ?? old?.Person.Id;
            if (id is null || access == "" || refresh == "") throw Unreadable();
            // From how long it counts and not until when: this PC's clock may be wrong.
            var lasts = Math.Clamp(said["expires_in"]?.GetValue<double>() ?? 3600, 0, 86400 * 365);
            return new(access, refresh, DateTimeOffset.UtcNow.AddSeconds(Math.Max(lasts - 60, lasts / 2)), new(id, user?["email"]?.GetValue<string>() ?? old?.Person.Email ?? ""));
        }
        catch (Exception e) when (e is InvalidOperationException or FormatException) { throw Unreadable(); }
    }

    // MARK: the functions

    async Task<JsonObject> Call(string function, JsonObject? arguments, CancellationToken stop)
    {
        var path = "rest/v1/rpc/" + function;
        arguments ??= [];
        var token = await Access(null, stop);
        var answer = await Send(path, arguments, token, stop: stop);
        if (answer.Status == 401) answer = await Send(path, arguments, await Access(token, stop), stop: stop);   // nothing was done, so it can simply be said again
        if (answer.Status != 200) throw answer.Error;
        var said = answer.Json();
        return Text(said, "status") switch
        {
            "wrong_epoch" => throw new AccountException(AccountProblem.WrongEpoch),
            "too_big" => throw new AccountException(AccountProblem.TooBig),
            "full" => throw new AccountException(AccountProblem.Full),
            _ => said,
        };
    }

    /// <summary>Higher than any number gets by counting.</summary>
    const long Most = 1L << 53;

    static string? Text(JsonObject said, string name) => said[name] is JsonValue v && v.TryGetValue<string>(out var text) ? text : null;
    static long? Number(JsonObject said, string name) => said[name] is JsonValue v && v.TryGetValue<long>(out var n) ? n : null;

    /// <summary>Postgres puts a line break after every 76 characters, which .NET leaves out too.</summary>
    static byte[]? Bytes(string? base64)
    {
        try { return base64 is null ? null : Convert.FromBase64String(base64); } catch (FormatException) { return null; }
    }

    public async Task<AccountHello> HelloAsync(CancellationToken stop = default)
    {
        var said = await Call("hello", null, stop);
        if (Number(said, "protocol") is not { } version || Number(said, "bytes_used") is not { } used || Number(said, "bytes_allowed") is not { } allowed) throw Unreadable();
        var check = Bytes(Text(said, "key_check"));
        if (said["key_check"] is not null && check is null) throw Unreadable();
        return new((int)Math.Clamp(version, 0, int.MaxValue), Text(said, "epoch"), check, Number(said, "last_seq") ?? 0, used, allowed);
    }

    public async Task<string?> StartAsync(byte[] keyCheck, CancellationToken stop = default)
    {
        var said = await Call("start_account", new() { ["key_check"] = Convert.ToBase64String(keyCheck) }, stop);
        return Text(said, "status") switch { "exists" => null, "started" when Text(said, "epoch") is { } epoch => epoch, _ => throw Unreadable() };
    }

    public async Task<AccountPut> PutAsync(string epoch, string id, long baseRev, string writeId, byte[]? body, CancellationToken stop = default)
    {
        var said = await Call("put", new()
        {
            ["epoch"] = epoch, ["id"] = id, ["base_rev"] = baseRev, ["write_id"] = writeId, ["deleted"] = body is null,
            ["body"] = body is null ? null : Convert.ToBase64String(body),
        }, stop);
        return (Text(said, "status"), Number(said, "rev"), Number(said, "seq")) switch
        {
            ("saved", { } rev, { } seq) when rev == baseRev + 1 && seq < Most => new(true, rev, seq),
            ("conflict", { } rev, _) => new(false, rev, 0),
            _ => throw Unreadable(),
        };
    }

    public async Task<AccountChanges> ChangesAsync(string epoch, long after, int max, CancellationToken stop = default)
    {
        var said = await Call("changes", new() { ["epoch"] = epoch, ["after_seq"] = after, ["max_count"] = max }, stop);
        if (Text(said, "status") != "ok" || said["records"] is not JsonArray records || said["more"] is not JsonValue m || !m.TryGetValue<bool>(out var more) || more && records.Count == 0) throw Unreadable();
        var (last, all) = (after, new List<AccountRecord>());
        foreach (var one in records)
        {
            // Out of order, one could be missed for good.
            if (one is not JsonObject r || Text(r, "id") is not { } id || Number(r, "rev") is not (> 0 and < Most and var rev) || Number(r, "seq") is not (< Most and var seq) || seq <= last
                || Text(r, "write_id") is not { } writeId || r["deleted"] is not JsonValue d || !d.TryGetValue<bool>(out var deleted)) throw Unreadable();
            last = seq;
            // A body that is missing or unreadable is an empty one, which no key opens: one broken record must not hold up the rest.
            all.Add(new(id, rev, seq, writeId, deleted, deleted ? null : Bytes(Text(r, "body")) ?? []));
        }
        return new(all, more);
    }

    public async Task<string> ResetAsync(string epoch, byte[] keyCheck, CancellationToken stop = default)
    {
        var said = await Call("reset_account", new() { ["epoch"] = epoch, ["new_key_check"] = Convert.ToBase64String(keyCheck) }, stop);
        return Text(said, "status") == "reset" && Text(said, "epoch") is { } made ? made : throw Unreadable();
    }

    /// <summary>SignedOut can also mean that an earlier try did it and its answer was lost.</summary>
    public async Task DeleteAccountAsync(CancellationToken stop = default)
    {
        int mine;
        lock (_gate) mine = _turn;
        if (Text(await Call("delete_account", null, stop), "status") != "deleted") throw Unreadable();
        lock (_gate)
        {
            if (mine != _turn) return;   // someone else has signed in meanwhile
            _turn++;
            Forget();
        }
    }

    // MARK: sending

    const long MostAnswered = 64 << 20;   // `changes` sends about 11 MB, or one record of that size

    sealed class Answer
    {
        public int Status;
        public double? Wait;           // Retry-After
        public byte[] Body = [];
        public string Reason = "";     // the server's name for what is wrong

        /// <summary>For the calls that need no access token: there, 401 is about the app key.</summary>
        public AccountException SignInError => Status == 401 ? new(AccountProblem.NotAllowed) : Error;

        public AccountException Error => Status switch
        {
            >= 300 and < 400 => new(AccountProblem.Other, "The account server sent Lectern to another address."),
            401 => new(AccountProblem.SignedOut),
            403 => new(AccountProblem.NotAllowed),
            408 => new(AccountProblem.Offline),
            413 => new(AccountProblem.TooBig),
            429 or 502 or 503 or 504 => new(AccountProblem.Busy, wait: Wait ?? 60),   // Supabase Auth doesn't say how long. It sends a code once a minute
            _ => new(AccountProblem.Other, $"The account server answered with error {Status}."),
        };

        public JsonObject Json()
        {
            JsonNode? read;
            // A page instead of an answer: the sign-in of a café's network, or half an answer.
            try { read = JsonNode.Parse(Body); } catch (JsonException) { throw new AccountException(AccountProblem.Offline); }
            return read as JsonObject ?? throw Unreadable();
        }
    }

    /// <summary>Seconds, or a date. At least 1 s, and at most a day whatever it says.</summary>
    internal static double? Seconds(string text)
    {
        double? wait = double.TryParse(text.Trim(), System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var s) ? s
            : DateTimeOffset.TryParseExact(text.Trim(), "r", System.Globalization.CultureInfo.InvariantCulture, default, out var date) ? (date - DateTimeOffset.UtcNow).TotalSeconds : null;
        return wait is { } w && !double.IsNaN(w) ? Math.Clamp(w, 1, 86400) : null;
    }

    async Task<Answer> Send(string path, JsonObject body, string? access = null, double? patience = null, CancellationToken stop = default)
    {
        using var ask = new HttpRequestMessage(HttpMethod.Post, new Uri(_base.AbsoluteUri + path));
        ask.Content = new ByteArrayContent(Encoding.UTF8.GetBytes(body.ToJsonString())) { Headers = { ContentType = new("application/json") } };
        ask.Headers.Accept.Add(new("application/json"));
        ask.Headers.TryAddWithoutValidation("User-Agent", "Lectern");
        ask.Headers.TryAddWithoutValidation("Accept-Language", "en");   // the same for everybody
        ask.Headers.TryAddWithoutValidation("apikey", _appKey);
        if (access is not null) ask.Headers.Authorization = new AuthenticationHeaderValue("Bearer", access);

        // As long as something arrives it goes on, up to ten minutes for the largest record on a slow connection. What is sent
        // tells nothing about how far it is, so that has the time of a slow line.
        var quiet = TimeSpan.FromSeconds(patience ?? _patience);
        using var late = CancellationTokenSource.CreateLinkedTokenSource(stop);
        late.CancelAfter(quiet + TimeSpan.FromSeconds(Math.Min(570, ask.Content.Headers.ContentLength.GetValueOrDefault() / 20_000.0)));
        var end = DateTime.UtcNow.AddSeconds(Math.Max(600, quiet.TotalSeconds));
        try
        {
            using var said = await _wire.SendAsync(ask, HttpCompletionOption.ResponseHeadersRead, late.Token);
            using var all = new MemoryStream();
            await using var from = await said.Content.ReadAsStreamAsync(late.Token);
            var piece = new byte[1 << 16];
            while (true)
            {
                late.CancelAfter(quiet);
                var n = await from.ReadAsync(piece, late.Token);
                if (n == 0) break;
                if (all.Length + n > MostAnswered) throw Unreadable();
                if (DateTime.UtcNow > end) throw new AccountException(AccountProblem.Offline);
                all.Write(piece, 0, n);
            }
            var answer = new Answer { Status = (int)said.StatusCode, Body = all.ToArray(), Wait = said.Headers.TryGetValues("Retry-After", out var after) ? Seconds(after.First()) : null };
            if (answer.Status >= 400) answer.Reason = ReasonIn(answer.Body);
            return answer;
        }
        catch (OperationCanceledException) when (stop.IsCancellationRequested) { throw; }
        catch (HttpRequestException e) when (e.HttpRequestError == HttpRequestError.SecureConnectionError && e.InnerException is AuthenticationException)
        {
            throw new AccountException(AccountProblem.Other, "The connection to the account server isn't secure.");
        }
        catch (Exception e) when (e is OperationCanceledException or HttpRequestException or IOException) { throw new AccountException(AccountProblem.Offline); }
    }

    /// <summary>Supabase Auth: error_code, and `error` in older ones. PostgREST: code, which is a number in Auth, or the message.</summary>
    static string ReasonIn(byte[] body)
    {
        try
        {
            if (JsonNode.Parse(body) is not JsonObject said) return "";
            var names = new[] { "error_code", "error", "code", "message" }.Select(n => Text(said, n)).OfType<string>().ToList();
            return names.Contains("not_allowed") ? "not_allowed" : names.FirstOrDefault() ?? "";
        }
        catch (JsonException) { return ""; }
    }
}
