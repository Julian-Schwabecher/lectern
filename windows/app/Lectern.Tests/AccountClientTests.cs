using System.Collections.Concurrent;
using System.Diagnostics;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json;
using Lectern.Core;
using Xunit;

// The cases of app/testbed/suites/account_client.py about the server and the sign-in. Several classes, so they run side by side.

/// <summary>Secrets in memory, which can be told to refuse, as a keychain that is locked.</summary>
sealed class AccountTestSecrets : IAccountSecrets
{
    readonly ConcurrentDictionary<AccountSecret, byte[]> _kept = new();
    public volatile bool Refuses;

    void Check() { if (Refuses) throw new AccountException(AccountProblem.Other, "locked"); }
    public byte[]? Read(AccountSecret secret) { Check(); return _kept.GetValueOrDefault(secret); }
    public void Write(AccountSecret secret, byte[] value) { Check(); _kept[secret] = value; }
    public void Remove(AccountSecret secret) { Check(); _kept.TryRemove(secret, out _); }

    public bool Has(AccountSecret secret) => _kept.ContainsKey(secret);
    public void Put(byte[] session) => _kept[AccountSecret.Session] = session;
    public byte[] Session => _kept[AccountSecret.Session];
    public string Token(string name)
    {
        using var json = JsonDocument.Parse(Session);
        return json.RootElement.GetProperty(name).GetString()!;
    }
}

/// <summary>One PC with a sign-in of its own.</summary>
sealed class AccountPc(AccountServerBox server, double patience = 10)
{
    public readonly AccountTestSecrets Secrets = new();
    AccountClient? _client;

    public AccountClient Client => _client ??= new(server.Config, Secrets, patience);

    /// <summary>As after a new start.</summary>
    public void Again() => _client = null;

    public async Task SignInAsync(string email = AccountCases.Anna)
    {
        await Client.AskForCodeAsync(email);
        await Client.SignInAsync(email, await server.CodeAsync(email));
    }
}

static class AccountCases
{
    public const string Anna = "anna@example.com", Ben = "ben@example.com";

    public static async Task<AccountException> Fails(AccountProblem problem, Func<Task> work)
    {
        var error = await Assert.ThrowsAsync<AccountException>(work);
        Assert.True(error.Problem == problem, $"{error.Problem} instead of {problem}: {error.Why} {error.Wait}");
        return error;
    }

    public static string Id(string name) => Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(name)));
    public static string Write() => Guid.NewGuid().ToString();
    public static byte[] Bytes(string text) => Encoding.UTF8.GetBytes(text);
}

public sealed class AccountClientCallTests
{
    const string Anna = AccountCases.Anna;
    static AccountPut Saved(long rev, long seq) => new(true, rev, seq);
    static AccountPut Conflict(long rev) => new(false, rev, 0);

    static void Record(AccountRecord got, string id, long rev, long seq, string write, byte[]? body)
    {
        Assert.Equal((id, rev, seq, write, body is null), (got.Id, got.Rev, got.Seq, got.WriteId, got.Deleted));
        Assert.Equal(body, got.Body);
    }

