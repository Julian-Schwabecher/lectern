// The optional account: what goes where, in which order, and what to remember. Step for step the engine of app/account_sync.swift, so that
// a PC and a Mac decide the same. See Contracts.Account.cs and research_notes/accounts/protocol.md.
//
// One pass (SyncAsync) does all there is to do now, and can be cut off anywhere. What makes that safe:
//   - Every write, on the server and on this PC, says which version it replaces, and is refused if there is another one by then.
//   - What is remembered is the last version that this PC and the server had in common. It is changed only after both have it.
//   - A write to the server is noted down before it is sent. When its answer is lost, its WriteId on the server says that it arrived.
//   - Without the memory, equal content is recognised, and different content counts as changed on both sides. Nothing is lost by that.
//   - A thing that isn't on this PC says nothing. Only IAccountShelf.Deletions() does.
// Nothing here writes to a log.
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Lectern.Core;

/// <summary>What the engine remembers between two passes, in one file. KeyCheck says which account it is about: for another one it isn't used.</summary>
sealed class AccountMemory
{
    /// <summary>What a version contains, with a hash in place of the text.</summary>
    public sealed class Print : IEquatable<Print>
    {
        public IReadOnlyDictionary<string, string> Fields { get; init; } = new Dictionary<string, string>();
        public string? Text { get; init; }
        public int Rank { get; init; }

        public static Print Of(AccountItem item) =>
            new() { Fields = item.Fields, Text = item.Text is null ? null : Convert.ToHexStringLower(SHA256.HashData(item.Text)), Rank = item.Rank };

        public bool Equals(Print? other) => other is not null && Text == other.Text && Rank == other.Rank && AccountItem.AlikeFields(Fields, other.Fields);
        public override bool Equals(object? other) => Equals(other as Print);
        public override int GetHashCode() => HashCode.Combine(Text, Rank);
        public static bool operator ==(Print? a, Print? b) => a is null ? b is null : a.Equals(b);
        public static bool operator !=(Print? a, Print? b) => !(a == b);
        /// <summary>The name in it, as JSON.</summary>
        [JsonIgnore] public string Name => Fields.GetValueOrDefault("name") ?? "";
    }

    /// <summary>A write that was sent, or was about to be. Content null: a deletion.</summary>
    public sealed record Pending(string WriteId, long Base, Print? Content);

    public enum Blocks { Newer, Damaged }

    /// <summary>A value, so that a copy is a copy: what a step has worked out counts only once it is put back.</summary>
    public struct Entry()
    {
        /// <summary>Null: a record that was never opened here.</summary>
        public AccountRef? Ref { get; set; }
        // The last version that this PC and the server had in common
        /// <summary>0: the server has none.</summary>
        public long Rev { get; set; }
        public string WriteId { get; set; } = "";
        /// <summary>Of a deleted thing: what it was before.</summary>
        public Print? Base { get; set; }
        public bool Deleted { get; set; }
        /// <summary>Deleted by this PC.</summary>
        public bool Mine { get; set; }
        /// <summary>Of the thing on this PC when it was the same as Base.</summary>
        public string? Stamp { get; set; }
        // The server's newest version, as far as it was seen
        public long Seq { get; set; }
        /// <summary>It isn't on this PC yet.</summary>
        public bool Open { get; set; }
        /// <summary>It can't be opened, and stays as it is on both sides.</summary>
        public Blocks? Blocked { get; set; }
        /// <summary>Open, because the person has not agreed to upload yet.</summary>
        public bool NeedsYes { get; set; }
        /// <summary>It is missing here and the person wants it back.</summary>
        public bool Wanted { get; set; }
        /// <summary>The WriteIds of the versions seen, newest last. After a restored backup they tell old from new.</summary>
        public IReadOnlyList<string> History { get; set; } = [];
        // Since the server was restored from a backup
        /// <summary>The server has not shown this one yet.</summary>
        public bool Unseen { get; set; }
        /// <summary>Base isn't what the server's version was made from.</summary>
        public bool Adrift { get; set; }
        /// <summary>The server has an older one, or none.</summary>
        public bool Resend { get; set; }
        public IReadOnlyList<Pending> Pending { get; set; } = [];
        // Two versions
        /// <summary>Is about to be put beside.</summary>
        public Print? Keeping { get; set; }
        /// <summary>Is beside.</summary>
        public Print? Kept { get; set; }
        // What the server or this PC didn't take
        /// <summary>Too big. Not sent again until it changes.</summary>
        public Print? Refused { get; set; }
        public int Tries { get; set; }
        public DateTimeOffset? TryAfter { get; set; }
    }

    public enum Note { TwoVersions, CameBack, KeptFromDeletion, Settings, Newer, Damaged, TooBig }

    public byte[]? KeyCheck { get; set; }
    public string? Epoch { get; set; }
    /// <summary>Everything up to this seq was seen.</summary>
    public long Cursor { get; set; }
    /// <summary>To upload what is on this PC.</summary>
    public bool Agreed { get; set; }
    /// <summary>By the id of the record.</summary>
    public Dictionary<string, Entry> Entries { get; set; } = [];
    /// <summary>What the person has yet to be told, and how often it happened.</summary>
    public Dictionary<Note, int> Notes { get; set; } = [];

    static readonly JsonSerializerOptions Form = new() { Converters = { new JsonStringEnumConverter() }, DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingDefault };

    public byte[] ToJson() => JsonSerializer.SerializeToUtf8Bytes(this, Form);

    /// <summary>Null for what is no such file.</summary>
    public static AccountMemory? FromJson(byte[] json)
    {
        try
        {
            return JsonSerializer.Deserialize<AccountMemory>(json, Form) is { Entries: not null, Notes: not null } read
                && read.Entries.Values.All(e => e is { WriteId: not null, History: not null, Pending: not null }) ? read : null;
        }
        catch (Exception e) when (e is JsonException or NotSupportedException or ArgumentException) { return null; }
    }
}

public sealed class AccountEngine : IDisposable
{
    /// <param name="Status">Without the email address, which the engine doesn't know.</param>
    /// <param name="Wait">Look again after this many seconds. Null: at the usual time, or not before the person did something.</param>
    /// <param name="MustWait">And not before, because the server asked for it.</param>
    /// <param name="Failed">The server did not answer as it should.</param>
    /// <param name="Missing">Things of the account that aren't on this PC, see BringBackMissing.</param>
    public sealed record Outcome(AccountStatus Status, double? Wait = null, bool MustWait = false, bool Failed = false, int Missing = 0);

