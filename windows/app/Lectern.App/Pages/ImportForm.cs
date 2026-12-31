// The import window: the Mac's "Transfer / Import". What an export holds, how it is paired, and what became of it.
using System.IO;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using Lectern.App.Main;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed class ImportForm : Grid
{
    private const string Anyway = "Find out from the recording";

    private readonly MainWindow window;
    private readonly List<string> paths = [];
    private readonly ComboBox source = new() { HorizontalAlignment = HorizontalAlignment.Left, MinWidth = 220 };
    private readonly ComboBox classes = new() { HorizontalAlignment = HorizontalAlignment.Left, MinWidth = 220 };
    private readonly StackPanel page = new() { Margin = new(0, 0, 8, 0) };
    private readonly StackPanel chosen = new(), found = new(), buttons = new() { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
    private readonly TextBlock status = Ui.Text("", "Quiet");
    private readonly ScrollViewer scroll;
    private readonly Button addFiles, addFolder;

    private TransferPlan? plan, before;   // before: what was arranged, when a later look failed
    private TransferReport? report;
    private bool reading, importing;
    private int look;   // only the newest preview counts

    public ImportForm(MainWindow window, IReadOnlyList<string> files, string? cls)
    {
        this.window = window;
        foreach (var (_, label) in TransferPlan.Sources) source.Items.Add(label);
        source.SelectedIndex = 0;
        source.Named("Source");
        source.SelectionChanged += (_, _) => _ = Read();
        classes.Items.Add(Anyway);
        foreach (var one in window.S.Library.Classes) classes.Items.Add(one);
        var at = classes.Items.Cast<string>().ToList().FindIndex(c => string.Equals(c, cls, StringComparison.CurrentCultureIgnoreCase));
        classes.SelectedIndex = Math.Max(0, at);
        classes.Named("Class");

        addFiles = Ui.Button("Add files…", () => Add(window.PickFiles("Choose files exported from the other app", false)));
        addFolder = Ui.Button("Add folder…", () => { if (window.PickFolder("Choose a folder exported from the other app") is { } f) Add([f]); });
        page.Children.Add(Ui.Text("Source", "Strong"));
        page.Children.Add(source.With(new(0, 4, 0, 4)));
        page.Children.Add(Ui.Text("Automatic reads the file names and the transcript. Override it if the guess is wrong.", "Quiet"));
        page.Children.Add(Ui.Text("Export", "Strong").With(new(0, 16, 0, 4)));
        page.Children.Add(chosen);
        page.Children.Add(new WrapPanel { Children = { addFiles.With(new(0, 8, 8, 0)), addFolder.With(new(0, 8, 0, 0)) } });
        page.Children.Add(Ui.Text("Class", "Strong").With(new(0, 16, 0, 4)));
        page.Children.Add(classes);
        page.Children.Add(found);

        scroll = new ScrollViewer { Content = page, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false };
        RowDefinitions.Add(new());
        RowDefinitions.Add(new() { Height = GridLength.Auto });
        Children.Add(scroll);
        status.VerticalAlignment = VerticalAlignment.Center;
        AutomationProperties.SetLiveSetting(status, AutomationLiveSetting.Polite);
        var foot = new DockPanel { Margin = new(0, 12, 0, 0) };
        DockPanel.SetDock(buttons, Dock.Right);
        foot.Children.Add(buttons.With(new(12, 0, 0, 0)));
        foot.Children.Add(status);
        Children.Add(foot.At(0, 1));

        Background = System.Windows.Media.Brushes.Transparent;   // so that files can be dropped between the controls too
        AllowDrop = true;
        DragOver += (_, e) => { e.Effects = Dropped(e).Length > 0 && !importing ? DragDropEffects.Copy : DragDropEffects.None; e.Handled = true; };
        Drop += (_, e) =>
        {
            e.Handled = true;
            // The program the files come from waits until this returns.
            if (Dropped(e) is { Length: > 0 } more) Dispatcher.BeginInvoke(() => Add(more));
        };
        Add(files);
    }

    private static string[] Dropped(DragEventArgs e) => e.Data.GetData(DataFormats.FileDrop) as string[] ?? [];

    /// <summary>Not in the middle of an import: nobody would be told how it went.</summary>
    public Task<bool> MayClose() => Task.FromResult(!importing);

    public void Add(IReadOnlyList<string> more)
    {
        if (importing || more.Count == 0) return;
        var slides = more.Any(MainWindow.IsSlides);
        paths.AddRange(more.Where(p => !MainWindow.IsSlides(p)).Except(paths, StringComparer.OrdinalIgnoreCase).ToList());
        report = null;
        _ = Read(slides ? "Slides are added at their lecture: open it and drop them there." : null);
    }

    private string Source => TransferPlan.Sources[Math.Max(0, source.SelectedIndex)].Id;

    private async Task Read(string? also = null)
    {
        if (importing) return;
        var mine = ++look;
        report = null;
        reading = paths.Count > 0;
        status.Text = reading ? "Reading the export…" : also ?? "";
        Fill();
        if (!reading) return;
        try
        {
            var next = await window.S.Library.PreviewImportAsync([.. paths], Source);
            if (mine != look) return;
            plan = next.Keep(plan ?? before);
            status.Text = plan.Lectures.Count == 0 ? "Nothing recognised in that export."
                : $"{Format.Count(plan.Lectures.Count, "lecture")} recognised.";
        }
        catch (Exception e)
        {
            Log.Write($"window: {e}");
            if (mine != look) return;
            before = plan ?? before;
            plan = null;
            status.Text = e is InvalidOperationException ? e.Message : "The export could not be read.";
        }
        if (also != null) status.Text += " " + also;
        reading = false;
        Fill();
    }

    private void Fill()
    {
        // What was in use is drawn anew. The keys stay with it.
        var was = Keyboard.FocusedElement is FrameworkElement f && IsAncestorOf(f) ? AutomationProperties.GetName(f) : null;
        chosen.Children.Clear();
        found.Children.Clear();
        buttons.Children.Clear();
        var names = paths.Take(8).Select(p => Path.GetFileName(Path.TrimEndingDirectorySeparator(p)));
        chosen.Children.Add(Ui.Text(paths.Count == 0 ? "A folder, zip, or set of files from the other app. You can drop them here."
            : string.Join(", ", names) + (paths.Count > 8 ? $" and {paths.Count - 8} more" : ""), "Quiet"));
        source.IsEnabled = classes.IsEnabled = addFiles.IsEnabled = addFolder.IsEnabled = !importing && report == null;
        if (report != null) FillReport(report);
        else
        {
            if (plan != null) FillPlan(plan);
            var import = Ui.Button(importing ? "Importing…" : "Import", () => _ = Import(), "AccentButtonStyle");
            import.IsEnabled = !importing && !reading && plan?.Shown.Any(l => !l.Skip) == true;
            buttons.Children.Add(import);
        }
        if (was is { Length: > 0 })
            Dispatcher.BeginInvoke(() =>
            {
                if (UiTest.Tree(this).OfType<Control>().FirstOrDefault(c => c.IsEnabled && AutomationProperties.GetName(c) == was) is { } again) again.Focus();
            }, DispatcherPriority.Input);
    }

    private void FillPlan(TransferPlan plan)
    {
        found.Children.Add(Ui.Text("Preview", "SectionTitle"));
        found.Children.Add(Ui.Text($"Detected source: {plan.SourceLabel} ({(Source == "auto" ? "automatic" : "overridden")})", "Quiet").With(new(0, 0, 0, 8)));
        List<UIElement> rows = [];
        if (plan.Lectures.Count == 0)
            rows.Add(Line("No lectures recognised", "Choose another folder, or pick the source by hand."));
        foreach (var lecture in plan.Shown)
        {
            var bits = new[] { lecture.Date, lecture.SourceLabel, FileName(lecture.Audio), FileName(lecture.Transcript),
                lecture.TextOnly ? "no audio" : "", lecture.Skip ? "skipped" : "" };
            var row = Line(lecture.Title, string.Join(" · ", bits.Where(b => b.Length > 0)));
            var controls = new WrapPanel();
            var choices = plan.Choices(lecture);
            if (!lecture.TextOnly && (choices.Count > 0 || lecture.Transcript != null)) controls.Children.Add(Pairing(lecture, choices));
            var skip = Ui.Button(lecture.Skip ? "Include" : "Skip", () => Change(p => p.Skip(lecture)))
                .Named($"{(lecture.Skip ? "Include" : "Skip")} {lecture.Title}");
            controls.Children.Add(skip.With(new(0, 6, 0, 0)));
            controls.IsEnabled = !importing && !reading;
            row.Children.Add(controls);
            rows.Add(row);
        }
        foreach (var (name, why) in plan.LeftOut) rows.Add(Line(name, why));
        if (rows.Count > 0) found.Children.Add(Ui.Card([.. rows]));
        found.Children.Add(Ui.Text("Copies into the Inbox and starts the usual transcription. Lectern still transcribes the audio. "
            + "The original text is kept beside our transcript. Skip a row to leave it out. Lectern does not rewrite the export folder.", "Quiet").With(new(0, 8, 0, 0)));
    }

    private static string FileName(string? path) => path is null ? "" : TransferPlan.NameOf(path);

    private static StackPanel Line(string title, string about) =>
        new() { Margin = new(12, 8, 12, 10), Children = { Ui.Text(title, "Strong"), Ui.Text(about, "Quiet") } };

    private ComboBox Pairing(TransferLecture lecture, IReadOnlyList<(string Name, string Path)> choices)
    {
        // The first entry is what the recording has.
        var all = choices.ToList();
        if (lecture.Transcript != null) all.Add(("No transcript", ""));
        var first = lecture.Transcript is null ? "Pair transcript…" : FileName(lecture.Transcript);
        var box = new ComboBox { Width = 240, Margin = new(0, 6, 8, 0), ToolTip = first }.Named($"Transcript for {lecture.Title}");
        box.Items.Add(first);
        foreach (var (name, _) in all) box.Items.Add(name);
        box.SelectedIndex = 0;
        box.SelectionChanged += (_, _) =>
        {
            if (box.SelectedIndex is > 0 and var i) Dispatcher.BeginInvoke(() => Change(p => p.Pick(lecture, all[i - 1].Path)));
        };
        return box;
    }

    private void Change(Func<TransferPlan, TransferPlan> change)
    {
        if (plan == null || reading || importing) return;
        plan = change(plan);
        Fill();
    }

    private async Task Import()
    {
        if (plan == null || reading || importing || window.FolderWaits()) return;
        importing = true;
        status.Text = "Importing…";
        Fill();
        try
        {
            var done = await window.S.Library.ImportPlanAsync([.. paths], plan, classes.SelectedIndex <= 0 ? null : (string)classes.SelectedItem);
            importing = false;
            // Rows somebody skipped are no news to them.
            if (done.Failed.Count == 0 && done.Landed.Count > 0 && done.Skipped.All(s => s.Why == "skipped"))
            {
                window.CloseSheet();
                window.SayAdded(done.Landed.Count);
                return;
            }
            report = done;
            // Whatever comes next, what is in the Inbox is not imported a second time.
            plan = plan with { Lectures = [.. plan.Lectures.Select(l => done.LandedIds.Contains(l.Id) ? l with { Skip = true } : l)] };
            status.Text = "Import finished.";
        }
        catch (Exception e)
        {
            Log.Write($"window: {e}");
            importing = false;
            status.Text = e is InvalidOperationException ? e.Message : "The import failed. The log says why.";
        }
        Fill();
        scroll.ScrollToEnd();
    }

    private void FillReport(TransferReport done)
    {
        found.Children.Add(Ui.Text("Result", "SectionTitle"));
        found.Children.Add(Ui.Text(done.Landed.Count == 0 ? "Nothing landed in the Inbox." : $"Imported {Format.Count(done.Landed.Count, "lecture")}.", "Strong"));
        foreach (var line in done.Landed) found.Children.Add(Ui.Text(line).With(new(0, 6, 0, 0)));
        foreach (var (title, why) in done.Failed)
            found.Children.Add(Ui.Text($"Could not import {title}: {why.TrimEnd('.')}.", "Body", "SystemFillColorCriticalBrush").With(new(0, 6, 0, 0)));
        foreach (var (title, why) in done.Skipped) found.Children.Add(Ui.Text($"Skipped {title}: {why.TrimEnd('.')}.", "Quiet").With(new(0, 6, 0, 0)));
        List<UIElement> all = [];
        if (done.Failed.Count > 0) all.Add(Ui.Button("Try again", () => _ = Read()));
        if (done.Landed.Count > 0) all.Add(Ui.Button("Activity", () => { window.CloseSheet(); window.Go(PageKey.Activity); }));
        all.Add(Ui.Button("Done", window.CloseSheet, "AccentButtonStyle"));
        buttons.Children.Add(Ui.Across(8, [.. all]));
    }
}
