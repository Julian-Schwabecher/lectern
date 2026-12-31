// Models: what this PC can run and what it should, a draft and an accurate model, cloud clients, and what is on the disk.
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using Lectern.App.Main;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Pages;

/// <summary>Who does a pass when it is not this PC.</summary>
public static class Passes
{
    /// <summary>A client without a key does nothing: then the engine works here.</summary>
    public static CloudClient? Client(Services s, CloudRole role) => s.Cloud is { } cloud && cloud.Of(role) is { } client && cloud.HasKey(client.Id) ? client : null;
    public static string? Host(Services s) => s.Settings.AgentValue("ACCURATE_HOST") is { Length: > 0 } host ? host : null;
    /// <summary>A cloud client goes first, then the other machine. Neither waits for the night. With the accurate model off the
    /// engine sends a machine nothing; a client needs no model.</summary>
    public static string? AccurateAway(Services s) => Client(s, CloudRole.Accurate)?.Name ?? (s.Settings.Current.AccurateModel is "off" or "" ? null : Host(s));

    /// <summary>Settings with another accurate model. Without anything to do at night the PC need not wake.</summary>
    public static Settings WithAccurate(Settings x, string id) => x with { AccurateModel = id, WakeAtNight = x.WakeAtNight && (id != "off" || x.DraftAtNight) };
}

public sealed class ModelsPage : ContentControl
{
    private readonly IShell shell;
    private readonly StackPanel column = new() { MaxWidth = 860, Margin = new(24, 4, 24, 24) };
    /// <summary>Each part is built again only when what it says changed, so the focus and the place on the page stay.</summary>
    private readonly List<(StackPanel Box, Func<string> Says, Action<StackPanel> Build)> parts = [];
    private readonly Dictionary<StackPanel, string> shown = [];
    private readonly List<Action> updates = [];
    private ModelInventory? stored;
    private int asked;
    private bool busy, wasRunning;

    public ModelsPage(IShell shell)
    {
        this.shell = shell;
        Focusable = false;
        Part(() => $"{S.Engine.Pc} {Passes.Client(S, CloudRole.Draft)?.Name} {Passes.AccurateAway(S)} {Now.AccurateModel == "off"}", ThisPcCard);
        Part(() => $"{List(Drafts)} {List(Accurates)} {Chosen}", Recommended);
        Part(() => $"{S.Engine.Download is { Running: true } or { Error: not null }} {S.Engine.Download.Running} {S.Engine.Download.Trouble} {string.Join(" ", S.Engine.Needed.Select(m => $"{m.Ready} {m.DownloadBytes}"))}", Download);
        Part(() => $"{List(Drafts)} {Chosen} {S.Engine.Pc}", box => Models(box, false));
        Part(() => $"{List(Accurates)} {Chosen} {S.Engine.Pc}", box => Models(box, true));
        column.Children.Add(new CloudSection(shell));
        Part(() => $"{Inventory()} {S.Engine.NamerBytes} {busy} {S.Engine.Download.Running}", Naming);
        Part(() => $"{Inventory()} {busy}", Stored);
        Content = new ScrollViewer { Content = column, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false };

        Action<Settings>? saved = null;
        this.Live(a => { S.Engine.Changed += a; saved = _ => a(); S.Settings.Changed += saved; if (S.Cloud is { } c) c.Changed += a; },
            a => { S.Engine.Changed -= a; S.Settings.Changed -= saved; if (S.Cloud is { } c) c.Changed -= a; }, Fill);
        Loaded += (_, _) => _ = Look();
    }

    private Services S => shell.S;
    private Settings Now => S.Settings.Current;
    private IReadOnlyList<ModelChoice> Drafts => S.Engine.DraftModels();
    private IReadOnlyList<ModelChoice> Accurates => S.Engine.AccurateModels();
    private static string List(IReadOnlyList<ModelChoice> models) => string.Join("\n", models);
    private string Chosen => $"{Now.DraftModel} {Now.AccurateModel} {S.Cloud?.Of(CloudRole.Draft)?.Name} {S.Cloud?.Of(CloudRole.Accurate)?.Name} {Passes.Host(S)}";
    private string Inventory() => stored is null ? "" : $"{stored.TotalBytes} {stored.UnusedBytes} {stored.Problem} {string.Join("\n", stored.Items)}";

