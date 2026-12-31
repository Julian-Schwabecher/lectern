// The optional Lectern account: signed in or not, one pass at a time, and what the page asks for. The Mac's AccountController in
// app/account_page.swift. Without account-server.json nothing starts, and without an account nothing here asks the server anything.
using System.Collections.Concurrent;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Lectern.Core;

/// <summary>What the controller needs of the others. Tests have their own.</summary>
public sealed record AccountParts(LecternPaths Paths, IAccountSecrets Secrets, Func<IAccountLooks, AccountFile, IAccountShelf> Shelf)
{
    public Func<AccountConfig?> Config { get; init; } = () => AccountConfig.Read(Paths.Support);
    public Func<AccountConfig, IAccountSecrets, IAccountServer> Server { get; init; } = (config, secrets) => new AccountClient(config, secrets);
    /// <summary>A shelf that writes the export into this folder.</summary>
    public Func<IAccountShelf, string, IAccountShelf> Export { get; init; } = (shelf, folder) => ((AccountShelf)shelf).Into(folder);
    /// <summary>The lecture with this id and transcript goes to the Recycle Bin and is noted for the other computers. False: it is in use.</summary>
    public Func<IAccountShelf, AccountRef, string, bool> Delete { get; init; } = (shelf, item, at) => ((AccountShelf)shelf).DeleteEverywhere(item, at);
    /// <summary>A recording runs, or the lectures may not be looked at yet. No pass begins then, and one that runs stops.</summary>
    public Func<bool> Busy { get; init; } = () => false;
    /// <summary>Windows Hello. Gets the window that asks.</summary>
    public Func<nint, Task<bool>> ConfirmPerson { get; init; } = _ => Task.FromResult(true);
    public AccountTimes Times { get; init; } = new();
}

/// <summary>Seconds. Every: between two looks. Settle: after a file changed, more changes come right after the first.
/// Watch: how often a pass looks whether a recording has begun.</summary>
public sealed record AccountTimes(double Every = 300, double Settle = 10, double Watch = 1);

/// <summary>The sentences of the page. The guide says the same.</summary>
public static class AccountText
{
    public const string LecturesStay = "The lectures stay on this PC.";
    public const string Plainly = "Without this key and without a computer that is signed in, nobody can read what is on the server. That includes the people who make Lectern.";
    public const string IfLast = "If this is your only computer with the account and you haven't saved the recovery key, nobody can read what is on the server any more.";
    public const string Backups = "The server's backups are gone after about a week.";

    public static string Count(int n, string one, string? more = null) => $"{n} {(n == 1 ? one : more ?? one + "s")}";

    static string Wait(double seconds) => seconds < 60 ? "a minute" : Count((int)Math.Ceiling(seconds / 60), "minute");

    /// <summary>Why something that the person asked for didn't happen.</summary>
    public static string Problem(Exception error) => error is not AccountException e ? $"This PC didn't allow it: {error.Message}" : e.Problem switch
    {
        AccountProblem.Offline => "The server can't be reached. Check that this PC is online, then try again.",
        AccountProblem.Busy => $"That was too often. Try again in {Wait(e.Wait)}.",
        AccountProblem.SignedOut => "You are no longer signed in. Sign in again first.",
        AccountProblem.NotAllowed => "The server doesn't take this copy of Lectern. Get the current version, then try again.",
        AccountProblem.WrongCode => "That code doesn't work. It may have a typing mistake, or be too old. Only the newest code counts.",
        AccountProblem.WrongEpoch => "The account was changed on another computer just now. Try again.",
        AccountProblem.Full => "The space of your account is full.",
        AccountProblem.TooBig => "One lecture is too big for the server.",
        AccountProblem.Damaged => "Something on the server can't be opened with your key.",
        AccountProblem.Newer => "Another of your computers has a newer Lectern. Update Lectern on this PC, then try again.",
        _ => e.Why == "" ? "The server's answer was not one that Lectern knows. Try again later." : e.Why,
    };
}

