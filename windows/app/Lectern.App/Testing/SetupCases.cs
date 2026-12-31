using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using Lectern.App.Fakes;
using Lectern.App.Pages;
using Lectern.App.Main;
using Lectern.Core;

namespace Lectern.App;

public static partial class UiTest
{
    private static readonly UiCase[] SetupCases =
    [
        new("setup-welcome", async s =>
        {
            await FirstRun(s);
            s.Check(s.Says("Step 1 of 5"), "the first of five steps");
            s.Check(!s.All<NavigationPane>().Single().IsVisible, "the page underneath is hidden");
            Escape(s);
            await Stage.Settle();
            s.Check(s.All<SetupPage>().Any(), "Esc does not close the first setup");
        }),
        new("setup-folder", async s => { await FirstRun(s); await ToStep(s, 2); }),
        new("setup-folder-problem", async s =>
        {
            await FirstRun(s, folder: @"Q:\Lectern");
            await s.Press("Continue");
            await Wait(s, () => s.Says("can't find the disk"), "a disk that is not there is named");
            s.Check(!s.All<Button>().Single(b => Stage.NameOf(b) == "Continue").IsEnabled, "no way on with this folder");
        }),
        new("setup-models", async s =>
        {
            await FirstRun(s);
            await ToStep(s, 3);
            s.Check(Radio(s, "Cohere Transcribe 2.0").IsChecked == true, "the recommended model is chosen");
            s.Check(!Radio(s, "Qwen3-ASR").IsEnabled, "a model that does not fit can't be chosen");
            s.Check(s.Says("5.3 GB"), "the download of the choice in total");
            s.Check(s.Says("Wake this PC at 1:30 am"), "the wake is offered");
            Radio(s, "Draft only").IsChecked = true;
            await Stage.Settle();
            s.Check(!s.Says("Wake this PC at 1:30 am") && s.Says("528 MB"), "draft only: no wake, a smaller download");
            Radio(s, "Cohere Transcribe 2.0").IsChecked = true;
        }),
        new("setup-models-no-gpu", async s =>
        {
            await FirstRun(s, gpu: false);
            await ToStep(s, 3);
            s.Check(Radio(s, "Draft only").IsChecked == true, "draft only without a graphics card");
            s.Check(!Radio(s, "Cohere Transcribe 2.0").IsEnabled, "the accurate model is off");
            s.Check(!s.Says("Wake this PC"), "nothing to wake for");
        }),
        new("setup-microphone", async s => { await FirstRun(s); await ToStep(s, 4); }),
        new("setup-microphone-denied", async s =>
        {
            MicrophoneAccess.Pretend = Microphone.Denied;
            try
            {
                await FirstRun(s);
                await ToStep(s, 4);
                s.Check(s.Says("doesn't let Lectern use the microphone"), "the microphone is off");
                s.Check(s.All<Button>().Any(b => b.IsVisible && Stage.NameOf(b) == "Open Windows Settings"), "a way to allow it");
            }
            finally { MicrophoneAccess.Pretend = Microphone.Allowed; }
        }),
        new("setup-save-failed", async s =>
        {
            await FirstRun(s);
            await ToStep(s, 5);
            s.Fakes.Settings.Refuse = "There is not enough space on the disk.";
            await s.Press("Continue");
            s.Check(s.Says("not enough space") && s.Says("Step 5 of 5"), "it stays and says why");
            s.Check(!s.Fakes.Engine.Done.Contains("download"), "nothing downloads without a saved choice");
        }),
        new("setup-downloading", async s =>
        {
            await FirstRun(s);
            var before = s.Fakes.Settings.Saves;
            await ToStep(s, 5);
            s.Check(s.Fakes.Settings.Saves == before && !s.Fakes.Settings.Current.SetUp, "nothing is saved before the end");
            await s.Press("Continue");
            var saved = s.Fakes.Settings.Current;
            s.Check(s.Fakes.Settings.Saves == before + 1 && saved.SetUp, "one save at the end");
            s.Check(saved.DraftModel == "cohere-nano" && saved.AccurateModel == "cohere2" && SetupFolder.Same(saved.MeetingsFolder, SetupFolder.Usual), "with the choices in it");
            s.Check(s.Fakes.Engine.Done.Contains("download"), "the download starts");
            s.Fakes.Engine.Download = new(true, "Downloading Cohere Transcribe 2.0", 0.42, null);
            await Stage.Settle();
            s.Check(s.Says("42%") && s.Says("You can record now. Transcripts are written when this is done."), "the progress, and that it need not be waited for");
        }),
        new("setup-download-failed", async s =>
        {
            await FirstRun(s);
            await ToStep(s, 5);
            await s.Press("Continue");
            s.Fakes.Engine.Download = new(false, null, 0.3, "The connection was lost.");
            await Stage.Settle();
            var started = s.Fakes.Engine.Done.Count(d => d == "download");
            await s.Press("Try again");
            s.Check(s.Fakes.Engine.Done.Count(d => d == "download") == started + 1, "Try again starts it again");
            s.Check(s.All<Button>().Any(b => b.IsVisible && b.IsEnabled && Stage.NameOf(b) == "Open Lectern"), "Open Lectern also now");
        }),
        new("setup-open-while-downloading", async s =>
        {
            await FirstRun(s);
            await ToStep(s, 5);
            await s.Press("Continue");
            s.Fakes.Engine.Download = new(true, "Downloading Cohere Transcribe 2.0", 0.42, null);
            await Stage.Settle();
            await s.Press("Open Lectern");
            s.Check(!s.All<SetupPage>().Any() && s.All<NavigationPane>().Single().IsVisible, "Lectern opens while it downloads");
        }),
        new("setup-again", async s =>
        {
            s.Window.Go(PageKey.Settings);
            await Stage.Settle();
            var saves = s.Fakes.Settings.Saves;
            await s.Press("Set up again…");
            s.Check(s.Says("Step 1 of 5"), "the setup again");
            await s.Press("Not now");
            s.Check(!s.All<SetupPage>().Any(), "Not now closes it");
            await s.Press("Set up again…");
            Escape(s);
            await Stage.Settle();
            s.Check(!s.All<SetupPage>().Any() && s.Fakes.Settings.Saves == saves, "Esc closes it, nothing saved");
            await s.Press("Set up again…");
            await ToStep(s, 2);
            s.Check(s.Says(s.Fakes.Settings.Current.MeetingsFolder), "with the folder there is");
        }),

        new("settings", async s =>
        {
            s.Check(!new Settings().ClaudeSorts && !new Settings().ClaudeNotes, "nothing goes to Claude by itself");
            await ToSettings(s);
            s.Check(Switch(s, "Sort recordings with Claude").IsChecked == false && Switch(s, "Study notes from Claude").IsChecked == false, "both switches are off");
        }),
        new("settings-transcription", async s => { await ToSettings(s); Scroll(s, "Transcription"); }),
        new("settings-privacy", async s => { await ToSettings(s); Scroll(s, "Privacy"); }),
        new("settings-claude-ask", async s =>
        {
            await ToSettings(s);
            Scroll(s, "Privacy");
            Switch(s, "Sort recordings with Claude").IsChecked = true;
            await Stage.Settle();
            s.Check(s.Says("Turn on sorting with Claude?") && s.Says("about 1,000 words") && s.Says("forbid uploading"), "it asks, and says what is sent");
            s.Check(!s.Fakes.Settings.Current.ClaudeSorts && Switch(s, "Sort recordings with Claude").IsChecked == false, "off until the answer");
        }),
        new("settings-claude-answers", async s =>
        {
            await ToSettings(s);
            Scroll(s, "Privacy");
            foreach (var name in new[] { "Sort recordings with Claude", "Study notes from Claude" })
            {
                Switch(s, name).IsChecked = true;
                await Stage.Settle();
                await s.Press("Cancel");
                s.Check(Switch(s, name).IsChecked == false && !s.Fakes.Settings.Current.ClaudeSorts && !s.Fakes.Settings.Current.ClaudeNotes, $"Cancel keeps {name} off");
            }
            Switch(s, "Study notes from Claude").IsChecked = true;
            await Stage.Settle();
            await s.Press("Turn on");
            s.Check(s.Fakes.Settings.Current.ClaudeNotes && !s.Fakes.Settings.Current.ClaudeSorts && Switch(s, "Study notes from Claude").IsChecked == true, "Turn on turns one on");
            Switch(s, "Study notes from Claude").IsChecked = false;
            await Stage.Settle();
            s.Check(!s.Fakes.Settings.Current.ClaudeNotes, "off again without a question");
        }),
        new("settings-about", async s =>
        {
            await ToSettings(s);
            Scroll(s, "About");
            var (before, opened) = (Open.Instead, "");
            Open.Instead = x => opened = x;
            await s.Press("Show credits");
            Open.Instead = before;
            s.Check(opened.EndsWith(@"\licences\README.txt", StringComparison.Ordinal), "the credits of the speech models");
        }),
        new("settings-problems", async s =>
        {
            MicrophoneAccess.Pretend = Microphone.Denied;
            try
            {
                s.Fakes.Engine.ModelsReady = false;
                s.Fakes.Engine.Download = new(false, null, 0.3, "The connection was lost.");
                await ToSettings(s);
                s.Check(s.Says("The connection was lost") && s.All<Button>().Any(b => b.IsVisible && Stage.NameOf(b) == "Try again"), "why the download failed, and again");
            }
            finally { MicrophoneAccess.Pretend = Microphone.Allowed; }
        }),
        new("settings-download-failed", async s =>
        {
            s.Fakes.Engine.ModelsReady = false;
            s.Fakes.Engine.Download = new(false, null, 0.3, "The connection was lost.");
            await ToSettings(s);
            Scroll(s, "Transcription");
            var before = s.Fakes.Engine.Done.Count;
            await s.Press("Try again");
            s.Check(s.Fakes.Engine.Done.Count == before + 1, "Try again starts the download");
        }),
        new("settings-night-hours", async s =>
        {
            await ToSettings(s);
            s.All<ComboBox>().Single(b => Stage.NameOf(b) == "Night hours, from").SelectedIndex = 22;
            await Stage.Settle();
            s.Check(s.Fakes.Settings.Current is { NightStart: 22, NightEnd: 7 }, "a picked hour is saved");
            Scroll(s, "Transcription");
        }),
        new("settings-downloading", async s =>
        {
            s.Fakes.Settings.Set(x => x with { AccurateModel = "off", RecordShortcut = "Ctrl+Alt+R" });
            await ToSettings(s);
            s.Fakes.Engine.Download = new(true, "Downloading Cohere Nano", 0.42, null);
            await Stage.Settle();
            Scroll(s, "Transcription");
            s.Check(s.Says("42%") && s.Says("Nothing runs at night"), "progress, and no night hours with draft only");
        }),
        new("settings-shortcut", async s =>
        {
            s.Check(ShortcutField.Read(Key.R, ModifierKeys.Control | ModifierKeys.Alt) == "Ctrl+Alt+R", "Ctrl+Alt+R");
            s.Check(ShortcutField.Read(Key.D5, ModifierKeys.Windows | ModifierKeys.Shift) == "Shift+Win+5", "Shift+Win+5");
            s.Check(ShortcutField.Read(Key.F9, ModifierKeys.Alt) == "Alt+F9", "Alt+F9");
            s.Check(ShortcutField.Read(Key.R, ModifierKeys.None) is null && ShortcutField.Read(Key.R, ModifierKeys.Shift) is null, "no shortcut without Ctrl, Alt or Win");
            await ToSettings(s);
            var field = s.All<ShortcutField>().Single();
            field.RaiseEvent(new(System.Windows.Controls.Primitives.ButtonBase.ClickEvent));
            field.Offer(Key.R, ModifierKeys.Shift);
            await Stage.Settle();
            s.Check(s.Says("Add Ctrl, Alt or the Windows key") && s.Fakes.Settings.Current.RecordShortcut is null, "refused, with the reason");
            s.Fakes.Settings.ShortcutProblem = "Another app already uses Ctrl+Alt+R.";
            field.Offer(Key.R, ModifierKeys.Control | ModifierKeys.Alt);
            await Stage.Settle();
            s.Check(s.Says("Another app already uses Ctrl+Alt+R."), "a shortcut another app holds, with the reason");
        }),
        new("settings-save-failed", async s =>
        {
            await ToSettings(s);
            s.Fakes.Settings.Refuse = "There is not enough space on the disk.";
            Switch(s, "Remind me to record").IsChecked = false;
            await Stage.Settle();
            s.Check(Switch(s, "Remind me to record").IsChecked == true && s.Fakes.Settings.Current.Reminders, "the switch goes back");
            s.Check(s.Says("not enough space"), "and it says why");
        }),
    ];

