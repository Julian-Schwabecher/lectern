// A Lectern account that is only in memory. Hidden unless a test shows it, so no other picture has it.
using System.IO;
using Lectern.Core;

namespace Lectern.App.Fakes;

public sealed partial class FakeServices
{
    public FakeAccount Account { get; } = new();

    partial void AddAccount(bool empty) => Services = Services with { Account = Account };
}

public sealed class FakeAccount : IAccount
{
    public AccountView View { get; private set; } = new(new AccountStatus());
    public event Action? Changed;
    public List<string> Done { get; } = [];
    /// <summary>The next call fails with this.</summary>
    public Exception? Fail { get; set; }
    /// <summary>A test sets this to keep a call going.</summary>
    public TaskCompletionSource? Gate { get; set; }
    public const string Code = "123456";
    public AccountNext Next { get; set; } = AccountNext.Done;
    public bool Fits { get; set; } = true;
    public bool Free { get; set; } = true;
    public int Unreadable { get; set; }
    /// <summary>The server doesn't confirm a deletion.</summary>
    public bool Unconfirmed { get; set; }
    public static AccountKey Key { get; } = new([.. Enumerable.Repeat((byte)7, 32)]);

    public void Show(AccountView view) { View = view; Changed?.Invoke(); }

    private async Task Call(string what)
    {
        Done.Add(what);
        if (Gate is { } gate) await gate.Task;
        if (Fail is { } why) { Fail = null; throw why; }
    }

    private void Signed(AccountPhase phase) => Show(View with { Status = View.Status with { Phase = phase, Why = "" } });

    public void Begin(IAccountLooks looks) => Done.Add("begin");
    public void Look(bool asked = false) => Done.Add($"look {asked}");
    public Task AskForCodeAsync(string email) => Call($"code {email}");

    public async Task<AccountNext> SignInAsync(string email, string code)
    {
        await Call($"sign in {email}");
        if (code != Code) throw new AccountException(AccountProblem.WrongCode);
        Show(View with { IsNew = Next == AccountNext.NewKey, Status = View.Status with { Email = email, Phase = Next == AccountNext.Done ? AccountPhase.Working : AccountPhase.NeedsKey } });
        return Next;
    }

    public AccountKey NewKey() => Key;

    public async Task<AccountNext> UseNewKeyAsync(AccountKey key, bool reset)
    {
        await Call($"new key {reset}");
        Signed(AccountPhase.Working);
        return AccountNext.Done;
    }

    public async Task<bool> UseRecoveryKeyAsync(AccountKey key)
    {
        await Call("recovery key");
        if (Fits) Signed(AccountPhase.Working);
        return Fits;
    }

    public async Task<string?> RecoveryKeyAsync(nint window)
    {
        await Call("show key");
        return Key.RecoveryText;
    }

    public async Task<bool> AnswerUploadAsync(bool yes)
    {
        await Call($"upload {yes}");
        if (yes) Signed(AccountPhase.Syncing);
        else Show(View with { Declined = true });
        return true;
    }

    public async Task<bool> ReadNoteAsync()
    {
        await Call("read note");
        Show(View with { Status = View.Status with { Note = "" } });
        return true;
    }

    public async Task<bool> BringBackAsync()
    {
        await Call("bring back");
        Show(View with { Missing = 0 });
        return true;
    }

    public async Task<AccountExported> ExportAsync(string folder)
    {
        await Call($"export {folder}");
        return new(Path.Combine(folder, "Lectern export 2026-10-14 14.24.00"), 12, Unreadable);
    }

    private void Gone(string note) => Show(new AccountView(new AccountStatus(AccountPhase.None)) { Note = note });

    public async Task SignOutAsync()
    {
        await Call("sign out");
        Gone("");
    }

    public async Task DeleteAccountAsync(string code)
    {
        await Call($"delete account {code}");
        if (code != Code) throw new AccountException(AccountProblem.WrongCode);
        if (Unconfirmed)
        {
            Show(View with { DeletionAsked = true, Status = View.Status with { Phase = AccountPhase.Paused, Why = "Lectern couldn't confirm that your account is deleted. Nothing is synced until you try again or keep the account." } });
            throw new AccountException(AccountProblem.Offline);
        }
        Gone($"Your account is deleted, with everything that was on the server. {AccountText.LecturesStay} {AccountText.Backups}");
    }

    public void KeepAccount()
    {
        Done.Add("keep");
        Show(View with { DeletionAsked = false, Status = View.Status with { Phase = AccountPhase.Working, Why = "" } });
    }

    public async Task<bool> DeleteEverywhereAsync(Lecture lecture)
    {
        await Call($"delete everywhere {lecture.Title}");
        return Free;
    }

    public Task ForgetThisPcAsync() => Call("forget");
}