/// <summary>Runs what it is given one after the other, and what follows an await too: the state below needs no locks.</summary>
sealed class OneAtATime : SynchronizationContext
{
    readonly ConcurrentQueue<(SendOrPostCallback, object?)> _todo = new();
    int _count;

    public override void Post(SendOrPostCallback work, object? state)
    {
        _todo.Enqueue((work, state));
        if (Interlocked.Increment(ref _count) == 1) ThreadPool.UnsafeQueueUserWorkItem(_ => Drain(), null);
    }

    public override SynchronizationContext CreateCopy() => this;

    void Drain()
    {
        var before = Current;
        SetSynchronizationContext(this);
        try
        {
            do
            {
                _todo.TryDequeue(out var next);
                try { next.Item1(next.Item2); }
                catch (Exception e) { Log.Write($"account: {e.GetType().Name}: {e.Message}"); }
            } while (Interlocked.Decrement(ref _count) > 0);
        }
        finally { SetSynchronizationContext(before); }
    }

    public void Post(Action work) => Post(_ => work(), null);

    public Task<T> Run<T>(Func<Task<T>> work)
    {
        var done = new TaskCompletionSource<T>(TaskCreationOptions.RunContinuationsAsynchronously);
        Post(async _ =>
        {
            try { done.SetResult(await work()); }
            catch (OperationCanceledException) { done.SetException(new AccountException(AccountProblem.Offline)); }
            catch (Exception e) { done.SetException(e); }
        }, null);
        return done.Task;
    }

    public Task Run(Func<Task> work) => Run(async () => { await work(); return true; });
}

public sealed class AccountController(AccountParts parts) : IAccount, IDisposable
{
    readonly OneAtATime _turns = new();
    readonly AccountFile _file = new(parts.Paths.Support);

    // Everything below is touched only inside _turns, and _view is read from everywhere.
    volatile AccountView _view = new(new AccountStatus());
    IAccountServer? _server;
    IAccountShelf? _shelf;
    AccountEngine? _engine;
    Task? _pass;
    CancellationTokenSource? _passStop;
    bool _again, _againAsked, _stopped, _offline;
    int _held;
    DateTimeOffset _notBefore;
    Timer? _every, _soon;
    DateTimeOffset _soonAt = DateTimeOffset.MaxValue;
    readonly List<FileSystemWatcher> _folders = [];

    const string Unsure = "Lectern couldn't confirm that your account is deleted. Nothing is synced until you try again or keep the account.";

    public AccountView View => _view;
    public event Action? Changed;

    void Set(Func<AccountView, AccountView> change)
    {
        var next = change(_view);
        next = next with
        {
            InUse = next is { SignedIn: true, MustSignIn: false, DeletionAsked: false } && _engine is not null
                && (next.Status.Phase is AccountPhase.Syncing or AccountPhase.Working or AccountPhase.Trouble or AccountPhase.Paused),
        };
        if (next == _view) return;
        _view = next;
        Changed?.Invoke();
    }

    void Status(AccountPhase phase, string why = "") => Set(v => v with { Status = v.Status with { Phase = phase, Why = why } });
    void Note(string note) => Set(v => v with { Note = note });

    static Task<T> Aside<T>(Func<T> work) => Task.Run(work);

    void DeletionAsked(bool asked)
    {
        if (_file.Now.DeletionAsked != asked) _file.Change(f => f with { DeletionAsked = asked });
        Set(v => v with { DeletionAsked = asked });
    }

    // MARK: beginning and end

    public void Begin(IAccountLooks looks) => _turns.Post(() =>
    {
        if (_server is not null || parts.Config() is not { } config) return;
        try { _server = parts.Server(config, parts.Secrets); }
        catch (AccountException e) { Log.Write($"account: {e.Message}"); return; }
        _shelf = parts.Shelf(looks, _file);
        Status(AccountPhase.None);
        try
        {
            if (_server.Person() is not { } who) return;
            Begin(who);
            DeletionAsked(_file.Now.DeletionAsked);
            if (_view.DeletionAsked) Status(AccountPhase.Paused, Unsure);
            LookNow(false);
        }
        catch (AccountException) { Note("Lectern couldn't read your sign-in on this PC. Open Lectern again to go on, or sign in again."); }
    });

