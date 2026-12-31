// The account's engine against a server, a key and folders that exist only in memory: app/account_sync_tests.swift, part for part.
// No network, made-up data, the same each time. LECTERN_ACCOUNT_SEEDS=5000: as many other random stories, from there on.
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Lectern.Core;
using Xunit;
using static Lectern.Tests.Made;

namespace Lectern.Tests;

// ---- fakes ----

sealed class Cut : Exception;

sealed class ServerState
{
    public string? Epoch;
    public byte[]? Check;
    public long Last;
    public Dictionary<string, AccountRecord> Records = [];
    public ServerState Copy() => new() { Epoch = Epoch, Check = Check, Last = Last, Records = new(Records) };
}

/// <summary>Follows research_notes/accounts/protocol.md. What goes wrong is set before a pass.</summary>
sealed class FakeAccountServer : IAccountServer
{
    ServerState state = new();
    public int Epochs;
    public long Allowed = 1 << 30, Largest = 8 << 20;
    public int? OfflineAfter;                           // so many more calls are answered
    public (AccountProblem Problem, double Wait)? Fails;   // every call
    public int? LosePut;                                // the n-th put from now does its work, and its answer is lost
    public bool LoseStart;
    public Dictionary<string, AccountProblem> Refuse = [];   // puts of this record
    public Action? BeforePut, BeforeStart;              // once
    public (int After, Func<Task> Work)? Meanwhile;     // before one of the next calls, once: another computer is at work too
    public readonly List<string> Calls = [];

    void Call(string name)
    {
        Calls.Add(name);
        if (Fails is { } f) throw new AccountException(f.Problem, wait: f.Wait);
        if (OfflineAfter is { } n)
        {
            if (n <= 0) throw new AccountException(AccountProblem.Offline);
            OfflineAfter = n - 1;
        }
    }

    async Task Others()
    {
        if (Meanwhile is not { } m) return;
        Meanwhile = m.After > 0 ? (m.After - 1, m.Work) : null;
        if (m.After <= 0) await m.Work();
    }

    string NewEpoch() => $"epoch-{++Epochs}";
    long Used => state.Records.Values.Sum(r => (long)(r.Body?.Length ?? 0));

    public ServerState Now { get => state.Copy(); set => state = value.Copy(); }
    /// <summary>As after a restored backup: a new epoch, and the same key.</summary>
    public void Restore(ServerState s) { Now = s; state.Epoch = NewEpoch(); }
    public int Count(string name) => Calls.Count(c => c == name);

    public Task AskForCodeAsync(string email, CancellationToken stop = default) => Task.CompletedTask;
    public Task SignInAsync(string email, string code, CancellationToken stop = default) => Task.CompletedTask;
    public Task SignOutAsync() => Task.CompletedTask;
    public AccountPerson? Person() => null;

    public async Task<AccountHello> HelloAsync(CancellationToken stop = default)
    {
        await Others();
        Call("hello");
        return new(1, state.Epoch, state.Check, state.Last, Used, Allowed);
    }

    public Task<string?> StartAsync(byte[] keyCheck, CancellationToken stop = default)
    {
        var first = BeforeStart;
        BeforeStart = null;
        first?.Invoke();
        Call("start");
        if (state.Epoch is not null) return Task.FromResult<string?>(null);
        state = new() { Epoch = NewEpoch(), Check = keyCheck };
        if (LoseStart) { LoseStart = false; throw new AccountException(AccountProblem.Offline); }
        return Task.FromResult<string?>(state.Epoch);
    }

    public async Task<AccountPut> PutAsync(string epoch, string id, long baseRev, string writeId, byte[]? body, CancellationToken stop = default)
    {
        await Others();
        var first = BeforePut;
        BeforePut = null;
        first?.Invoke();
        Call("put");
        if (epoch != state.Epoch) throw new AccountException(AccountProblem.WrongEpoch);
        if (Refuse.TryGetValue(id, out var problem)) throw new AccountException(problem);
        var old = state.Records.GetValueOrDefault(id);
        if (old is not null && old.WriteId == writeId) return new(true, old.Rev, old.Seq);
        if ((old?.Rev ?? 0) != baseRev) return new(false, old?.Rev ?? 0, 0);
        if ((body?.Length ?? 0) > Largest) throw new AccountException(AccountProblem.TooBig);
        if (body is not null && Used - (old?.Body?.Length ?? 0) + body.Length > Allowed) throw new AccountException(AccountProblem.Full);
        state.Last++;
        state.Records[id] = new(id, baseRev + 1, state.Last, writeId, body is null, body);
        if (LosePut is { } n)
        {
            LosePut = n > 1 ? n - 1 : null;
            if (n <= 1) throw new AccountException(AccountProblem.Offline);
        }
        return new(true, baseRev + 1, state.Last);
    }

    public async Task<AccountChanges> ChangesAsync(string epoch, long after, int max, CancellationToken stop = default)
    {
        await Others();
        Call("changes");
        if (epoch != state.Epoch) throw new AccountException(AccountProblem.WrongEpoch);
        var all = state.Records.Values.Where(r => r.Seq > after).OrderBy(r => r.Seq).ToList();
        return new(all.Take(max).ToList(), all.Count > max);
    }

    public Task<string> ResetAsync(string epoch, byte[] keyCheck, CancellationToken stop = default)
    {
        Call("reset");
        if (epoch != state.Epoch) throw new AccountException(AccountProblem.WrongEpoch);
        state = new() { Epoch = NewEpoch(), Check = keyCheck };
        return Task.FromResult(state.Epoch!);
    }

    public Task DeleteAccountAsync(CancellationToken stop = default) { state = new(); return Task.CompletedTask; }
}

/// <summary>Seals nothing, and checks everything a real one checks.</summary>
sealed class FakeAccountSealer(string key) : IAccountSealer
{
    sealed record Sealed(string Key, string Id, long Rev, string Kind, string Item, int Format, SortedDictionary<string, string> Fields, byte[]? Text, int Rank, bool Deleted);

    public string RecordId(AccountRef item) => Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes($"{key}|{item.Kind}|{item.Id}")));

    public byte[] Seal(AccountItem item, long rev) => JsonSerializer.SerializeToUtf8Bytes(new Sealed(key, RecordId(item.Ref), rev, item.Ref.Kind, item.Ref.Id,
        item.Format, new(item.Fields.ToDictionary(), StringComparer.Ordinal), item.Text, item.Rank, item.Deleted));

    public AccountItem Open(byte[] body, string id, long rev)
    {
        Sealed? s = null;
        try { s = JsonSerializer.Deserialize<Sealed>(body); } catch (JsonException) { }
        if (s is null || s.Key != key || s.Id != id || s.Rev != rev || RecordId(new(s.Kind, s.Item)) != id) throw new AccountException(AccountProblem.Damaged);
        if (s.Format > 1) throw new AccountException(AccountProblem.Newer);
        return new(new(s.Kind, s.Item)) { Format = s.Format, Fields = s.Fields, Text = s.Text, Rank = s.Rank, Deleted = s.Deleted };
    }

    public byte[] KeyCheck() => Encoding.UTF8.GetBytes($"check {key}");
    public bool Fits(byte[] keyCheck) => keyCheck.AsSpan().SequenceEqual(KeyCheck());
}

sealed class FakeAccountShelf(string pc) : IAccountShelf
{
    public sealed class Away : Exception;
    public readonly string Pc = pc;
    public Dictionary<AccountRef, AccountItem> Items = [];
    public Dictionary<AccountRef, int> Stamps = [];
    public readonly List<AccountItem> Trashed = [];
    public readonly List<AccountRef> Deleted = [];
    public bool IsAway;
    public HashSet<AccountRef> Busy = [], Broken = [];
    public Action? BeforeWrite;     // once: something changes between the reading and the writing
    public int Besides, Writes, Reads;
    int count;

    public void Set(AccountItem item) { count++; Items[item.Ref] = item; Stamps[item.Ref] = count; }
    public void Remove(AccountRef item) { if (Items.Remove(item, out var i)) Trashed.Add(i); Stamps.Remove(item); }
    /// <summary>The command that deletes everywhere.</summary>
    public void Delete(AccountRef item) { Remove(item); if (!Deleted.Contains(item)) Deleted.Add(item); }

