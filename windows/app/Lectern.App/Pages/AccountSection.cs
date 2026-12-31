// Settings, Lectern account: the steps to sign in, to save and to enter the recovery key, to leave. The Mac's AccountCard in
// app/account_page.swift, with its sentences. Without a server nothing of it shows.
using System.IO;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using Lectern.App.Main;
using Lectern.App.Parts;
using Lectern.Core;
using Microsoft.Win32;

namespace Lectern.App.Pages;

public sealed class AccountSection : StackPanel
{
    // Windows' dialogs and the clipboard, unless a test stands in.
    public static Action<string>? CopyInstead { get; set; }
    public static Func<string, string?>? SaveInstead { get; set; }
    public static Action<string>? PrintInstead { get; set; }
    public static Func<string?>? FolderInstead { get; set; }
    /// <summary>Which group of the key is asked for, of so many.</summary>
    public static Func<int, int>? GroupInstead { get; set; }

    private const double NewCodeAfter = 60;

    private abstract record Step;
    private sealed record Overview : Step;
    private sealed record Email : Step;
    private sealed record Code(bool Delete) : Step;
    private sealed record Fresh(AccountKey Key, bool Reset) : Step;
    private sealed record Confirm(AccountKey Key, bool Reset, int Group) : Step;
    private sealed record Enter : Step;
    private sealed record Lost : Step;
    private sealed record Saved(string Text) : Step;

    private readonly IShell shell;
    private readonly IAccount account;
    private Step step = new Overview();
    private int steps, left;
    // What runs, in words. Nothing can be pressed meanwhile.
    private string working = "", problem = "", said = "", email = "", shown = "";
    private DateTime codeSent = DateTime.MinValue;

    // What is typed stays while the section is drawn again.
    private readonly TextBox emailField = new TextBox().Named("Email address");
    private readonly TextBox codeField = new TextBox { FontFamily = new("Consolas") }.Named("Six-digit code");
    private readonly TextBox keyField = new TextBox { FontFamily = new("Consolas"), TextWrapping = TextWrapping.Wrap }.Named("Recovery key");
    private readonly TextBox pieceField = new TextBox { FontFamily = new("Consolas") }.Named("Part of the recovery key");
    private Button? goOn, resend;
    private TextBlock? resendNote, keyNote, wrong;
    private readonly DispatcherTimer second = new() { Interval = TimeSpan.FromSeconds(1) };

    public AccountSection(IShell shell, IAccount account)
    {
        (this.shell, this.account) = (shell, account);
        foreach (var field in Fields)
        {
            field.TextChanged += (_, _) => Typing();
            field.KeyDown += (_, e) => { if (e.Key == Key.Enter) { e.Handled = true; Proceed(); } };
        }
        // A field of one line would keep only the first line of a key that was copied over two.
        DataObject.AddPastingHandler(keyField, (_, e) =>
        {
            if (e.DataObject.GetData(DataFormats.UnicodeText) is string text && text.AsSpan().IndexOfAny('\r', '\n') >= 0)
                e.DataObject = new DataObject(DataFormats.UnicodeText, text.ReplaceLineEndings(" ").Trim());
        });
        second.Tick += (_, _) => Tick();
        this.Live(a => account.Changed += a, a => account.Changed -= a, Fill);
        Unloaded += (_, _) => { second.Stop(); Leave(); };
        IsVisibleChanged += (_, _) => { if (!IsVisible) Leave(); };
        Fill();
    }

    private TextBox[] Fields => [emailField, codeField, keyField, pieceField];

    /// <summary>The key is not left on a page that nobody looks at. One that is new and not confirmed yet stays, so that nobody loses it.</summary>
    private void Leave()
    {
        left++;
        if (step is Saved) Go(new Overview());
    }

    // MARK: drawing