    [Fact]
    public async Task EachCallSaysWhatTheServerSays()
    {
        using var server = AccountServerBox.Start();
        if (server is null) return;
        var pc = new AccountPc(server);
        Assert.Null(pc.Client.Person());
        await AccountCases.Fails(AccountProblem.SignedOut, () => pc.Client.HelloAsync());
        Assert.Empty(await server.CallsAsync());

        await pc.SignInAsync();
        pc.Again();
        var me = pc.Client.Person()!;
        Assert.Equal(Anna, me.Email);
        var check = Enumerable.Range(0, 100).Select(i => (byte)i).ToArray();   // long enough for a line break in the server's base64
        var before = await pc.Client.HelloAsync();
        Assert.Equal((1, null, null, 0L, 0L, 1L << 30), (before.Protocol, before.Epoch, before.KeyCheck, before.LastSeq, before.BytesUsed, before.BytesAllowed));
        var epoch = (await pc.Client.StartAsync(check))!;
        Assert.Null(await pc.Client.StartAsync(AccountCases.Bytes("other")));
        var after = await pc.Client.HelloAsync();
        Assert.Equal((1, epoch, 0L, 0L, 1L << 30), (after.Protocol, after.Epoch, after.LastSeq, after.BytesUsed, after.BytesAllowed));
        Assert.Equal(check, after.KeyCheck);

        var (a, b) = (AccountCases.Id("a"), AccountCases.Id("b"));
        var w = Enumerable.Range(0, 5).Select(_ => AccountCases.Write()).ToArray();
        var body = RandomNumberGenerator.GetBytes(300);
        byte[] reversed = [.. body.Reverse()];
        Assert.Equal(Saved(1, 1), await pc.Client.PutAsync(epoch, a, 0, w[0], body));
        Assert.Equal(Saved(1, 2), await pc.Client.PutAsync(epoch, b, 0, w[1], AccountCases.Bytes("b1")));
        Assert.Equal(Saved(2, 3), await pc.Client.PutAsync(epoch, a, 1, w[2], reversed));
        Assert.Equal(Conflict(2), await pc.Client.PutAsync(epoch, a, 1, w[3], AccountCases.Bytes("late")));
        Assert.Equal(Saved(2, 3), await pc.Client.PutAsync(epoch, a, 1, w[2], reversed));
        Assert.Equal(Conflict(0), await pc.Client.PutAsync(epoch, AccountCases.Id("c"), 4, w[3], AccountCases.Bytes("c")));
        Assert.Equal(Saved(2, 4), await pc.Client.PutAsync(epoch, b, 1, w[4], null));

        var first = await pc.Client.ChangesAsync(epoch, 0, 1);
        Assert.True(first.More);
        Record(Assert.Single(first.Records), a, 2, 3, w[2], reversed);
        var second = await pc.Client.ChangesAsync(epoch, 3, 10);
        Assert.False(second.More);
        Record(Assert.Single(second.Records), b, 2, 4, w[4], null);
        var none = await pc.Client.ChangesAsync(epoch, 4, 10);
        Assert.Equal((false, 0), (none.More, none.Records.Count));

        var next = await pc.Client.ResetAsync(epoch, AccountCases.Bytes("new"));
        Assert.NotEqual(epoch, next);
        await AccountCases.Fails(AccountProblem.WrongEpoch, () => pc.Client.PutAsync(epoch, a, 0, w[0], AccountCases.Bytes("x")));
        await AccountCases.Fails(AccountProblem.WrongEpoch, () => pc.Client.ChangesAsync(epoch, 0, 9));
        await AccountCases.Fails(AccountProblem.WrongEpoch, () => pc.Client.ResetAsync(epoch, AccountCases.Bytes("y")));
        Assert.Empty((await pc.Client.ChangesAsync(next, 0, 9)).Records);

        await server.LimitsAsync(bytesAllowed: 5000, recordBytes: 4000);
        await AccountCases.Fails(AccountProblem.TooBig, () => pc.Client.PutAsync(next, a, 0, w[0], new byte[4001]));
        Assert.Equal(Saved(1, 1), await pc.Client.PutAsync(next, a, 0, w[0], new byte[4000]));
        await AccountCases.Fails(AccountProblem.Full, () => pc.Client.PutAsync(next, b, 0, w[1], new byte[1001]));

        await pc.Client.DeleteAccountAsync();
        Assert.Null(pc.Client.Person());
        Assert.False(pc.Secrets.Has(AccountSecret.Session));
        await AccountCases.Fails(AccountProblem.SignedOut, () => pc.Client.HelloAsync());
        Assert.Empty((await server.StateAsync(Anna)).GetProperty("records").EnumerateArray());
        await pc.SignInAsync();
        Assert.NotEqual(me.Id, pc.Client.Person()!.Id);
    }

    [Fact]
    public async Task TheLargestRecordGoesThereAndBackAndTwoComeOneAtATime()
    {
        using var server = AccountServerBox.Start();
        if (server is null) return;
        var pc = new AccountPc(server);
        await pc.SignInAsync();
        var epoch = (await pc.Client.StartAsync(AccountCases.Bytes("check")))!;
        var body = Enumerable.Repeat((byte)7, 8 << 20).ToArray();
        Assert.Equal(Saved(1, 1), await pc.Client.PutAsync(epoch, AccountCases.Id("1"), 0, AccountCases.Write(), body));
        Assert.Equal(Saved(1, 2), await pc.Client.PutAsync(epoch, AccountCases.Id("2"), 0, AccountCases.Write(), body));
        await AccountCases.Fails(AccountProblem.TooBig, () => pc.Client.PutAsync(epoch, AccountCases.Id("3"), 0, AccountCases.Write(), new byte[(8 << 20) + 1]));
        foreach (var (after, more) in new[] { (0L, true), (1L, false) })
        {
            var got = await pc.Client.ChangesAsync(epoch, after, 100);
            Assert.Equal(more, got.More);
            Assert.True(body.AsSpan().SequenceEqual(Assert.Single(got.Records).Body));
        }
    }
}