    public Dictionary<AccountRef, string> List() => IsAway ? throw new Away() : Stamps.ToDictionary(p => p.Key, p => $"s{p.Value}");

    public AccountItem? Read(AccountRef item)
    {
        if (Broken.Contains(item)) throw new Away();
        Reads++;
        return Items.GetValueOrDefault(item);
    }

    public bool Write(AccountItem item, AccountItem? over)
    {
        var first = BeforeWrite;
        BeforeWrite = null;
        first?.Invoke();
        if (Busy.Contains(item.Ref) || !AccountItem.Alike(Items.GetValueOrDefault(item.Ref), over)) return false;
        Writes++;
        Set(item);
        return true;
    }

    public AccountRef KeepBeside(AccountItem item)
    {
        Besides++;
        count++;
        var fields = item.Fields.ToDictionary();
        if (fields.TryGetValue("name", out var n)) fields["name"] = n[..^1] + " (second version)\"";
        var copy = item.With(fields: fields, item: new(item.Ref.Kind, $"{item.Ref.Id}-{Pc}-{count}"));
        Set(copy);
        return copy.Ref;
    }

    public bool Trash(AccountRef item, AccountItem over)
    {
        if (Busy.Contains(item) || !AccountItem.Alike(Items.GetValueOrDefault(item), over)) return false;
        Remove(item);
        return true;
    }

    public IReadOnlyList<AccountRef> Deletions() => Deleted.ToList();
    public void Forget(AccountRef deletion) => Deleted.RemoveAll(d => d == deletion);
}

static class Made
{
    public static readonly DateTimeOffset Start = DateTimeOffset.FromUnixTimeSeconds(1_800_000_000);
    public static readonly AccountRef Prefs = new(AccountRef.Settings, "main");

    public static AccountRef Ref(string id) => new(AccountRef.Lecture, id);

    public static AccountItem Lecture(string id, string name = "Talk", string text = "words", int rank = 1, string course = "Geometry") =>
        new(Ref(id)) { Fields = new Dictionary<string, string> { ["name"] = $"\"{name}\"", ["class"] = $"\"{course}\"" }, Text = Bytes(text), Rank = rank };

    public static byte[] Bytes(string s) => Encoding.UTF8.GetBytes(s);
    public static string Str(byte[]? b) => b is null ? "" : Encoding.UTF8.GetString(b);

    public static AccountItem Field(this AccountItem item, string key, string value) =>
        item.With(fields: new Dictionary<string, string>(item.Fields.ToDictionary()) { [key] = value });

    /// <summary>A record as another writer would have left it, on top of everything.</summary>
    public static void Forge(FakeAccountServer server, string id, Func<AccountRecord, AccountRecord> work, AccountRecord? from = null)
    {
        var s = server.Now;
        s.Last++;
        s.Records[id] = work(from ?? s.Records[id]) with { Seq = s.Last };
        server.Now = s;
    }

    public static bool Alike(Dictionary<AccountRef, AccountItem> a, Dictionary<AccountRef, AccountItem> b) =>
        a.Count == b.Count && a.All(p => b.TryGetValue(p.Key, out var other) && AccountItem.Alike(p.Value, other));

    public static void Same(Dictionary<AccountRef, AccountItem> want, Dictionary<AccountRef, AccountItem> got) =>
        Assert.True(Alike(want, got), $"expected [{Shown(want)}], got [{Shown(got)}]");

    static string Shown(Dictionary<AccountRef, AccountItem> d) =>
        string.Join("; ", d.OrderBy(p => p.Key.Key, StringComparer.Ordinal).Select(p => $"{p.Key} {Line(p.Value)}"));

    public static string Line(AccountItem i) =>
        $"{i.Ref.Kind}|{string.Join(",", i.Fields.OrderBy(f => f.Key, StringComparer.Ordinal).Select(f => f.Key + "=" + f.Value))}|{(i.Text is null ? "-" : Str(i.Text))}|{i.Rank}";

    public static string? Field(this FakeAccountShelf shelf, string id, string key) => shelf.Items[Ref(id)].Fields.GetValueOrDefault(key);
    public static string Text(this FakeAccountShelf shelf, string id) => Str(shelf.Items[Ref(id)].Text);
}

/// <summary>One PC: its folder, what its engine remembers, and its clock.</summary>
sealed class Pc
{
    public readonly FakeAccountShelf Shelf;
    public readonly string Folder;
    readonly FakeAccountServer server;
    public string Key = "key";
    public DateTimeOffset Now = Start;
    public AccountEngine Engine = null!;
    public int Piece = 100;
    public (string Step, int N)? Cut;
    public Dictionary<string, int> Seen = [];

    public Pc(string name, World world, FakeAccountShelf? shelf = null)
    {
        (Shelf, server) = (shelf ?? new(name), world.Server);
        Folder = Path.Combine(world.Folder, name);
        Restart();
    }

    public string File => Path.Combine(Folder, "account-sync.json");
    public AccountMemory Memory => (System.IO.File.Exists(File) ? AccountMemory.FromJson(System.IO.File.ReadAllBytes(File)) : null) ?? new();

    /// <summary>As after a crash: only what is on the disk is left.</summary>
    public void Restart()
    {
        Engine?.Dispose();
        Engine = new(server, new FakeAccountSealer(Key), Shelf, Folder, flushes: false, piece: Piece, clock: () => Now, step: name =>
        {
            var n = Seen[name] = Seen.GetValueOrDefault(name) + 1;
            if (Cut is { } c && c.Step == name && c.N == n) { Cut = null; throw new Cut(); }
        });
    }

    public async Task<AccountEngine.Outcome?> Sync(bool now = true)
    {
        try { return await Engine.SyncAsync(now); }
        catch (Cut) { Restart(); return null; }
    }

    /// <summary>Until yes was said and everything went.</summary>
    public async Task Join()
    {
        await Sync();
        Engine.AgreeToUpload();
        await Sync();
    }

    public void Edit(string id, Func<AccountItem, AccountItem> work)
    {
        if (Shelf.Items.GetValueOrDefault(Ref(id)) is { } i) Shelf.Set(work(i));
    }

    public void Set(string id, string field, string value) => Edit(id, i => i.Field(field, value));
    public void Write(string id, string text) => Edit(id, i => i.With(text: Bytes(text)));
}

sealed class World : IDisposable
{
    public readonly FakeAccountServer Server = new();
    public readonly string Folder = Path.Combine(Path.GetTempPath(), "lectern-account-" + Guid.NewGuid().ToString("N"));
    public readonly List<Pc> Pcs = [];

    public World(params string[] names) { foreach (var n in names) Pcs.Add(new(n, this)); }

    public void Dispose()
    {
        foreach (var m in Pcs) m.Engine.Dispose();
        try { Directory.Delete(Folder, recursive: true); } catch (DirectoryNotFoundException) { }
    }

    /// <summary>Everybody looks until nothing moves any more. False: it never comes to rest.</summary>
    public async Task<bool> Quiet(int rounds = 14)
    {
        var still = 0;   // twice, because something can have been put off
        List<int> Moved() => Pcs.Select(m => m.Shelf.Writes + m.Shelf.Besides + m.Shelf.Trashed.Count).ToList();
        for (var i = 0; i < rounds; i++)
        {
            var (before, epoch, writes) = (Server.Now.Last, Server.Now.Epoch, Moved());
            foreach (var m in Pcs) { m.Now += TimeSpan.FromHours(8); await m.Sync(); }
            still = Server.Now.Last == before && Server.Now.Epoch == epoch && writes.SequenceEqual(Moved()) ? still + 1 : 0;
            if (still == 2) return true;
        }
        return false;
    }

    public Dictionary<AccountRef, AccountItem> OnServer(string key = "key")
    {
        var found = new Dictionary<AccountRef, AccountItem>();
        foreach (var r in Server.Now.Records.Values.Where(r => !r.Deleted))
            try
            {
                var i = new FakeAccountSealer(key).Open(r.Body!, r.Id, r.Rev);
                if (!i.Deleted) found[i.Ref] = i;
            }
            catch (AccountException) { }
        return found;
    }