    /// <summary>Draws the section when it would say something else than it does. A field that someone types in is left alone.</summary>
    private void Fill()
    {
        var view = account.View;
        if (!view.Shown)
        {
            (step, shown) = (new Overview(), "");
            Children.Clear();
            Visibility = Visibility.Collapsed;
            return;
        }
        Visibility = Visibility.Visible;
        if (Drawn() == shown) { Tick(); return; }
        shown = Drawn();
        var focus = Fields.FirstOrDefault(f => f.IsKeyboardFocused);
        foreach (var field in Fields) (field.Parent as Panel)?.Children.Remove(field);
        Children.Clear();
        (goOn, resend, resendNote, keyNote, wrong) = (null, null, null, null, null);
        switch (step)
        {
            case Overview: DrawOverview(view); break;
            case Email: AskEmail(); break;
            case Code code: AskCode(code.Delete); break;
            case Fresh fresh: ShowNew(fresh.Key.RecoveryText); break;
            case Confirm confirm: AskPiece(confirm.Group); break;
            case Enter: AskKey(); break;
            case Lost: ExplainLoss(); break;
            case Saved saved: ShowSaved(saved.Text); break;
        }
        Typed();
        Tick();
        if (focus?.Parent is not null) FocusSoon(focus);
    }

    // Only the overview says how things stand, so nothing else is drawn again for what happens in the background.
    private string Drawn() => $"{steps}|{working}|{problem}|{said}" + (step is Overview ? $"|{account.View}|{Ago(account.View.Status.Checked)}" : "");

    private void FocusSoon(UIElement field) => Dispatcher.BeginInvoke(DispatcherPriority.Input, () => { if (field.IsVisible) field.Focus(); });

    private void Title(string text) => Children.Add(Ui.Text(text, "SectionTitle"));

    private TextBlock? Foot(string text, bool warns = false)
    {
        if (text == "") return null;
        var words = Ui.Text(text, "Quiet", warns ? "SystemFillColorCriticalBrush" : null).With(new(0, 8, 0, 0));
        AutomationProperties.SetLiveSetting(words, warns ? AutomationLiveSetting.Assertive : AutomationLiveSetting.Polite);
        Children.Add(words);
        return words;
    }

    private Button Press(string text, Action click, string? says = null, string? style = null)
    {
        var button = Ui.Button(text, click, style);
        button.IsEnabled = working == "";
        if (says is not null) button.Named(says);
        return button;
    }

    private static Row Line(string icon, string title, string? about = null, object? control = null, string? brush = null)
    {
        var row = new Row(icon, title, about, control);
        if (brush is not null) row.SetResourceReference(Row.IconBrushProperty, brush);
        return row;
    }

    private static TextBlock Value(string text) => Ui.Text(text, "Quiet");

    // MARK: how things stand

    private void DrawOverview(AccountView view)
    {
        var s = view.Status;
        Title("Lectern account");
        if (!view.SignedIn)
        {
            Children.Add(Ui.Card(
                Line("\uE77B", "Create an account or sign in", "Your transcripts, classes, marks and word lists are then the same on each of your computers. The audio stays on the computer that has it.",
                    Press("Continue…", BeginSignIn, "Create an account or sign in")),
                Line(Icons.Lock, "Only you can read it", "Everything is encrypted on this PC before it is sent, with a key that the server never gets.")));
            // Windows can keep a sign-in that was to go: then this is where it is said.
            if (working != "") Foot(working);
            else if (problem != "") Foot(problem, true);
            else Foot(view.Note != "" ? view.Note : "You don't need an account. Until you make one, Lectern sends nothing to its server.");
            return;
        }
        List<UIElement> rows = [Line("\uE77B", s.Email, "Signed in on this PC.", Press("Sign out…", () => _ = SignOut())), Standing(view)];
        if (s.Waiting > 0) rows.Add(Line(Icons.Inbox, "Waiting", "Not on the server yet.", Value(AccountText.Count(s.Waiting, "change"))));
        if (view.Missing > 0 && s.Phase != AccountPhase.NeedsKey)
        {
            var one = view.Missing == 1;
            rows.Add(Line(Icons.Import, "Removed on this PC",
                $"{AccountText.Count(view.Missing, "thing")} of your account {(one ? "isn't" : "aren't")} on this PC any more, and still on the server. {(one ? "It stays" : "They stay")} away until you bring {(one ? "it" : "them")} back.",
                Press("Bring back", () => Quick(account.BringBackAsync))));
        }
        if (s.Note != "") rows.Add(Line(Icons.Info, "What happened", s.Note, Press("OK", () => Quick(account.ReadNoteAsync), "OK, I read what happened")));
        if (s.BytesAllowed > 0) rows.Add(Line("\uEDA2", "Space used", null, Value($"{Format.Bytes(s.BytesUsed)} of {Format.Bytes(s.BytesAllowed)}")));
        Children.Add(Ui.Card([.. rows]));
        if (working != "") Foot(working);
        else if (problem != "") Foot(problem, true);
        else Foot(string.Join(" ", new[] { said, view.Note }.Where(t => t != "")));

        var hasKey = s.Phase != AccountPhase.NeedsKey && !view.MustSignIn;
        if (hasKey)
        {
            Title("Recovery key");
            Children.Add(Ui.Card(Line("\uE8D7", "Show recovery key", "Another computer asks for it. If you lost it, this PC can show it again, so save it now.",
                Press("Show…", ShowKey, "Show recovery key"))));
        }
        List<UIElement> data = [];
        if (hasKey && !view.DeletionAsked)
            data.Add(Line(Icons.Export, "Export everything", "All that the server has, in Lectern's usual files, in a folder that you pick.", Press("Export…", Export, "Export everything")));
        data.Add(Line(Icons.Delete, "Delete account", $"Removes the account and all that is on the server. {AccountText.LecturesStay}",
            Press("Delete…", () => _ = DeleteAccount(), "Delete account")));
        Title("Your data");
        Children.Add(Ui.Card([.. data]));
    }