public sealed class AccountClientFaultTests
{
    const string Anna = AccountCases.Anna;

    [Fact]
    public async Task ACodeIsTakenAsPeopleTypeIt()
    {
        using var server = AccountServerBox.Start();
        if (server is null) return;
        var pc = new AccountPc(server);
        await pc.Client.AskForCodeAsync($"  {Anna}\n");
        var refused = await AccountCases.Fails(AccountProblem.Other, () => pc.Client.AskForCodeAsync("nobody"));
        Assert.Equal("The server doesn't take this email address.", refused.Why);
        var code = await server.CodeAsync(Anna);
        var other = $"{(int.Parse(code) + 1) % 1000000:000000}";
        await server.ForgetCallsAsync();
        foreach (var typed in new[] { "", code[..5], code + "1", "12345x" })
            await AccountCases.Fails(AccountProblem.WrongCode, () => pc.Client.SignInAsync(Anna, typed));
        Assert.Empty(await server.CallsAsync());

        await AccountCases.Fails(AccountProblem.WrongCode, () => pc.Client.SignInAsync(Anna, other));
        Assert.Null(pc.Client.Person());
        await pc.Client.SignInAsync(Anna, $" {code[..3]} {code[3..]}\n");
        await AccountCases.Fails(AccountProblem.WrongCode, () => pc.Client.SignInAsync(Anna, code));
        pc.Again();
        Assert.Equal(Anna, pc.Client.Person()?.Email);   // a wrong code later signs nobody out

        (string On, Func<Task> Step)[] steps = [("otp", () => pc.Client.AskForCodeAsync(Anna)), ("verify", () => pc.Client.SignInAsync(Anna, "123456"))];
        foreach (var (on, step) in steps)
        {
            foreach (var (kind, seconds, want, wait) in new[] { ("429", 7, AccountProblem.Busy, 7), ("429", 0, AccountProblem.Busy, 60),
                         ("403", 0, AccountProblem.NotAllowed, 0), ("no_answer_before", 0, AccountProblem.Offline, 0) })
            {
                await server.FaultAsync(on, kind, seconds: seconds);
                Assert.Equal(wait, (await AccountCases.Fails(want, step)).Wait);
            }
            await server.FaultAsync(on, "garbage");
            if (on == "otp") await step();   // nothing is read from that answer
            else await AccountCases.Fails(AccountProblem.Offline, step);
        }

        var stranger = new AccountClient(server.Config with { AppKey = "wrong" }, new AccountTestSecrets(), 10);
        await AccountCases.Fails(AccountProblem.NotAllowed, () => stranger.AskForCodeAsync(Anna));
        await AccountCases.Fails(AccountProblem.NotAllowed, () => stranger.SignInAsync(Anna, "123456"));
    }