    /// <summary>What is different between a PC and the server, or "".</summary>
    public string Differs()
    {
        var there = OnServer();
        foreach (var m in Pcs.Where(m => !Alike(m.Shelf.Items, there)))
        {
            var keys = there.Keys.Union(m.Shelf.Items.Keys)
                .Where(k => !AccountItem.Alike(there.GetValueOrDefault(k), m.Shelf.Items.GetValueOrDefault(k))).Select(k => k.Id).Order(StringComparer.Ordinal);
            return $"PC {m.Shelf.Pc} and the server differ in {string.Join(",", keys)}";
        }
        foreach (var m in Pcs.Where(m => m.Shelf.Deleted.Count > 0)) return $"PC {m.Shelf.Pc} still has deletions";
        return "";
    }

    /// <summary>The contents of everything, without the ids that the second versions got.</summary>
    public List<string> Contents() => Pcs.Select(m => string.Join("\n", m.Shelf.Items.Values.Select(Line).Order(StringComparer.Ordinal))).ToList();
}

/// <summary>Cleans up the worlds of one test.</summary>
public abstract class AccountWorlds : IDisposable
{
    readonly List<World> worlds = [];

    private protected World NewWorld(params string[] names)
    {
        var w = new World(names.Length == 0 ? ["a", "b"] : names);
        worlds.Add(w);
        return w;
    }

    private protected World Empty()
    {
        var w = new World();
        worlds.Add(w);
        return w;
    }

    /// <summary>Two PCs that have the same lectures and are up to date.</summary>
    private protected async Task<World> Pair(AccountItem[]? items = null, string[]? names = null)
    {
        var w = NewWorld(names ?? []);
        foreach (var i in items ?? [Lecture("one")]) w.Pcs[0].Shelf.Set(i);
        foreach (var m in w.Pcs) await m.Join();
        await w.Quiet();
        return w;
    }

    public void Dispose() { foreach (var w in worlds) w.Dispose(); }
}

// ---- the checks ----

public sealed class AccountSyncBasicsTests : AccountWorlds
{
    [Fact]
    public async Task EverythingGoesUpAndDownAndNothingGoesTwice()
    {
        var w = NewWorld();
        var a = w.Pcs[0];
        a.Shelf.Set(Lecture("one"));
        a.Shelf.Set(new(new(AccountRef.Words, "Geometry")) { Text = Bytes("cosine\n") });
        a.Shelf.Set(new(Prefs) { Fields = new Dictionary<string, string> { ["theme"] = "1" } });
        await a.Join();
        Same(a.Shelf.Items, w.OnServer());
        await w.Pcs[1].Sync();
        Same(a.Shelf.Items, w.Pcs[1].Shelf.Items);
        var (puts, reads) = (w.Server.Count("put"), a.Shelf.Reads);
        var result = await a.Sync();
        Assert.Equal(AccountPhase.Working, result?.Status.Phase);
        Assert.Equal(puts, w.Server.Count("put"));
        Assert.Equal(reads, a.Shelf.Reads);
    }

    [Fact]
    public async Task ALectureThatBothPcsHaveGoesUpOnce()
    {
        var w = NewWorld();
        foreach (var m in w.Pcs) m.Shelf.Set(Lecture("one"));
        foreach (var m in w.Pcs) await m.Join();
        Assert.Equal(1, w.Server.Now.Last);
        Assert.Equal([1, 1], w.Pcs.Select(m => m.Shelf.Items.Count));
    }

    [Fact]
    public async Task AFirstSyncGoesInPiecesAndAnExportHandsOverEverything()
    {
        var w = NewWorld();
        var a = w.Pcs[0];
        for (var i = 0; i < 25; i++) a.Shelf.Set(Lecture($"l{i}"));
        a.Piece = 10;
        a.Restart();
        await a.Sync();
        a.Engine.AgreeToUpload();
        var first = await a.Sync();
        Assert.Equal(10, w.OnServer().Count);
        Assert.Equal(15, first?.Status.Waiting);
        Assert.Equal(1, first?.Wait);
        a.Restart();
        await a.Sync();
        await a.Sync();
        Assert.Equal(25, w.OnServer().Count);
        Assert.Equal(25, w.Server.Now.Last);

        var got = new List<AccountItem>();
        var (items, _) = await w.Pcs[1].Engine.ExportAsync(got.Add);
        Assert.Equal(25, items);
        Assert.Equal(a.Shelf.Items.Keys.ToHashSet(), got.Select(i => i.Ref).ToHashSet());
        Assert.Empty(w.Pcs[1].Shelf.Items);
    }
}

public sealed class AccountSyncEditTests : AccountWorlds
{
    [Fact]
    public async Task DifferentFieldsAreMerged()
    {
        var w = await Pair();
        w.Pcs[0].Set("one", "name", "\"Angles\"");
        w.Pcs[1].Set("one", "class", "\"Algebra\"");
        Assert.True(await w.Quiet());
        Assert.Equal("\"Angles\"", w.Pcs[0].Shelf.Field("one", "name"));
        Assert.Equal("\"Algebra\"", w.Pcs[0].Shelf.Field("one", "class"));
        Assert.Equal("", w.Differs());
        Assert.Equal([0, 0], w.Pcs.Select(m => m.Shelf.Besides));
    }

    [Theory]
    [InlineData("name")]
    [InlineData("text")]
    public async Task TwoVersionsAreBothKeptOnce(string what)
    {
        var w = await Pair(names: ["a", "b", "c"]);
        foreach (var m in w.Pcs.Take(2))
            if (what == "name") m.Set("one", "name", $"\"From {m.Shelf.Pc}\""); else m.Write("one", $"text of {m.Shelf.Pc}");
        Assert.True(await w.Quiet());
        Assert.Equal(1, w.Pcs.Sum(m => m.Shelf.Besides));
        Assert.Equal(2, w.Pcs[2].Shelf.Items.Count);
        Assert.Equal("", w.Differs());
        Assert.True(w.Pcs[1].Engine.ClearNote());
    }

    [Fact]
    public async Task AnAccurateTranscriptReplacesADraft()
    {
        var w = await Pair();
        w.Pcs[0].Write("one", "draft, corrected");
        w.Pcs[1].Edit("one", i => i.With(text: Bytes("accurate"), rank: 3));
        await w.Quiet();
        Assert.Equal("accurate", w.Pcs[0].Shelf.Text("one"));
        Assert.Equal([1, 1], w.Pcs.Select(m => m.Shelf.Items.Count));
    }

    [Fact]
    public async Task OfASettingTheFirstOneCountsAndNothingIsPutBeside()
    {
        var w = await Pair([new(Prefs) { Fields = new Dictionary<string, string> { ["theme"] = "1", ["size"] = "1" } }]);
        for (var i = 0; i < w.Pcs.Count; i++) w.Pcs[i].Shelf.Set(w.Pcs[i].Shelf.Items[Prefs].Field("theme", $"{i + 5}"));
        await w.Quiet();
        Assert.Equal("5", w.Pcs[1].Shelf.Items[Prefs].Fields["theme"]);
        Assert.Equal(0, w.Pcs[1].Shelf.Besides);
    }

    // The transcriber is at work on it, or it changes at this moment.
    [Fact]
    public async Task WhatIsInUseOrChangesDuringTheWritingIsNotLost()
    {
        var w = await Pair();
        w.Pcs[0].Set("one", "name", "\"New\"");
        await w.Pcs[0].Sync();
        var shelf = w.Pcs[1].Shelf;
        shelf.Busy = [Ref("one")];
        var result = await w.Pcs[1].Sync();
        Assert.Equal("\"Talk\"", shelf.Field("one", "name"));
        Assert.Equal(15, result?.Wait);
        shelf.Busy = [];
        shelf.BeforeWrite = () => shelf.Set(shelf.Items[Ref("one")].Field("class", "\"Typed just now\""));
        Assert.True(await w.Quiet());
        Assert.Equal("\"New\"", w.Pcs[0].Shelf.Field("one", "name"));
        Assert.Equal("\"Typed just now\"", w.Pcs[0].Shelf.Field("one", "class"));
    }