    private static string? Ago(DateTimeOffset? at)
    {
        if (at is not { } then) return null;
        var m = (int)(Clock.Now - then.LocalDateTime).TotalMinutes;
        return m < 1 ? "just now" : m < 60 ? $"{m} min ago" : m < 48 * 60 ? $"{m / 60} h ago" : $"{m / 1440} days ago";
    }

    private Row Standing(AccountView view)
    {
        var s = view.Status;
        var last = Ago(s.Checked) is { } ago ? $"Last synced {ago}." : null;
        string With(string text) => string.Join(" ", new[] { text, last }.Where(t => !string.IsNullOrEmpty(t)));
        const string caution = "SystemFillColorCautionBrush", good = "SystemFillColorSuccessBrush";
        Button Now() => Press("Sync now", SyncNow);
        if (view.DeletionAsked)
        {
            var text = s.Phase == AccountPhase.Paused ? s.Why : "Lectern couldn't confirm that your account is deleted. Nothing is synced until this is settled.";
            return Line(Icons.Warning, "Not confirmed", text, Press("Keep account", KeepAccount), caution);
        }
        switch (s.Phase)
        {
            case AccountPhase.NeedsKey when view.IsNew:
                return Line("\uE8D7", "Your account isn't finished", "It still needs its recovery key. Nothing is synced until then.",
                    Press("Continue…", MakeKey, "Make the recovery key"), caution);
            case AccountPhase.NeedsKey:
                return Line("\uE8D7", "This PC needs your recovery key", "It opens what your other computer has put on the server. Nothing is synced until then.",
                    Press("Enter key…", EnterKey, "Enter recovery key"), caution);
            case AccountPhase.AsksToUpload:
                var n = s.Count;
                var upload = Press(n == 0 ? "Sync" : "Upload", () => Quick(() => account.AnswerUploadAsync(true)), style: "AccentButtonStyle");
                object answers = view.Declined ? upload : Ui.Across(8, Press("Not now", () => Quick(() => account.AnswerUploadAsync(false))), upload);
                return n == 0
                    ? Line(Icons.Question, "Sync this PC?", "This account has every lecture of this PC. New lectures, word lists and a few settings go to it from now on, encrypted first. Nothing is uploaded until you say yes.", answers)
                    : Line(Icons.Up, $"Upload {AccountText.Count(n, "lecture")}?",
                        $"This account hasn't had {(n == 1 ? "it" : "them")} yet. {(n == 1 ? "It is" : "They are")} encrypted first. Word lists and a few settings go too. Nothing is uploaded until you say yes.", answers);
            case AccountPhase.Syncing:
                var busy = Now();
                busy.IsEnabled = false;
                return Line(Icons.Activity, "Syncing", With("You can go on working."), busy);
            case AccountPhase.Working when view.WaitsForRecording:
                return Line(Icons.Pause, "Waiting for the recording", With("Lectern syncs again when it is saved."));
            case AccountPhase.Working:
                return Line(Icons.Done, s.Waiting == 0 ? "Up to date" : "Signed in", last ?? "Not synced yet.", Now(), good);
            case AccountPhase.Paused:
                return Line(Icons.Warning, "Syncing has stopped", With(s.Why), view.MustSignIn ? Press("Sign in…", BeginSignIn, "Sign in again") : Now(), caution);
            default:
                return Line(Icons.Warning, "Can't sync just now", With(s.Why), Now(), caution);
        }
    }

