// The optional Lectern account: what its parts agree on, and what the window may ask. It is the Mac's, see app/account_types.swift;
// research_notes/accounts/protocol.md has the server's side.
//
//   AccountClient.cs       the server: sign-in and the calls             IAccountServer
//   AccountKey.cs          the key, the recovery key, sealing records    IAccountSealer
//   AccountSync.cs         what goes where, merging, what to remember    AccountEngine
//   AccountShelf.cs        lectures, word lists and settings on this PC (with account_shelf.py)   IAccountShelf
//   AccountController.cs   signed in or not, one pass at a time          IAccount
//
// Without a configured server none of this shows anywhere, and without an account nothing of it calls the server.
using System.Text;
using System.Text.Json.Serialization;

namespace Lectern.Core;

/// <summary>Where the server is. Read from account-server.json in the support folder: {"url": …, "app_key": …}. No file: no accounts.
/// No address and no key of a server belongs in the repository.</summary>
public sealed record AccountConfig([property: JsonPropertyName("url")] string Url, [property: JsonPropertyName("app_key")] string AppKey)
{
    public static AccountConfig? Read(string support) =>
        Files.ReadJson<AccountConfig>(Path.Combine(support, "account-server.json")) is { Url.Length: > 0, AppKey: not null } found ? found : null;
}

public enum AccountProblem
{
    /// <summary>No network, or no answer.</summary>
    Offline,
    /// <summary>Come back after Wait.</summary>
    Busy,
    /// <summary>The tokens no longer count.</summary>
    SignedOut,
    /// <summary>The server turns this PC away.</summary>
    NotAllowed,
    /// <summary>Or too old.</summary>
    WrongCode,
    /// <summary>See AccountHello.Epoch.</summary>
    WrongEpoch,
    TooBig, Full,
    /// <summary>A record that can't be opened with the key, or isn't what it says.</summary>
    Damaged,
    /// <summary>Made by a newer Lectern.</summary>
    Newer,
    /// <summary>Why says it. Never with a code, a token or content in it.</summary>
    Other,
}

public sealed class AccountException(AccountProblem problem, string why = "", double wait = 0) : Exception(why == "" ? problem.ToString() : why)
{
    public AccountProblem Problem => problem;
    public string Why => why;
    /// <summary>Seconds.</summary>
    public double Wait => wait;
}

// MARK: the server

/// <summary>Epoch null: start was not called yet. A new one after a reset, and after a restored backup.</summary>
public sealed record AccountHello(int Protocol, string? Epoch, byte[]? KeyCheck, long LastSeq, long BytesUsed, long BytesAllowed);

/// <summary>Id: 64 hex characters. Deleted is never sent by this app: a deletion is a sealed item too, see AccountItem.Deleted. Body: sealed.</summary>
public sealed record AccountRecord(string Id, long Rev, long Seq, string WriteId, bool Deleted, byte[]? Body);

public sealed record AccountChanges(IReadOnlyList<AccountRecord> Records, bool More);

/// <summary>Not saved: the server has another version, Rev, or with 0 no such record.</summary>
public readonly record struct AccountPut(bool Saved, long Rev, long Seq);

/// <summary>Every call can throw AccountException, and OperationCanceledException when it was cancelled, and nothing else.</summary>
public interface IAccountServer
{
    Task AskForCodeAsync(string email, CancellationToken stop = default);
    Task SignInAsync(string email, string code, CancellationToken stop = default);
    /// <summary>Forgets the tokens in any case.</summary>
    Task SignOutAsync();
    Task<AccountHello> HelloAsync(CancellationToken stop = default);
    /// <summary>Null: another computer was faster.</summary>
    Task<string?> StartAsync(byte[] keyCheck, CancellationToken stop = default);
    Task<AccountPut> PutAsync(string epoch, string id, long baseRev, string writeId, byte[]? body, CancellationToken stop = default);
    Task<AccountChanges> ChangesAsync(string epoch, long after, int max, CancellationToken stop = default);
    Task<string> ResetAsync(string epoch, byte[] keyCheck, CancellationToken stop = default);
    Task DeleteAccountAsync(CancellationToken stop = default);
    /// <summary>Who is signed in, or null. Asks the server nothing. Throws when that can't be read, which doesn't mean signed out.</summary>
    AccountPerson? Person();
}

/// <summary>Id is the server's. The same address gets another one after its account was deleted.</summary>
public sealed record AccountPerson(string Id, string Email);

// MARK: the key

/// <summary>Seals with the person's key. A record can only be opened under the id and the rev it was sealed for.</summary>
public interface IAccountSealer
{
    string RecordId(AccountRef item);
    byte[] Seal(AccountItem item, long rev);
    /// <summary>Also checks that the item's ref belongs to the id.</summary>
    AccountItem Open(byte[] body, string id, long rev);
    byte[] KeyCheck();
    bool Fits(byte[] keyCheck);
}