    /// <summary>Someone is signed in: from now on there is something to look for.</summary>
    void Begin(AccountPerson who)
    {
        // What was only carried along belongs to the account it came from.
        if (_file.Now.Person != who.Id || _file.Now.SettingsOf != who.Id)
            _file.Change(f => f with { Person = who.Id, SettingsOf = who.Id, Settings = f.SettingsOf == who.Id ? f.Settings : [] });
        _stopped = false;
        Set(v => v with { Note = "", Status = v.Status with { Email = who.Email, Phase = v.Status.Phase == AccountPhase.None ? AccountPhase.Syncing : v.Status.Phase } });
        _every ??= new(_ => _turns.Post(() => LookNow(false)), null, TimeSpan.FromSeconds(parts.Times.Every), TimeSpan.FromSeconds(parts.Times.Every));
    }

    /// <summary>Nobody is signed in any more: nothing is left that could ask the server.</summary>
    void End()
    {
        Halt();
        CloseEngine();
        _notBefore = default;
        _file.Change(f => f with { Person = null, DeletionAsked = false });
        Set(_ => new(new AccountStatus(_server is null ? AccountPhase.Hidden : AccountPhase.None)));
    }

    /// <summary>What is half done is taken up by the next pass: every record is saved whole or not at all.</summary>
    void Halt()
    {
        _stopped = true;
        _passStop?.Cancel();
        _every?.Dispose();
        _soon?.Dispose();
        (_every, _soon, _soonAt) = (null, null, DateTimeOffset.MaxValue);
        foreach (var folder in _folders) folder.Dispose();
        _folders.Clear();
    }

    /// <summary>What was remembered of the account has titles in it. Also without an engine, as after a new start.</summary>
    bool ForgetMemory()
    {
        if (_engine is { } engine) return engine.Forget();
        using var made = Engine(new AccountKey());
        return made.Forget();
    }

    void CloseEngine()
    {
        _engine?.Dispose();
        _engine = null;
    }

    /// <summary>When Lectern quits. Waits some seconds for a pass that runs.</summary>
    public void Dispose()
    {
        var over = _turns.Run(async () =>
        {
            Halt();
            if (_pass is { } pass) await pass;
            CloseEngine();
            (_shelf as IDisposable)?.Dispose();
            (_server as IDisposable)?.Dispose();
        });
        try { over.Wait(TimeSpan.FromSeconds(5)); } catch (AggregateException) { }
    }

    /// <summary>The PC woke up, or has a network again.</summary>
    public void Back(double seconds = 3) => _turns.Post(() => LookSoon(seconds));

    void LookSoon(double seconds)
    {
        if (_stopped || !_view.SignedIn) return;
        var at = DateTimeOffset.UtcNow.AddSeconds(seconds);
        if (_soon is not null && _soonAt <= at && _soonAt > DateTimeOffset.UtcNow.AddSeconds(-5)) return;
        _soon?.Dispose();
        _soonAt = at;
        _soon = new(_ => _turns.Post(() => { _soonAt = DateTimeOffset.MaxValue; LookNow(false); }), null, TimeSpan.FromSeconds(seconds), Timeout.InfiniteTimeSpan);
    }

    // MARK: one pass at a time

    public void Look(bool asked = false) => _turns.Post(() => LookNow(asked));

    /// <summary>For the tests: one whole look, and what is still due after it.</summary>
    internal Task LookThroughAsync() => _turns.Run(async () =>
    {
        LookNow(true);
        while (_pass is { } pass) await pass;
    });