    // MARK: the steps

    /// <summary>A step: what it is, a card with its field, and the way back and on.</summary>
    private void Ask(string name, string about, TextBox? field, UIElement[]? extra = null, string? next = null, bool danger = false, string back = "Cancel")
    {
        Title(name);
        var inside = new StackPanel();
        inside.Children.Add(Ui.Text(about));
        if (field is not null)
        {
            field.IsReadOnly = working != "";
            field.Margin = new(0, 12, 0, 0);
            inside.Children.Add(field);
        }
        foreach (var part in extra ?? [])
        {
            if (part is FrameworkElement e) e.Margin = new(0, 12, 0, 0);
            inside.Children.Add(part);
        }
        var card = new Border { Child = inside };
        card.SetResourceReference(StyleProperty, "Card");
        Children.Add(card);
        if (working != "") Foot(working);
        else wrong = Foot(problem, true);
        // On a line of their own, and on two if a small window asks for it.
        var buttons = new WrapPanel { HorizontalAlignment = HorizontalAlignment.Right };
        buttons.Children.Add(Press(back, GoBack).With(new(8, 8, 0, 0)));
        if (next is not null)
        {
            goOn = Press(next, Proceed, style: danger ? "RecordButton" : "AccentButtonStyle");
            buttons.Children.Add(goOn.With(new(8, 8, 0, 0)));
        }
        Children.Add(buttons);
    }

    /// <summary>A note that wraps, and a button at its right.</summary>
    private static DockPanel Beside(TextBlock note, Button button)
    {
        var line = new DockPanel();
        DockPanel.SetDock(button, Dock.Right);
        button.Margin = new(12, 0, 0, 0);
        note.VerticalAlignment = VerticalAlignment.Center;
        line.Children.Add(button);
        line.Children.Add(note);
        return line;
    }

    private void AskEmail() => Ask("Your email address", "Lectern sends a six-digit code there. That is all you need to make an account, and to sign in later. There is no password.",
        emailField, next: "Send code");

    private void AskCode(bool delete)
    {
        var what = delete ? $"Enter it to delete your account for good. {AccountText.LecturesStay}" : "Type or paste it here.";
        resendNote = Ui.Text("", "Quiet");
        resend = Press("Send a new code", () => Send(delete));
        Ask(delete ? "Delete your account" : "Enter the code", $"A six-digit code is on its way to {(delete ? account.View.Status.Email : email)}. {what}",
            codeField, [Beside(resendNote, resend)], delete ? "Delete account" : "Continue", delete);
    }

    private StackPanel KeyBox(string text)
    {
        var key = new TextBox
        {
            Text = text, IsReadOnly = true, TextWrapping = TextWrapping.Wrap, FontFamily = new("Consolas"), FontSize = 16, FontWeight = FontWeights.Medium,
        }.Named("Recovery key");
        var ways = new WrapPanel();
        foreach (var button in new[] { Press("Copy", () => CopyKey(text), "Copy recovery key"), Press("Save…", () => SaveKey(text), "Save recovery key to a file"),
            Press("Print…", () => PrintKey(text), "Print recovery key") })
            ways.Children.Add(button.With(new(0, 8, 8, 0)));
        return new StackPanel { Children = { key, ways } };
    }

    private void ShowNew(string key) => Ask("Save your recovery key", $"{AccountText.Plainly} Save it now, somewhere other than this PC. Another computer asks for it when you sign in there.",
        null, [KeyBox(key), Ui.Text(said == "" ? "The next step asks for a part of it." : said, "Quiet")], "I saved it");