// MARK: what is synced

/// <summary>Kind: "lecture", "words" or "settings". Id: a lecture's `id`, a class's name, "main". An é as one letter and as two is
/// the same id, as in Swift.</summary>
public sealed class AccountRef(string kind, string id) : IEquatable<AccountRef>
{
    public const string Lecture = "lecture", Words = "words", Settings = "settings";
    public string Kind => kind;
    public string Id => id;
    /// <summary>For sorting and comparing.</summary>
    [JsonIgnore] public string Key { get; } = kind + "/" + Same(id);

    /// <summary>One form for each text. What is no valid Unicode stays as it is.</summary>
    public static string Same(string text)
    {
        try { return text.Normalize(NormalizationForm.FormC); }
        catch (ArgumentException) { return text; }
    }

    public bool Equals(AccountRef? other) => other is not null && Key == other.Key;
    public override bool Equals(object? other) => Equals(other as AccountRef);
    public override int GetHashCode() => Key.GetHashCode();
    public override string ToString() => Key;
    public static bool operator ==(AccountRef? a, AccountRef? b) => a is null ? b is null : a.Equals(b);
    public static bool operator !=(AccountRef? a, AccountRef? b) => !(a == b);
}

/// <summary>One thing that is synced. Fields are merged one by one, Text only as a whole. Not changed once it is made.</summary>
public sealed class AccountItem(AccountRef item)
{
    public AccountRef Ref => item;
    public int Format { get; init; } = 1;
    /// <summary>lecture: name, class, marks. settings: one for each setting. words: none. Each value is JSON with sorted keys.</summary>
    public IReadOnlyDictionary<string, string> Fields { get; init; } = new Dictionary<string, string>();
    /// <summary>lecture: the transcript's JSON without those fields and without paths of this PC. words: the list without its @folder
    /// and @sources lines.</summary>
    public byte[]? Text { get; init; }
    /// <summary>A text with a higher rank replaces one with a lower: 1 draft, 2 draft-only, 3 accurate. 0 for the rest.</summary>
    public int Rank { get; init; }
    /// <summary>Fields that this Lectern doesn't know and only passes on. Never sealed: where the server has none of them any more, another
    /// computer took them out, and this one must not bring them back.</summary>
    public IReadOnlySet<string> Carried { get; init; } = new HashSet<string>();
    /// <summary>The thing was deleted, and nothing else is in here. Sealed like everything, so the server can't make one up.</summary>
    public bool Deleted { get; init; }

    public AccountItem With(IReadOnlyDictionary<string, string>? fields = null, byte[]? text = null, int? rank = null, AccountRef? item = null, int? format = null) =>
        new(item ?? Ref) { Format = format ?? Format, Fields = fields ?? Fields, Text = text ?? Text, Rank = rank ?? Rank, Deleted = Deleted };

    public static bool Alike(AccountItem? a, AccountItem? b) =>
        a is null ? b is null : b is not null && a.Ref == b.Ref && a.Format == b.Format && a.Rank == b.Rank && a.Deleted == b.Deleted
            && AlikeFields(a.Fields, b.Fields) && (a.Text is null ? b.Text is null : b.Text is not null && a.Text.AsSpan().SequenceEqual(b.Text));

    public static bool AlikeFields(IReadOnlyDictionary<string, string> a, IReadOnlyDictionary<string, string> b) =>
        a.Count == b.Count && a.All(f => b.TryGetValue(f.Key, out var other) && other == f.Value);
}

/// <summary>Lectures, word lists and settings on this PC. Called on threads that may wait. What it throws means: not now.</summary>
public interface IAccountShelf
{
    /// <summary>Everything there is, each with a stamp that changes when the thing may have changed. Throws when the folder can't be read
    /// as a whole. Something that is missing here was NOT deleted by the person: only Deletions says that.</summary>
    Dictionary<AccountRef, string> List();
    AccountItem? Read(AccountRef item);
    /// <summary>Writes the item, whole or not at all. `over` is what the engine last read of it, null for something new here.
    /// False: it has changed since, or the transcriber is at work on it. Nothing was written, and the engine comes back later.</summary>
    bool Write(AccountItem item, AccountItem? over);
    /// <summary>Puts a second version beside the first, as a lecture (or list) of its own with a new id, and returns that.</summary>
    AccountRef KeepBeside(AccountItem item);
    /// <summary>To the Recycle Bin, never erased. False as above.</summary>
    bool Trash(AccountRef item, AccountItem over);
    /// <summary>What the person deleted everywhere, by the command for it. Kept until Forget.</summary>
    IReadOnlyList<AccountRef> Deletions();
    void Forget(AccountRef deletion);
}

/// <summary>What the window knows of the settings that are synced: the colours and icons of classes, and how a transcript is read.
/// Each value is JSON, by the names of the Mac. All of it on the window's own thread.</summary>
public interface IAccountLooks
{
    Dictionary<string, string> Read();
    /// <summary>False: this Lectern can't use the value.</summary>
    bool Apply(string name, string json);
    /// <summary>Runs this where nobody can change a setting meanwhile.</summary>
    T Alone<T>(Func<T> work);
}