    void LookNow(bool asked)
    {
        if (_stopped || !_view.SignedIn || _held > 0 || _view.DeletionAsked) return;
        if (!asked)
        {
            // A clock that was set back must not keep it waiting for longer than the server can ask for.
            if (_view.MustSignIn || DateTimeOffset.UtcNow < _notBefore && _notBefore < DateTimeOffset.UtcNow.AddDays(1)) return;
            if (_view.Status.Phase is AccountPhase.AsksToUpload or AccountPhase.NeedsKey) return;
        }
        var waits = parts.Busy();
        Set(v => v with { WaitsForRecording = waits });
        if (waits) return;
        if (_pass is not null) { (_again, _againAsked) = (true, _againAsked || asked); return; }
        var stop = _passStop = new();
        var watch = new Timer(_ => { if (parts.Busy()) _turns.Post(() => { if (_passStop == stop) { Set(v => v with { WaitsForRecording = true }); stop.Cancel(); } }); }, null,
            TimeSpan.FromSeconds(parts.Times.Watch), TimeSpan.FromSeconds(parts.Times.Watch));
        if (_engine is not null) Status(AccountPhase.Syncing);   // not "Up to date" until the pass has begun
        _pass = Whole();

        async Task Whole()
        {
            await Task.Yield();   // so that _pass is set before it can end
            await Pass(asked, stop.Token);
            await watch.DisposeAsync();
            (_pass, _passStop) = (null, null);
            var (again, againAsked) = (_again, _againAsked);
            (_again, _againAsked) = (false, false);
            if (again && !_view.WaitsForRecording) LookNow(againAsked);
        }
    }

    async Task Pass(bool asked, CancellationToken stop)
    {
        try
        {
            if (await Ready(stop) is not { } engine) return;
            Status(AccountPhase.Syncing);
            WatchFolders();
            engine.OnStatus = s => _turns.Post(() =>
            {
                if (_view.Status.Phase == AccountPhase.Syncing)
                    Set(v => v with { Status = v.Status with { Waiting = s.Waiting, BytesUsed = s.BytesUsed, BytesAllowed = s.BytesAllowed } });
            });
            var outcome = await Task.Run(() => engine.SyncAsync(asked, stop));
            stop.ThrowIfCancellationRequested();
            Took(outcome);
        }
        catch (Exception e)
        {
            if (!_view.SignedIn) return;   // signed out in the meantime
            if (stop.IsCancellationRequested || e is OperationCanceledException)
            {
                if (_view.Status.Phase == AccountPhase.Syncing) Status(AccountPhase.Working);   // it goes on later
                return;
            }
            Failed(e);
        }
    }

    /// <summary>The engine, or null without a key. Then the server says whether the account has one, and the phase tells the page.</summary>
    async Task<AccountEngine?> Ready(CancellationToken stop = default)
    {
        if (_engine is not null) return _engine;
        if (_server is not { } server) return null;
        var key = await Aside(() => AccountKey.Stored(parts.Secrets));
        stop.ThrowIfCancellationRequested();
        if (key is not null) return _engine = Engine(key);
        var hello = await server.HelloAsync(stop);
        stop.ThrowIfCancellationRequested();
        Set(v => v with
        {
            MustSignIn = false, IsNew = hello.Epoch is null,
            Status = v.Status with { BytesUsed = hello.BytesUsed, BytesAllowed = hello.BytesAllowed, Phase = AccountPhase.NeedsKey, Why = "" },
        });
        return null;
    }

    AccountEngine Engine(AccountKey key) => new(_server!, key, _shelf!, parts.Paths.Support);