    /// <summary>As on a new PC: nothing chosen, nothing downloaded.</summary>
    private static async Task FirstRun(Stage s, bool gpu = true, string folder = "")
    {
        (s.Fakes.Engine.HasGpu, s.Fakes.Engine.ModelsReady) = (gpu, false);
        s.Fakes.Settings.Set(_ => new Settings { MeetingsFolder = folder });
        s.Window.ShowSetup();   // as the window does when it starts
        await Stage.Settle();
        s.Check(s.All<SetupPage>().Any(), "the setup opens");
    }

    private static async Task Wait(Stage s, Func<bool> good, string what)
    {
        for (var i = 0; i < 200 && !good(); i++) await Task.Delay(25);
        await Stage.Settle();
        s.Check(good(), what);
    }

    private static async Task ToStep(Stage s, int step)
    {
        for (var at = 1; at < step; at++)
        {
            await s.Press("Continue");
            // The folder is looked at in the background.
            if (at == 1) await Wait(s, () => s.Says("Lectern can write here") || s.Says("Not much room"), "the folder is fine");
        }
        s.Check(s.Says($"Step {step} of 5"), $"step {step}");
    }

    private static async Task ToSettings(Stage s)
    {
        s.Window.Go(PageKey.Settings);
        await Stage.Settle();
    }

    private static RadioButton Radio(Stage s, string name) => s.All<RadioButton>().Single(r => r.IsVisible && Stage.NameOf(r) == name);
    private static CheckBox Switch(Stage s, string name) => s.All<CheckBox>().Single(b => b.IsVisible && Stage.NameOf(b) == name);

    private static void Scroll(Stage s, string section)
    {
        var scroll = (ScrollViewer)s.All<SettingsPage>().Single().Content;
        var content = (Visual)scroll.Content;
        var head = s.All<SettingsPage>().SelectMany(Tree).OfType<TextBlock>().First(t => t.Text == section);
        scroll.ScrollToVerticalOffset(head.TransformToAncestor(content).Transform(new Point()).Y);
    }

    private static void Escape(Stage s) => s.All<SetupPage>().Single().RaiseEvent(
        new KeyEventArgs(Keyboard.PrimaryDevice, PresentationSource.FromVisual(s.Window)!, 0, Key.Escape) { RoutedEvent = UIElement.KeyDownEvent });
}