    // The other PC is faster between reading and sending.
    [Fact]
    public async Task AWriteNotBasedOnTheNewestVersionIsMergedFirst()
    {
        var w = await Pair();
        var (b, server, sealer) = (w.Pcs[1], w.Server, new FakeAccountSealer("key"));
        var id = sealer.RecordId(Ref("one"));
        b.Set("one", "name", "\"From b\"");
        server.BeforePut = () => Forge(server, id, r => r with { Rev = r.Rev + 1, WriteId = "other", Body = sealer.Seal(Lecture("one", course: "From a"), r.Rev + 1) });
        await b.Sync();
        var merged = w.OnServer()[Ref("one")];
        Assert.Equal("\"From b\"", merged.Fields["name"]);
        Assert.Equal("\"From a\"", merged.Fields["class"]);
    }

    // Another lecture arrives there between looking and sending.
    [Fact]
    public async Task TwoPcsAtWorkAtOnce()
    {
        for (var n = 0; n < 6; n++)
        {
            var w = await Pair();
            var (a, b) = (w.Pcs[0], w.Pcs[1]);
            b.Shelf.Set(Lecture("from b"));
            a.Shelf.Set(Lecture("from a"));
            a.Write("one", "a");
            w.Server.Meanwhile = (n, () => b.Sync());
            await a.Sync();
            w.Server.Meanwhile = null;
            Assert.True(await w.Quiet() && w.Differs() == "" && w.OnServer().Count == 3, $"from call {n}: {w.Differs()}");
        }
    }

    [Fact]
    public async Task ASharedFolderGetsOneSecondVersion()
    {
        var w = NewWorld("a");
        var shared = new FakeAccountShelf("shared");
        w.Pcs.Add(new("x", w, shared));
        w.Pcs.Add(new("y", w, shared));
        w.Pcs[0].Shelf.Set(Lecture("one"));
        foreach (var m in w.Pcs) await m.Join();
        w.Pcs[0].Write("one", "from a");
        w.Pcs[1].Write("one", "from the folder");
        Assert.True(await w.Quiet());
        Assert.Equal(1, shared.Besides);
        Assert.Equal("", w.Differs());
    }
}

public sealed class AccountSyncDeletionTests : AccountWorlds
{
    [Fact]
    public async Task AMissingThingIsNotADeletion()
    {
        var w = await Pair();
        var (a, b) = (w.Pcs[0], w.Pcs[1]);
        a.Shelf.Remove(Ref("one"));
        var result = await a.Sync();
        await w.Quiet();
        Assert.Single(w.OnServer());
        Assert.Single(b.Shelf.Items);
        Assert.Equal(1, result?.Missing);
        Assert.Empty(a.Shelf.Items);                // it doesn't come back by itself
        Assert.True(a.Engine.BringBackMissing());
        await a.Sync();
        Assert.Equal("", w.Differs());
        a.Shelf.Items = [];
        a.Shelf.Stamps = [];
        b.Set("one", "name", "\"Newer\"");
        await w.Quiet();
        Assert.Empty(a.Shelf.Items);                // nor when it changes elsewhere
        a.Shelf.Set(Lecture("one"));
        await w.Quiet();
        Assert.Equal("\"Newer\"", a.Shelf.Field("one", "name"));
    }

    [Fact]
    public async Task ADeletionReachesEverywhereAndCanBeUndoneFromTheBin()
    {
        var w = await Pair();
        var (a, b) = (w.Pcs[0], w.Pcs[1]);
        a.Shelf.Delete(Ref("one"));
        await w.Quiet();
        Assert.Empty(w.OnServer());
        Assert.Empty(b.Shelf.Items);
        Assert.Single(b.Shelf.Trashed);
        Assert.Empty(a.Shelf.Deleted);
        b.Shelf.Set(b.Shelf.Trashed[0]);
        await w.Quiet();
        Assert.Single(a.Shelf.Items);
    }

    [Fact]
    public async Task AnEditFromBeforeWinsOverADeletion()
    {
        var w = await Pair();
        var (a, b) = (w.Pcs[0], w.Pcs[1]);
        a.Shelf.Delete(Ref("one"));
        b.Write("one", "edited");
        await b.Sync();
        var told = await a.Sync();
        await w.Quiet();
        Assert.Equal("edited", a.Shelf.Text("one"));
        Assert.Contains("you deleted is back", told?.Status.Note);
        Assert.Equal("", w.Differs());
    }

    [Fact]
    public async Task AnEditWinsAlsoWhenTheDeletionWasThereFirst()
    {
        var w = await Pair();
        var (a, b) = (w.Pcs[0], w.Pcs[1]);
        a.Shelf.Delete(Ref("one"));
        b.Write("one", "edited");
        await a.Sync();
        var kept = await b.Sync();
        await w.Quiet();
        Assert.Equal("edited", a.Shelf.Text("one"));
        Assert.Contains("deleted on another computer", kept?.Status.Note);
    }

    [Fact]
    public async Task AFolderThatCannotBeReadIsSaidAndDeletesNothing()
    {
        var w = await Pair();
        w.Pcs[0].Shelf.IsAway = true;
        var away = await w.Pcs[0].Sync();
        Assert.Equal(AccountPhase.Trouble, away?.Status.Phase);
        Assert.Equal(AccountEngine.FolderAway, away?.Status.Why);
        Assert.Single(w.OnServer());
    }
}

public sealed class AccountSyncAgreeingTests : AccountWorlds
{
    [Fact]
    public async Task ItAsksBeforeAnythingGoesUp()
    {
        var w = await Pair([Lecture("theirs")], ["a"]);
        var b = new Pc("b", w);
        w.Pcs.Add(b);
        b.Shelf.Set(Lecture("private"));
        b.Shelf.Set(Lecture("theirs", text: "another version"));
        var puts = w.Server.Count("put");
        var result = await b.Sync();
        Asks(2, result);
        await b.Sync();
        b.Restart();
        Asks(2, await b.Sync());
        Assert.Equal(puts, w.Server.Count("put"));
        Assert.Equal("another version", b.Shelf.Text("theirs"));
        Assert.True(b.Engine.AgreeToUpload());
        await w.Quiet();
        Assert.Equal("", w.Differs());
        Assert.Equal(3, b.Shelf.Items.Count);
    }

    static void Asks(int count, AccountEngine.Outcome? result)
    {
        Assert.Equal(AccountPhase.AsksToUpload, result?.Status.Phase);
        Assert.Equal(count, result?.Status.Count);
    }

    // Nothing here that the account hasn't: what comes later is asked about all the same.
    [Fact]
    public async Task APcWithNothingNewAsksToo()
    {
        var w = await Pair([Lecture("theirs")], ["a"]);
        var added = new Pc("new", w);
        w.Pcs.Add(added);
        Asks(0, await added.Sync());
        added.Shelf.Set(Lecture("later"));
        Asks(1, await added.Sync());
        Assert.Single(w.OnServer());
    }

    [Fact]
    public async Task AnotherAccountOnTheSamePcAsksAgain()
    {
        var w = await Pair([Lecture("theirs")], ["a"]);
        var b = new Pc("b", w);
        w.Pcs.Add(b);
        b.Shelf.Set(Lecture("private"));
        b.Shelf.Set(Lecture("theirs", text: "another version"));
        await b.Join();
        await w.Quiet();

        var other = Empty();
        var again = new Pc("b", other, b.Shelf);
        other.Pcs.Add(again);
        Directory.CreateDirectory(again.Folder);
        File.Copy(b.File, again.File, overwrite: true);
        again.Key = "other key";
        again.Restart();
        b.Shelf.Delete(Ref("private"));
        Asks(2, await again.Sync());
        Assert.Equal(0, other.Server.Count("put"));
        Assert.Empty(again.Memory.Entries);
    }