    void Took(AccountEngine.Outcome outcome)
    {
        var s = outcome.Status with { Email = _view.Status.Email };
        var needsKey = s.Phase == AccountPhase.NeedsKey;
        if (needsKey) CloseEngine();
        _offline = s is { Phase: AccountPhase.Trouble } && s.Why == AccountEngine.Sentence(AccountProblem.Offline);
        if (outcome.Wait is { } wait)
        {
            if (outcome.MustWait) _notBefore = DateTimeOffset.UtcNow.AddSeconds(wait);
            LookSoon(wait + (outcome.MustWait ? 0.2 : 0));
        }
        Set(v => v with
        {
            Status = s, Missing = outcome.Missing, MustSignIn = s.Phase == AccountPhase.Paused && s.Why == AccountEngine.Sentence(AccountProblem.SignedOut),
            IsNew = !needsKey && v.IsNew,
            Note = needsKey ? "The recovery key of this account was changed on another computer. Enter the new one here. Nothing on this PC was changed." : v.Note,
        });
    }

    /// <summary>What the server answered when it was asked beside the engine.</summary>
    void Failed(Exception error)
    {
        if (error is not AccountException e)
        {
            Log.Write($"account: {error.GetType().Name}: {error.Message}");
            Status(AccountPhase.Trouble, "Lectern couldn't sync just now. It tries again by itself.");
            return;
        }
        if (e.Problem is AccountProblem.SignedOut or AccountProblem.NotAllowed)
        {
            Set(v => v with { MustSignIn = e.Problem == AccountProblem.SignedOut });
            Status(AccountPhase.Paused, AccountEngine.Sentence(e.Problem));
            return;
        }
        if (e.Problem == AccountProblem.Busy)
        {
            _notBefore = DateTimeOffset.UtcNow.AddSeconds(e.Wait);
            LookSoon(e.Wait + 0.2);
        }
        _offline = e.Problem == AccountProblem.Offline;
        Status(AccountPhase.Trouble, e.Problem == AccountProblem.Other && e.Why != "" ? e.Why : AccountEngine.Sentence(e.Problem));
    }

    /// <summary>The network changed. Only one that was missing is a reason to look.</summary>
    public void NetworkIs(bool on) => _turns.Post(() =>
    {
        var back = on && _offline;
        _offline = !on;
        if (back) LookSoon(2);
    });

    void WatchFolders()
    {
        if (_stopped || _folders.Count > 0) return;
        foreach (var folder in new[] { parts.Paths.Transcripts, parts.Paths.Vocab })
            try
            {
                if (!Directory.Exists(folder)) continue;
                var watch = new FileSystemWatcher(folder) { IncludeSubdirectories = true };
                void Told(object _, FileSystemEventArgs e) => _turns.Post(() => LookSoon(parts.Times.Settle));
                watch.Changed += Told;
                watch.Created += Told;
                watch.Deleted += Told;
                watch.Renamed += Told;
                watch.EnableRaisingEvents = true;
                _folders.Add(watch);
            }
            catch (Exception e) when (e is ArgumentException || Files.IsBusy(e)) { Log.Write($"account: {folder} can't be watched: {e.Message}"); }   // then every five minutes has to do
    }

    /// <summary>For what must not happen beside a pass. A pass that runs is stopped first.</summary>
    async Task<T> Alone<T>(Func<Task<T>> work)
    {
        _held++;
        try
        {
            _passStop?.Cancel();
            if (_pass is { } pass) await pass;
            return await work();
        }
        finally { _held--; }
    }

    /// <summary>Something the engine does between two passes, and then the next pass.</summary>
    Task<bool> Between(Func<AccountEngine, bool> work) => _turns.Run(async () =>
    {
        if (_engine is not { } engine) return false;
        var done = await Alone(() => Aside(() => work(engine)));
        if (done) LookNow(true);
        return done;
    });

    // MARK: what the page asks for

    IAccountServer Need() => _server ?? throw new AccountException(AccountProblem.Offline);

    public Task AskForCodeAsync(string email) => _turns.Run(() => Need().AskForCodeAsync(email));