    [Fact]
    public async Task EachWayACallCanFailIsItsOwnError()
    {
        using var server = AccountServerBox.Start();
        if (server is null) return;
        var pc = new AccountPc(server);
        await pc.SignInAsync();
        // Only the slow answer is not waited for. A busy machine can need more than a second for any other.
        var hasty = new AccountClient(server.Config, pc.Secrets, 1);
        var epoch = (await pc.Client.StartAsync(AccountCases.Bytes("check")))!;
        var write = AccountCases.Write();
        Task<AccountPut> Put() => pc.Client.PutAsync(epoch, AccountCases.Id("a"), 0, write, Enumerable.Repeat((byte)'a', 500).ToArray());
        Task<AccountChanges> Get() => pc.Client.ChangesAsync(epoch, 0, 9);

        foreach (var (kind, seconds, want, wait, why) in new[]
                 {
                     ("no_answer_before", 0, AccountProblem.Offline, 0, ""), ("cut", 0, AccountProblem.Offline, 0, ""), ("slow", 3, AccountProblem.Offline, 0, ""),
                     ("garbage", 0, AccountProblem.Offline, 0, ""), ("429", 30, AccountProblem.Busy, 30, ""), ("429", 0, AccountProblem.Busy, 60, ""),
                     ("503", 0, AccountProblem.Busy, 60, ""), ("502", 0, AccountProblem.Busy, 60, ""),
                     ("500", 0, AccountProblem.Other, 0, "The account server answered with error 500."), ("403", 0, AccountProblem.NotAllowed, 0, ""),
                     ("wrong_epoch", 0, AccountProblem.WrongEpoch, 0, ""),
                 })
        {
            await server.FaultAsync("changes", kind, seconds: seconds);
            var error = await AccountCases.Fails(want, kind == "slow" ? () => hasty.ChangesAsync(epoch, 0, 9) : Get);
            Assert.Equal((kind, (double)wait, why), (kind, error.Wait, error.Why));
            Assert.Empty((await Get()).Records);
        }

        await server.FaultAsync("put", "conflict");
        Assert.Equal(new AccountPut(false, 0, 0), await Put());
        await server.FaultAsync("put", "full");
        await AccountCases.Fails(AccountProblem.Full, Put);
        await server.FaultAsync("put", "too_big");
        await AccountCases.Fails(AccountProblem.TooBig, Put);
        Assert.Empty((await server.StateAsync(Anna)).GetProperty("records").EnumerateArray());

        await server.FaultAsync("put", "no_answer_after");
        await AccountCases.Fails(AccountProblem.Offline, Put);
        Assert.Equal(new AccountPut(true, 1, 1), await Put());   // the answer got lost, and the same call again
        Assert.Single((await server.StateAsync(Anna)).GetProperty("records").EnumerateArray());

        var config = server.Config;
        server.Dispose();
        var gone = new AccountClient(config, new AccountTestSecrets(), 1);
        await AccountCases.Fails(AccountProblem.Offline, () => gone.AskForCodeAsync(Anna));
    }

    [Fact]
    public void RetryAfterIsSecondsOrADateFromASecondToADay()
    {
        foreach (var (text, want) in new (string, double?)[] { ("5", 5), (" 0 ", 1), ("-3", 1), ("1e99", 86400), ("nan", null), ("soon", null), ("", null) })
            Assert.Equal((text, want), (text, AccountClient.Seconds(text)));
        Assert.Equal(1, AccountClient.Seconds(DateTimeOffset.UtcNow.AddSeconds(-50).ToString("r")));
        Assert.InRange(AccountClient.Seconds(DateTimeOffset.UtcNow.AddSeconds(120).ToString("r"))!.Value, 100, 121);
    }
}

public sealed class AccountClientConnectTests
{
    const string Anna = AccountCases.Anna;

    /// <summary>A few lines of HTTP server that answers what the test says, with a certificate or without.</summary>
    sealed class Odd : IDisposable
    {
        readonly TcpListener _listener = new(IPAddress.Loopback, 0);
        readonly X509Certificate2? _certificate;
        public readonly ConcurrentQueue<string> Heads = new();
        public Func<string, string> Says = _ => "{}";
        public int Port => ((IPEndPoint)_listener.LocalEndpoint).Port;

        public Odd(X509Certificate2? certificate = null)
        {
            _certificate = certificate;
            _listener.Start();
            _ = Task.Run(async () =>
            {
                try { while (true) _ = Serve(await _listener.AcceptTcpClientAsync()); }
                catch (Exception e) when (e is SocketException or ObjectDisposedException) { }
            });
        }

        async Task Serve(TcpClient caller)
        {
            using var _ = caller;
            try
            {
                Stream wire = caller.GetStream();
                if (_certificate is not null)
                {
                    var safe = new SslStream(wire);
                    await safe.AuthenticateAsServerAsync(new SslServerAuthenticationOptions { ServerCertificate = _certificate });
                    wire = safe;
                }
                var head = new StringBuilder();
                var one = new byte[1];
                while (!head.ToString().EndsWith("\r\n\r\n", StringComparison.Ordinal))
                {
                    if (await wire.ReadAsync(one) == 0) return;
                    head.Append((char)one[0]);
                }
                var length = head.ToString().Split("\r\n").Where(l => l.StartsWith("Content-Length:", StringComparison.OrdinalIgnoreCase))
                    .Select(l => int.Parse(l[15..])).FirstOrDefault();
                await wire.ReadExactlyAsync(new byte[length]);
                Heads.Enqueue(head.ToString());
                var data = Encoding.UTF8.GetBytes(Says(head.ToString().Split(' ')[1]));
                await wire.WriteAsync(Encoding.ASCII.GetBytes("HTTP/1.1 200 OK\r\nSet-Cookie: odd=cookie-of-the-server; Max-Age=9999\r\n"
                    + $"Cache-Control: max-age=9999\r\nConnection: close\r\nContent-Length: {data.Length}\r\n\r\n"));
                await wire.WriteAsync(data);
                await wire.FlushAsync();
            }
            catch (Exception e) when (e is IOException or System.Security.Authentication.AuthenticationException) { }
        }