    private void Part(Func<string> says, Action<StackPanel> build)
    {
        var box = new StackPanel();
        parts.Add((box, says, build));
        column.Children.Add(box);
    }

    private void Fill()
    {
        foreach (var (box, says, build) in parts)
        {
            var now = says();
            if (shown.GetValueOrDefault(box) == now) continue;
            shown[box] = now;
            // The button that had the focus keeps it.
            var focused = box.IsKeyboardFocusWithin && Keyboard.FocusedElement is UIElement e ? AutomationProperties.GetName(e) : "";
            box.Children.Clear();
            build(box);
            if (focused != "")
                _ = Dispatcher.BeginInvoke(() => WordListView.Buttons(box).FirstOrDefault(b => AutomationProperties.GetName(b) == focused)?.Focus(), DispatcherPriority.Input);
        }
        foreach (var update in updates) update();
        // What arrived is on the disk now.
        if (wasRunning && !S.Engine.Download.Running) _ = Look();
        wasRunning = S.Engine.Download.Running;
    }

    /// <summary>Asks the engine what is on the disk. That starts a program, so not on every change.</summary>
    private async Task Look()
    {
        var mine = ++asked;
        var found = await S.Engine.InventoryAsync();
        if (mine != asked) return;
        stored = found;
        if (IsLoaded) Fill();
    }

    private static void Head(StackPanel box, string title, bool first = false)
    {
        var text = Ui.Text(title, "SectionTitle");
        if (first) text.Margin = new(0, 8, 0, 8);
        box.Children.Add(text);
    }

    private static TextBlock Value(string text)
    {
        var value = Ui.Text(text, "Quiet");
        value.VerticalAlignment = VerticalAlignment.Center;
        return value;
    }

    // MARK: this PC

    private void ThisPcCard(StackPanel box)
    {
        var pc = S.Engine.Pc;
        Head(box, "This PC", first: true);
        List<UIElement> rows =
        [
            new Row(Icons.Model, "Processor", Format.Join(pc.Processor == "" ? "Not known" : pc.Processor, pc.Cores > 0 ? Format.Count(pc.Cores, "core") : null)),
            new Row("\uE964", "Memory", pc.MemoryGb > 0 ? $"{Math.Round(pc.MemoryGb):0} GB" : "Not known"),
            new Row("\uE7F4", "Graphics card", Format.Join(pc.Card ?? "Not known", pc.NvidiaGb is { } gb ? $"{gb:0} GB, Lectern can use it" : "Lectern works on the processor")),
        ];
        if (Passes.Client(S, CloudRole.Draft) is { } draft) rows.Add(new Row(Icons.Cloud, "Draft", $"On {draft.Name}"));
        if (Passes.AccurateAway(S) is { } away) rows.Add(new Row(Icons.Cloud, "Accurate version", $"On {away}"));
        box.Children.Add(Ui.Card([.. rows]));
    }

    // MARK: the recommended pair

    private void Recommended(StackPanel box)
    {
        var draft = Drafts.FirstOrDefault(m => m.Recommended);
        if (draft is null) return;
        var accurate = Accurates.FirstOrDefault(m => m.Recommended && m.FitsThisPc);
        var uses = Now.DraftModel == draft.Id && Now.AccurateModel == (accurate?.Id ?? "off") && S.Cloud?.Of(CloudRole.Draft) is null && S.Cloud?.Of(CloudRole.Accurate) is null;
        Head(box, "Recommended");
        object end = uses ? Value("In use") : Ui.Button("Use recommended", () => Use(draft.Id, accurate?.Id ?? "off"), "AccentButtonStyle");
        var why = accurate is null ? "The draft is the transcript: this PC has no room for a second pass."
            : accurate.OnCard ? $"{draft.Name} drafts in minutes. {accurate.Name} makes the accurate version at night, on the graphics card."
            : $"{draft.Name} drafts in minutes. {accurate.Name} makes the accurate version at night.";
        box.Children.Add(Ui.Card(new Row(Icons.Star, uses ? "Using the recommended pair" : "Recommended pair", why, end)));
    }