    /// <summary>When only the look after it fails, the sign-in counts and the status has the reason.</summary>
    public Task<AccountNext> SignInAsync(string email, string code) => _turns.Run(async () =>
    {
        var next = await Alone(async () =>
        {
            var server = Need();
            await server.SignInAsync(email, code);
            var who = server.Person() ?? new("", email);
            if (who.Id != _file.Now.Person)   // nothing of another account may be used for this one
            {
                CloseEngine();
                await Aside(() => { parts.Secrets.Remove(AccountSecret.Key); return true; });
                DeletionAsked(false);
                Set(_ => new(new AccountStatus(AccountPhase.None)));
            }
            Set(v => v with { MustSignIn = false, Declined = false });
            Begin(who);
            try { return await Ready() is not null ? AccountNext.Done : _view.IsNew ? AccountNext.NewKey : AccountNext.EnterKey; }
            catch (AccountException e) { Failed(e); return AccountNext.Done; }
        });
        if (next == AccountNext.Done && (_view.Status.Phase == AccountPhase.Syncing || _engine is not null)) LookNow(true);
        return next;
    });

    public AccountKey NewKey() => new();

    public Task<AccountNext> UseNewKeyAsync(AccountKey key, bool reset) => _turns.Run(async () =>
    {
        var next = await Alone(async () =>
        {
            var server = Need();
            var hello = await server.HelloAsync();
            // It fits when the answer to an earlier try was lost.
            if (hello.KeyCheck is not { } check || !key.Fits(check))
            {
                if (hello.Epoch is not null)
                {
                    if (!reset) return AccountNext.EnterKey;   // another computer was faster, and its key is the one
                    CloseEngine();
                    _engine = Engine(key);
                    try { await _engine.StartOverAsync(); } catch { CloseEngine(); throw; }
                }
                else if (await server.StartAsync(key.KeyCheck()) is null) return AccountNext.EnterKey;
            }
            await Take(key);
            return AccountNext.Done;
        });
        if (next == AccountNext.Done) LookNow(true);
        return next;
    });

    public Task<bool> UseRecoveryKeyAsync(AccountKey key) => _turns.Run(async () =>
    {
        var fits = await Alone(async () =>
        {
            if ((await Need().HelloAsync()).KeyCheck is not { } check || !key.Fits(check)) return false;
            await Take(key);
            return true;
        });
        if (fits) LookNow(true);
        return fits;
    });

    async Task Take(AccountKey key)
    {
        CloseEngine();
        await Aside(() => { key.Store(parts.Secrets); return true; });
        Set(v => v with { IsNew = false, Declined = false, Note = "" });
        Status(AccountPhase.Syncing);
    }

    public Task<string?> RecoveryKeyAsync(nint window) => _turns.Run(async () =>
    {
        if (!await parts.ConfirmPerson(window)) return null;
        return (await Aside(() => AccountKey.Stored(parts.Secrets)) ?? throw new AccountException(AccountProblem.Other, "This PC has no recovery key.")).RecoveryText;
    });

    public Task<bool> AnswerUploadAsync(bool yes) => _turns.Run(async () =>
    {
        if (_view.Status.Phase != AccountPhase.AsksToUpload) return true;
        Set(v => v with { Declined = !yes });
        return !yes || await Between(e => e.AgreeToUpload());
    });

    public Task<bool> ReadNoteAsync() => Between(e => e.ClearNote());
    public Task<bool> BringBackAsync() => Between(e => e.BringBackMissing());