        public void Dispose() => _listener.Stop();
    }

    [Fact]
    public async Task AnAnswerThatWouldLoseARecordIsRefusedAndOneBrokenRecordIsNot()
    {
        using var server = new Odd();
        var answer = "";
        server.Says = path => path.Contains("/auth/")
            ? JsonSerializer.Serialize(new { access_token = "a", refresh_token = "r", expires_in = 3600, user = new { id = "u", email = Anna } })
            : answer;
        using var client = new AccountClient(new($"http://127.0.0.1:{server.Port}", "k"), new AccountTestSecrets(), 10);
        await client.SignInAsync(Anna, "123456");

        static Dictionary<string, object?> Row(long seq = 5, long rev = 1, string? body = "YQ==") =>
            new() { ["id"] = AccountCases.Id("a"), ["rev"] = rev, ["seq"] = seq, ["write_id"] = "w", ["deleted"] = false, ["body"] = body };
        static string Ok(bool more = false, string status = "ok", params object[] records) => JsonSerializer.Serialize(new { status, more, records });
        var nonsense = new Dictionary<string, string>
        {
            ["an old seq"] = Ok(records: Row(seq: 4)), ["out of order"] = Ok(records: [Row(), Row()]), ["more of nothing"] = Ok(more: true),
            ["another status"] = Ok(status: "fine"), ["no records"] = """{"status": "ok", "more": false}""", ["a list"] = "[]",
            ["rev 0"] = Ok(records: Row(rev: 0)), ["a rev near the end"] = Ok(records: Row(rev: long.MaxValue)),
            ["a seq near the end"] = Ok(records: Row(seq: long.MaxValue)), ["a word"] = "\"ok\"",
        };
        foreach (var (name, says) in nonsense)
        {
            answer = says;
            var error = await AccountCases.Fails(AccountProblem.Other, () => client.ChangesAsync("e", 4, 9));
            Assert.Equal((name, "The account server gave an answer that Lectern doesn't understand."), (name, error.Why));
        }

        answer = Ok(records: [Row(body: null), Row(seq: 6, body: "?"), Row(seq: 7)]);
        var got = await client.ChangesAsync("e", 4, 9);
        Assert.Equal(["", "", "YQ=="], got.Records.Select(r => Convert.ToBase64String(r.Body!)));

        // What the headers tell about this PC: nothing, and no cookie comes back.
        foreach (var head in server.Heads)
        {
            var lines = head.Split("\r\n");
            Assert.Contains("User-Agent: Lectern", lines);
            Assert.Contains("Accept-Language: en", lines);
            Assert.DoesNotContain(lines, l => l.StartsWith("Cookie:", StringComparison.OrdinalIgnoreCase));
        }
    }

    [Fact]
    public async Task OnlyHttpsExceptToThisPc()
    {
        const string https = "The address of the account server has to begin with https.";
        // Refused before there is anything that could call them.
        foreach (var (url, why) in new[]
                 {
                     ("http://example.com", https), ("http://127.0.0.1.example.com", https), ("http://localhost.example.com", https), ("ftp://127.0.0.1", https),
                     ("file:///etc", https), ("", https), ("https://a:b@example.com", "The address of the account server has more in it than an address."),
                 })
        {
            var error = Assert.Throws<AccountException>(() => new AccountClient(new(url, "k"), new AccountTestSecrets()));
            Assert.Equal((url, why), (url, error.Why));
        }

        using var server = AccountServerBox.Start();
        if (server is null) return;
        foreach (var url in new[] { server.Url.Replace("127.0.0.1", "localhost"), server.Url + "/" })
        {
            using var client = new AccountClient(new(url, server.AppKey), new AccountTestSecrets(), 10);
            await client.AskForCodeAsync(Anna);
        }
    }