    /// <summary>The places where a pass can be cut off, for the tests. `step` is called with each name right before or after what it is about.</summary>
    internal static readonly string[] Steps =
    [
        "hello", "start", "started", "epoch", "changes", "take", "write", "written", "keep", "kept", "trash", "trashed", "page",
        "restored", "intend", "put", "saved", "delete", "deleted", "forget", "forgotten", "tidy",
    ];

    /// <summary>This one thing has to wait. The others go on.</summary>
    sealed class Later(string why) : Exception(why);
    /// <summary>The pass ends here, for a reason on this PC.</summary>
    sealed class Halt(string why) : Exception(why);

    readonly IAccountServer _server;
    readonly IAccountSealer _sealer;
    readonly IAccountShelf _shelf;
    readonly string _folder;
    readonly bool _flushes;
    readonly int _piece;
    readonly Func<DateTimeOffset> _clock;
    readonly Action<string> _step;
    /// <summary>While a pass is under way.</summary>
    public Action<AccountStatus>? OnStatus { get; set; }

    AccountMemory _memory = new();
    bool _damaged;
    AccountStatus _status = new(AccountPhase.Syncing);
    FileStream? _lock;
    int _running, _failures, _pageSize = 50;
    DateTimeOffset? _notBefore, _fullSince;
    long _fullAt = -1;
    bool _retriedBlocked;

    // Of one pass
    CancellationToken _stop;
    Dictionary<AccountRef, string> _here = [];   // what is on this PC, with its stamp. "": just written
    HashSet<AccountRef> _gone = [];              // what the person deleted everywhere
    string? _trouble;
    bool _soon, _again, _slow;
    HashSet<string> _tried = [];                 // waits for the next pass
    HashSet<string> _same = [];                  // just taken from the server as it is
    HashSet<string> _conflicts = [];
    readonly Dictionary<AccountRef, AccountMemory.Print?> _prints = [];   // of things the account doesn't know, so that they are read once
    int _sent, _offlines, _strange;
    HashSet<string> _askFor = [];

    /// <summary>`sealer` has the person's key. An account that isn't started yet is started with it.</summary>
    public AccountEngine(IAccountServer server, IAccountSealer sealer, IAccountShelf shelf, string folder, bool flushes = true, int piece = 100,
        Func<DateTimeOffset>? clock = null, Action<string>? step = null)
    {
        (_server, _sealer, _shelf, _folder, _flushes, _piece) = (server, sealer, shelf, folder, flushes, Math.Max(1, piece));
        (_clock, _step) = (clock ?? (() => DateTimeOffset.UtcNow), step ?? (_ => { }));
    }

    /// <summary>Lets another engine use the memory. A pass must not be under way.</summary>
    public void Dispose()
    {
        _lock?.Dispose();
        _lock = null;
    }

    // MARK: a pass

    const double LongestBusy = 3600;

    /// <summary>Throws only when it was cut off: by a test, or because the app quits. `now`: the person asked, so nothing is put off.</summary>
    public async Task<Outcome> SyncAsync(bool now = false, CancellationToken stop = default)
    {
        if (!Enter()) return new(_status, Wait: 2);
        try
        {
            _stop = stop;
            if (_notBefore is { } t && t > _clock() && (t - _clock()).TotalSeconds <= LongestBusy)
            {
                // Also when the person asked: the server said so.
                _status = _status with { Phase = AccountPhase.Trouble, Why = Sentence(AccountProblem.Busy) };
                return new(_status, (t - _clock()).TotalSeconds, MustWait: true);
            }
            _notBefore = null;
            if (!Hold())
            {
                _status = _status with { Phase = AccountPhase.Trouble, Why = OtherCopy };
                return new(_status, Wait: 60);
            }
            (_trouble, _soon, _slow, _sent, _offlines, _strange) = (null, false, false, 0, 0, 0);
            (_tried, _same, _conflicts, _askFor) = ([], [], [], []);
            _prints.Clear();
            if (now) _fullSince = null;
            _status = _status with { Phase = AccountPhase.Syncing, Why = "" };
            OnStatus?.Invoke(_status);
            double? wait = null;
            var mustWait = false;
            AccountStatus? ended = null;
            try
            {
                Load();
                for (var rounds = 0; ; rounds++)
                {
                    try { ended = await Pass(now); break; }
                    catch (AccountException e) when (e.Problem == AccountProblem.WrongEpoch && rounds < 2) { }   // reset or restored while we were at it: from the start
                }
            }
            catch (AccountException e)
            {
                ended = new(e.Problem is AccountProblem.SignedOut or AccountProblem.NotAllowed ? AccountPhase.Paused : AccountPhase.Trouble) { Why = Sentence(e.Problem) };
                if (e.Problem == AccountProblem.Busy)
                {
                    (wait, mustWait) = (double.IsFinite(e.Wait) ? Math.Clamp(e.Wait, 1, LongestBusy) : 60, true);
                    _notBefore = _clock().AddSeconds(wait.Value);
                }
                else if (ended.Phase == AccountPhase.Trouble) _slow = true;
            }
            catch (Halt e)
            {
                _slow = true;
                ended = new(AccountPhase.Trouble) { Why = e.Message };
            }
            _failures = _slow ? _failures + 1 : 0;
            if (ended is null && _trouble is not null) ended = new(AccountPhase.Trouble) { Why = _trouble };
            if (_slow && wait is null) wait = Math.Min(60 * Math.Pow(2, Math.Min(_failures, 6) - 1), 1800);
            if (wait is null && _soon) wait = _sent >= _piece ? 1 : 15;
            _status = _status with { Phase = ended?.Phase ?? AccountPhase.Working, Why = ended?.Why ?? "", Count = ended?.Count ?? 0, Note = Sentence(_memory.Notes) };
            var missing = _memory.Entries.Values.Count(e => !e.Deleted && e.Base is not null && e.Ref is { } r && !_here.ContainsKey(r) && !_gone.Contains(r));
            return new(_status, wait, mustWait, _slow, missing);
        }
        finally { Leave(); }
    }

    /// <summary>Before each thing that can't be undone, and after it.</summary>
    void At(string name)
    {
        _stop.ThrowIfCancellationRequested();
        _step(name);
    }