    [Fact]
    public async Task WhatCannotBeComparedIsNotTakenForAgreement()
    {
        var w = await Pair([Lecture("one")], ["a"]);
        var c = new Pc("c", w);
        w.Pcs.Add(c);
        c.Shelf.Set(Lecture("one", text: "mine"));
        c.Shelf.Broken = [Ref("one")];
        await c.Sync();
        Assert.False(c.Memory.Agreed);
    }

    [Fact]
    public async Task TheSlowerOfTwoPcsStartingTheAccountIsAskedForTheKey()
    {
        var w = NewWorld();
        var (slow, server) = (w.Pcs[1], w.Server);
        slow.Key = "slow key";
        slow.Restart();
        server.BeforeStart = () => server.Now = new() { Epoch = "first", Check = new FakeAccountSealer("key").KeyCheck() };
        var result = await slow.Sync();
        Assert.Equal(AccountPhase.NeedsKey, result?.Status.Phase);
        slow.Key = "key";
        slow.Restart();
        Asks(0, await slow.Sync());
    }

    [Fact]
    public async Task ADeletedAccountPausesAndIsNotStartedAgain()
    {
        var w = NewWorld();
        var a = w.Pcs[0];
        w.Server.LoseStart = true;
        await a.Sync();
        await a.Sync();
        Assert.Equal(1, w.Server.Epochs);                  // a lost answer starts the account once
        w.Server.Now = new();
        var result = await a.Sync();
        Assert.Equal(AccountPhase.Paused, result?.Status.Phase);
        Assert.Equal(1, w.Server.Epochs);
        Assert.True(a.Engine.Forget());
        Assert.False(File.Exists(a.File));
    }
}

public sealed class AccountSyncEpochTests : AccountWorlds
{
    [Fact]
    public async Task ARestoredBackupLosesNothing()
    {
        var w = await Pair([Lecture("one"), Lecture("two"), Lecture("three")]);
        var a = w.Pcs[0];
        var backup = w.Server.Now;
        a.Write("one", "after the backup");
        a.Shelf.Delete(Ref("two"));
        a.Shelf.Set(Lecture("four"));
        await w.Quiet();
        var want = new Dictionary<AccountRef, AccountItem>(a.Shelf.Items);
        w.Server.Restore(backup);
        Assert.True(await w.Quiet());
        Same(want, a.Shelf.Items);
        Assert.Equal("", w.Differs());
        Assert.Equal([0, 0], w.Pcs.Select(m => m.Shelf.Besides));
    }

    [Fact]
    public async Task AnEditWithALowerRevIsNotTakenForAnOldOne()
    {
        var w = await Pair();
        var (a, b) = (w.Pcs[0], w.Pcs[1]);
        var old = w.Server.Now;
        for (var i = 1; i <= 4; i++) { b.Write("one", $"b{i}"); await b.Sync(); }
        await w.Quiet();
        w.Server.Restore(old);
        await a.Sync();
        a.Write("one", "a, newest");
        await a.Sync();
        await w.Quiet();
        Assert.All(w.Pcs, m => Assert.Contains(m.Shelf.Items.Values, i => Str(i.Text) == "a, newest"));
        Assert.Equal("", w.Differs());
    }

    [Fact]
    public async Task ARestoreDuringAPassIsTakenInIt()
    {
        var w = await Pair();
        var (before, server) = (w.Server.Now, w.Server);
        w.Pcs[0].Write("one", "x");
        server.BeforePut = () => server.Restore(before);
        var result = await w.Pcs[0].Sync();
        Assert.Equal(AccountPhase.Working, result?.Status.Phase);
        Assert.Equal("x", Str(w.OnServer()[Ref("one")].Text));
    }

    [Fact]
    public async Task AResetByAnotherPcDeletesNothing()
    {
        var w = await Pair();
        var (a, b) = (w.Pcs[0], w.Pcs[1]);
        a.Key = "new key";
        a.Restart();
        Assert.Equal(AccountPhase.NeedsKey, (await a.Sync())?.Status.Phase);
        await a.Engine.StartOverAsync();
        await a.Engine.StartOverAsync();
        Assert.Equal(1, w.Server.Count("reset"));
        await a.Join();
        var stopped = await b.Sync();
        Assert.Equal(AccountPhase.NeedsKey, stopped?.Status.Phase);
        Assert.Single(b.Shelf.Items);
        b.Key = "new key";
        b.Restart();
        await b.Sync();
        Same(w.OnServer("new key"), b.Shelf.Items);
    }
}

public sealed class AccountSyncRecordTests : AccountWorlds
{
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task ARecordThatCannotBeTakenStaysAsItIs(bool newer)
    {
        var w = await Pair([Lecture("one"), Lecture("two")]);
        var (a, sealer) = (w.Pcs[0], new FakeAccountSealer("key"));
        var id = sealer.RecordId(Ref("one"));
        byte[] body = [];
        Forge(w.Server, id, r => r with
        {
            Rev = r.Rev + 1, WriteId = "w", Body = body = newer ? sealer.Seal(Lecture("one").With(format: 2), r.Rev + 1) : Bytes("rubbish"),
        });
        a.Write("one", "edited");
        w.Pcs[1].Write("two", "goes on");
        await w.Quiet();
        Assert.Equal(body, w.Server.Now.Records[id].Body);
        Assert.Equal("edited", a.Shelf.Text("one"));
        Assert.Equal("goes on", a.Shelf.Text("two"));
        Assert.Equal(1, a.Memory.Notes.GetValueOrDefault(newer ? AccountMemory.Note.Newer : AccountMemory.Note.Damaged));
        var calls = w.Server.Count("changes");
        await a.Sync();
        Assert.Equal(calls, w.Server.Count("changes"));
    }

    [Fact]
    public async Task OneThatIsTooBigDoesNotHoldUpTheOthers()
    {
        var w = await Pair();
        var a = w.Pcs[0];
        w.Server.Largest = 3000;
        a.Shelf.Set(Lecture("big", text: new string('x', 9000)));
        a.Shelf.Set(Lecture("small"));
        var result = await a.Sync();
        Assert.Equal([Ref("one"), Ref("small")], w.OnServer().Keys.OrderBy(r => r.Id, StringComparer.Ordinal));
        Assert.Equal(1, result?.Status.Waiting);
        var puts = w.Server.Count("put");
        await a.Sync();
        Assert.Equal(puts, w.Server.Count("put"));
        a.Shelf.Set(Lecture("big", text: "shorter"));
        await a.Sync();
        Assert.Equal(3, w.OnServer().Count);
    }

    [Fact]
    public async Task AFullAccountIsSaidAndDownloadsGoOn()
    {
        var w = await Pair();
        var a = w.Pcs[0];
        w.Server.Allowed = 400;
        a.Shelf.Set(Lecture("more", text: new string('y', 400)));
        w.Pcs[1].Set("one", "name", "\"Tale\"");
        await w.Pcs[1].Sync();
        var result = await a.Sync();
        Assert.Equal(AccountPhase.Trouble, result?.Status.Phase);
        Assert.Equal(AccountEngine.Sentence(AccountProblem.Full), result?.Status.Why);
        Assert.Equal("\"Tale\"", a.Shelf.Field("one", "name"));
        w.Server.Allowed = 1 << 20;
        await w.Quiet();
        Assert.Equal("", w.Differs());
    }

    [Fact]
    public async Task OneThatFailsDoesNotHoldUpTheOthersAndIsTriedAgain()
    {
        var w = await Pair();
        var a = w.Pcs[0];
        w.Server.Refuse[new FakeAccountSealer("key").RecordId(Ref("bad"))] = AccountProblem.Other;
        a.Shelf.Set(Lecture("bad"));
        a.Shelf.Set(Lecture("good"));
        a.Shelf.Set(Lecture("unreadable"));
        a.Shelf.Broken = [Ref("unreadable")];
        await w.Quiet();
        Assert.Equal([Ref("good"), Ref("one")], w.OnServer().Keys.OrderBy(r => r.Id, StringComparer.Ordinal));
        w.Server.Refuse = [];
        a.Shelf.Broken = [];
        await w.Quiet();
        Assert.Equal("", w.Differs());
    }
}