    [Fact]
    public async Task ARedirectIsNotFollowed()
    {
        using var server = AccountServerBox.Start();
        using var elsewhere = AccountServerBox.Start();
        if (server is null || elsewhere is null) return;
        var pc = new AccountPc(server);
        await pc.SignInAsync();
        (string On, Func<Task> Step)[] steps = [("hello", () => pc.Client.HelloAsync()), ("otp", () => pc.Client.AskForCodeAsync(Anna))];
        foreach (var (on, step) in steps)
        {
            await server.FaultAsync(on, "redirect", to: elsewhere.Url + "/rest/v1/rpc/hello");
            var error = await AccountCases.Fails(AccountProblem.Other, step);
            Assert.Equal("The account server sent Lectern to another address.", error.Why);
        }
        Assert.Empty(await elsewhere.CallsAsync());
    }

    [Fact]
    public async Task ACertificateOfItsOwnMakingGetsNothing()
    {
        using var rsa = RSA.Create(2048);
        var request = new CertificateRequest("CN=localhost", rsa, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        var names = new SubjectAlternativeNameBuilder();
        names.AddDnsName("localhost");
        request.CertificateExtensions.Add(names.Build());
        using var made = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(2));
        // Windows' TLS doesn't take a key that was never stored, so it goes through a PKCS#12 once.
        using var certificate = X509CertificateLoader.LoadPkcs12(made.Export(X509ContentType.Pfx), null);
        using var server = new Odd(certificate);
        using var client = new AccountClient(new($"https://localhost:{server.Port}", "k"), new AccountTestSecrets(), 10);
        var error = await AccountCases.Fails(AccountProblem.Other, () => client.AskForCodeAsync(Anna));
        Assert.Equal("The connection to the account server isn't secure.", error.Why);
        Assert.Empty(server.Heads);
    }
}

public sealed class AccountClientTokenTests
{
    const string Anna = AccountCases.Anna;

    [Fact]
    public async Task ManyCallsAtOnceGetOneNewPairBetweenThem()
    {
        using var server = AccountServerBox.Start();
        if (server is null) return;
        var pc = new AccountPc(server);
        await pc.SignInAsync();
        var old = pc.Secrets.Token("Refresh");
        await server.ExpireAsync(Anna);
        await server.ForgetCallsAsync();
        await server.FaultAsync("token", "slow", seconds: 0.5);
        var answers = await Task.WhenAll(Enumerable.Range(0, 12).Select(_ => Task.Run(() => pc.Client.HelloAsync())));
        Assert.All(answers, a => Assert.Equal(1, a.Protocol));
        Assert.Equal([200], (await server.CallsAsync()).Where(c => c.Call == "token").Select(c => c.Status));
        Assert.NotEqual(old, pc.Secrets.Token("Refresh"));
        pc.Again();
        Assert.Equal(1, (await pc.Client.HelloAsync()).Protocol);
        Assert.Single(await server.CallsAsync(), c => c.Call == "token");
    }

    [Fact]
    public async Task ATokenThatIsAboutToRunOutIsRenewedBeforeTheCall()
    {
        // Renewed from half its time on. The other half is for a busy test machine: too late, the server refuses it first.
        using var server = AccountServerBox.Start(accessSeconds: 10);
        if (server is null) return;
        var pc = new AccountPc(server);
        await pc.SignInAsync();
        await server.ForgetCallsAsync();
        for (var i = 0; i < 2; i++)
        {
            await Task.Delay(5500);
            Assert.Equal(1, (await pc.Client.HelloAsync()).Protocol);
        }
        Assert.Equal([("token", 200), ("hello", 200), ("token", 200), ("hello", 200)], await server.CallsAsync());
    }

    [Fact]
    public async Task ALostAnswerLeavesThePersonSignedIn()
    {
        using var server = AccountServerBox.Start();
        if (server is null) return;
        var pc = new AccountPc(server);
        await pc.SignInAsync();
        foreach (var kind in new[] { "no_answer_after", "no_answer_before", "cut" })
        {
            await server.ExpireAsync(Anna);
            await server.FaultAsync("token", kind);
            await AccountCases.Fails(AccountProblem.Offline, () => pc.Client.HelloAsync());
            Assert.Equal(1, (await pc.Client.HelloAsync()).Protocol);
        }
        foreach (var (kind, want, wait, why) in new[]
                 {
                     ("429", AccountProblem.Busy, 9, ""), ("503", AccountProblem.Busy, 60, ""), ("403", AccountProblem.NotAllowed, 0, ""),
                     ("500", AccountProblem.Other, 0, "The account server answered with error 500."),
                 })
        {
            await server.ExpireAsync(Anna);
            await server.FaultAsync("token", kind, seconds: 9);
            var error = await AccountCases.Fails(want, () => pc.Client.HelloAsync());
            Assert.Equal((kind, (double)wait, why), (kind, error.Wait, error.Why));
            Assert.Equal(1, (await pc.Client.HelloAsync()).Protocol);
        }

        // Quit after the server has handed out a new pair and before it was saved: the file still has the one from before.
        await server.ExpireAsync(Anna);
        var kept = pc.Secrets.Session;
        var before = pc.Secrets.Token("Refresh");
        await pc.Client.HelloAsync();
        Assert.NotEqual(before, pc.Secrets.Token("Refresh"));
        pc.Secrets.Put(kept);
        pc.Again();
        Assert.Equal(1, (await pc.Client.HelloAsync()).Protocol);
    }