    ref AccountMemory.Entry Known(string id)
    {
        ref var entry = ref CollectionsMarshal.GetValueRefOrAddDefault(_memory.Entries, id, out var there);
        if (!there) entry = new();
        return ref entry;
    }

    AccountMemory.Entry? Find(string id) => _memory.Entries.TryGetValue(id, out var e) ? e : null;

    static AccountStatus Paused(string why) => new(AccountPhase.Paused) { Why = why };

    /// <summary>Answers with what the person has to do, or null.</summary>
    async Task<AccountStatus?> Pass(bool now)
    {
        At("hello");
        var hello = await _server.HelloAsync(_stop);
        if (hello.Protocol > 1) return Paused("Your account needs a newer version of Lectern. Your lectures stay on this PC.");
        if (hello.Epoch is null)
        {
            if (_memory.Epoch is not null && _memory.KeyCheck is { } old && _sealer.Fits(old))
                // Not started again by itself: the person may have deleted it on another computer.
                return Paused("This account isn't on the server any more. Your lectures are still on this PC. Sign out, and sign in again to start a new one.");
            var mine = Own(_sealer.KeyCheck);
            At("start");
            await _server.StartAsync(mine, _stop);   // null: there is one by now, perhaps ours. The next line tells
            At("started");
            hello = await _server.HelloAsync(_stop);
        }
        if (hello is not { Epoch: { } epoch, KeyCheck: { } check }) throw new AccountException(AccountProblem.Other, "The account could not be started.");
        _status = _status with { BytesUsed = hello.BytesUsed, BytesAllowed = hello.BytesAllowed };
        // Another computer started the account first, or has reset it. What is remembered stays until there is a key that fits.
        if (!_sealer.Fits(check)) return new(AccountPhase.NeedsKey);
        if (_memory.KeyCheck is not { } known || !known.AsSpan().SequenceEqual(check))
        {
            _memory = new() { KeyCheck = check, Epoch = epoch };
            (_retriedBlocked, _fullSince) = (false, null);
        }
        else if (_memory.Epoch != epoch || hello.LastSeq < _memory.Cursor)
        {
            (_memory.Epoch, _memory.Cursor) = (epoch, 0);
            foreach (var id in _memory.Entries.Keys.ToList()) Known(id).Unseen = Known(id).Adrift = true;
        }
        Remember();
        At("epoch");

        // The deletions first: what is listed after them and is still there was put back since.
        try
        {
            _gone = [.. _shelf.Deletions()];
            _here = _shelf.List();
        }
        catch (Exception e) when (e is not OperationCanceledException) { throw new Halt(FolderAway); }
        (_tried, _same, _conflicts) = ([], [], []);   // the server may have been restored since the pass began
        bool reread = false;
        var round = 0;
        do
        {
            _again = false;
            _askFor = [];
            if (hello.LastSeq > _memory.Cursor || _memory.Cursor == 0 || round > 0) await ReadChanges(epoch);
            if (_conflicts.Count > 0 && !reread)
            {
                // The server has a version of these that it did not show: the memory is older than it should be.
                reread = true;
                _memory.Cursor = 0;
                await ReadChanges(epoch);
            }
            _conflicts = [];
            MissingOnServer();
            await ReadOpen(epoch, now);
            _status = _status with { Checked = _clock() };
            await CarryOutDeletions(epoch);
            await Upload(epoch, now);
            round++;
        } while (_again && round < 3);
        if (_again) _soon = true;
        _retriedBlocked = true;
        foreach (var e in _memory.Entries.Values) if (e is { NeedsYes: true, Open: true, Ref: { } r }) _askFor.Add(r.Key);
        At("tidy");
        Remember(flush: true);
        // Also when the account has all there is here: what is recorded later would go up without having been asked about.
        // Not when something could not be read or compared: then _trouble says so, and nothing goes up either.
        var compared = _trouble is null && !_memory.Entries.Values.Any(e => e.Open || e.Blocked is not null);
        if (!_memory.Agreed && (_askFor.Count > 0 || compared))
            return new(AccountPhase.AsksToUpload) { Count = _askFor.Count(k => k.StartsWith(AccountRef.Lecture + "/", StringComparison.Ordinal)) };
        return null;
    }

    // MARK: from the server

    async Task ReadChanges(string epoch)
    {
        while (true)
        {
            At("changes");
            AccountChanges page;
            try { page = await _server.ChangesAsync(epoch, _memory.Cursor, _pageSize, _stop); }
            catch (AccountException e) when (e.Problem == AccountProblem.Offline)
            {
                _pageSize = Math.Max(1, _pageSize / 4);   // on a weak network a smaller piece may arrive
                throw;
            }
            _pageSize = Math.Min(50, _pageSize * 2);
            foreach (var r in page.Records) TakeOrLeave(r);
            var last = page.Records.Count > 0 ? page.Records.Max(r => r.Seq) : _memory.Cursor;
            if (last <= _memory.Cursor && page.More) throw new AccountException(AccountProblem.Other, "The server's answer makes no sense.");
            _memory.Cursor = Math.Max(last, _memory.Cursor);
            At("page");
            Remember();
            OnStatus?.Invoke(_status);
            if (!page.More) return;
        }
    }

    /// <summary>The server's newest versions that could not be taken when they came.</summary>
    async Task ReadOpen(string epoch, bool now)
    {
        foreach (var (id, e) in _memory.Entries.OrderBy(p => p.Key, StringComparer.Ordinal).ToList())
        {
            if (_tried.Contains(id) || e.Seq <= 0) continue;
            if (e.Blocked is not null)
            {
                if (_retriedBlocked) continue;   // once for each start of Lectern, which may be a newer one
            }
            else
            {
                if (!e.Open || e.NeedsYes && !_memory.Agreed || !now && Waits(e, _clock())) continue;
                // What was here and is missing stays away until it is back or wanted.
                if (!e.Wanted && e.Ref is { } r0 && !_here.ContainsKey(r0) && e.Base is not null && !e.Deleted && !_gone.Contains(r0)) continue;
            }
            At("changes");
            var found = await _server.ChangesAsync(epoch, e.Seq - 1, 1, _stop);
            if (found.Records.Count == 0 || found.Records[0].Id != id) { _again = true; continue; }   // changed since: it comes with the others
            TakeOrLeave(found.Records[0]);
        }
        Remember();
    }

