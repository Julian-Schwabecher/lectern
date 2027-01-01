using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Lectern.Core;
using Xunit;

/// <summary>The cases that both apps have to answer alike (app/testdata/shared). app/testbed/suites/shared.py runs them for the Mac.</summary>
public sealed class SharedCasesTests : IDisposable
{
    readonly ScheduleTestFolder _folder = new();
    public void Dispose() => _folder.Dispose();

    static JsonObject Read(string name) => JsonNode.Parse(File.ReadAllText(Path.Combine(ScheduleTestFolder.TestData, "shared", name)))!.AsObject();
    static JsonObject Case(string file, string id) => Read(file)["cases"]!.AsArray().Select(c => c!.AsObject()).Single(c => Said(c, "id") == id);
    static string Said(JsonNode of, string key) => (string)of[key]!;
    static List<string> Strings(JsonNode? list) => [.. list!.AsArray().Select(s => (string)s!)];

    static TheoryData<string> Ids(string file)
    {
        var data = new TheoryData<string>();
        foreach (var c in Read(file)["cases"]!.AsArray()) data.Add(Said(c!, "id"));
        return data;
    }

    /// <summary>What Windows has to answer: what both should, or its own answer where the file says that it is known to differ. So the
    /// case fails on the day that changes, and the mark goes.</summary>
    static JsonNode? Want(JsonObject one) => one["known"] is JsonObject known && Said(known, "app") == "windows" ? known["got"] : one["want"];

    /// <summary>In one order, and an accent in one form.</summary>
    static string Lines(IEnumerable<string> found) => string.Join("\n", found.Select(l => l.Normalize(NormalizationForm.FormC)).Order(StringComparer.Ordinal));

    // MARK: the account

    static readonly JsonObject Account = Read("account.json");
    static readonly AccountKey Key = new(Convert.FromBase64String(Said(Account, "key")));

    /// <summary>Every row of one list in account.json. A row names what is wrong by its "about".</summary>
    static void Each(string list, Func<JsonObject, (string? Got, string? Want)> ask)
    {
        var rows = Account[list]!.AsArray();
        Assert.NotEmpty(rows);
        var wrong = new List<string>();
        foreach (var row in rows.Select(r => r!.AsObject()))
            if (ask(row) is var (got, want) && got != want) wrong.Add($"{(string?)row["about"] ?? $"{row["kind"]} {row["id"]}"}: {got}, not {want}");
        Assert.True(wrong.Count == 0, string.Join("\n", wrong));
    }

    static AccountItem Item(JsonNode item) => new(new(Said(item, "kind"), Said(item, "id")))
    {
        Format = (int)item["format"]!, Rank = (int)item["rank"]!, Fields = item["fields"]!.AsObject().ToDictionary(f => f.Key, f => (string)f.Value!),
        Text = (string?)item["text"] is { } text ? Encoding.UTF8.GetBytes(text) : null,
    };

    static string Shown(AccountItem item) => JsonSerializer.Serialize(new
    {
        item.Format, item.Ref.Kind, item.Ref.Id, item.Rank, item.Deleted, Fields = new SortedDictionary<string, string>(item.Fields.ToDictionary(), StringComparer.Ordinal),
        Text = item.Text is null ? null : Encoding.UTF8.GetString(item.Text),
    });

    /// <summary>A record as it opens, or "damaged" or "newer".</summary>
    static string Opened(JsonObject row, AccountRef item)
    {
        try { return Shown(Key.Open(Convert.FromBase64String(Said(row, "sealed")), Key.RecordId(item), (long)row["rev"]!)); }
        catch (AccountException e) { return e.Problem.ToString().ToLowerInvariant(); }
    }

    [Fact]
    public void AccountNames()
    {
        Assert.Equal(Said(Account, "key_check"), Convert.ToBase64String(Key.KeyCheck()));
        Assert.Equal(Said(Account, "recovery"), Key.RecoveryText);
        Each("ids", row => (Key.RecordId(new(Said(row, "kind"), Said(row, "id"))), Said(row, "record_id")));
    }

    [Fact]
    public void AccountSealing()
    {
        static byte[] Filled(byte with, int n) => [.. Enumerable.Repeat(with, n)];
        Each("seals", row =>
        {
            var item = Item(row["item"]!);
            return (Convert.ToBase64String(Key.SealContents(AccountKey.Pack(item), item.Ref, (long)row["rev"]!, Filled(0x11, 32), Filled(0x22, 12), Filled(0x33, 12))), Said(row, "sealed"));
        });
        Each("seals", row => (Opened(row, Item(row["item"]!).Ref), Shown(Item(row["item"]!))));
    }

    [Fact]
    public void AccountOpening() => Each("opens", row =>
        (Opened(row, new(Said(row, "kind"), Said(row, "id"))), Want(row) is JsonObject item ? Shown(Item(item)) : (string?)Want(row)));

