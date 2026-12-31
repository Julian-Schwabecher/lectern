// Sound, updates and the factory reset.
using System.IO;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Documents;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed partial class SettingsPage
{
    // MARK: sound

    partial void Sound()
    {
        var level = new Slider { Minimum = 0, Maximum = 100, Width = 140, SmallChange = 1, LargeChange = 10, VerticalAlignment = VerticalAlignment.Center }.Named("Input volume");
        var percent = Ui.Text("");
        (percent.VerticalAlignment, percent.MinWidth, percent.TextAlignment, percent.TextWrapping) = (VerticalAlignment.Center, 44, TextAlignment.Right, TextWrapping.NoWrap);
        level.ValueChanged += (_, _) =>
        {
            percent.Text = $"{Math.Round(level.Value)}%";
            if (!filling) shell.S.Recorder.SetInputVolume(level.Value / 100);
        };
        fills.Add(() =>
        {
            var now = shell.S.Recorder.InputVolume;
            level.IsEnabled = now is not null;
            if (now is { } volume) level.Value = Math.Round(volume * 100);
            percent.Text = now is null ? "–" : $"{Math.Round(level.Value)}%";
        });

        var quality = new ComboBox { Width = 200 };
        foreach (var (id, title, _) in SoundQuality.All) quality.Items.Add(new ComboBoxItem { Content = title, Tag = id });
        quality.SelectionChanged += (_, _) => { if (!filling && quality.SelectedItem is ComboBoxItem { Tag: string id }) Save(x => x with { AudioQuality = id }); };
        fills.Add(() => quality.SelectedItem = quality.Items.OfType<ComboBoxItem>().FirstOrDefault(i => (string)i.Tag == Now.AudioQuality) ?? quality.Items[1]);

        var command = Path.Combine(AppContext.BaseDirectory, "record-meeting.cmd");
        var copy = Ui.Button("Copy command", () =>
        {
            // The & lets PowerShell run a path in quotes; cmd.exe is happy with the path alone.
            try { Clipboard.SetText($"& \"{command}\" --help"); shell.Say("Copied. Paste it into PowerShell.", Tone.Good); }
            catch (System.Runtime.InteropServices.COMException) { shell.Say("Another app is using the clipboard. Try again in a moment.", Tone.Warning); }
        });

        Section("Sound",
            new Row(Icons.Sound, "Input volume", "The level of the microphone a recording will use. It is Windows' own setting, so other apps get it too.", Ui.Across(8, level, percent)),
            new Row(Icons.Model, "Quality", "The recording that is saved. Standard is enough for a lecture.", quality),
            new Row(Icons.Keyboard, "Soften my typing", "While the microphone records, Lectern notes when keys are pressed, never which. It then saves a second copy for playback with the clicks turned down. The original stays, and transcripts use it.",
                Switch(x => x.SoftenTyping, on => Save(x => x with { SoftenTyping = on }))),
            new Row("\uE756", "Record from a terminal", "record-meeting.cmd starts and stops a recording, and lists your microphones.", copy));
    }

    // MARK: updates

    private const string Releases = "https://github.com/Julian-Schwabecher/lectern/releases";

    partial void Updates()
    {
        if (shell.S.Updates is not { } updates || updates.Status.Phase == UpdatePhase.None)
        {
            Section("Updates", new Row(Icons.Download, "Updates", "This version doesn't look for updates. New versions are on GitHub.", Ui.Button("Open releases", () => Open.Link(Releases))));
            return;
        }
        var row = new Row(Icons.Download, "Updates");
        var check = Ui.Button("Check for updates", () => _ = updates.CheckAsync());
        var install = Ui.Button("Install", () => _ = updates.InstallAsync(), "AccentButtonStyle");
        var bar = new ProgressBar { Width = 120, Height = 4, Maximum = 1 }.Named("Download");
        var notes = Ui.Button("What's new", () => _ = ShowNotes(updates.Status));
        void Show()
        {
            var now = updates.Status;
            row.Title = now.Phase switch
            {
                UpdatePhase.Offered => $"Lectern {now.Version} is available",
                UpdatePhase.Downloading => $"Downloading Lectern {now.Version}",
                UpdatePhase.Waiting or UpdatePhase.Installing => $"Lectern {now.Version} is ready",
                UpdatePhase.Checking => "Checking…",
                _ => now is { LastCheck: not null, Problem: null } ? "Lectern is up to date" : "Updates",
            };
            var last = now.LastCheck is { } at ? $"Last checked {Format.Inline(Format.When(at.LocalDateTime))}." : "Not checked yet.";
            row.About = now.Problem ?? now.Phase switch
            {
                UpdatePhase.Offered => $"{Format.Bytes(now.Size)}. Lectern closes for about a minute and starts again.",
                UpdatePhase.Downloading => $"{Math.Round(now.Progress * 100)}% of {Format.Bytes(now.Size)}",
                UpdatePhase.Waiting => now.InTheWay ?? "It is installed in a moment.",
                UpdatePhase.Installing => "Lectern closes and starts again.",
                _ => last,
            };
            bar.Value = now.Progress;
            // Its own words each time, because a button in a row keeps its name.
            object? control = now.Phase switch
            {
                UpdatePhase.Idle => check, UpdatePhase.Offered or UpdatePhase.Waiting => install, UpdatePhase.Downloading => bar, _ => null,
            };
            if (row.Content != control) row.Content = control;
            row.SetResourceReference(Row.IconBrushProperty, now.Problem is null ? "TextFillColorPrimaryBrush" : "SystemFillColorCriticalBrush");
            notes.Content = now.Notes is { Length: > 0 } ? "What's new" : "Release notes";
        }
        fills.Add(Show);
        this.Live(a => updates.Changed += a, a => updates.Changed -= a, () => Run([Show]));

        var itself = Switch(x => x.InstallUpdates, on => Save(x => x with { InstallUpdates = on }));
        fills.Add(() => itself.IsEnabled = Now.CheckForUpdates);
        Section("Updates", row,
            new Row(Icons.Retry, "Check automatically", "Once a day Lectern asks its website for the newest version. Nothing about you, this PC or your lectures is sent.",
                Switch(x => x.CheckForUpdates, on => Save(x => x with { CheckForUpdates = on }))),
            new Row(Icons.Night, "Install by itself", "When its window is closed, nothing is being recorded, and no class is on or about to start.", itself),
            new Row(Icons.Document, "Release notes", "What changed in the newest version.", notes));
    }

    private async Task ShowNotes(UpdateStatus now)
    {
        if (now.Notes is not { Length: > 0 } text) { Open.Link(Releases); return; }
        if (await shell.Show($"New in Lectern {now.Version}", NotesView(text), "Open on GitHub", no: "Close")) Open.Link(Releases);
    }

    /// <summary>They come from the network, so they are words and https links and nothing else.</summary>
    internal static StackPanel NotesView(string markdown)
    {
        var all = new StackPanel();
        foreach (var line in UpdateFeed.Notes(markdown))
        {
            var block = Ui.Text("", line.Heading ? "Strong" : "Body");
            block.TextWrapping = TextWrapping.Wrap;
            if (line.Bullet) block.Inlines.Add(new Run("•  "));
            foreach (var (words, link) in line.Parts)
            {
                if (link is null) { block.Inlines.Add(new Run(words)); continue; }
                var to = new Hyperlink(new Run(words)) { ToolTip = link };
                AutomationProperties.SetName(to, words);
                to.Click += (_, _) => Open.Link(link);
                block.Inlines.Add(to);
            }
            all.Children.Add(block.With(new(line.Bullet ? 8 : 0, line.Heading && all.Children.Count > 0 ? 12 : 0, 0, 6)));
        }
        return all;
    }

    // MARK: factory reset

    partial void Reset()
    {
        var button = Ui.Button("Factory reset…", () => _ = FactoryResetNow());
        var row = new Row(Icons.Retry, "Factory reset", "", button);
        void Show()
        {
            var free = shell.S.Recorder.Status.State is RecorderState.Idle or RecorderState.Failed;
            button.IsEnabled = free;
            row.About = free ? "Puts Lectern's settings back to how it comes. Recordings, transcripts, word lists and models stay." : "Not while Lectern records or saves.";
        }
        fills.Add(Show);
        // Not for every change of the level, ten times a second.
        RecorderState? was = null;
        Action<RecorderStatus>? told = null;
        this.Live(a => { told = s => { if (s.State != was) { was = s.State; a(); } }; shell.S.Recorder.Changed += told; }, _ => shell.S.Recorder.Changed -= told, () => Run([Show]));
        Section("Reset", row);
    }

    private async Task FactoryResetNow()
    {
        var account = shell.S.Account is { View.SignedIn: true } signedIn ? signedIn : null;
        var question = account is null ? FactoryReset.Question
            : $"{FactoryReset.Question} This PC is signed out of your Lectern account and forgets its key. {AccountText.IfLast} Settings can show the key now.";
        if (!await shell.Ask("Put Lectern back to how it comes?", question, "Reset", danger: true)) return;
        try
        {
            await shell.RestartAfter(() =>
            {
                // A server that doesn't answer, or anything else, never stops the reset.
                try { account?.ForgetThisPcAsync().Wait(TimeSpan.FromSeconds(5)); }
                catch (AggregateException e) { Log.Write($"account: {e.InnerException?.Message}"); }
                FactoryReset.Order(shell.S.Paths.Support, FactoryReset.After(Now, shell.S.Engine.DraftModels(), shell.S.Engine.AccurateModels()));
            });
        }
        catch (Exception e) when (Files.IsBusy(e)) { shell.Say($"Nothing was reset: {e.Message}", Tone.Bad); }
    }
}