    void TakeOrLeave(AccountRecord r)
    {
        _conflicts.Remove(r.Id);
        try { Take(r); }
        catch (Later e)
        {
            _trouble = e.Message;
            LeaveOpen(r);
            PutOff(r.Id);
        }
    }

    /// <summary>It stays on the server, and is looked at again in the next pass.</summary>
    void LeaveOpen(AccountRecord r, bool needsYes = false)
    {
        ref var e = ref Known(r.Id);
        (e.Open, e.NeedsYes, e.Seq, e.Unseen) = (true, needsYes, r.Seq, false);
        _tried.Add(r.Id);
    }

    /// <summary>The thing on this PC was in use, or changed at this moment. Soon again, and then every few minutes.</summary>
    void LeaveForNow(AccountRecord r)
    {
        LeaveOpen(r);
        PutOff(r.Id, longest: 600);
        if (Known(r.Id).Tries == 1) _soon = true;
    }

    void Take(AccountRecord r)
    {
        var e = Find(r.Id) ?? new();
        if (r.Rev == e.Rev && r.WriteId == e.WriteId && !e.Wanted)   // known
        {
            (e.Seq, e.Unseen, e.Open, e.NeedsYes, e.Blocked) = (r.Seq, false, false, false, null);
            if (!e.Resend) e.Adrift = false;
            _memory.Entries[r.Id] = e;
            return;
        }
        if (e.Pending.FirstOrDefault(p => p.WriteId == r.WriteId && r.Rev == p.Base + 1) is { } ours)   // ours, and the answer was lost
        {
            Settle(ref e, r, ours.Content);
            e.Mine = ours.Content is null;
            _memory.Entries[r.Id] = e;
            return;
        }
        if (e.Adrift && !e.Wanted && e.History.Contains(r.WriteId))   // from the backup, and older than what this PC has
        {
            OlderOnServer(ref e, r);
            _memory.Entries[r.Id] = e;
            return;
        }
        At("take");
        AccountItem item;
        try
        {
            // A version only ever gets a higher number. One that doesn't is an old one, shown again by a server that is broken or
            // lies: opening it would work, and would undo what was changed since. Nor does its bare word count that a thing was deleted.
            if (!e.Adrift && (r.Rev < e.Rev || r.Rev == e.Rev && r.WriteId != e.WriteId)) throw new AccountException(AccountProblem.Damaged);
            if (r.Deleted || r.Body is null) throw new AccountException(AccountProblem.Damaged);
            item = _sealer.Open(r.Body, r.Id, r.Rev);
            if (item.Format > 1) throw new AccountException(AccountProblem.Newer);
        }
        catch (Exception error) when (error is not OperationCanceledException)
        {
            var newer = error is AccountException { Problem: AccountProblem.Newer };
            var why = newer ? AccountMemory.Blocks.Newer : AccountMemory.Blocks.Damaged;
            if (e.Blocked != why) Tell(newer ? AccountMemory.Note.Newer : AccountMemory.Note.Damaged);
            (e.Blocked, e.Seq, e.Open, e.Unseen) = (why, r.Seq, false, false);
            _memory.Entries[r.Id] = e;
            _tried.Add(r.Id);
            return;
        }
        var what = item.Ref;
        var there = AccountMemory.Print.Of(item);
        e.Ref = what;
        if (item.Deleted) { TakeDeletion(r, e); return; }
        if (Read(what) is not { } local) { TakeMissing(r, item, there, e); return; }
        var mineNow = AccountMemory.Print.Of(local);
        if (mineNow == there)
        {
            Settle(ref e, r, there);
            e.Stamp = _here.GetValueOrDefault(what);
            _memory.Entries[r.Id] = e;
            _same.Add(r.Id);
            return;
        }
        var older = e.Adrift && r.Rev < e.Rev;
        var (merged, conflict) = Merge(e.Adrift ? null : e.Base, local, item, preferLocal: older);
        if (conflict && what.Kind != AccountRef.Settings)
        {
            _memory.Entries[r.Id] = e;
            if (!_memory.Agreed) { LeaveOpen(r, needsYes: true); return; }
            KeepBeside(older ? item : local, r.Id);
            e = _memory.Entries[r.Id];
        }
        var result = AccountMemory.Print.Of(merged);
        if (result != mineNow && !Write(merged, local, r, e)) return;
        if (conflict && what.Kind == AccountRef.Settings) Tell(AccountMemory.Note.Settings);
        Settle(ref e, r, there);
        _memory.Entries[r.Id] = e;
        if (result == there) _same.Add(r.Id); else _same.Remove(r.Id);
    }

    /// <summary>The server has a version, and the thing isn't on this PC.</summary>
    void TakeMissing(AccountRecord r, AccountItem item, AccountMemory.Print there, AccountMemory.Entry e)
    {
        var deletedHere = _gone.Contains(item.Ref);
        if (e.Base is { } was && was == there)
        {
            if (e.Deleted && e.Adrift)   // another computer sent again what was deleted here before the server was restored
            {
                OlderOnServer(ref e, r);
                _memory.Entries[r.Id] = e;
                return;
            }
            if (deletedHere || !(e.Deleted || e.Wanted))   // the same content as before. A deletion goes on top of it
            {
                Settle(ref e, r, there);
                _memory.Entries[r.Id] = e;
                return;
            }
        }
        else if (e.Base is not null && !e.Deleted && !deletedHere && !e.Wanted)
        {
            // It was here and is missing. That is no deletion, and it does not come back by itself either.
            _memory.Entries[r.Id] = e;
            LeaveOpen(r);
            return;
        }
        if (!Write(item, null, r, e)) return;
        if (e.Deleted && e.Mine && !deletedHere) Tell(AccountMemory.Note.CameBack);   // for one that is still in _gone, CarryOutDeletions says it
        Settle(ref e, r, there);
        _memory.Entries[r.Id] = e;
        _same.Add(r.Id);
    }