    private static readonly string[] Ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth", "sixteenth"];

    private static string NameOfGroup(int n) => n >= 0 && n < Ordinals.Length ? $"{Ordinals[n]} group" : $"group number {n + 1}";

    private void AskPiece(int group) =>
        Ask("Check your copy", $"Look at the copy that you saved and type the {NameOfGroup(group)} of the key.", pieceField, next: "Continue", back: "Show key again");

    private void AskKey()
    {
        keyNote = Ui.Text("", "Quiet");
        Ask("Enter your recovery key", "You saved it when you made the account. A computer that is signed in can show it: Settings → Account → Show recovery key.",
            keyField, [Beside(keyNote, Press("I lost my key…", () => Go(new Lost())))], "Continue");
    }

    private void ExplainLoss() => Ask("If you lost your key",
        "Do you still have a computer that is signed in? Then nothing is lost: open Settings → Account → Show recovery key there.\n\n"
        + $"If not, nobody can read what is on the server any more. You can start again with a new key. That deletes everything on the server. {AccountText.LecturesStay} Lectern then asks whether to upload them. Your other computers need the new key.",
        null, next: "Start again with a new key", danger: true);

    private void ShowSaved(string key) => Ask("Your recovery key", AccountText.Plainly, null,
        said == "" ? [KeyBox(key)] : [KeyBox(key), Ui.Text(said, "Quiet")], back: "Done");

    // MARK: moving on

    private void Go(Step next)
    {
        (step, problem, said) = (next, "", "");
        steps++;
        switch (next)
        {
            case Code: codeField.Text = ""; break;
            case Confirm: pieceField.Text = ""; break;
            case Overview: codeField.Text = keyField.Text = pieceField.Text = ""; break;
        }
        Fill();
        if (!IsVisible) return;
        if (Field is { } field) FocusSoon(field);
        // A step is shorter than the overview, and must not end up out of sight.
        _ = Dispatcher.BeginInvoke(DispatcherPriority.Loaded, () => BringIntoView());
    }

    private TextBox? Field => step switch { Email => emailField, Code => codeField, Confirm => pieceField, Enter => keyField, _ => null };

    private void Fail(string text)
    {
        problem = text;
        Fill();
        if (IsVisible && Field is { } field) FocusSoon(field);
        _ = Dispatcher.BeginInvoke(DispatcherPriority.Loaded, () =>
        {
            if (wrong is not null) UIElementAutomationPeer.CreatePeerForElement(wrong)?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
        });
    }

    /// <summary>Something that takes a moment. What goes wrong is said on the page.</summary>
    private async void Run(string words, Func<Task> work)
    {
        if (working != "") return;
        (working, problem, said) = (words, "", "");
        Fill();
        try
        {
            await work();
            working = "";
            Fill();
        }
        catch (Exception e)
        {
            working = "";
            Fail(AccountText.Problem(e));
        }
    }

    private void Quick(Func<Task<bool>> work) => Run("One moment.", async () => { if (!await work()) problem = "That didn't work just now. Try again in a moment."; });

    private void BeginSignIn()
    {
        if (emailField.Text == "") emailField.Text = account.View.Status.Email;
        Go(new Email());
    }

    private void MakeKey() => Go(new Fresh(account.NewKey(), false));
    private void EnterKey() { keyField.Text = ""; Go(new Enter()); }

    private void SyncNow()
    {
        (said, problem) = ("", "");
        account.Look(true);
        Fill();
    }

    private void KeepAccount()
    {
        problem = "";
        account.KeepAccount();
        Fill();
    }

    private void GoBack()
    {
        if (working != "") return;
        Go(step switch { Confirm c => new Fresh(c.Key, c.Reset), Lost => new Enter(), _ => new Overview() });
    }

    private static string Digits(string text) => string.Concat(text.Where(char.IsDigit).Select(c => (int)char.GetNumericValue(c)));
    private static string[] Groups(string key) => [.. Regex.Split(key, @"[^\p{L}\p{N}]+").Where(g => g != "")];

