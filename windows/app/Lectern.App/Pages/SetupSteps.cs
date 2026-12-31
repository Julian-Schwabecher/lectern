// The four questions of the setup and what comes after them.
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed partial class SetupPage
{
    private const long RoomToRecord = 5_000_000_000;

    private string folder = "", draft = "", accurate = "off";
    private bool wake, atSignIn, folderFine;
    private long? free;
    private int asked;   // an answer about another folder is an old one
    private IReadOnlyList<ModelChoice> drafts = [], accurates = [];
    private readonly Notice failure = new(Tone.Bad, "Lectern can't save this");

    /// <summary>What is chosen when the setup opens: what there is, or on a new PC what is recommended.</summary>
    private void Choose()
    {
        var now = shell.S.Settings.Current;
        folder = now.MeetingsFolder is { Length: > 0 } chosen ? chosen : SetupFolder.Usual;
        wake = now.WakeAtNight;
        atSignIn = now.RunAtSignIn;
        ChooseModels();
    }

    /// <summary>Again when the engine has answered: only it knows what this PC can run.</summary>
    private void ChooseModels()
    {
        var now = shell.S.Settings.Current;
        drafts = shell.S.Engine.DraftModels();
        accurates = shell.S.Engine.AccurateModels();
        draft = drafts.Any(m => m.Id == now.DraftModel && m.FitsThisPc) ? now.DraftModel : drafts.FirstOrDefault(m => m.FitsThisPc)?.Id ?? now.DraftModel;
        var keep = now.DraftModel != "" && (now.AccurateModel == "off" || accurates.Count == 0 || accurates.Any(m => m.Id == now.AccurateModel && m.FitsThisPc));
        accurate = keep ? now.AccurateModel : accurates.FirstOrDefault(m => m.FitsThisPc && m.Id != "off")?.Id ?? "off";
    }

    private IEnumerable<ModelChoice> Chosen() => drafts.Where(m => m.Id == draft).Concat(accurates.Where(m => m.Id == accurate));
    private long ToDownload() => Chosen().Where(m => !m.Ready).Sum(m => m.DownloadBytes);

    private static StackPanel Column(params UIElement[] parts)
    {
        var column = new StackPanel { MaxWidth = 608, Margin = new(24, 24, 24, 24) };
        foreach (var part in parts) column.Children.Add(part);
        return column;
    }

    private static TextBlock Heading(string text) => Ui.Text(text, "LargeTitle").With(new(0, 0, 0, 8));
    private static TextBlock Lead(string text) => Ui.Text(text, "Body", "TextFillColorSecondaryBrush").With(new(0, 0, 0, 20));

    // MARK: 1, ask before you record

    private FrameworkElement Welcome()
    {
        var frames = new IconBitmapDecoder(new Uri("pack://application:,,,/Lectern;component/Lectern.ico"), BitmapCreateOptions.None, BitmapCacheOption.OnLoad).Frames;
        var icon = new Image { Source = frames.OrderBy(f => f.PixelWidth).FirstOrDefault(f => f.PixelWidth >= 96) ?? frames.MaxBy(f => f.PixelWidth), Width = 64, Height = 64 };
        RenderOptions.SetBitmapScalingMode(icon, BitmapScalingMode.HighQuality);
        icon.HorizontalAlignment = HorizontalAlignment.Left;
        return Column(icon.With(new(0, 8, 0, 16)), Heading("Welcome to Lectern"),
            Lead("Lectern records your lectures and turns them into text, here on this PC."),
            new Notice(Tone.Info, "Ask before you record",
                "Many schools require the instructor's permission, and some courses forbid uploading course material to AI services. "
                + "Check both before you record, and before you turn on Claude."));
    }

    // MARK: 2, the folder

    private FrameworkElement Folder()
    {
        var usual = SetupFolder.Usual;
        var here = Choice("setup-folder", "This PC", "In your Documents folder. OneDrive copies it too if it syncs Documents.");
        var other = Choice("setup-folder", "Another folder…", "Dropbox, Google Drive, an external disk, or any other folder.");
        var saving = new Row(Icons.Folder, "Saving to", folder);
        var state = new StackPanel { Margin = new(0, 12, 0, 0) };
        (SetupFolder.Same(folder, usual) ? here : other).IsChecked = true;
        here.Checked += (_, _) => Use(usual);
        other.Click += (_, _) =>
        {
            if (shell.PickFolder("Where should recordings go?", folder) is { } picked)
            {
                Use(picked);
                (SetupFolder.Same(picked, usual) ? here : other).IsChecked = true;
            }
            else if (SetupFolder.Same(folder, usual)) here.IsChecked = true;
        };
        start = SetupFolder.Same(folder, usual) ? here : other;
        Use(folder);
        return Column(Heading("Where should recordings go?"), Lead("Recordings and transcripts go in the folder you pick."),
            Ui.Card(here, other), Ui.Card(saving).With(new(0, 12, 0, 0)), state);

        async void Use(string path)
        {
            folder = path;
            saving.About = path;
            (folderFine, free) = (false, null);
            next.IsEnabled = false;
            state.Children.Clear();
            state.Children.Add(Ui.Text("Looking at this folder…", "Quiet"));
            var mine = ++asked;
            var found = await Task.Run(() => SetupFolder.Check(path));
            if (mine != asked || step != 1) return;
            (folderFine, free) = (found.Problem is null, found.Free);
            next.IsEnabled = folderFine;
            state.Children.Clear();
            if (found.Problem is { } problem) state.Children.Add(new Notice(Tone.Bad, problem));
            else if (ShortOfRoom() is { } shortage) state.Children.Add(new Notice(Tone.Warning, "Not much room", shortage));
            else state.Children.Add(Ui.Text(found.Free is { } bytes ? $"Lectern can write here. {Format.Bytes(bytes)} free." : "Lectern can write here.", "Quiet"));
        }
    }

    private string? ShortOfRoom()
    {
        if (free is not { } bytes) return null;
        var need = ToDownload();
        if (bytes >= Math.Max(need, RoomToRecord)) return null;
        return $"This disk has {Format.Bytes(bytes)} free."
            + (bytes < need ? $" The models need {Format.Bytes(need)}, and recordings need room too." : " Recordings need room.");
    }

    // MARK: 3, the models

    private FrameworkElement Models()
    {
        var column = Column(Heading("Which model?"),
            Lead("A model turns speech into text. Lectern writes a quick draft after class, and a more accurate version overnight."));
        if (drafts.Count == 0)
        {
            column.Children.Add(new Notice(Tone.Warning, "The list of models is missing", "Lectern keeps the models it has."));
            return column;
        }
        var total = Ui.Text("", "Strong").With(new(0, 16, 0, 0));
        var room = new Notice(Tone.Warning, "Not much room") { Margin = new(0, 8, 0, 0) };
        var flip = Ui.Switch(wake, on => wake = on);
        var waking = Ui.Card(new Row(Icons.Deadline, "Wake this PC at 1:30 am", "The overnight version is made only while this PC is awake and plugged in.", flip));
        waking.Margin = new(0, 16, 0, 0);

        void Fill()
        {
            var need = ToDownload();
            total.Text = need > 0 ? $"This choice downloads {Format.Bytes(need)}." : "What this choice needs is on this PC already.";
            waking.Visibility = accurate == "off" ? Visibility.Collapsed : Visibility.Visible;
            room.Text = ShortOfRoom() ?? "";
            room.Visibility = room.Text == "" ? Visibility.Collapsed : Visibility.Visible;
        }

        UIElement Pick(string group, ModelChoice m, bool recommended, bool chosen, string unfit, Action<string> pick)
        {
            var size = m.Ready ? "On this PC already." : $"{Format.Bytes(m.DownloadBytes)} to download.";
            var radio = Choice(group, m.Name, $"{m.Description} {size}", recommended, m.FitsThisPc ? null : unfit);
            radio.IsChecked = chosen;
            radio.Checked += (_, _) => { pick(m.Id); Fill(); };
            if (chosen && group == "setup-draft") start = radio;
            return radio;
        }

        var best = drafts.FirstOrDefault(m => m.FitsThisPc);
        var bestAccurate = accurates.FirstOrDefault(m => m.FitsThisPc);
        column.Children.Add(Ui.Text("Quick draft, right after class", "SectionTitle").With(new(0, 0, 0, 8)));
        column.Children.Add(Ui.Card([.. drafts.Select(m => Pick("setup-draft", m, m == best, m.Id == draft, "This PC can't run it.", id => draft = id))]));
        column.Children.Add(Ui.Text("Accurate version, overnight", "SectionTitle"));
        var only = Choice("setup-accurate", "Draft only", "No second pass at night: the quick draft is the transcript.", bestAccurate is null);
        only.IsChecked = accurate == "off";
        only.Checked += (_, _) => { accurate = "off"; Fill(); };
        column.Children.Add(Ui.Card([.. accurates.Select(m => Pick("setup-accurate", m, m == bestAccurate, m.Id == accurate,
            "It needs a more powerful graphics card than this PC has.", id => accurate = id)), only]));
        column.Children.Add(total);
        column.Children.Add(room);
        column.Children.Add(waking);
        column.Children.Add(Ui.Text(first ? "The models download in the background. You can change this later in Settings."
            : "What a new choice needs downloads in the background.", "Quiet").With(new(0, 12, 0, 0)));
        Fill();
        return column;
    }

    /// <summary>A radio button that is a whole line of a card. `unfit` says why it can't be chosen.</summary>
    private static RadioButton Choice(string group, string title, string detail, bool recommended = false, string? unfit = null)
    {
        var name = Ui.Text(title, "Strong", unfit is null ? null : "TextFillColorDisabledBrush");
        var head = new WrapPanel { Children = { name } };
        if (recommended)
        {
            var badge = new Border { Child = Ui.Text("Recommended", "Quiet"), Margin = new(8, 0, 0, 0) };
            badge.SetResourceReference(StyleProperty, "Badge");
            head.Children.Add(badge);
        }
        var words = new StackPanel { Children = { head, Ui.Text(detail, "Quiet", unfit is null ? null : "TextFillColorDisabledBrush").With(new(0, 2, 0, 0)) } };
        if (unfit is not null) words.Children.Add(Ui.Text(unfit, "Quiet").With(new(0, 2, 0, 0)));
        var radio = new RadioButton
        {
            GroupName = group, Content = words, IsEnabled = unfit is null, Margin = new(12, 4, 12, 4), Padding = new(8, 6, 0, 6),
            HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
            VerticalContentAlignment = VerticalAlignment.Center,
        };
        AutomationProperties.SetName(radio, title);
        AutomationProperties.SetHelpText(radio, string.Join(" ", new[] { recommended ? "Recommended." : null, detail, unfit }.Where(p => p is not null)));
        return radio;
    }

    // MARK: 4, the microphone and starting

    private FrameworkElement Starting()
    {
        var mic = new Row(Icons.Microphone, "Microphone");
        var open = Ui.Button("Open Windows Settings", MicrophoneAccess.OpenSettings);
        void Read()
        {
            var denied = MicrophoneAccess.State == Microphone.Denied;
            mic.About = denied ? "Windows doesn't let Lectern use the microphone. Turn on microphone access in Windows Settings, then come back here."
                : MicrophoneAccess.State == Microphone.Allowed ? "Windows lets Lectern use it. Lectern listens only while you record."
                : "Lectern listens only while you record.";
            mic.Content = denied ? open : null;
            mic.SetResourceReference(Row.IconBrushProperty, denied ? "SystemFillColorCautionBrush" : "TextFillColorPrimaryBrush");
        }
        again = Read;
        Read();
        var flip = Ui.Switch(atSignIn, on => atSignIn = on);
        start = flip;
        failure.Visibility = Visibility.Collapsed;
        failure.Margin = new(0, 12, 0, 0);
        // The same box is used each time this step opens.
        if (failure.Parent is Panel old) old.Children.Remove(failure);
        return Column(Heading("Microphone and starting"), Lead("Then Lectern is ready when a class is."),
            Ui.Card(mic, new Row(Icons.Power, "Start Lectern when you sign in", "So it can remind you to record, without its window opening.", flip),
                new Row(Icons.Up, "In the notification area", "Click Lectern's icon to record, also when the window is closed. Right-click it for marks, Settings and Quit.")),
            failure);
    }

    // MARK: after the questions

    private readonly TextBlock readyTitle = Ui.Text("", "LargeTitle"), readyText = Ui.Text("", "Body", "TextFillColorSecondaryBrush"), progressText = Ui.Text("", "Body");
    private readonly ProgressBar progress = new() { Height = 4, Maximum = 1 };
    private Notice? downloadFailed;
    private StackPanel? progressBox;
    private string? threw;

    private FrameworkElement Ready()
    {
        downloadFailed = new(Tone.Bad, "The download did not finish", "", Ui.Button("Try again", () => _ = Download())) { Margin = new(0, 0, 0, 16) };
        AutomationProperties.SetName(progress, "Download");
        progressBox = new StackPanel { Children = { progressText, progress.With(new(0, 8, 0, 0)) }, Margin = new(0, 0, 0, 16) };
        return Column(readyTitle.With(new(0, 8, 0, 16)), downloadFailed, progressBox, readyText, Classes());
    }

    private async Task Download(bool pressed = true)
    {
        threw = null;
        FillClosing();
        try { await (pressed ? shell.S.Engine.DownloadAsync() : shell.S.Engine.DownloadSoonAsync()); }
        catch (OperationCanceledException) { }
        catch (Exception e) { threw = e.Message; }
        FillClosing();
    }

    private void FillClosing()
    {
        if (step != Closing || downloadFailed is null || progressBox is null) return;
        var now = shell.S.Engine.Download;
        var error = now.Error ?? (now.Running ? null : threw);
        var ids = Chosen().Select(m => m.Id).ToHashSet();
        var ready = !now.Running && error is null
            && shell.S.Engine.DraftModels().Concat(shell.S.Engine.AccurateModels()).Where(m => ids.Contains(m.Id)).All(m => m.Ready);
        readyTitle.Text = ready ? "Ready to record" : "Almost ready";
        readyText.Text = ready ? "Lectern records and writes transcripts on this PC."
            : "You can record now. Transcripts are written when this is done.";
        progressBox.Visibility = now.Running || (!ready && error is null) ? Visibility.Visible : Visibility.Collapsed;
        progressText.Text = now.Running ? $"{now.What ?? "Downloading what transcripts need"}: {Math.Round(now.Progress * 100)}%" : "The download runs in the background.";
        progress.Visibility = now.Running ? Visibility.Visible : Visibility.Collapsed;
        progress.Value = now.Progress;
        var fresh = error is not null && (downloadFailed.Visibility != Visibility.Visible || downloadFailed.Text != error);
        downloadFailed.Text = error ?? "";
        downloadFailed.Visibility = error is null ? Visibility.Collapsed : Visibility.Visible;
        if (fresh) downloadFailed.Announce();
    }
}