    [Fact]
    public void AccountTypedKey() => Each("typed", row =>
    {
        string got;
        try { got = AccountKey.FromRecovery(Said(row, "typed")).Bytes.AsSpan().SequenceEqual(Key.Bytes) ? "key" : "another key"; }
        catch (AccountKeyMistake e) { got = e.Fault.ToString().ToLowerInvariant() + (e.Fault == AccountKeyFault.Typing ? "" : $" {e.Number}"); }
        return (got, (string?)Want(row));
    });

    // MARK: a calendar

    void Lists(JsonObject one)
    {
        foreach (var (name, text) in one["lists"]!.AsObject()) _folder.List(name, (string)text!);
    }

    public static TheoryData<string> Calendars() => Ids("calendar.json");

    /// <summary>Through the whole of it: Google's answer, what was chosen, and the schedule.</summary>
    [Theory]
    [MemberData(nameof(Calendars))]
    public async Task Calendar(string id)
    {
        var one = Case("calendar.json", id);
        Lists(one);
        var clock = new ScheduleTestClock(new(2026, 10, 19, 7, 0, 0));
        var schedule = new Schedule(_folder.Paths, clock);
        using var google = new GoogleCalendar(_folder.Paths, new Plain(), schedule, _ => { }, clock, new Answers(one["events"]!.AsArray())) { Api = "http://127.0.0.1/" };
        Directory.CreateDirectory(_folder.Paths.Support);
        File.WriteAllText(Path.Combine(_folder.Paths.Support, "google-lectures.json"), (one["picks"] ?? new JsonArray()).ToJsonString());
        // Signed in, as GoogleCalendar keeps it.
        var tokens = JsonSerializer.SerializeToUtf8Bytes(new { Access = "access", Refresh = "", Until = clock.GetUtcNow().AddHours(1) });
        File.WriteAllText(Path.Combine(_folder.Paths.Support, "google-calendar-tokens.json"), new JsonObject { ["protected"] = Convert.ToBase64String(tokens) }.ToJsonString());
        await google.RefreshAsync();
        Assert.Null(google.Status.Problem);
        Assert.NotNull(google.Status.Read);
        Assert.Equal(Lines(Strings(Want(one))), Lines(schedule.Slots.Select(s => string.Join(" | ", ((string[])[s.Key, s.ClassName, s.Room]).Where(x => x.Length > 0)))));
    }

    // MARK: recordings

    public static TheoryData<string> Recordings() => Ids("recordings.json");

    [Theory]
    [MemberData(nameof(Recordings))]
    public void Recorded(string id)
    {
        var one = Case("recordings.json", id);
        Lists(one);
        foreach (var (name, text) in one["files"]!.AsObject()) _folder.File(name, (string)text!);
        static DateTime At(JsonNode? time) => DateTime.ParseExact((string)time!, "yyyy-MM-dd'T'HH:mm", null);
        var now = At(one["now"]);
        var schedule = new Schedule(_folder.Paths, new ScheduleTestClock(now));
        // The timetable as somebody types it: a row for each class, on its one day.
        List<ClassTime> rows = [];
        List<string> keys = [];
        foreach (var s in one["slots"]!.AsArray())
        {
            var start = At(s!["start"]);
            var day = DateOnly.FromDateTime(start);
            // A row that ends when it starts has no end.
            rows.Add(new(Said(s, "className"), day.DayOfWeek, TimeOnly.FromDateTime(start), TimeOnly.FromDateTime(s["end"] is { } end ? At(end) : start), null, Said(s, "kind"), day, day));
            keys.Add($"{Said(s, "course")} {Said(s, "kind")} {start:yyyy-MM-dd HH:mm}");
        }
        schedule.Save(rows);
        Assert.Equal(Lines(keys), Lines(schedule.Slots.Select(s => s.Key)));

        var want = Want(one)!;
        Assert.Equal(Lines(Strings(want["recorded"])), Lines(schedule.Slots.Where(schedule.IsRecorded).Select(s => s.Key)));
        if (one["recording"] is { } running) schedule.RecordingIs(At(running["start"]), Said(running, "name"), null);
        Assert.Equal(Lines(Strings(want["missed"])), Lines(schedule.Missed.Select(m => schedule.Slots.Single(s => s.ClassName == m.Class && s.Start == m.Start).Key)));
        foreach (var (name, slot) in want["record_for"]?.AsObject() ?? []) Assert.Equal($"{name}: {slot}", $"{name}: {schedule.ForRecording(name, now)?.Key}");
    }

    sealed class Plain : ISecretKeeper
    {
        public byte[] Protect(byte[] plain) => plain;
        public byte[] Unprotect(byte[] kept) => kept;
    }

    /// <summary>Google with one calendar that has these events.</summary>
    sealed class Answers(JsonArray events) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage ask, CancellationToken stop) => Task.FromResult(new HttpResponseMessage
        {
            Content = new StringContent(ask.RequestUri!.AbsolutePath.EndsWith("calendarList", StringComparison.Ordinal)
                ? """{"items": [{"id": "main@example.com", "summary": "Main", "primary": true}]}""" : new JsonObject { ["items"] = events.DeepClone() }.ToJsonString()),
        });
    }
}