    private async void Proceed()
    {
        if (working != "") return;
        switch (step)
        {
            case Email:
                var typed = emailField.Text.Trim();
                if (!Regex.IsMatch(typed, @"^[^@\s]+@[^@\s]+\.[^@\s]+$")) { Fail("That isn't a whole email address yet."); return; }
                email = typed;
                Send(false);
                break;
            case Code code:
                var digits = Digits(codeField.Text);
                if (digits.Length != 6) { Fail("The code has six digits."); return; }
                if (code.Delete) FinishDeleting(digits);
                else Run("Checking the code.", async () =>
                {
                    var next = await account.SignInAsync(email, digits);
                    working = "";
                    Follow(next);
                });
                break;
            case Fresh fresh:
                var count = Groups(fresh.Key.RecoveryText).Length;
                Go(new Confirm(fresh.Key, fresh.Reset, GroupInstead?.Invoke(count) ?? Random.Shared.Next(count)));
                break;
            case Confirm confirm:
                if (string.Concat(Groups(pieceField.Text)).ToUpperInvariant() != Groups(confirm.Key.RecoveryText)[confirm.Group].ToUpperInvariant())
                {
                    Fail("That isn't the same as in the key. Check your copy, or show the key again.");
                    return;
                }
                Run(confirm.Reset ? "Starting again with the new key." : "Making your account.", async () =>
                {
                    var next = await account.UseNewKeyAsync(confirm.Key, confirm.Reset);
                    working = "";
                    Follow(next);
                    if (next == AccountNext.EnterKey)
                    {
                        problem = "Another computer has set up this account in the meantime. Enter the key that you saved there. The one you just saved is of no use.";
                        Fill();
                    }
                });
                break;
            case Enter:
                AccountKey key;
                try { key = AccountKey.FromRecovery(keyField.Text); }
                catch (AccountKeyMistake) { Fail("The key isn't complete, or it has a typing mistake."); return; }
                Run("Checking the key.", async () =>
                {
                    var fits = await account.UseRecoveryKeyAsync(key);
                    working = "";
                    if (fits) Go(new Overview());
                    else Fail("That is the key of another account, or an old one. Enter the newest key of this account.");
                });
                break;
            case Lost:
                if (!await shell.Ask("Delete everything on the server?", $"This happens once you have saved the new key. {AccountText.LecturesStay}", "Make a new key", danger: true)) return;
                if (step is Lost) Go(new Fresh(account.NewKey(), true));
                break;
        }
    }

    private void Follow(AccountNext next)
    {
        switch (next)
        {
            case AccountNext.NewKey: MakeKey(); break;
            case AccountNext.EnterKey: EnterKey(); break;
            default: Go(new Overview()); break;
        }
    }

    private void Send(bool delete)
    {
        var to = delete ? account.View.Status.Email : email;
        Run("Sending the code.", async () =>
        {
            await account.AskForCodeAsync(to);
            codeSent = Clock.Now;
            working = "";
            Go(new Code(delete));
        });
    }

    // MARK: while someone types

    private void Typing()
    {
        if (problem != "")
        {
            // The field keeps the keyboard and the place in its text: only the sentence goes.
            problem = "";
            if (wrong is not null) wrong.Visibility = Visibility.Collapsed;
            shown = Drawn();
        }
        Typed();
    }

    private void Typed()
    {
        if (goOn is null) return;
        var free = working == "";
        switch (step)
        {
            case Email: goOn.IsEnabled = free && emailField.Text.Contains('@'); break;
            case Code: goOn.IsEnabled = free && Digits(codeField.Text).Length == 6; break;
            case Confirm: goOn.IsEnabled = free && pieceField.Text != ""; break;
            case Enter:
                var (says, mistake, whole) = ("Capital or small letters are the same.", false, false);
                try
                {
                    AccountKey.FromRecovery(keyField.Text);
                    (says, whole) = ("The key is complete.", true);
                }
                catch (AccountKeyMistake m) when (m.Fault == AccountKeyFault.Length)
                {
                    if (m.Number > AccountKey.RecoveryLength) (says, mistake) = ("That is too long for a recovery key.", true);
                    else if (m.Number > 0) says = $"{AccountText.Count(AccountKey.RecoveryLength - m.Number, "sign")} to go.";
                }
                catch (AccountKeyMistake m) when (m.Fault == AccountKeyFault.Character) { (says, mistake) = ($"There is a typing mistake in the {NameOfGroup(m.Number - 1)}.", true); }
                catch (AccountKeyMistake) { (says, mistake) = ("There is a typing mistake in the key.", true); }
                if (keyNote is not null)
                {
                    keyNote.Text = says;
                    keyNote.SetResourceReference(TextBlock.ForegroundProperty, mistake ? "SystemFillColorCriticalBrush" : "TextFillColorSecondaryBrush");
                }
                goOn.IsEnabled = free && whole;
                break;
        }
    }