/// <summary>A server that lies, or was put back without a new epoch.</summary>
public sealed class AccountSyncLieTests : AccountWorlds
{
    [Theory]
    [InlineData(true)]     // a deletion that nobody sealed
    [InlineData(false)]    // an old version shown again
    public async Task AForgedRecordChangesNothing(bool bare)
    {
        var w = await Pair();
        var id = new FakeAccountSealer("key").RecordId(Ref("one"));
        var old = w.Server.Now.Records[id];
        w.Pcs[0].Write("one", "newer");
        await w.Quiet();
        Forge(w.Server, id, r => bare ? r with { Rev = r.Rev + 1, WriteId = "w", Deleted = true, Body = null } : r, bare ? null : old);
        await w.Quiet();
        foreach (var m in w.Pcs)
        {
            Assert.Equal("newer", m.Shelf.Text("one"));
            Assert.Empty(m.Shelf.Trashed);
            Assert.Equal(1, m.Memory.Notes.GetValueOrDefault(AccountMemory.Note.Damaged));
        }
    }

    // The number of a write that this PC sent, without an answer, on an old version.
    [Fact]
    public async Task ABorrowedWriteNumberOpensNoWayBack()
    {
        var p = await Pair();
        var (id, a) = (new FakeAccountSealer("key").RecordId(Ref("one")), p.Pcs[0]);
        var olds = new List<AccountRecord> { p.Server.Now.Records[id] };
        foreach (var text in new[] { "second", "third" })
        {
            a.Write("one", text);
            await a.Sync();
            olds.Add(p.Server.Now.Records[id]);
        }
        p.Server.Refuse[id] = AccountProblem.Other;
        a.Write("one", "the newest");
        await a.Sync();
        var sent = a.Memory.Entries.GetValueOrDefault(id).Pending?.LastOrDefault()?.WriteId ?? "";
        Assert.NotEqual("", sent);
        foreach (var (rev, writeId, body) in new[] { (1L, sent, Bytes("x")), (olds[1].Rev, olds[1].WriteId, olds[1].Body!) })
        {
            Forge(p.Server, id, r => r with { Rev = rev, WriteId = writeId, Body = body }, olds[1]);
            await a.Sync();
        }
        Assert.Equal("the newest", a.Shelf.Text("one"));
    }

    // A real deletion from before the lecture came back.
    [Fact]
    public async Task AnOldDeletionShownAgainDeletesNothing()
    {
        var w = await Pair();
        var id = new FakeAccountSealer("key").RecordId(Ref("one"));
        var one = w.Pcs[0].Shelf.Items[Ref("one")];
        w.Pcs[0].Shelf.Delete(Ref("one"));
        await w.Quiet();
        var deletion = w.Server.Now.Records[id];
        Assert.False(deletion.Deleted);                    // a deletion goes sealed
        w.Pcs[0].Shelf.Set(one);
        await w.Quiet();
        Forge(w.Server, id, r => r, deletion);
        await w.Quiet();
        Assert.Equal([1, 1], w.Pcs.Select(m => m.Shelf.Items.Count));
    }
}

public sealed class AccountSyncNetworkTests : AccountWorlds
{
    [Fact]
    public async Task ItWaitsAsAskedAndPausesWhenSignedOut()
    {
        var w = await Pair();
        var a = w.Pcs[0];
        w.Server.Fails = (AccountProblem.Offline, 0);
        double?[] waits = [(await a.Sync())?.Wait, (await a.Sync())?.Wait, (await a.Sync())?.Wait];
        Assert.Equal([60, 120, 240], waits);
        w.Server.Fails = (AccountProblem.Busy, 90);
        var result = await a.Sync();
        Assert.Equal(90, result?.Wait);
        w.Server.Fails = null;
        var calls = w.Server.Calls.Count;
        result = await a.Sync();
        Assert.Equal(calls, w.Server.Calls.Count);         // isn't called before, also when asked
        Assert.True(result?.MustWait);
        a.Now += TimeSpan.FromSeconds(91);
        result = await a.Sync();
        Assert.Equal(AccountPhase.Working, result?.Status.Phase);
        w.Server.Fails = (AccountProblem.SignedOut, 0);
        result = await a.Sync();
        Assert.Equal(AccountPhase.Paused, result?.Status.Phase);
        Assert.Equal(AccountEngine.Sentence(AccountProblem.SignedOut), result?.Status.Why);
        Assert.Null(result?.Wait);
        Assert.Single(a.Shelf.Items);
    }

    [Fact]
    public async Task LostAnswersMakeNoSecondVersion()
    {
        var w = await Pair();
        var a = w.Pcs[0];
        a.Write("one", "sent");
        w.Server.LosePut = 1;
        await a.Sync();
        a.Write("one", "sent, and edited");
        await w.Quiet();
        Assert.Equal([0, 0], w.Pcs.Select(m => m.Shelf.Besides));
        Assert.Equal("sent, and edited", Str(w.OnServer()[Ref("one")].Text));
        Assert.Equal(3, w.Server.Now.Records.Values.First().Rev);
        a.Shelf.Delete(Ref("one"));
        w.Server.LosePut = 1;
        await a.Sync();
        await w.Quiet();
        Assert.Equal("", w.Differs());
        Assert.Empty(w.OnServer());
    }

    [Fact]
    public async Task OfflineAfterAnyNumberOfCallsEndsTheSame()
    {
        for (var n = 0; n < 14; n++)
        {
            var w = await Pair([Lecture("one"), Lecture("two")]);
            w.Pcs[0].Write("one", "a");
            w.Pcs[0].Shelf.Set(Lecture("three"));
            w.Pcs[1].Write("two", "b");
            foreach (var m in w.Pcs) { w.Server.OfflineAfter = n; await m.Sync(); }
            w.Server.OfflineAfter = null;
            await w.Quiet();
            Assert.True(w.Differs() == "" && w.OnServer().Count == 3 && w.Pcs.All(m => m.Shelf.Besides == 0), $"offline after {n} calls: {w.Differs()}");
        }
    }
}

public sealed class AccountSyncMemoryTests : AccountWorlds
{
    [Theory]
    [InlineData("missing")]
    [InlineData("damaged")]
    [InlineData("older")]
    public async Task ALostMemoryLosesNothing(string what)
    {
        var w = await Pair([Lecture("one"), Lecture("two"), Lecture("three")]);
        var (a, b) = (w.Pcs[0], w.Pcs[1]);
        var old = File.ReadAllBytes(a.File);
        a.Write("one", "a1");
        b.Write("two", "b1");
        await w.Quiet();
        switch (what)
        {
            case "missing": File.Delete(a.File); break;
            case "damaged": File.WriteAllText(a.File, "{\"Entries\":"); break;
            default: File.WriteAllBytes(a.File, old); break;
        }
        a.Restart();
        var last = w.Server.Now.Last;
        Assert.True(await w.Quiet());
        Assert.Equal(last, w.Server.Now.Last);             // nothing is sent again
        Assert.Equal("", w.Differs());
        Assert.Equal([3, 3], w.Pcs.Select(m => m.Shelf.Items.Count));
        Assert.True(a.Engine.AgreeToUpload());

        // Lost with an edit under way.
        b.Write("one", "b2");
        await b.Sync();
        a.Write("one", "a2");
        File.Delete(a.File);
        a.Restart();
        await a.Join();
        await w.Quiet();
        var texts = w.OnServer().Values.Select(i => Str(i.Text)).ToList();
        Assert.Contains("a2", texts);
        Assert.Contains("b2", texts);
        Assert.Equal("", w.Differs());
    }

    // It says that all was read, and doesn't know of a record.
    [Fact]
    public async Task AMemoryWithAHoleFindsWhatItDoesNotKnow()
    {
        var w = await Pair();
        var a = w.Pcs[0];
        var holey = a.Memory;
        holey.Entries = [];
        File.WriteAllBytes(a.File, holey.ToJson());
        a.Set("one", "name", "\"Later\"");
        await w.Quiet();
        Assert.Equal("", w.Differs());
        Assert.Contains(w.OnServer().Values, i => i.Fields.GetValueOrDefault("name")?.Contains("Later") == true);
    }

