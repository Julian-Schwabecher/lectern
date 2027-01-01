// The optional Lectern account: its page in every state, and what it adds elsewhere. No server, no Windows dialog, no clipboard.
using System.IO;
using System.Windows.Controls;
using Lectern.App.Fakes;
using Lectern.App.Main;
using Lectern.App.Pages;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App;

public static partial class UiTest
{
    private static readonly UiCase[] AccountCases =
    [
        new("account-hidden", async s =>
        {
            await ToSettings(s);
            Scroll(s, "About");
            s.Check(!s.Says("Lectern account") && !s.Says("Create an account"), "nothing of an account");
            s.Check(!MenuOfALecture(s).Any(i => (string)i.Header == "Delete everywhere…"), "nor in a lecture's menu");
            // It comes and goes by itself.
            s.Fakes.Account.Show(new(new AccountStatus(AccountPhase.None)));
            await Stage.Settle();
            s.Check(s.Says("Lectern account"), "it appears");
            s.Fakes.Account.Show(new(new AccountStatus()));
            await Stage.Settle();
            s.Check(!s.Says("Lectern account") && !s.Says("Create an account"), "and goes");
        }),
        new("account-none", async s =>
        {
            await AccountPage(s, new(new AccountStatus(AccountPhase.None)));
            s.Check(s.Says("Only you can read it") && s.Says("Lectern sends nothing to its server"), "what it is");
        }),
        new("account-email", async s =>
        {
            await AccountPage(s, new(new AccountStatus(AccountPhase.None)));
            await s.Press("Create an account or sign in");
            Box(s, "Email address").Text = "a@example";
            await s.Press("Send code");
            s.Check(s.Says("isn't a whole email address yet") && !s.Fakes.Account.Done.Any(d => d.StartsWith("code")), "nothing is sent");
            Box(s, "Email address").Text = "a@example.co";
            await Stage.Settle();
            s.Check(!s.Says("isn't a whole email address"), "the sentence goes when typing goes on");
            // What happens in the background leaves the field as it is.
            var field = Box(s, "Email address");
            s.Fakes.Account.Show(s.Fakes.Account.View with { Note = "Something else." });
            await Stage.Settle();
            s.Check(Box(s, "Email address") == field && field.Text == "a@example.co", "the field stays");
        }),
        new("account-code", async s =>
        {
            await ToCode(s);
            s.Check(s.Says("on its way to a@example.com") && s.Says("new code in 60 s"), "where it went, and when the next can be asked for");
            s.Check(!Button(s, "Send a new code").IsEnabled && !Button(s, "Continue").IsEnabled, "not yet");
        }),
        new("account-code-wrong", async s =>
        {
            await ToCode(s);
            Box(s, "Six-digit code").Text = "000 000";
            await s.Press("Continue");
            s.Check(s.Says("That code doesn't work") && Box(s, "Six-digit code").Text == "000 000", "why, and what was typed stays");
        }),
        new("account-new-key", async s =>
        {
            await ToNewKey(s);
            s.Check(Box(s, "Recovery key").Text == FakeAccount.Key.RecoveryText, "the key");
            var (copied, printed, file) = ("", "", Path.Combine(s.Fakes.Services.Paths.Support, "Lectern recovery key.txt"));
            Directory.CreateDirectory(s.Fakes.Services.Paths.Support);
            (AccountSection.CopyInstead, AccountSection.PrintInstead, AccountSection.SaveInstead) = (t => copied = t, t => printed = t, _ => file);
            await s.Press("Copy recovery key");
            s.Check(copied == FakeAccount.Key.RecoveryText && s.Says("Paste it into a password manager"), "copied");
            await s.Press("Print recovery key");
            await s.Press("Save recovery key to a file");
            s.Check(s.Says("Saved as Lectern recovery key.txt.") && File.ReadAllText(file) == printed && printed.Contains("Account: a@example.com") && printed.Contains(copied), "the paper");
            // Another page and back: a new key stays.
            s.Window.Go(PageKey.Today);
            await Stage.Settle();
            await ToSettings(s);
            s.Check(Box(s, "Recovery key").Text == FakeAccount.Key.RecoveryText, "it is still there");
            Scroll(s, "Save your recovery key");
        }),
        new("account-confirm-wrong", async s =>
        {
            await ToNewKey(s);
            AccountSection.GroupInstead = _ => 2;
            await s.Press("I saved it");
            s.Check(s.Says("type the third group"), "which group");
            Box(s, "Part of the recovery key").Text = "ZZZZ";
            await s.Press("Continue");
            s.Check(s.Says("isn't the same as in the key") && !s.Fakes.Account.Done.Any(d => d.StartsWith("new key")), "the account is not made");
        }),
        new("account-confirm-right", async s =>
        {
            await ToNewKey(s);
            AccountSection.GroupInstead = _ => 2;
            await s.Press("I saved it");
            await s.Press("Show key again");
            await s.Press("I saved it");
            s.Check(!s.Fakes.Account.Done.Any(d => d.StartsWith("new key")), "not before the key was typed");
            Box(s, "Part of the recovery key").Text = FakeAccount.Key.RecoveryText.Split('-')[2].ToLowerInvariant();
            await s.Press("Continue");
            s.Check(s.Fakes.Account.Done.Contains("new key False") && s.Says("Up to date"), "now it is");
        }),
        new("account-enter-key", async s =>
        {
            await AccountPage(s, SignedIn(AccountPhase.NeedsKey));
            s.Check(s.Says("This PC needs your recovery key") && !s.Says("Show recovery key") && !s.Says("Export everything"), "what is missing");
            await s.Press("Enter recovery key");
            var key = FakeAccount.Key.RecoveryText;
            Box(s, "Recovery key").Text = key[..9];
            await Stage.Settle();
            s.Check(s.Says("48 signs to go."), "how much is left");
            Box(s, "Recovery key").Text = key[..^1] + (key[^1] == '0' ? '1' : '0');
            await Stage.Settle();
            s.Check(s.Says("There is a typing mistake in the key.") && !Button(s, "Continue").IsEnabled, "a typing mistake");
        }),
        new("account-lost-key", async s =>
        {
            await AccountPage(s, SignedIn(AccountPhase.NeedsKey));
            await s.Press("Enter recovery key");
            await s.Press("I lost my key…");
            s.Check(s.Says("Your other computers need the new key."), "what it means");
            await s.Press("Start again with a new key");
            s.Check(s.Says("Delete everything on the server?"), "asked once more");
            await s.Press("Make a new key");
            s.Check(Box(s, "Recovery key").Text == FakeAccount.Key.RecoveryText && !s.Fakes.Account.Done.Any(d => d.StartsWith("new key")), "nothing is deleted before the key is saved");
        }),
        new("account-upload", async s =>
        {
            await AccountPage(s, SignedIn(AccountPhase.AsksToUpload, count: 12));
            s.Check(s.Says("Upload 12 lectures?") && s.Says("Nothing is uploaded until you say yes."), "asked");
        }),
        new("account-upload-none", async s =>
        {
            await AccountPage(s, SignedIn(AccountPhase.AsksToUpload));
            s.Check(s.Says("Sync this PC?"), "asked");
            await s.Press("Sync");
            s.Check(s.Fakes.Account.Done.Contains("upload True"), "yes");
        }),
        new("account-declined", async s =>
        {
            await AccountPage(s, SignedIn(AccountPhase.AsksToUpload, count: 1));
            await s.Press("Not now");
            s.Check(s.Says("Upload 1 lecture?") && !s.All<Button>().Any(b => b.IsVisible && Stage.NameOf(b) == "Not now"), "the question stays");
        }),
        new("account-syncing", async s =>
        {
            await AccountPage(s, SignedIn(AccountPhase.Syncing, waiting: 3));
            s.Check(s.Says("You can go on working.") && s.Says("3 changes") && !Button(s, "Sync now").IsEnabled, "it says so");
        }),
        new("account-working", async s =>
        {
            await AccountPage(s, SignedIn(AccountPhase.Working));
            s.Check(s.Says("Up to date") && s.Says("Last synced 3 min ago.") && s.Says("12 MB of 1 GB"), "how things stand");
            await s.Press("Sync now");
            s.Check(s.Fakes.Account.Done.Contains("look True"), "it looks");
        }),
        new("account-recording", async s =>
        {
            await AccountPage(s, SignedIn(AccountPhase.Working) with { WaitsForRecording = true });
            s.Check(s.Says("Waiting for the recording"), "it waits");
        }),
        new("account-paused", async s =>
        {
            await AccountPage(s, SignedIn(AccountPhase.Paused, "You are no longer signed in. Sign in again first.") with { MustSignIn = true });
            s.Check(s.Says("Syncing has stopped") && !s.Says("Export everything"), "stopped");
            await s.Press("Sign in again");
            s.Check(Box(s, "Email address").Text == "a@example.com", "the address is there already");
        }),
        new("account-trouble", async s =>
        {
            await AccountPage(s, SignedIn(AccountPhase.Trouble, "The server can't be reached."));
            s.Check(s.Says("Can't sync just now") && s.Says("The server can't be reached."), "why");
        }),
        new("account-removed", async s =>
        {
            var view = SignedIn(AccountPhase.Working);
            await AccountPage(s, view with { Missing = 2, Status = view.Status with { Note = "A lecture was changed on two computers. Both versions were kept." } });
            s.Check(s.Says("2 things of your account aren't on this PC any more") && s.Says("Both versions were kept.") && s.Says("12 MB of 1 GB"), "all three");
        }),
        new("account-show-key", async s =>
        {
            await AccountPage(s, SignedIn(AccountPhase.Working));
            await s.Press("Show recovery key");
            s.Check(Box(s, "Recovery key").Text == FakeAccount.Key.RecoveryText, "shown");
            s.Window.Go(PageKey.Today);
            await Stage.Settle();
            await ToSettings(s);
            s.Check(!s.All<TextBox>().Any(t => t.Text == FakeAccount.Key.RecoveryText), "gone after leaving the page");
            Scroll(s, "Lectern account");
            await s.Press("Show recovery key");
        }),
        new("account-sign-out", async s =>
        {
            await AccountPage(s, SignedIn(AccountPhase.Working, waiting: 1));
            await s.Press("Sign out…");
            s.Check(s.Says("1 change of this PC is not on the server yet.") && s.Says("only computer with the account"), "what is at stake");
            await s.Press("Sign out");
            s.Check(s.Fakes.Account.Done.Contains("sign out") && s.Says("Create an account or sign in"), "signed out");
        }),
        new("account-delete", async s =>
        {
            await ToDeleteCode(s);
            Box(s, "Six-digit code").Text = FakeAccount.Code;
            await s.Press("Delete account");
            s.Check(s.Says("Your account is deleted"), "gone");
        }),
        new("account-delete-unconfirmed", async s =>
        {
            s.Fakes.Account.Unconfirmed = true;
            await ToDeleteCode(s);
            Box(s, "Six-digit code").Text = FakeAccount.Code;
            await s.Press("Delete account");
            s.Check(s.Says("Not confirmed") && s.Says("The server can't be reached.") && !s.Says("Export everything"), "not settled");
        }),
        new("account-export", async s =>
        {
            s.Fakes.Account.Unreadable = 1;
            AccountSection.FolderInstead = () => Path.Combine(s.Fakes.Services.Paths.Support, "Export");
            await AccountPage(s, SignedIn(AccountPhase.Working));
            await s.Press("Export everything");
            s.Check(s.Says("Exported 12 lectures into Lectern export") && s.Says("1 thing on the server could not be opened with your key and is missing there."), "what came of it");
        }),
        new("account-lecture-menu", async s =>
        {
            s.Fakes.Account.Show(SignedIn(AccountPhase.Working));
            s.Check(!MenuOfALecture(s).Any(i => (string)i.Header == "Delete everywhere…"), "not while the account is not in use");
            s.Fakes.Account.Show(SignedIn(AccountPhase.Working) with { InUse = true });
            s.Fakes.Account.Free = false;
            var item = MenuOfALecture(s).Single(i => (string)i.Header == "Delete everywhere…");
            item.RaiseEvent(new(MenuItem.ClickEvent));
            await Stage.Settle();
            s.Check(s.Says("It is also deleted from the server."), "asked");
            await s.Press("Delete everywhere");
            s.Check(s.Says("Lectern is working on it just now."), "in use");
        }),
        new("account-colours", async s =>
        {
            // What the window gives a class by itself is not what somebody chose.
            var looks = new AccountLooks(s.Window.Dispatcher, s.Window.State);
            ClassColours.Index("Who am I");
            s.Check(!looks.Read().Keys.Any(k => k.EndsWith(":Who am I")), "an automatic colour and no icon say nothing");
            s.Check(looks.Apply("colour:Who am I", "\"Green\"") && looks.Apply("icon:Who am I", "\"brain\"") && !looks.Apply("colour:Calculus", "\"future\""), "both are taken");
            s.Check(looks.Read()["colour:Who am I"] == "\"Green\"" && looks.Read()["icon:Who am I"] == "\"brain\"" && !looks.Read().ContainsKey("colour:Calculus"), "and count from then on");
            ClassIcons.Set("Who am I", null);
            s.Check(looks.Read()["icon:Who am I"] == "null" && ClassIcons.Of("Who am I") is null, "one that was taken away says so");
            // Several from another computer are one redraw.
            var (redraws, why) = (0, "");
            void Redrawn() => redraws++;
            ClassColours.Changed += Redrawn;
            try
            {
                s.Check(await Task.Run(() => looks.Alone(() => looks.Apply("colour:Who am I", "\"Pink\"") && looks.Apply("icon:Who am I", "\"atom\"") && looks.Apply("colour:Physics", "\"Gold\"")
                    && redraws == 0 && looks.Read()["colour:Physics"] == "\"Gold\"")), "all three are taken and count at once");
                s.Check(redraws == 1 && ClassIcons.Of("Who am I")?.Symbol == "atom", "drawn once, after the last");
                await Task.Run(() => looks.Alone(() => looks.Apply("speed", "1")));
                s.Check(redraws == 1, "what is no colour and no icon draws nothing");
                try { looks.Alone<bool>(() => { looks.Apply("colour:Physics", "\"Blue\""); throw new IOException("made up"); }); } catch (IOException e) { why = e.Message; }
                s.Check(redraws == 2 && why == "made up" && ClassColours.Index("Physics") == 0, "also when the last one fails");
                s.Check(looks.Apply("colour:Physics", "\"Green\"") && redraws == 3, "and one by itself at once");
            }
            finally { ClassColours.Changed -= Redrawn; }
            await AccountPage(s, SignedIn(AccountPhase.Working));
        }),
        new("account-reset", async s =>
        {
            await AccountPage(s, SignedIn(AccountPhase.Working));
            Scroll(s, "Reset");
            Restart.Instead = () => { };
            await s.Press("Factory reset…");
            s.Check(s.Says("This PC is signed out of your Lectern account") && s.Says("Settings can show the key now."), "the account too");
            await s.Press("Reset");
            s.Check(s.Fakes.Account.Done.Contains("forget"), "forgotten");
            await s.Press("Factory reset…");
        }),
    ];