    /// <summary>Counts down to the moment a new code can be asked for.</summary>
    private void Tick()
    {
        if (step is not Code || resend is null || resendNote is null) { second.Stop(); return; }
        var wait = (int)Math.Ceiling(NewCodeAfter - (Clock.Now - codeSent).TotalSeconds);
        resend.IsEnabled = wait <= 0 && working == "";
        resendNote.Text = wait > 0 ? $"No email? Look in the spam folder. You can ask for a new code in {wait} s." : "No email? Look in the spam folder, or ask for a new code.";
        second.Start();
    }

    // MARK: the key

    private string Paper(string key) => $"Lectern recovery key\n\n{key}\n\nAccount: {account.View.Status.Email}\n\n{AccountText.Plainly}\nKeep this somewhere other than your PC.\n";

    private void Tell(string text) { said = text; Fill(); }

    private void CopyKey(string key)
    {
        try
        {
            (CopyInstead ?? CopyAway)(key);
            Tell("Copied. Paste it into a password manager, for example.");
        }
        catch (System.Runtime.InteropServices.COMException) { shell.Say("Another program is using the clipboard. Try again.", Tone.Warning); }
    }

    private static DispatcherTimer? forget;

    /// <summary>Not into the clipboard's history (Win+V), not to other devices, and gone after five minutes.</summary>
    private static void CopyAway(string key)
    {
        var data = new DataObject();
        data.SetData(DataFormats.UnicodeText, key);
        foreach (var format in new[] { "ExcludeClipboardContentFromMonitorProcessing", "CanIncludeInClipboardHistory", "CanUploadToCloudClipboard" })
            data.SetData(format, new MemoryStream(BitConverter.GetBytes(0)));
        Clipboard.SetDataObject(data, true);
        forget?.Stop();
        forget = new() { Interval = TimeSpan.FromMinutes(5) };
        forget.Tick += (_, _) =>
        {
            forget!.Stop();
            try { if (Clipboard.ContainsText() && Clipboard.GetText() == key) Clipboard.Clear(); }
            catch (System.Runtime.InteropServices.COMException) { forget.Start(); }   // another program has it open: a little later
        };
        forget.Start();
    }

    private void SaveKey(string key)
    {
        var file = SaveInstead is { } instead ? instead("Lectern recovery key.txt") : Choose("Lectern recovery key.txt");
        if (file is null) return;
        try
        {
            Files.WriteWhole(file, Paper(key));
            Tell($"Saved as {Path.GetFileName(file)}.");
        }
        catch (Exception e) when (Files.IsBusy(e)) { Tell($"It could not be saved there: {e.Message}"); }
    }

    private static string? Choose(string name)
    {
        var dialog = new SaveFileDialog { FileName = name, DefaultExt = ".txt", Filter = "Text file (*.txt)|*.txt" };
        return dialog.ShowDialog() == true ? dialog.FileName : null;
    }

    private void PrintKey(string key)
    {
        try { (PrintInstead ?? Print)(Paper(key)); }
        catch (Exception e) { Tell($"It could not be printed: {e.Message}"); }
    }

    private static void Print(string paper)
    {
        var dialog = new PrintDialog();
        if (dialog.ShowDialog() != true) return;
        var page = new FlowDocument(new Paragraph(new Run(paper)))
        {
            FontFamily = new("Segoe UI"), FontSize = 14, Foreground = Brushes.Black, Background = Brushes.White, PagePadding = new(72),
            PageWidth = dialog.PrintableAreaWidth, PageHeight = dialog.PrintableAreaHeight, ColumnWidth = dialog.PrintableAreaWidth,
        };
        dialog.PrintDocument(((IDocumentPaginatorSource)page).DocumentPaginator, "Lectern recovery key");
    }