    [Fact]
    public async Task OnlyOneCopyOfLecternDoesThis()
    {
        var w = await Pair();
        using var second = new AccountEngine(w.Server, new FakeAccountSealer("key"), w.Pcs[0].Shelf, w.Pcs[0].Folder);
        var result = await second.SyncAsync();
        Assert.Equal(AccountPhase.Trouble, result.Status.Phase);
        Assert.Equal(AccountEngine.OtherCopy, result.Status.Why);
    }

    // Every property away from its default, so that one that isn't written or read is noticed.
    [Fact]
    public void EverythingThatIsRememberedComesBackFromTheFile()
    {
        var print = new AccountMemory.Print { Fields = new Dictionary<string, string> { ["name"] = "\"N\"", ["class"] = "\"C\"" }, Text = "abc", Rank = 3 };
        var other = new AccountMemory.Print { Fields = new Dictionary<string, string> { ["marks"] = "[1]" }, Text = "def", Rank = 1 };
        var entry = new AccountMemory.Entry
        {
            Ref = new(AccountRef.Words, "Algèbre"), Rev = 7, WriteId = "write", Base = print, Deleted = true, Mine = true, Stamp = "s9", Seq = 12,
            Open = true, Blocked = AccountMemory.Blocks.Newer, NeedsYes = true, Wanted = true, History = ["x", "y"], Unseen = true, Adrift = true,
            Resend = true, Pending = [new("p1", 6, other), new("p2", 7, null)], Keeping = other, Kept = print, Refused = other, Tries = 4,
            TryAfter = Start.AddSeconds(1.5),
        };
        var damaged = entry;                               // a copy, as it is a value
        damaged.Blocked = AccountMemory.Blocks.Damaged;
        var memory = new AccountMemory
        {
            KeyCheck = [1, 2, 3], Epoch = "epoch-2", Cursor = 41, Agreed = true,
            Entries = new() { ["id"] = entry, ["other"] = damaged, ["empty"] = new() },
            Notes = Enum.GetValues<AccountMemory.Note>().ToDictionary(n => n, n => (int)n + 1),
        };
        object blank = new AccountMemory.Entry();
        foreach (var p in typeof(AccountMemory.Entry).GetProperties())
            Assert.False(Equals(p.GetValue(entry), p.GetValue(blank)), $"{p.Name} is still the default");

        var read = AccountMemory.FromJson(memory.ToJson());
        Assert.NotNull(read);
        Assert.Equal(memory.KeyCheck, read.KeyCheck);
        Assert.Equal((memory.Epoch, memory.Cursor, memory.Agreed), (read.Epoch, read.Cursor, read.Agreed));
        Assert.Equal(memory.Notes.OrderBy(n => n.Key), read.Notes.OrderBy(n => n.Key));
        Assert.Equal(memory.Entries.Keys.Order(), read.Entries.Keys.Order());
        foreach (var (id, want) in memory.Entries)
        {
            object a = want, b = read.Entries[id];
            foreach (var p in typeof(AccountMemory.Entry).GetProperties())
            {
                var (x, y) = (p.GetValue(a), p.GetValue(b));
                var same = x switch
                {
                    IReadOnlyList<string> list => y is IReadOnlyList<string> l && list.SequenceEqual(l),
                    IReadOnlyList<AccountMemory.Pending> list => y is IReadOnlyList<AccountMemory.Pending> l && list.SequenceEqual(l),
                    _ => Equals(x, y),
                };
                Assert.True(same, $"{p.Name} of {id} came back different");
            }
        }
    }
}

/// <summary>A little of everything, cut off at each step.</summary>
static class BusyPair
{
    /// <summary>A merge, two versions, a deletion each way, an edit against a deletion, something new.</summary>
    public static async Task<World> Make(bool restored)
    {
        var w = new World("a", "b");
        var (a, b) = (w.Pcs[0], w.Pcs[1]);
        foreach (var id in new[] { "merge", "both", "gone", "gone there", "edited", "plain" }) a.Shelf.Set(Lecture(id));
        foreach (var m in w.Pcs) await m.Join();
        await w.Quiet();
        var backup = w.Server.Now;
        if (restored)
        {
            a.Write("plain", "after the backup");
            await w.Quiet();
            w.Server.Restore(backup);
        }
        b.Set("merge", "name", "\"From b\"");
        b.Write("both", "b");
        b.Write("edited", "edited by b");
        b.Shelf.Delete(Ref("gone there"));
        b.Shelf.Set(Lecture("new there"));
        await b.Sync();
        a.Set("merge", "class", "\"From a\"");
        a.Write("both", "a");
        a.Shelf.Delete(Ref("gone"));
        a.Shelf.Delete(Ref("edited"));
        a.Shelf.Set(Lecture("new here"));
        a.Seen = [];
        return w;
    }
}

public sealed class AccountSyncCutTests
{
    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task APassCutOffAnywhereEndsTheSame(bool restored)
    {
        using var calm = await BusyPair.Make(restored);
        await calm.Pcs[0].Sync();
        var steps = new Dictionary<string, int>(calm.Pcs[0].Seen);
        await calm.Quiet();
        var want = calm.Contents();
        Assert.Equal("", calm.Differs());
        Assert.Equal([], AccountEngine.Steps.Where(s => !steps.ContainsKey(s) && s is not ("start" or "started" or "restored")));
        var bad = new List<string>();
        foreach (var (step, times) in steps.OrderBy(p => p.Key, StringComparer.Ordinal))
            for (var n = 1; n <= times; n++)
            {
                using var w = await BusyPair.Make(restored);
                var a = w.Pcs[0];
                a.Cut = (step, n);
                await a.Sync();
                if (a.Cut is not null) bad.Add($"{step} {n} was never reached");
                a.Restart();
                await a.Join();
                if (!await w.Quiet()) bad.Add($"{step} {n} never rests");
                var got = w.Contents();
                if (!got.SequenceEqual(want)) bad.Add($"{step} {n} ends differently: {got[0]} INSTEAD OF {want[0]}");
                if (w.Differs() != "") bad.Add($"{step} {n}: {w.Differs()}");
            }
        Assert.True(bad.Count == 0, string.Join("\n", bad.Take(10)));
    }

    // The very first pass.
    [Theory]
    [InlineData("hello")]
    [InlineData("start")]
    [InlineData("started")]
    [InlineData("epoch")]
    [InlineData("intend")]
    [InlineData("put")]
    [InlineData("saved")]
    [InlineData("tidy")]
    public async Task AFirstPassCutOffGoesUpOnce(string step)
    {
        using var w = new World("a", "b");
        var a = w.Pcs[0];
        a.Shelf.Set(Lecture("one"));
        a.Cut = (step, 1);
        await a.Join();
        await a.Join();
        await w.Quiet();
        Assert.Null(a.Cut);
        Assert.Equal("", w.Differs());
        Assert.Equal(1, w.Server.Epochs);
        Assert.Equal(1, w.Server.Now.Last);
    }
}

/// <summary>The same, and what is remembered is lost with it. A deletion may come back then, but no content is lost or there twice.</summary>
public sealed class AccountSyncCutLostTests
{
    [Fact]
    public async Task ACutWithALostMemoryKeepsEveryContentOnce()
    {
        using var calm = await BusyPair.Make(restored: false);
        await calm.Pcs[0].Sync();
        var bad = new List<string>();
        foreach (var (step, times) in calm.Pcs[0].Seen.OrderBy(p => p.Key, StringComparer.Ordinal).ToList())
            for (var n = 1; n <= times; n++)
            {
                using var w = await BusyPair.Make(restored: false);
                var a = w.Pcs[0];
                a.Cut = (step, n);
                await a.Sync();
                File.Delete(a.File);
                a.Restart();
                await a.Join();
                if (!await w.Quiet()) bad.Add($"{step} {n} never rests");
                if (w.Differs() != "") bad.Add($"{step} {n}: {w.Differs()}");
                var all = w.OnServer().Values.ToList();
                foreach (var t in new[] { "a", "b", "edited by b" })
                    if (all.Count(i => Str(i.Text) == t) != 1) bad.Add($"{step} {n}: «{t}» is there {all.Count(i => Str(i.Text) == t)} times");
                var names = string.Concat(all.SelectMany(i => i.Fields.Values));
                if (!names.Contains("From a") || !names.Contains("From b")) bad.Add($"{step} {n}: a merged field is lost");
            }
        Assert.True(bad.Count == 0, string.Join("\n", bad.Take(10)));
    }
}