    private void Use(string? draft, string? accurate)
    {
        try
        {
            S.Settings.Save(Passes.WithAccurate(Now with { DraftModel = draft ?? Now.DraftModel }, accurate ?? Now.AccurateModel));
            // Whoever picks a model here wants this PC to do that pass.
            if (draft is not null && S.Cloud?.Of(CloudRole.Draft) is not null) S.Cloud.Assign(CloudRole.Draft, null);
            if (accurate is not null && S.Cloud?.Of(CloudRole.Accurate) is not null) S.Cloud.Assign(CloudRole.Accurate, null);
        }
        catch (Exception e) { shell.Say($"Lectern can't save this: {e.Message}", Tone.Bad); return; }
        // Somebody picked the accurate model just now, so it comes over a metered network too.
        _ = accurate is not null ? S.Engine.DownloadAsync() : S.Engine.DownloadSoonAsync();
    }

    // MARK: the download

    private void Download(StackPanel box)
    {
        updates.Clear();
        if (DownloadRow(shell, updates) is not { } row) return;
        Head(box, "Download");
        box.Children.Add(Ui.Card(row));
    }

    /// <summary>How far it is, what stopped it, or what is still to come. Null when all is here.</summary>
    public static Row? DownloadRow(IShell shell, List<Action> updates)
    {
        var engine = shell.S.Engine;
        var missing = engine.Needed.Where(m => !m.Ready && m.FitsThisPc).Sum(m => m.DownloadBytes);
        if (engine.Download is { Running: false, Error: null } && missing == 0) return null;
        var row = new Row(Icons.Download, "Download");
        var bar = new ProgressBar { Width = 120, Height = 4, Maximum = 1 }.Named("Download");
        var fetch = Ui.Button("Download", () => _ = engine.DownloadAsync());
        updates.Add(() =>
        {
            var now = engine.Download;
            row.About = now.Error ?? (now.Running ? Format.Join($"{now.What ?? "Downloading what transcripts need"}: {Math.Floor(now.Progress * 100)}%", now.Left) : $"{Format.Bytes(missing)} still to download.");
            bar.Value = now.Progress;
            fetch.Content = now.Trouble == DownloadTrouble.Metered ? "Download now" : now.Error is null ? "Download" : "Try again";
            FrameworkElement end = now.Running ? bar : fetch;
            if (row.Content != end) row.Content = end;
            row.SetResourceReference(Row.IconBrushProperty, now.Error is null ? "TextFillColorPrimaryBrush" : "SystemFillColorCautionBrush");
        });
        return row;
    }

    // MARK: the lists

    private void Models(StackPanel box, bool accurate)
    {
        Head(box, accurate ? "Accurate version" : "Draft");
        var role = accurate ? CloudRole.Accurate : CloudRole.Draft;
        var client = S.Cloud?.Of(role);
        var chosen = accurate ? Now.AccurateModel : Now.DraftModel;
        List<UIElement> rows = [.. (accurate ? Accurates : Drafts).Select(m => Model(m, client is null && m.Id == chosen, accurate))];
        if (accurate)
        {
            var off = client is null && chosen is "off" or "";
            rows.Add(new Row(Icons.Pause, "Off, keep the draft", "No second pass. The draft is the transcript.",
                off ? Value("In use") : Ui.Button("Use", () => Use(null, "off")).Named("Use no accurate version")));
        }
        box.Children.Add(Ui.Card([.. rows]));
        box.Children.Add(Ui.Text(accurate ? "The second pass, overnight. Transcripts that are finished are left alone."
            : "The fast pass, minutes after a recording lands. The next run uses the model you pick.", "Quiet").With(new(0, 8, 0, 0)));
    }

    private Row Model(ModelChoice m, bool inUse, bool accurate)
    {
        var room = ModelRoom.Of(m, S.Engine.Pc.MemoryGb);
        var facts = Format.Join(m.Recommended ? "Recommended" : null, m.Languages > 1 ? $"{m.Languages} languages" : "English only", $"{Format.Bytes(m.DownloadBytes)}{(m.Ready ? ", on this PC" : " to download")}",
            m.MemoryGb <= 0 ? null : m.OnCard ? $"{m.MemoryGb:0.#} GB of a graphics card" : $"{m.MemoryGb:0.#} GB of memory",
            !m.FitsThisPc ? "can't run here" : room switch { Room.TooBig => "too big for this PC", Room.Tight => "tight on this PC", Room.Fits => "fits this PC", _ => null });
        var row = new Row(m.Recommended ? Icons.Star : accurate ? Icons.Model : Icons.Document, m.Name, string.Join("\n", new[] { facts, m.Description, m.WhyNot }.Where(t => t != "")));
        if (inUse) row.Content = Value("In use");
        else if (m.FitsThisPc) row.Content = Ui.Button("Use", () => Use(accurate ? null : m.Id, accurate ? m.Id : null)).Named($"Use {m.Name}");
        return row;
    }