    [Fact]
    public async Task ASaveThatIsRefusedForAWhileIsMadeUpFor()
    {
        using var server = AccountServerBox.Start();
        if (server is null) return;
        var pc = new AccountPc(server);
        await pc.SignInAsync();
        await server.ExpireAsync(Anna);
        var old = pc.Secrets.Token("Refresh");
        await server.ForgetCallsAsync();
        await server.FaultAsync("token", "slow", seconds: 0.5);
        var call = pc.Client.HelloAsync();
        for (var waited = Stopwatch.StartNew(); !(await server.CallsAsync()).Any(c => c.Call == "token"); await Task.Delay(20))
            Assert.True(waited.Elapsed < TimeSpan.FromSeconds(10), "no refresh was begun");
        pc.Secrets.Refuses = true;
        Assert.Equal(1, (await call).Protocol);   // the new tokens work meanwhile
        pc.Secrets.Refuses = false;
        Assert.Equal(old, pc.Secrets.Token("Refresh"));
        Assert.Equal(1, (await pc.Client.HelloAsync()).Protocol);
        Assert.NotEqual(old, pc.Secrets.Token("Refresh"));
        Assert.Single(await server.CallsAsync(), c => c.Call == "token");

        // Secrets that can't be read are not the same as signed out.
        pc.Secrets.Refuses = true;
        pc.Again();
        Assert.Equal("locked", Assert.Throws<AccountException>(() => pc.Client.Person()).Why);
        Assert.Equal("locked", (await AccountCases.Fails(AccountProblem.Other, () => pc.Client.HelloAsync())).Why);
    }

    [Fact]
    public async Task ACancelledCallEndsAtOnceAndTheOthersStillGetTheirAnswer()
    {
        using var server = AccountServerBox.Start();
        if (server is null) return;
        var pc = new AccountPc(server);
        await pc.SignInAsync();
        async Task Cancelled()
        {
            using var stop = new CancellationTokenSource(300);
            await Assert.ThrowsAnyAsync<OperationCanceledException>(() => pc.Client.HelloAsync(stop.Token));
        }
        await server.FaultAsync("hello", "slow", seconds: 5);
        var started = Stopwatch.StartNew();
        await Cancelled();
        Assert.True(started.Elapsed < TimeSpan.FromSeconds(4.5), "it waited for the server");
        await server.ExpireAsync(Anna);
        await server.FaultAsync("token", "slow", seconds: 1);
        await Cancelled();
        Assert.Equal(1, (await pc.Client.HelloAsync()).Protocol);
    }
}

public sealed class AccountClientSignOutTests
{
    const string Anna = AccountCases.Anna, Ben = AccountCases.Ben;

    static async Task<int> Sessions(AccountServerBox server) => (await server.StateAsync(Anna)).GetProperty("sessions").GetInt32();