    void TakeDeletion(AccountRecord r, AccountMemory.Entry e)
    {
        if (e.Ref is not { } what || Read(what) is not { } local)
        {
            Settle(ref e, r, null);
            _memory.Entries[r.Id] = e;
            return;
        }
        if (e.Adrift && !e.Deleted && r.Rev <= e.Rev)   // perhaps from before what this PC has. What is here stays
        {
            Tell(AccountMemory.Note.KeptFromDeletion);
            OlderOnServer(ref e, r);
        }
        else if (!e.Deleted && e.Base == AccountMemory.Print.Of(local))
        {
            At("trash");
            if (!OnShelf(() => _shelf.Trash(what, local)))
            {
                _memory.Entries[r.Id] = e;
                LeaveForNow(r);
                return;
            }
            At("trashed");
            _here.Remove(what);
            Settle(ref e, r, null);
        }
        else
        {
            // Changed here since, or nobody knows: the edit wins. Upload sends it on top of the deletion.
            Tell(AccountMemory.Note.KeptFromDeletion);
            Settle(ref e, r, null);
        }
        _memory.Entries[r.Id] = e;
    }

    /// <summary>The version of the server is what both have in common now. `content` null: a deletion.</summary>
    static void Settle(ref AccountMemory.Entry e, AccountRecord r, AccountMemory.Print? content)
    {
        Common(ref e, r.Rev, r.WriteId, content);
        e.Seq = r.Seq;
    }

    static void Common(ref AccountMemory.Entry e, long rev, string writeId, AccountMemory.Print? content) => e = new()
    {
        Ref = e.Ref, Rev = rev, WriteId = writeId, Base = content ?? e.Base, Deleted = content is null, Mine = content is null && e.Mine, Seq = e.Seq,
        History = [.. e.History.Where(w => w != writeId).Append(writeId).TakeLast(12)], Refused = e.Refused,
    };

    /// <summary>What this PC has is newer. Upload and CarryOutDeletions send it again, on top of the server's.</summary>
    static void OlderOnServer(ref AccountMemory.Entry e, AccountRecord r)
    {
        (e.Rev, e.WriteId, e.Seq) = (r.Rev, r.WriteId, r.Seq);
        (e.Resend, e.Unseen, e.Open, e.NeedsYes, e.Blocked, e.Pending) = (true, false, false, false, null, []);
    }

    /// <summary>After a restored backup, once everything was read: what the server did not show is not there.</summary>
    void MissingOnServer()
    {
        if (!_memory.Entries.Values.Any(e => e.Unseen)) return;
        At("restored");
        foreach (var (id, e) in _memory.Entries.Where(p => p.Value.Unseen).ToList())
        {
            if (e.Base is null) { _memory.Entries.Remove(id); continue; }
            var n = e;
            (n.Rev, n.WriteId, n.Seq, n.Unseen, n.Open, n.NeedsYes, n.Wanted, n.Blocked, n.Pending) = (0, "", 0, false, false, false, false, null, []);
            n.Resend = true;
            _memory.Entries[id] = n;
        }
        Remember();
    }

    // MARK: two versions

    /// <summary>Fields one by one, the text as a whole. Where both changed the same, the server's counts (or with `preferLocal` this PC's), and
    /// Conflict says that the other one has to be kept. Without a `was` whatever differs was changed on both sides.</summary>
    internal static (AccountItem Item, bool Conflict) Merge(AccountMemory.Print? was, AccountItem local, AccountItem remote, bool preferLocal = false)
    {
        var fields = new Dictionary<string, string>(remote.Fields);
        var conflict = false;
        foreach (var key in local.Fields.Keys.Union(remote.Fields.Keys).ToList())
        {
            string? b = was?.Fields.GetValueOrDefault(key), l = local.Fields.GetValueOrDefault(key), r = remote.Fields.GetValueOrDefault(key);
            if (l == r || was is not null && l == b) continue;   // as the server has it
            if (r is null && local.Carried.Contains(key)) continue;
            if (was is not null && r == b)
            {
                if (l is null) fields.Remove(key); else fields[key] = l;
                continue;
            }
            if (l is null) continue;                             // removed on one side and changed on the other: the change stays
            if (r is null) { fields[key] = l; continue; }
            conflict = true;
            if (preferLocal) fields[key] = l;
        }
        AccountMemory.Print lp = AccountMemory.Print.Of(local), rp = AccountMemory.Print.Of(remote);
        var takeLocal = false;
        var rank = remote.Rank;
        if (lp.Text == rp.Text) rank = Math.Max(local.Rank, remote.Rank);
        else if (was is not null && lp.Text == was.Text && lp.Rank == was.Rank) { }
        else if (was is not null && rp.Text == was.Text && rp.Rank == was.Rank) takeLocal = true;
        else if (local.Rank != remote.Rank) takeLocal = local.Rank > remote.Rank;
        else if (remote.Text is null || local.Text is null) takeLocal = remote.Text is null;
        else (conflict, takeLocal) = (true, preferLocal);
        return (new(remote.Ref)
        {
            Format = remote.Format, Fields = fields, Text = takeLocal ? local.Text : remote.Text, Rank = takeLocal ? local.Rank : rank, Deleted = remote.Deleted,
        }, conflict);
    }

    /// <summary>Once for each version, also when the pass is cut off right after it.</summary>
    void KeepBeside(AccountItem item, string id)
    {
        var content = AccountMemory.Print.Of(item);
        if (Known(id).Kept == content) return;
        var cutOff = Known(id).Keeping == content;
        if ((cutOff || Known(id).Base is null) && LeftBeside(item, content, anyName: cutOff) is { } left) _here.TryAdd(left, "");
        else if (!_memory.Entries.Any(p => p.Key != id && !p.Value.Deleted && p.Value.Base == content && p.Value.Ref?.Kind == item.Ref.Kind))
        {
            Known(id).Keeping = content;
            Remember();
            At("keep");
            var beside = OnShelf(() => _shelf.KeepBeside(item));
            At("kept");
            _here[beside] = "";
        }
        ref var e = ref Known(id);
        (e.Keeping, e.Kept) = (null, content);
        Tell(AccountMemory.Note.TwoVersions);
        Remember();
    }

    /// <summary>The second version from a pass that was cut off before it could note it down, or from before the memory was lost. The shelf
    /// may have added something to its name.</summary>
    AccountRef? LeftBeside(AccountItem item, AccountMemory.Print content, bool anyName)
    {
        var start = content.Name.EndsWith('"') ? content.Name[..^1] : content.Name;
        foreach (var other in _here.Keys.Where(r => r.Kind == item.Ref.Kind && r != item.Ref).OrderBy(r => r.Id, StringComparer.Ordinal).ToList())
        {
            if (Find(_sealer.RecordId(other))?.Base is not null) continue;
            if (_prints.GetValueOrDefault(other) is null) _prints[other] = Read(other) is { } read ? AccountMemory.Print.Of(read) : null;
            if (_prints[other] is not { } p || !anyName && !p.Name.StartsWith(start, StringComparison.Ordinal)) continue;
            var fields = new Dictionary<string, string>(p.Fields);
            if (content.Fields.TryGetValue("name", out var name)) fields["name"] = name; else fields.Remove("name");
            if (new AccountMemory.Print { Fields = fields, Text = p.Text, Rank = p.Rank } == content) return other;
        }
        return null;
    }