/// <summary>The same numbers for the same seed.</summary>
struct Dice(ulong seed)
{
    ulong state = unchecked(seed * 0x9E3779B97F4A7C15UL + 1);

    ulong Next()
    {
        unchecked
        {
            state += 0x9E3779B97F4A7C15UL;
            var z = state;
            z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9UL;
            z = (z ^ (z >> 27)) * 0x94D049BB133111EBUL;
            return z ^ (z >> 31);
        }
    }

    public int Below(int n) => (int)(Next() % (ulong)n);
    public bool OneIn(int n) => Below(n) == 0;
}

/// <summary>Every edit writes a word that is nowhere else. In the end each word must be somewhere, but for those that a person replaced
/// knowingly, and drafts that an accurate transcript replaced.</summary>
static class Stories
{
    public static async Task Many(ulong first, int count, bool restores)
    {
        var from = ulong.TryParse(Environment.GetEnvironmentVariable("LECTERN_ACCOUNT_SEEDS"), out var set) ? set : first;
        var bad = new List<string>();
        for (var seed = from; seed < from + (ulong)count; seed++)
            if (await Story(seed, restores) is { Length: > 0 } what) bad.Add($"seed {seed}: {what}");
        Assert.True(bad.Count == 0, $"{bad.Count} of {count} stories\n" + string.Join("\n", bad.Take(8)));
    }

    /// <summary>The words in a version. A second version has a longer name.</summary>
    static IEnumerable<string> Inside(string s)
    {
        var word = new StringBuilder();
        foreach (var c in s + " ")
            if (char.IsLetterOrDigit(c) || c == '.') word.Append(c);
            else
            {
                var w = word.ToString();
                word.Clear();
                if (w.StartsWith('w') && w.EndsWith('.')) yield return w;
            }
    }

    static async Task<string> Story(ulong seed, bool restores)
    {
        var dice = new Dice(seed);
        var words = 0;
        HashSet<string> replaced = [], accurate = [];
        Dictionary<string, string> drafts = [];
        List<string> log = [];
        using var w = new World("a", "b", "c");
        foreach (var m in w.Pcs) await m.Join();
        var backup = w.Server.Now;
        Dictionary<string, byte[]> oldMemory = [];
        string Word() => $"w{++words}.";
        for (var turn = 0; turn < 50; turn++)
        {
            var at = dice.Below(3);
            var (m, other) = (w.Pcs[at], w.Pcs[(at + 1 + dice.Below(2)) % 3]);
            var refs = m.Shelf.Items.Keys.OrderBy(r => r.Id, StringComparer.Ordinal).ToList();
            var name = m.Shelf.Pc;
            switch (dice.Below(18))
            {
                case 0 or 1:
                {
                    var t = Word();
                    var id = $"l{words}";
                    var i = Lecture(id, name: Word(), text: t, course: Word());
                    drafts[t] = id;
                    m.Shelf.Set(i);
                    log.Add($"{name} new {id}");
                    break;
                }
                case >= 2 and <= 4 when refs.Count > 0:
                {
                    var r = refs[dice.Below(refs.Count)];
                    var field = dice.OneIn(2) ? "name" : "class";
                    var added = Word();
                    m.Edit(r.Id, i =>
                    {
                        replaced.UnionWith(Inside(i.Fields.GetValueOrDefault(field) ?? ""));
                        return i.Field(field, $"\"{added}\"");
                    });
                    log.Add($"{name} {field} of {r.Id} is {added}");
                    break;
                }
                case 5 or 6 when refs.Count > 0:
                {
                    var r = refs[dice.Below(refs.Count)];
                    var added = Word();
                    m.Edit(r.Id, i =>
                    {
                        replaced.UnionWith(Inside(Str(i.Text)));
                        var rank = i.Rank == 1 && dice.OneIn(4) ? 3 : i.Rank;
                        if (rank == 3) accurate.Add(r.Id); else drafts[added] = r.Id;
                        return i.With(text: Bytes(added), rank: rank);
                    });
                    log.Add($"{name} text of {r.Id} is {added}");
                    break;
                }
                case 7 when refs.Count > 0:
                {
                    var r = refs[dice.Below(refs.Count)];
                    m.Shelf.Delete(r);
                    log.Add($"{name} deletes {r.Id}");
                    break;
                }
                case 8 when refs.Count > 0 && dice.OneIn(2):
                {
                    var r = refs[dice.Below(refs.Count)];
                    m.Shelf.Remove(r);
                    log.Add($"{name} misses {r.Id}");
                    break;
                }
                case 9:
                    m.Cut = (AccountEngine.Steps[dice.Below(AccountEngine.Steps.Length)], 1 + dice.Below(3));
                    m.Seen = [];
                    log.Add($"{name} cut at {m.Cut}");
                    await m.Sync();
                    m.Cut = null;
                    break;
                case 10:
                    w.Server.OfflineAfter = dice.Below(6);
                    log.Add($"{name} offline after {w.Server.OfflineAfter}");
                    await m.Sync();
                    w.Server.OfflineAfter = null;
                    break;
                case 11:
                    w.Server.LosePut = 1 + dice.Below(2);
                    log.Add($"{name} loses an answer");
                    await m.Sync();
                    w.Server.LosePut = null;
                    break;
                case 12 when dice.OneIn(3):
                    log.Add($"{name} memory");
                    if (dice.OneIn(2) && oldMemory.TryGetValue(name, out var old)) File.WriteAllBytes(m.File, old); else File.Delete(m.File);
                    m.Restart();
                    await m.Join();
                    break;
                case 13 when dice.OneIn(2):
                    if (restores && dice.OneIn(2)) { w.Server.Restore(backup); log.Add("restore"); }
                    else
                    {
                        backup = w.Server.Now;
                        log.Add("backup");
                        if (File.Exists(m.File)) oldMemory[name] = File.ReadAllBytes(m.File); else oldMemory.Remove(name);
                    }
                    break;
                case 14 or 15:
                {
                    var after = dice.Below(5);
                    log.Add($"{name} syncs, and {other.Shelf.Pc} before its call {after}");
                    w.Server.Meanwhile = (after, () => other.Sync());
                    await m.Sync();
                    w.Server.Meanwhile = null;
                    break;
                }
                default:
                    log.Add($"{name} syncs");
                    m.Now += TimeSpan.FromSeconds(dice.Below(4000));
                    await m.Sync(now: dice.OneIn(2));
                    break;
            }
        }
        string Log() => "\n" + string.Join("\n", log);
        foreach (var m in w.Pcs) await m.Join();
        if (!await w.Quiet(25)) return "never comes to rest" + Log();
        foreach (var m in w.Pcs) m.Engine.BringBackMissing();
        if (!await w.Quiet(25)) return "never comes to rest in the end" + Log();
        if (w.Differs() != "") return w.Differs() + Log();
        HashSet<string> found = [];
        foreach (var i in w.Pcs.SelectMany(m => m.Shelf.Items.Values.Concat(m.Shelf.Trashed)))
        {
            foreach (var f in i.Fields.Values) found.UnionWith(Inside(f));
            found.UnionWith(Inside(Str(i.Text)));
        }
        var lost = Enumerable.Range(1, words).Select(n => $"w{n}.")
            .Where(t => !found.Contains(t) && !replaced.Contains(t) && !(drafts.TryGetValue(t, out var id) && accurate.Contains(id))).ToList();
        return lost.Count == 0 ? "" : $"lost {string.Join(",", lost)}" + Log();
    }
}

public sealed class AccountSyncRandomTests
{
    [Fact]
    public Task RandomStoriesOnThreePcsLoseNothing() => Stories.Many(1, 150, restores: false);
}

public sealed class AccountSyncRandomRestoredTests
{
    [Fact]
    public Task RandomStoriesWithRestoredBackupsLoseNothing() => Stories.Many(1001, 100, restores: true);
}