    [Fact]
    public async Task SigningOutForgetsThisPcOnlyAndAnEndedSessionIsSignedOut()
    {
        using var server = AccountServerBox.Start();
        if (server is null) return;
        AccountPc pc = new(server), other = new(server), third = new(server);
        foreach (var one in new[] { pc, other, third }) await one.SignInAsync();
        Assert.Equal(3, await Sessions(server));
        async Task Out(AccountPc who)
        {
            await who.Client.SignOutAsync();
            Assert.Null(who.Client.Person());
            Assert.False(who.Secrets.Has(AccountSecret.Session));
        }
        await Out(pc);
        await AccountCases.Fails(AccountProblem.SignedOut, () => pc.Client.HelloAsync());
        await pc.Client.SignOutAsync();
        Assert.Equal(2, await Sessions(server));
        Assert.Equal(1, (await other.Client.HelloAsync()).Protocol);

        await server.ExpireAsync(Anna);   // it takes a new token to say goodbye
        await Out(other);
        Assert.Equal(1, await Sessions(server));

        await server.FaultAsync("logout", "no_answer_before");
        await Out(third);

        await pc.SignInAsync();
        await server.EndSessionsAsync(Anna);
        await AccountCases.Fails(AccountProblem.SignedOut, () => pc.Client.HelloAsync());
        Assert.Null(pc.Client.Person());
        Assert.False(pc.Secrets.Has(AccountSecret.Session));

        // Signed out while a refresh is under way: its answer must not sign the person in again.
        await pc.SignInAsync();
        await server.ExpireAsync(Anna);
        await server.FaultAsync("token", "slow", seconds: 1);
        var call = pc.Client.HelloAsync();
        await Task.Delay(300);
        await Out(pc);
        try { await call; } catch (AccountException) { }
        Assert.Null(pc.Client.Person());
        Assert.False(pc.Secrets.Has(AccountSecret.Session));

        await pc.SignInAsync(Anna);
        await pc.SignInAsync(Ben);
        Assert.Equal(Ben, pc.Client.Person()?.Email);

        // 401 that a new token doesn't cure
        await server.FaultAsync("hello", "401", times: 2);
        await AccountCases.Fails(AccountProblem.SignedOut, () => pc.Client.HelloAsync());
        Assert.Equal(1, (await pc.Client.HelloAsync()).Protocol);
    }

    sealed class Backwards : ISecretKeeper
    {
        public byte[] Protect(byte[] plain) => [.. plain.Reverse()];
        public byte[] Unprotect(byte[] kept) => [.. kept.Reverse()];
    }

    [Fact]
    public async Task TokensKeyAndAddressAreInTheSecretsOnly()
    {
        using var server = AccountServerBox.Start();
        if (server is null) return;
        var support = Directory.CreateTempSubdirectory("lectern-account-client-").FullName;
        try
        {
            var secrets = new AccountSecretFiles(support, new Backwards());
            using var client = new AccountClient(server.Config, secrets, 10);
            await client.AskForCodeAsync(Anna);
            var code = await server.CodeAsync(Anna);
            await client.SignInAsync(Anna, code);
            var epoch = (await client.StartAsync(AccountCases.Bytes("check")))!;
            await client.PutAsync(epoch, AccountCases.Id("a"), 0, AccountCases.Write(), AccountCases.Bytes("some sealed words"));
            await client.ChangesAsync(epoch, 0, 9);
            var key = new AccountKey();
            key.Store(secrets);
            Assert.Equal(key.Bytes, AccountKey.Stored(secrets)!.Bytes);

            string access, refresh;
            using (var session = JsonDocument.Parse(secrets.Read(AccountSecret.Session)!))
                (access, refresh) = (session.RootElement.GetProperty("Access").GetString()!, session.RootElement.GetProperty("Refresh").GetString()!);
            Assert.Equal(["account-key.json", "account-session.json"], Directory.GetFileSystemEntries(support).Select(Path.GetFileName).Order(StringComparer.Ordinal));
            string[] secret = [access, refresh, Anna, Convert.ToBase64String(key.Bytes), "some sealed words", code];
            foreach (var file in Directory.GetFiles(support))
                Assert.All(secret, s => Assert.DoesNotContain(s, Encoding.Latin1.GetString(File.ReadAllBytes(file))));

            // Neither does anything that an error says.
            var said = new List<string>();
            foreach (var kind in new[] { "500", "403", "429", "garbage", "cut", "401" })
            {
                await server.FaultAsync("changes", kind, times: kind == "401" ? 2 : 1);
                said.Add((await Assert.ThrowsAsync<AccountException>(() => client.ChangesAsync(epoch, 0, 9))).ToString());
            }
            said.Add((await Assert.ThrowsAsync<AccountException>(() => client.SignInAsync(Anna, code))).ToString());
            said.Add((await Assert.ThrowsAsync<AccountException>(() => client.AskForCodeAsync("anna@nowhere"))).ToString());
            Assert.All(said, s => Assert.All([.. secret, server.AppKey, "anna@nowhere", "a fault of the test"], x => Assert.DoesNotContain(x, s)));
        }
        finally { Directory.Delete(support, true); }
    }
}