    // MARK: to the server

    async Task CarryOutDeletions(string epoch)
    {
        foreach (var what in _gone.OrderBy(r => r.Key, StringComparer.Ordinal).ToList())
        {
            var id = _sealer.RecordId(what);
            try
            {
                if (Read(what) is not null) Tell(AccountMemory.Note.CameBack);   // because it was changed on another computer, or the person put it back
                else if (Find(id) is { } e)
                {
                    if (e.Open || e.Blocked is not null) { _status = _status with { Waiting = _status.Waiting + 1 }; continue; }   // its newest version was not seen here yet
                    if (!e.Deleted && e.Rev > 0)
                    {
                        if (!await PutDeletion(id, epoch)) continue;
                    }
                    else if (!e.Deleted) Known(id).Deleted = Known(id).Mine = true;
                }
                Remember();
                At("forget");
                OnShelf(() => { _shelf.Forget(what); return true; });
                At("forgotten");
                _gone.Remove(what);
            }
            catch (Later e) { _trouble = e.Message; }
        }
        // Deleted before the server was restored
        foreach (var (id, e) in _memory.Entries.OrderBy(p => p.Key, StringComparer.Ordinal).Where(p => p.Value is { Deleted: true, Resend: true } && (p.Value.Ref is not { } r || !_here.ContainsKey(r))).ToList())
            if (e.Rev > 0) await PutDeletion(id, epoch); else Known(id).Resend = false;
    }

    async Task<bool> PutDeletion(string id, string epoch)
    {
        try { return await Put(id, epoch, null, null); }
        catch (Later e) { _trouble = e.Message; return false; }
    }

    async Task Upload(string epoch, bool now)
    {
        var ids = _here.Keys.ToDictionary(r => r, _sealer.RecordId);
        var left = new List<AccountRef>();
        var waiting = 0;
        foreach (var (what, stamp) in _here)
        {
            if (_same.Contains(ids[what])) continue;
            if (Find(ids[what]) is { } e)
            {
                if (e.Blocked is not null) continue;
                if (e.Open) { waiting++; continue; }
                if (!e.Deleted && !e.Resend && e.Rev > 0 && e.Stamp == stamp && stamp != "") continue;
            }
            left.Add(what);
        }
        left = [.. left.OrderBy(r => Find(ids[r])?.Tries ?? 0).ThenBy(r => r.Kind switch { AccountRef.Settings => 0, AccountRef.Words => 1, _ => 2 }).ThenBy(r => r.Id, StringComparer.Ordinal)];
        var others = waiting + _gone.Count;
        var stays = 0;
        for (var n = 0; n < left.Count; n++)
        {
            var what = left[n];
            var id = ids[what];
            _status = _status with { Waiting = others + stays + left.Count - n };
            try
            {
                if (Find(id) is null && OnlyCounts())
                {
                    if (!_memory.Agreed) _askFor.Add(what.Key);
                    stays++;
                    continue;
                }
                if (Read(what) is not { } item) continue;
                var content = AccountMemory.Print.Of(item);
                if (Find(id) is { } e)
                {
                    if (!e.Deleted && !e.Resend && e.Rev > 0 && e.Base == content)
                    {
                        Known(id).Stamp = _here[what];
                        continue;
                    }
                    if (e.Refused == content || !now && Waits(e, _clock())) { stays++; continue; }
                }
                if (!_memory.Agreed) { _askFor.Add(what.Key); stays++; continue; }
                if (_sent >= _piece) { _soon = true; stays++; continue; }
                if (IsFull()) { _trouble = Sentence(AccountProblem.Full); stays++; continue; }
                Known(id).Ref = what;
                OnStatus?.Invoke(_status);
                if (!await Put(id, epoch, item, _here[what])) stays++;
            }
            catch (Later e)
            {
                _trouble = e.Message;
                stays++;
                PutOff(id);
            }
        }
        _status = _status with { Waiting = others + stays };
    }

    /// <summary>Whether a thing that the account doesn't know stays here in this pass whatever is in it, and an earlier one has already
    /// settled what the pass ends with. Then it isn't read: that takes long, and each pass would read all that are left.</summary>
    bool OnlyCounts() => !_memory.Agreed ? _askFor.Count > 0 : _sent >= _piece ? _soon : _trouble == Sentence(AccountProblem.Full) && IsFull();

    /// <summary>Asked again after half an hour, or when there is room.</summary>
    bool IsFull()
    {
        if (_fullSince is not { } since) return false;
        if (_status.BytesUsed == _fullAt && Math.Abs((_clock() - since).TotalSeconds) <= 1800) return true;
        _fullSince = null;
        return false;
    }