    private static AccountView SignedIn(AccountPhase phase, string why = "", int count = 0, int waiting = 0) => new(new AccountStatus(phase)
    {
        Email = "a@example.com", Why = why, Count = count, Waiting = waiting, Checked = new DateTimeOffset(Clock.Now.AddMinutes(-3)),
        BytesUsed = 12_000_000, BytesAllowed = 1_000_000_000,
    });

    private static async Task AccountPage(Stage s, AccountView view)
    {
        s.Fakes.Account.Show(view);
        await ToSettings(s);
        Scroll(s, "Lectern account");
        await Stage.Settle();
    }

    private static async Task ToCode(Stage s)
    {
        await AccountPage(s, new(new AccountStatus(AccountPhase.None)));
        await s.Press("Create an account or sign in");
        Box(s, "Email address").Text = "a@example.com";
        await s.Press("Send code");
    }

    private static async Task ToNewKey(Stage s)
    {
        s.Fakes.Account.Next = AccountNext.NewKey;
        await ToCode(s);
        Box(s, "Six-digit code").Text = FakeAccount.Code;
        await s.Press("Continue");
    }

    private static async Task ToDeleteCode(Stage s)
    {
        await AccountPage(s, SignedIn(AccountPhase.Working));
        await s.Press("Delete account");
        s.Check(s.Says("use Export everything first"), "the copy is offered");
        await s.Press("Send code");
    }

    private static List<MenuItem> MenuOfALecture(Stage s) => [.. LectureMenu.Items(s.Window, s.Fakes.Library.Lectures[0], () => { }).OfType<MenuItem>()];
}