    /// <summary>Lectures and word lists as Lectern's usual files, written by a shelf whose folder is the new one, and the settings as JSON.</summary>
    public Task<AccountExported> ExportAsync(string folder) => _turns.Run(async () =>
    {
        try
        {
            return await Alone(async () =>
            {
                var engine = await Ready() ?? throw new AccountException(AccountProblem.Other, "This PC needs your recovery key first.");
                var into = Path.Combine(folder, $"Lectern export {DateTime.Now:yyyy-MM-dd HH.mm.ss}");
                if (Path.Exists(into)) throw new IOException($"{into} is there already.");
                Directory.CreateDirectory(into);
                var shelf = parts.Export(_shelf!, into);
                try
                {
                    var lectures = new HashSet<AccountRef>();
                    var (_, unreadable) = await Task.Run(() => engine.ExportAsync(item =>
                    {
                        if (item.Ref.Kind == AccountRef.Settings)
                        {
                            Files.WriteWhole(Path.Combine(into, "settings.json"), new JsonObject(item.Fields.OrderBy(f => f.Key, StringComparer.Ordinal)
                                .Select(f => KeyValuePair.Create(f.Key, (JsonNode?)f.Value))).ToJsonString(Files.Json) + "\n");
                            return;
                        }
                        // One that changed meanwhile comes twice.
                        if (!shelf.Write(item, shelf.Read(item.Ref))) throw new IOException("a lecture could not be written there.");
                        if (item.Ref.Kind == AccountRef.Lecture) lectures.Add(item.Ref);
                    }));
                    return new AccountExported(into, lectures.Count, unreadable);
                }
                finally { await Aside(() => { (shelf as IDisposable)?.Dispose(); return true; }); }
            });
        }
        finally { LookNow(false); }
    });

    /// <summary>The memory of the engine stays, and is used again only for the same account. Throws when Windows keeps something: nobody should
    /// think that this PC has forgotten a key that it still has. The key goes first, so that the person is still signed in then.</summary>
    public Task SignOutAsync() => _turns.Run(async () =>
    {
        await Alone(async () =>
        {
            try { await Aside(() => { parts.Secrets.Remove(AccountSecret.Key); return true; }); }
            catch (AccountException) { throw new AccountException(AccountProblem.Other, "Windows didn't let go of your key, so you are still signed in. Try to sign out again."); }
            if (_server is not null) await _server.SignOutAsync();
            return true;
        });
        var left = true;
        try { left = await Aside(() => parts.Secrets.Read(AccountSecret.Session) is not null); } catch (AccountException) { }
        End();
        if (left) throw new AccountException(AccountProblem.Other, "The key is gone from this PC, but Windows kept the sign-in. Quit Lectern, open it and sign out again.");
    });

    public Task ForgetThisPcAsync() => _turns.Run(async () =>
    {
        if (!_view.SignedIn) return;
        await Alone(async () =>
        {
            try { parts.Secrets.Remove(AccountSecret.Key); } catch (AccountException) { }   // the reset removes the file once more
            // It forgets the tokens first, and then tells the server, which may not answer.
            if (_server is not null) await Task.WhenAny(_server.SignOutAsync(), Task.Delay(TimeSpan.FromSeconds(4)));
            ForgetMemory();
            return true;
        });
        End();
    });

    public Task DeleteAccountAsync(string code) => _turns.Run(async () =>
    {
        await Alone(async () =>
        {
            var server = Need();
            await server.SignInAsync(_view.Status.Email, code);
            DeletionAsked(true);
            try { await server.DeleteAccountAsync(); }
            catch (AccountException)
            {
                Status(AccountPhase.Paused, Unsure);
                throw;
            }
            await server.SignOutAsync();
            await Aside(ForgetMemory);
            await Aside(() => { try { parts.Secrets.Remove(AccountSecret.Key); } catch (AccountException) { } return true; });
            return true;
        });
        End();
        Note($"Your account is deleted, with everything that was on the server. {AccountText.LecturesStay} {AccountText.Backups}");
    });

    public void KeepAccount() => _turns.Post(() =>
    {
        DeletionAsked(false);
        Status(AccountPhase.Syncing);
        LookNow(true);
    });

    public Task<bool> DeleteEverywhereAsync(Lecture lecture) => _turns.Run(async () =>
    {
        if (_shelf is not { } shelf || !_view.InUse) return false;
        // The file says who it is: an entry of the list can be of a lecture that has moved since.
        if (Files.ReadObject(lecture.JsonPath)?["id"] is not JsonValue v || !v.TryGetValue<string>(out var id) || id == "") return false;
        if (!await Aside(() => parts.Delete(shelf, new(AccountRef.Lecture, id), lecture.JsonPath))) return false;
        LookNow(true);
        return true;
    });
}