// MARK: what Settings shows

public enum AccountPhase
{
    /// <summary>No server is configured.</summary>
    Hidden,
    /// <summary>No account on this PC.</summary>
    None,
    /// <summary>Signed in, and the recovery key is missing on this PC.</summary>
    NeedsKey,
    /// <summary>Signed in, with Count lectures here that this account has not had. Nothing goes up until yes.</summary>
    AsksToUpload,
    Syncing,
    /// <summary>Up to date, or waiting for the next look.</summary>
    Working,
    /// <summary>Stopped until the person does something. Why says what.</summary>
    Paused,
    /// <summary>It goes on by itself.</summary>
    Trouble,
}

public sealed record AccountStatus(AccountPhase Phase = AccountPhase.Hidden)
{
    public string Why { get; init; } = "";
    /// <summary>For AsksToUpload.</summary>
    public int Count { get; init; }
    public string Email { get; init; } = "";
    public DateTimeOffset? Checked { get; init; }
    /// <summary>Changes of this PC that the server does not have.</summary>
    public int Waiting { get; init; }
    public long BytesUsed { get; init; }
    public long BytesAllowed { get; init; }
    /// <summary>What happened that the person should know, such as that two versions were kept.</summary>
    public string Note { get; init; } = "";
}

/// <summary>All that the page shows, at one moment.</summary>
public sealed record AccountView(AccountStatus Status)
{
    /// <summary>What the controller has to say itself. Status.Note is the engine's.</summary>
    public string Note { get; init; } = "";
    /// <summary>Things of the account that were removed on this PC only.</summary>
    public int Missing { get; init; }
    /// <summary>The account has no key yet: it was made a moment ago, or never finished.</summary>
    public bool IsNew { get; init; }
    /// <summary>The person said "Not now". The question stays, and nothing goes up.</summary>
    public bool Declined { get; init; }
    /// <summary>A recording runs, so the next look waits for its end.</summary>
    public bool WaitsForRecording { get; init; }
    /// <summary>The server said that the sign-in no longer counts.</summary>
    public bool MustSignIn { get; init; }
    /// <summary>The account was to be deleted and the server did not confirm it. Nothing is synced until that is settled.</summary>
    public bool DeletionAsked { get; init; }
    /// <summary>A lecture can be deleted everywhere: signed in, with a key, and uploading was agreed to.</summary>
    public bool InUse { get; init; }
    public bool Shown => Status.Phase != AccountPhase.Hidden;
    public bool SignedIn => Status.Email != "";
}

public enum AccountNext { NewKey, EnterKey, Done }

public sealed record AccountExported(string Folder, int Lectures, int Unreadable);

/// <summary>The account as the window sees it. Every task can throw AccountException. Events can come from any thread.</summary>
public interface IAccount
{
    AccountView View { get; }
    event Action? Changed;
    /// <summary>From the window, once: from now on the account works. Without a server this does nothing.</summary>
    void Begin(IAccountLooks looks);

    /// <summary>`asked`: by the person, who may also do so when Lectern itself would wait.</summary>
    void Look(bool asked = false);
    Task AskForCodeAsync(string email);
    /// <summary>Signs in and says what comes next.</summary>
    Task<AccountNext> SignInAsync(string email, string code);
    AccountKey NewKey();
    /// <summary>The person has saved this key. Only now is the account made with it, or put on it after a reset.</summary>
    Task<AccountNext> UseNewKeyAsync(AccountKey key, bool reset);
    /// <summary>False: a key, but not the one of this account.</summary>
    Task<bool> UseRecoveryKeyAsync(AccountKey key);
    /// <summary>The key as text, once the person has shown that this is their PC. Null: they didn't.</summary>
    Task<string?> RecoveryKeyAsync(nint window);
    Task<bool> AnswerUploadAsync(bool yes);
    Task<bool> ReadNoteAsync();
    Task<bool> BringBackAsync();
    /// <summary>Everything the server has, in a new folder inside this one.</summary>
    Task<AccountExported> ExportAsync(string folder);
    Task SignOutAsync();
    /// <summary>With the new code. Throws unless the server says that the account is gone.</summary>
    Task DeleteAccountAsync(string code);
    void KeepAccount();
    /// <summary>False: the lecture is in use just now.</summary>
    Task<bool> DeleteEverywhereAsync(Lecture lecture);
    /// <summary>For the factory reset. It doesn't wait long for the server: the sign-in and the key go from this PC either way.</summary>
    Task ForgetThisPcAsync();
}

public sealed partial record Services
{
    /// <summary>Null, or hidden: this copy of Lectern knows no server, and nobody sees anything of an account.</summary>
    public IAccount? Account { get; init; }
}