    // MARK: names

    private StoredModel? Namer => stored?.Items.FirstOrDefault(i => i.Role == "Lecture naming");

    private void Naming(StackPanel box)
    {
        if (S.Engine.NamerBytes == 0 || stored is null) return;
        Head(box, "Names for lectures");
        var here = Namer is { Complete: true };
        var end = here ? Value("On this PC") : (FrameworkElement)Ui.Button(Namer is null ? "Download" : "Go on", () => _ = GetNamer()).Named("Download the model that names lectures");
        end.IsEnabled = here || !busy && !S.Engine.Download.Running;
        box.Children.Add(Ui.Card(new Row(Icons.Rename, "Name lectures with a small model on this PC",
            here ? "It reads each transcript and writes a topic of 2 to 6 words. Nothing is sent. Remove it below to go back to names from the text alone."
                : $"It reads each transcript and writes a topic of 2 to 6 words. Nothing is sent. Without it, names come from the text alone. {Format.Bytes(S.Engine.NamerBytes)} to download.", end)));
    }

    private async Task GetNamer()
    {
        if (await S.Engine.DownloadNamerAsync() is { } why) shell.Say($"The model for names was not downloaded: {why}", Tone.Bad);
        await Look();
    }

    // MARK: what is on the disk

    private void Stored(StackPanel box)
    {
        Head(box, "On this PC");
        if (stored is null) { box.Children.Add(Ui.Card(new Row(Icons.Folder, "Reading the downloaded models…"))); return; }
        if (stored.Problem is { } problem) { box.Children.Add(Ui.Card(new Row(Icons.Warning, "The downloaded models could not be read", problem))); return; }
        if (stored.Items.Count == 0) { box.Children.Add(Ui.Card(new Row(Icons.Folder, "Nothing downloaded yet", "Models appear here when they are on this PC."))); return; }
        List<UIElement> rows = [new Row(Icons.Folder, "Downloaded", stored.UnusedBytes > 0 ? $"{Format.Bytes(stored.UnusedBytes)} not in use" : "Every download is in use", Value(Format.Bytes(stored.TotalBytes)))];
        foreach (var item in stored.Items)
        {
            FrameworkElement end = Value(Format.Bytes(item.Bytes));
            if (item.CanRemove)
            {
                var remove = Ui.Button("Remove", () => _ = Remove(item)).Named($"Remove {item.Name}, {item.Role}");
                remove.IsEnabled = !busy;
                end = Ui.Across(12, end, remove);
            }
            rows.Add(new Row(item.InUse ? Icons.Done : Icons.Document, item.Name, Format.Join(item.Role, item.Complete ? item.Status : "Not complete"), end));
        }
        if (stored.UnusedBytes > 0)
        {
            var all = Ui.Button("Remove unused", () => _ = Remove(null));
            all.IsEnabled = !busy;
            rows.Add(new Row(Icons.Delete, "Unused downloads", $"Frees {Format.Bytes(stored.UnusedBytes)} without changing the models in use.", all));
        }
        box.Children.Add(Ui.Card([.. rows]));
        box.Children.Add(Ui.Text("A removed model is downloaded again the next time it is needed. The one for names is not, unless you download it.", "Quiet").With(new(0, 8, 0, 0)));
    }

    private async Task Remove(StoredModel? one)
    {
        if (busy || stored is null) return;
        var yes = await shell.Ask(one is null ? "Remove unused downloads?" : $"Remove {one.Name}?",
            one is null ? $"This frees {Format.Bytes(stored.UnusedBytes)}. Models in use stay." : one.Role == "Lecture naming" ? "Its files leave this PC. Names then come from the text alone." : "Its files leave this PC. It is downloaded again when it is needed.", "Remove", danger: true);
        if (!yes) return;
        busy = true;
        Fill();
        var why = one is null ? await S.Engine.RemoveUnusedAsync() : await S.Engine.RemoveModelAsync(one.Id);
        busy = false;
        if (why is not null) shell.Say($"It was not removed. {why}", Tone.Bad);
        await Look();
        Fill();
    }
}