    /// <summary>`item` null: a deletion, which goes as a sealed record that says so. False: the server has another version by now, or does
    /// not take this one.</summary>
    async Task<bool> Put(string id, string epoch, AccountItem? item, string? stamp)
    {
        var e = _memory.Entries[id];
        var content = item is null ? null : AccountMemory.Print.Of(item);
        var was = e.Rev;
        if ((item ?? (e.Ref is { } r ? new AccountItem(r) { Deleted = true } : null)) is not { } whole) return false;
        byte[] body;
        try { body = _sealer.Seal(whole, was + 1); }
        catch (AccountException error) when (error.Problem == AccountProblem.TooBig)
        {
            Known(id).Refused = content;
            Tell(AccountMemory.Note.TooBig);
            return false;
        }
        catch (Exception error) when (error is not OperationCanceledException)
        {
            throw new Later("Something on this PC could not be prepared for your account. Lectern tries again by itself.");
        }
        // The same write once more keeps its WriteId, so that the server knows it again.
        AccountMemory.Pending write;
        if (e.Pending.Count > 0 && e.Pending[^1] is var last && last.Base == was && last.Content == content) write = last;
        else
        {
            write = new(Guid.NewGuid().ToString(), was, content);
            e.Pending = [.. e.Pending.Append(write).TakeLast(8)];
            _memory.Entries[id] = e;
        }
        At("intend");
        Remember();
        At(item is null ? "delete" : "put");
        AccountPut answer;
        try { answer = await _server.PutAsync(epoch, id, was, write.WriteId, body, _stop); }
        catch (AccountException error)
        {
            _stop.ThrowIfCancellationRequested();
            switch (error.Problem)
            {
                case AccountProblem.TooBig:
                    ref var known = ref Known(id);
                    (known.Refused, known.Pending) = (content, []);
                    Tell(AccountMemory.Note.TooBig);
                    return false;
                case AccountProblem.Full:
                    (_fullSince, _fullAt) = (_clock(), _status.BytesUsed);
                    _trouble = Sentence(AccountProblem.Full);
                    return false;
                case AccountProblem.Offline:
                    // Not the end of the pass: one long lecture on a weak network must not hold up the others.
                    _offlines++;
                    _slow = true;
                    if (_offlines >= 2) { PutOff(id); throw; }
                    throw new Later(Sentence(error.Problem));
                case AccountProblem.Busy or AccountProblem.SignedOut or AccountProblem.NotAllowed or AccountProblem.WrongEpoch: throw;
                default:
                    _strange++;
                    if (_strange >= 3) { PutOff(id); throw; }
                    throw new Later(Sentence(error.Problem));
            }
        }
        (_offlines, _strange) = (0, 0);
        if (!answer.Saved)
        {
            // Changed since it was read. It comes with the next changes.
            _conflicts.Add(id);
            _again = true;
            return false;
        }
        At(item is null ? "deleted" : "saved");
        Common(ref e, answer.Rev, write.WriteId, content);
        (e.Seq, e.Stamp, e.Mine, e.Refused) = (answer.Seq, stamp == "" ? null : stamp, item is null, null);
        _memory.Entries[id] = e;
        // Nothing came between, so this PC's own version need not be fetched again.
        if (answer.Seq == _memory.Cursor + 1) _memory.Cursor = answer.Seq;
        _sent++;
        return true;
    }

    // MARK: this PC

    AccountItem? Read(AccountRef what) => _here.ContainsKey(what) ? OnShelf(() => _shelf.Read(what)) : null;

    /// <summary>False: later. It is marked as open then.</summary>
    bool Write(AccountItem item, AccountItem? over, AccountRecord r, AccountMemory.Entry e)
    {
        At("write");
        if (!OnShelf(() => _shelf.Write(item, over)))
        {
            _memory.Entries[r.Id] = e;
            LeaveForNow(r);
            return false;
        }
        At("written");
        _here[item.Ref] = "";
        return true;
    }

    static T OnShelf<T>(Func<T> work)
    {
        try { return work(); }
        catch (Exception e) when (e is not OperationCanceledException)
        {
            throw new Later("Something in your recordings folder can't be read or changed right now. Lectern tries again by itself.");
        }
    }

    static T Own<T>(Func<T> work)
    {
        try { return work(); }
        catch (Exception e) when (e is not OperationCanceledException)
        {
            throw new Halt("The key of your account can't be used on this PC right now. Lectern tries again by itself.");
        }
    }

    const double Longest = 6 * 3600;

    void PutOff(string id, double longest = Longest)
    {
        if (!_memory.Entries.ContainsKey(id)) return;
        ref var e = ref Known(id);
        e.Tries = Math.Min(e.Tries + 1, 20);
        e.TryAfter = e.Tries == 1 ? null : _clock().AddSeconds(Math.Min(120 * Math.Pow(2, e.Tries - 1), longest));
    }

    static bool Waits(AccountMemory.Entry e, DateTimeOffset now) => e.TryAfter is { } t && t > now && (t - now).TotalSeconds <= Longest;   // further away only when the clock was set back

    // MARK: what the person asks for. Each of these only between two passes: false when one is under way, or the memory can't be used

    /// <summary>The answer to AsksToUpload. It counts for this account only.</summary>
    public bool AgreeToUpload() => Change(m => m.Agreed = true);

    /// <summary>What Status.Note said was read.</summary>
    public bool ClearNote()
    {
        var done = Change(m => m.Notes = []);
        if (done) _status = _status with { Note = "" };
        return done;
    }

    /// <summary>Fetches again what the account has and this PC hasn't, in the next pass.</summary>
    public bool BringBackMissing()
    {
        Dictionary<AccountRef, string> listed;
        IReadOnlyList<AccountRef> deleted;
        try { (listed, deleted) = (_shelf.List(), _shelf.Deletions()); } catch (Exception e) when (e is not OperationCanceledException) { return false; }
        return Change(m =>
        {
            foreach (var (id, e) in m.Entries.Where(p => p.Value is { Deleted: false, Seq: > 0, Ref: not null }).ToList())
            {
                if (listed.ContainsKey(e.Ref!) || deleted.Contains(e.Ref!)) continue;
                var n = e;
                (n.Open, n.Wanted, n.TryAfter) = (true, true, null);
                m.Entries[id] = n;
            }
        });
    }

    /// <summary>After the account was deleted. Nothing on this PC is touched but the engine's own file. After signing out it can stay: it is
    /// used again only for the same account.</summary>
    public bool Forget()
    {
        if (!Enter()) return false;
        try
        {
            if (!Hold()) return false;
            _memory = new();
            _status = new(AccountPhase.None);
            (_failures, _notBefore, _fullSince) = (0, null, null);
            foreach (var file in new[] { MemoryFile + ".new", MemoryFile })
                try { Files.Retry(() => File.Delete(file)); } catch (Exception e) when (Files.IsBusy(e)) { }
            return !File.Exists(MemoryFile);
        }
        finally { Leave(); }
    }

    /// <summary>For a lost key: everything on the server is deleted, and the account starts again with the key of this engine. Safe to repeat.</summary>
    public async Task StartOverAsync(CancellationToken stop = default)
    {
        var hello = await _server.HelloAsync(stop);
        if (hello.KeyCheck is { } check && _sealer.Fits(check)) return;   // done before, and the answer was lost
        if (hello.Epoch is not { } epoch) return;                          // the next pass starts it
        await _server.ResetAsync(epoch, _sealer.KeyCheck(), stop);
    }