    private void ShowKey()
    {
        var before = left;
        Run("Waiting for Windows Hello.", async () =>
        {
            var window = Window.GetWindow(this);
            var key = await account.RecoveryKeyAsync(window is null ? 0 : new WindowInteropHelper(window).Handle);
            // Not onto a page that was left in the meantime.
            if (key is null || left != before) return;
            working = "";
            Go(new Saved(key));
        });
    }

    // MARK: leaving

    private async Task SignOut()
    {
        var waiting = account.View.Status.Waiting;
        var text = string.Join(" ", new[]
        {
            AccountText.LecturesStay + " They are no longer synced, and this PC forgets the key.",
            waiting > 0 ? $"{AccountText.Count(waiting, "change")} of this PC {(waiting == 1 ? "is" : "are")} not on the server yet." : null,
            AccountText.IfLast,
        }.OfType<string>());
        if (await shell.Ask("Sign out on this PC?", text, "Sign out", danger: true)) Run("Signing out.", account.SignOutAsync);
    }

    private void Export()
    {
        var folder = FolderInstead is { } instead ? instead() : shell.PickFolder("Where should the export go?");
        if (folder is null) return;
        Run("Exporting. This can take a few minutes.", async () =>
        {
            var done = await account.ExportAsync(folder);
            said = $"Exported {AccountText.Count(done.Lectures, "lecture")} into {Path.GetFileName(done.Folder)}.";
            if (done.Unreadable > 0)
                problem = $"{said} {AccountText.Count(done.Unreadable, "thing")} on the server could not be opened with your key and {(done.Unreadable == 1 ? "is" : "are")} missing there.";
        });
    }

    private async Task DeleteAccount()
    {
        var view = account.View;
        var canExport = view.Status.Phase != AccountPhase.NeedsKey && !view.MustSignIn && !view.DeletionAsked;
        var text = $"Everything on the server is deleted at once, for all your computers. {AccountText.LecturesStay} {AccountText.Backups} Lectern sends you a code first, to be sure that it is you."
            + (canExport ? "\n\nTo keep a copy of what is on the server, press Cancel and use Export everything first. It is just above." : "");
        if (await shell.Ask("Delete your Lectern account?", text, "Send code", danger: true)) Send(true);
    }

    private void FinishDeleting(string code) => Run("Deleting your account.", async () =>
    {
        try { await account.DeleteAccountAsync(code); }
        catch (Exception e) when (account.View.DeletionAsked)   // else the code was wrong: nothing has happened
        {
            working = "";
            Go(new Overview());
            Fail(e is AccountException { Problem: AccountProblem.SignedOut }
                ? "The server no longer knows this sign-in. The account may be deleted already. To be sure, sign out and sign in again: if Lectern then offers you a new recovery key, the old account is gone."
                : AccountText.Problem(e));
            return;
        }
        working = "";
        Go(new Overview());
    });

    // MARK: a lecture

    /// <summary>From a lecture's menu. `close` lets go of its recording first, as before Delete.</summary>
    public static async Task DeleteEverywhere(IShell shell, IAccount account, Lecture lecture, Action close)
    {
        if (!await shell.Ask($"Delete “{lecture.Title}” everywhere?",
            "It goes to the Recycle Bin on this PC now, and on your other computers the next time they sync. It is also deleted from the server. If you changed it on another computer in the meantime, it stays there and comes back.",
            "Delete everywhere", danger: true)) return;
        close();
        try
        {
            if (await account.DeleteEverywhereAsync(lecture)) shell.Say("Moved to the Recycle Bin.", Tone.Good);
            else shell.Say("Lectern is working on it just now. Try again in a few minutes.", Tone.Warning);
        }
        catch (Exception e)
        {
            Log.Write($"window: {lecture.JsonPath}: {e}");
            shell.Say(AccountText.Problem(e), Tone.Bad);
        }
    }
}