    /// <summary>Everything the server has, opened, one after the other. What is changed meanwhile comes once more, and the later one counts.
    /// Uses nothing that is remembered, so it can run beside a pass.</summary>
    public async Task<(int Items, int Unreadable)> ExportAsync(Action<AccountItem> hand, CancellationToken stop = default)
    {
        var hello = await _server.HelloAsync(stop);
        if (hello is not { Epoch: { } epoch, KeyCheck: { } check }) return (0, 0);
        if (!_sealer.Fits(check)) throw new AccountException(AccountProblem.Damaged);
        var (items, unreadable, after, seen) = (0, 0, 0L, new HashSet<string>());
        while (true)
        {
            stop.ThrowIfCancellationRequested();
            var page = await _server.ChangesAsync(epoch, after, 10, stop);
            foreach (var r in page.Records)
            {
                after = Math.Max(after, r.Seq);
                AccountItem? item = null;
                if (!r.Deleted && r.Body is not null) try { item = _sealer.Open(r.Body, r.Id, r.Rev); } catch (AccountException) { }
                if (item is null or { Format: > 1 }) { unreadable++; continue; }
                if (item.Deleted) continue;
                hand(item);
                if (seen.Add(r.Id)) items++;
            }
            if (!page.More || page.Records.Count == 0) return (items, unreadable);
        }
    }

    // MARK: memory

    string MemoryFile => Path.Combine(_folder, "account-sync.json");

    bool Enter() => Interlocked.CompareExchange(ref _running, 1, 0) == 0;
    void Leave() => Volatile.Write(ref _running, 0);

    bool Change(Action<AccountMemory> work)
    {
        if (!Enter()) return false;
        try
        {
            if (!Hold()) return false;
            Load();
            if (_memory.KeyCheck is null) return false;
            work(_memory);
            Remember(flush: true);
            return true;
        }
        catch (Halt) { return false; }
        finally { Leave(); }
    }

    /// <summary>One copy of Lectern at a time.</summary>
    bool Hold()
    {
        if (_lock is not null) return true;
        try
        {
            Directory.CreateDirectory(_folder);
            _lock = new(Path.Combine(_folder, "account-sync.lock"), FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
            return true;
        }
        catch (Exception e) when (Files.IsBusy(e)) { return false; }
    }

    void Load()
    {
        _damaged = false;
        (_memory, _written, _durable) = (new(), null, false);
        try
        {
            byte[]? kept = null;
            Files.Retry(() => kept = File.ReadAllBytes(MemoryFile));
            _written = kept;
            if (AccountMemory.FromJson(kept!) is { } known) _memory = known; else _damaged = true;
        }
        catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException) { }
        catch (Exception e) when (Files.IsBusy(e)) { throw new Halt(OwnFolder); }
    }

    // What is in the file, and whether it is known to be on the disk itself
    byte[]? _written;
    bool _durable;

    /// <summary>Whole or not at all. `flush`: it also survives a power cut. An older memory only costs work, so that is done once for each pass.</summary>
    void Remember(bool flush = false)
    {
        try
        {
            var data = _memory.ToJson();
            if (!_damaged && (!flush || _durable) && _written is not null && data.AsSpan().SequenceEqual(_written)) return;
            using (var file = new FileStream(MemoryFile + ".new", FileMode.Create, FileAccess.Write, FileShare.None))
            {
                file.Write(data);
                file.Flush(flush && _flushes);
            }
            Files.Retry(() => File.Move(MemoryFile + ".new", MemoryFile, overwrite: true));
            (_written, _durable) = (data, flush);
        }
        catch (Exception e) when (Files.IsBusy(e)) { throw new Halt(OwnFolder); }
        _damaged = false;
    }

    // MARK: sentences

    void Tell(AccountMemory.Note note) => _memory.Notes[note] = _memory.Notes.GetValueOrDefault(note) + 1;

    internal static string Sentence(IReadOnlyDictionary<AccountMemory.Note, int> notes) => string.Join(" ", Enum.GetValues<AccountMemory.Note>().Where(n => notes.GetValueOrDefault(n) > 0).Select(note =>
    {
        var n = notes[note];
        var one = n == 1;
        return note switch
        {
            AccountMemory.Note.TwoVersions => (one ? "Something was" : $"{n} things were") + " changed on two computers at once. Both versions were kept, side by side.",
            AccountMemory.Note.CameBack => (one ? "Something you deleted is" : $"{n} things you deleted are") + " back, because it may have been changed on another computer since.",
            AccountMemory.Note.KeptFromDeletion => (one ? "Something was" : $"{n} things were") + " deleted on another computer and changed on this one, so it was kept.",
            AccountMemory.Note.Settings => "A setting was different on two computers. The one that reached your account first counts.",
            AccountMemory.Note.Newer => (one ? "Something in your account was" : $"{n} things in your account were") + " made by a newer Lectern. Update Lectern on this PC to get it.",
            AccountMemory.Note.Damaged => (one ? "Something in your account" : $"{n} things in your account") + " can't be read. What is on this PC stays as it is.",
            _ => (one ? "Something on this PC is" : $"{n} things on this PC are") + " too big for your account and only here.",
        };
    }));

    internal static string Sentence(AccountProblem problem) => problem switch
    {
        AccountProblem.Offline => "Your account can't be reached. Lectern tries again by itself.",
        AccountProblem.Busy => "The server is busy and asked Lectern to wait. It goes on by itself.",
        AccountProblem.SignedOut => "You are signed out of your account. Sign in again to go on. Your lectures are still on this PC.",
        AccountProblem.NotAllowed => "The server doesn't accept this PC.",
        AccountProblem.Full => "Your account is full. New lectures stay on this PC until there is room.",
        AccountProblem.WrongEpoch => "Your account is being changed on the server. Lectern looks again by itself.",
        AccountProblem.TooBig => "This is too big for your account.",
        AccountProblem.Damaged => "Something in your account can't be read.",
        AccountProblem.Newer => "Something in your account was made by a newer Lectern.",
        AccountProblem.WrongCode => "The code is wrong or too old.",
        _ => "The server did not answer as expected. Lectern tries again by itself.",
    };

    internal const string OtherCopy = "Another copy of Lectern is running and looks after your account. Quit one of them.";
    internal const string FolderAway = "The folder with your recordings can't be read. Lectern looks again by itself.";
    internal const string OwnFolder = "Lectern can't use its own folder on this PC, so your account waits.";
}
