// What somebody changes in the open lecture: a paragraph, the name of a speaker, its slides.
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using Lectern.App.Main;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed partial class Reader
{
    private enum Way { New, Undo, Redo }

    private readonly StackPanel notices = new();
    private readonly ContentControl foot = new() { Focusable = false };
    /// <summary>What was typed and not saved, by the lecture it is in. It is there again when that one is opened.</summary>
    private readonly Dictionary<string, List<Typed>> kept = [];
    private readonly Dictionary<string, string> names = [];   // the titles of those lectures
    private readonly Stack<(Turn Now, string Old)> undo = [], redo = [];
    private CorrectionEditor? editor;
    private string editing = "";   // the lecture it is in
    private int clicked = -1;      // the word under the pointer when the menu opened

    // MARK: what is typed is never lost

    public bool Unsaved => editor is { Now.Changed: true } || kept.Count > 0;

    /// <summary>For whoever ends Lectern: false to go back to what was typed.</summary>
    public async Task<bool> MayLeave()
    {
        if (editor is { Saving: true })
        {
            // It is on its way to the files, so there is nothing to ask yet.
            for (var i = 0; i < 100 && editor is { Saving: true }; i++) await Task.Delay(100);
        }
        LeaveEditor();
        if (kept.Count == 0) return true;
        // Also of a lecture that is not listed: its disk may only be unplugged.
        var titles = kept.Keys.Select(id => $"“{names.GetValueOrDefault(id, "a lecture")}”");
        if (await shell.Ask("Discard your corrections?", $"What you typed in {string.Join(", ", titles)} is not saved.", "Discard", danger: true))
        {
            kept.Clear();
            return true;
        }
        if (shell.S.Library.Lectures.FirstOrDefault(l => kept.ContainsKey(l.Id)) is { } there) shell.OpenLecture(there);
        else shell.Say("That lecture is not there just now. Is its disk connected? What you typed is kept while Lectern runs.", Tone.Warning);
        return false;
    }

    /// <summary>Another lecture or another paragraph comes: what was typed is put aside.</summary>
    private void LeaveEditor()
    {
        if (editor is not { } was) return;
        var now = was.Now;
        Forget(now, editing);
        if (now.Changed)
        {
            if (!kept.TryGetValue(editing, out var list)) kept[editing] = list = [];
            list.Add(now);
        }
        RemoveEditor();
    }

    private void Forget(Typed typed, string id)
    {
        if (!kept.TryGetValue(id, out var list)) return;
        list.RemoveAll(t => t.Same(typed));
        if (list.Count == 0) kept.Remove(id);
    }

    private void RemoveEditor()
    {
        if (editor is not { } was) return;
        var row = EditedRow();
        editor = null;
        (was.Parent as Panel)?.Children.Remove(was);
        View(row)?.Build();
    }

    /// <summary>What was put aside in this lecture last, in its paragraph again.</summary>
    private void Again(bool take = false)
    {
        if (editor is null && Lecture is { } l && Text is not null && kept.TryGetValue(l.Id, out var list)) Edit(list[^1], take);
    }

    // MARK: the field

    private static Typed Typing(ReaderRow row) => Typed.Of(row.From!, row.FirstToken, row.EndToken, row.Time);

    /// <summary>Its paragraph. When the lecture was written again meanwhile, the one that is said at that time.</summary>
    private int EditedRow()
    {
        if (editor?.Now is not { } at || Text is not { } text) return -1;
        var last = -1;
        for (var i = 0; i < text.Rows.Count; i++)
        {
            if (text.Rows[i] is not { Kind: RowKind.Text, From: { } turn } row) continue;
            if (turn.Start == at.Turn.Start && turn.Own == at.Turn.Own && Typing(row).From == at.From) return i;
            if (row.Time <= at.Time || last < 0) last = i;
        }
        return last;
    }

    public FrameworkElement? EditorIn(ReaderRow row)
    {
        if (editor is null || EditedRow() is not (>= 0 and var at) || !ReferenceEquals(Text!.Rows[at], row)) return null;
        editor.TextSize = TextSize;
        return editor;
    }

    private void Edit(Typed typed, bool take = true, int word = -1)
    {
        var one = editor = new(typed);
        editing = Lecture!.Id;
        names[editing] = Lecture.Title;
        one.Cancel += () => { if (one == editor) { Forget(one.Now, editing); Close(); } };
        one.Save += now => _ = Change(now, now.Whole, Way.New, one);
        var row = EditedRow();
        View(row)?.Build();
        if (!take) return;
        follow = false;
        Scroll(row);
        View(row)?.Build();   // it may not have been on screen before
        one.Take(word);
    }

    /// <summary>Saved or cancelled. A version of the lecture that came meanwhile is shown now.</summary>
    private async void Close()
    {
        RemoveEditor();
        if (waiting) await Reload(); else Again();
        if (editor is null && !(Keyboard.FocusedElement is UIElement { IsVisible: true } e && e is TextBox)) FocusRow();
    }

    private void FocusRow()
    {
        if (list.SelectedItem is { } item && list.ItemContainerGenerator.ContainerFromItem(item) is ListBoxItem box) box.Focus(); else list.Focus();
    }

    private void Correct(ReaderRow row, int word = -1)
    {
        if (row is not { Kind: RowKind.Text, From: not null } || editor is { Saving: true }) return;
        var typed = Typing(row);
        if (editor is { } open && open.Now.Same(typed)) { open.Take(); return; }
        LeaveEditor();
        player?.Pause();
        list.SelectedItem = row;
        var left = kept.GetValueOrDefault(Lecture!.Id)?.FirstOrDefault(t => t.Same(typed));
        // Maths is one piece on the page and many words in the field.
        var extra = row.Text.StartsWith("[unclear]") && !row.From.Stored.TrimStart().StartsWith("[unclear]") ? 1 : 0;
        Edit(left ?? typed, true, left is null && word >= 0 && row.Stretches.All(s => s.Latex is null) ? Math.Max(0, word - extra) : -1);
    }

    /// <summary>The paragraph that is picked, being said, or at the top of the page.</summary>
    public void CorrectParagraph()
    {
        if (Text is null || Lecture is null) return;
        transcriptTab.IsChecked = true;
        if (editor is { } open) { Scroll(EditedRow()); open.Take(); return; }
        var said = player is { Playing: true } || timeline.Time > 0 ? Text.At(timeline.Time).Row : -1;
        var row = (list.SelectedItem as ReaderRow is { Kind: RowKind.Text } picked ? picked : null) ?? (said >= 0 ? Text.Rows[said] : null)
            ?? (Top() is { Kind: RowKind.Text } top ? top : null) ?? Text.Rows.FirstOrDefault(r => r.Kind == RowKind.Text);
        if (row is not null) Correct(row);
    }

    // MARK: saving

    /// <summary>Gives a turn another text in every file of the lecture. `from`: the field it was typed in. Undo and the menu have
    /// none, and what is being typed meanwhile has nothing to do with them.</summary>
    private async Task Change(Typed what, string whole, Way way, CorrectionEditor? from = null)
    {
        if (Text is null || Lecture is not { } lecture) return;
        var (open, old) = (Text.Transcript, what.Turn.Stored);
        if (from is not null) from.Saving = true; else if (editor is not { Saving: true }) LeaveEditor(); else return;
        foot.Content = null;
        var answer = await shell.S.Library.CorrectAsync(open, what.Turn, whole);
        if (answer.Ok && from is not null) Forget(what, lecture.Id);
        if (Lecture?.Id != lecture.Id)
        {
            // Another lecture is open now.
            if (!answer.Ok) shell.Say($"The correction in “{lecture.Title}” is not saved. {answer.Problem} What you typed is still there.", Tone.Bad, "Open", () => shell.OpenLecture(lecture));
            return;
        }
        if (!answer.Ok && from is not null && from == editor) { from.Fail(answer.Problem!); return; }
        if (from is not null && from == editor) RemoveEditor(); else if (editor is not { Saving: true }) LeaveEditor();
        await Reload(settle: text =>
        {
            // Typed in another paragraph of this turn before: it is about the text that is there now.
            if (answer.Ok && Find(text, what.Turn.Start, whole) is { } now && kept.TryGetValue(lecture.Id, out var others))
                for (var i = 0; i < others.Count; i++) others[i] = others[i].After(what.Turn, now);
        });
        if (Lecture?.Id != lecture.Id) return;
        if (!answer.Ok) { Card(answer.Problem!, null, []); return; }
        var here = Text is { } fresh ? Find(fresh, what.Turn.Start, whole) : null;
        if (here is not null)
        {
            (way == Way.Undo ? redo : undo).Push((here, old));
            if (way == Way.New) redo.Clear();
        }
        IReadOnlyList<WordOffer> offers = [];
        if (way == Way.New && shell.S.Spelling is { } spelling && open.Language == "en" && lecture.Class is { Length: > 0 } cls && whole != what.Turn.Was)
        {
            try { offers = await Task.Run(() => WordOffers.For(old, whole, cls, shell.S.Paths, spelling)); }
            catch (Exception e) { Log.Write($"window: {e}"); }   // the correction is saved, which is what counts
            if (Lecture?.Id != lecture.Id) return;
        }
        Card(way == Way.Undo ? "Put back in the transcript, the subtitles and the JSON." : "Corrected in the transcript, the subtitles and the JSON.",
            here is not null && way != Way.Undo ? () => _ = Step(undo, Way.Undo) : null, offers);
        if (editor is null) FocusRow();
    }

    private static Turn? Find(ReaderText text, double start, string whole) =>
        text.Transcript.Turns.FirstOrDefault(t => Math.Abs(t.Start - start) < 0.01 && Typed.Tidy(t.Stored) == Typed.Tidy(whole));

    private void Card(string said, Action? back, IReadOnlyList<WordOffer> offers) =>
        foot.Content = new CorrectionCard(shell.S.Paths, said, back, offers, () => foot.Content = null);

    private async Task Step(Stack<(Turn Now, string Old)> steps, Way way)
    {
        if (editor is { Saving: true } || stepping || Text is not { } text || !steps.TryPop(out var step)) return;
        if (Find(text, step.Now.Start, step.Now.Stored) is not { } turn)
        {
            shell.Say("That paragraph was written again since, so this can't be taken back here.", Tone.Warning);
            return;
        }
        stepping = true;
        try { await Change(new(turn, 0, 0, turn.Start, ""), step.Old, way); }
        finally { stepping = false; }
    }
    private bool stepping;

    /// <summary>The same lecture from its files again.</summary>
    private async Task Reload(Action<ReaderText>? settle = null)
    {
        if (Lecture is not { } lecture) return;
        waiting = false;
        settling = settle;
        await Open(shell.S.Library.Lectures.FirstOrDefault(l => l.Id == lecture.Id) ?? lecture);
        settling = null;
    }
    private Action<ReaderText>? settling;
    /// <summary>The lecture was written again while somebody typed. The page waits until that is saved or cancelled.</summary>
    private bool waiting;

    // MARK: right-click

    private void FillMenu(ContextMenu menu)
    {
        menu.Items.Clear();
        if (list.SelectedItem is not ReaderRow row) return;
        menu.Items.Add(RecordControl.Item("Play from here", Icons.Play, () => Hear(row.Time), "Enter"));
        menu.Items.Add(RecordControl.Item("Copy", Icons.Copy, CopyPicked, "Ctrl+C"));
        if (row.From is not { } turn) return;
        var word = clicked;
        menu.Items.Add(new Separator());
        menu.Items.Add(RecordControl.Item("Correct paragraph…", Icons.Edit, () => Correct(row, word), "Ctrl+Shift+E"));
        if (turn.Was is { } was) menu.Items.Add(RecordControl.Item("Put back what Lectern heard", Icons.Retry, () => _ = Change(Typing(row), was, Way.New)));
        menu.Items.Add(RecordControl.Item($"Rename {turn.Speaker}…", Icons.Rename, () => NameSpeaker(row)));
        if (turn.Label is { } own) menu.Items.Add(RecordControl.Item($"Use “{own}” again", null, () => _ = GiveName(turn, "", all: true)));
    }

    private static int WordUnderPointer()
    {
        for (var at = Mouse.DirectlyOver as DependencyObject; at is Visual; at = VisualTreeHelper.GetParent(at))
            if (at is WordText words) return words.WordAt(Mouse.GetPosition(words));
        return -1;
    }

    // MARK: who speaks

    public async void NameSpeaker(ReaderRow row)
    {
        if (row.From is not { } turn || Text is not { } text || Lecture is not { } lecture) return;
        var others = text.Transcript.Turns.Where(t => t.Speaker == turn.Speaker && t.Own != turn.Own).Select(t => t.Own).Distinct().ToList();
        var box = new TextBox { Text = turn.Label is null ? "" : turn.Speaker, MaxLength = 200, MinWidth = 320 }.Named("Name");
        var all = new CheckBox { Content = Ui.Text($"Also {And(others)}, with the same name"), IsChecked = true, Margin = new(0, 8, 0, 0), Visibility = others.Count > 0 ? Visibility.Visible : Visibility.Collapsed };
        all.Named("Also the others with the same name");
        var form = new StackPanel();
        form.Children.Add(box);
        form.Children.Add(all);
        form.Children.Add(Ui.Text("The name changes everywhere in this lecture, and only in this one." + (turn.Label is { } own ? $" Leave it empty to use “{own}” again." : ""), "Quiet").With(new(0, 8, 0, 0)));
        var problem = Ui.Text("", "Body", "SystemFillColorCriticalBrush").With(new(0, 8, 0, 0));
        problem.Visibility = Visibility.Collapsed;
        form.Children.Add(problem);
        box.Loaded += (_, _) => { box.Focus(); box.SelectAll(); };
        while (true)
        {
            // Emptied, the name goes. That is nothing to save where there is none.
            if (!await shell.Show($"Who is {turn.Speaker}?", form, "Save", () => box.Text.Trim() == "" && turn.Label is null ? "Type a name." : null)) return;
            if (Lecture?.Id != lecture.Id) return;
            if (await GiveName(turn, box.Text.Trim(), others.Count > 0 && all.IsChecked == true, quiet: true) is not { } why) return;
            // What was typed stays.
            (problem.Text, problem.Visibility) = (why, Visibility.Visible);
            (form.Parent as Panel)?.Children.Remove(form);
        }
    }

    private static string And(IReadOnlyList<string> names) => names.Count < 2 ? string.Concat(names) : $"{string.Join(", ", names.Take(names.Count - 1))} and {names[^1]}";

    /// <summary>What went wrong, or null.</summary>
    private async Task<string?> GiveName(Turn turn, string name, bool all, bool quiet = false)
    {
        if (Text is not { } text || Lecture is not { } lecture) return null;
        var answer = await shell.S.Library.NameSpeakerAsync(text.Transcript, turn, name, all);
        if (!answer.Ok && !quiet) shell.Say(answer.Problem!, Tone.Bad);
        if (answer.Ok) await Edited(lecture);
        return answer.Problem;
    }

    /// <summary>An edit keeps the dates of the files, so nothing else would show it.</summary>
    private async Task Edited(Lecture lecture)
    {
        if (Lecture?.Id != lecture.Id) return;
        if (editor is { Saving: true }) { waiting = true; return; }
        LeaveEditor();
        await Reload();
    }

    // MARK: what the accurate pass could not place

    private void FillNotices(Transcript t)
    {
        notices.Children.Clear();
        if (t.UnplacedNames is { Count: > 0 } names)
            notices.Children.Add(new Notice(Tone.Info, "", $"Lectern could not tell for sure who {And([.. names.Select(n => $"“{n}”")])} {(names.Count == 1 ? "is" : "are")} in the accurate version. Click a speaker’s name to set it again.",
                Ui.Button("Dismiss", () => _ = Dismiss("name"))).With(new(24, 0, 16, 8)));
        if (t.UnplacedTexts is not { Count: > 0 } texts) return;
        var places = new StackPanel();
        foreach (var left in texts)
        {
            var link = Ui.Button("", () => Seek(left.Time), "LinkButton");
            var what = Ui.Text($"{Format.Time(left.Time)}  {Changed(left)}", "Quiet", "AccentTextFillColorPrimaryBrush");
            link.Content = what;
            link.HorizontalAlignment = HorizontalAlignment.Left;
            places.Children.Add(link.Named($"{Format.SpokenTime(left.Time)}, {Changed(left)}"));
        }
        notices.Children.Add(new Notice(Tone.Info, "", $"The accurate version says something else where you corrected the draft, so Lectern left it alone. Your {(texts.Count == 1 ? "correction" : "corrections")}:",
            Ui.Button("Dismiss", () => _ = Dismiss("text"))).With(new(24, 0, 16, 0)));
        notices.Children.Add(new ScrollViewer { Content = places, MaxHeight = 96, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false, Margin = new(24, 0, 16, 8) });
    }

    private static string Changed(UnplacedText left)
    {
        var all = WordOffers.Changes(left.Heard, left.Said).Take(3).Select(c =>
        {
            var (heard, said) = (string.Join(" ", c.Heard), string.Join(" ", c.Said));
            return heard == "" ? $"“{said}” added" : said == "" ? $"“{heard}” taken out" : $"“{heard}” to “{said}”";
        }).ToList();
        return all.Count == 0 ? "punctuation" : string.Join(", ", all);
    }

    private async Task Dismiss(string kind)
    {
        if (Text is not { } text || Lecture is not { } lecture) return;
        var answer = await shell.S.Library.ForgetUnplacedAsync(text.Transcript, kind);
        if (answer.Ok) await Edited(lecture); else shell.Say(answer.Problem!, Tone.Bad);
    }

    // MARK: slides

    private Button slides = null!;
    private Border deckDrop = null!;

    private void BuildSlides(Panel tools)
    {
        slides = Ui.IconButton(Icons.Document, "Slides", () => { });
        slides.Click += (_, _) =>
        {
            if (Text is null) return;
            if (Text.Transcript.Decks.Count == 0) { PickSlides(); return; }
            RecordControl.Menu(slides, [RecordControl.Item("Add slides…", Icons.Add, PickSlides), RecordControl.Item("Remove slides", Icons.Delete, () => _ = RemoveSlides())]);
        };
        tools.Children.Add(slides);
        var words = Ui.Across(12, Ui.Icon(Icons.Document, 28, "AccentTextFillColorPrimaryBrush"), Ui.Text("Drop to add the slides to this lecture", "PageTitle"));
        words.HorizontalAlignment = HorizontalAlignment.Center;
        words.VerticalAlignment = VerticalAlignment.Center;
        deckDrop = new() { Child = words, BorderThickness = new(2), Visibility = Visibility.Collapsed, IsHitTestVisible = false };
        deckDrop.SetResourceReference(Border.BackgroundProperty, "PaneSolidBrush");
        deckDrop.SetResourceReference(Border.BorderBrushProperty, "AccentFillColorDefaultBrush");
        SetRowSpan(deckDrop, 5);
        SetColumnSpan(deckDrop, 2);
        AllowDrop = true;
        DragOver += (_, e) =>
        {
            if (!TakesDrop(e)) { deckDrop.Visibility = Visibility.Collapsed; return; }   // the window looks at it
            (e.Effects, e.Handled, deckDrop.Visibility) = (DragDropEffects.Copy, true, Visibility.Visible);
        };
        DragLeave += (_, _) => deckDrop.Visibility = Visibility.Collapsed;
        Drop += (_, e) =>
        {
            deckDrop.Visibility = Visibility.Collapsed;
            if (!TakesDrop(e)) return;
            e.Handled = true;
            var files = Decks.Dropped(e);
            Dispatcher.BeginInvoke(() => _ = AddSlides(files));   // the program the files come from waits until this returns
        };
    }

    private bool TakesDrop(DragEventArgs e) => Lecture is not null && Decks.Dropped(e) is { Count: > 0 } files && files.All(Decks.Is);

    private void PickSlides()
    {
        if (Decks.Pick(Window.GetWindow(this)) is { Count: > 0 } files) _ = AddSlides(files);
    }

    public Task AddSlides(IReadOnlyList<string> files) => ChangeSlides(l => shell.S.Library.AddSlidesAsync(l, files));

    private async Task RemoveSlides()
    {
        if (await shell.Ask("Remove the slides?", "Their files go to the Recycle Bin, and the slide lines leave the transcript.", "Remove", danger: true))
            await ChangeSlides(shell.S.Library.RemoveSlidesAsync);
    }

    private async Task ChangeSlides(Func<Lecture, Task> change)
    {
        if (Lecture is not { } lecture || !slides.IsEnabled || shell.FolderWaits()) return;
        slides.IsEnabled = false;
        more.Text = "Updating slides…";   // reading a deck can take a while
        more.Visibility = Visibility.Visible;
        try { await change(lecture); }
        catch (Exception e)
        {
            Log.Write($"window: {e}");
            shell.Say(e is InvalidOperationException ? e.Message : "The slides could not be changed. The log says why.", Tone.Bad);
        }
        slides.IsEnabled = true;
        if (Lecture?.Id == lecture.Id) await Edited(lecture);
    }

    // MARK: marks

    public void StepMark(int by)
    {
        if (Text?.Transcript.Marks is not { Count: > 0 } marks) return;
        var now = Now;
        var to = by > 0 ? marks.FirstOrDefault(m => m.Time > now + 0.5) : marks.LastOrDefault(m => m.Time < now - 0.5);
        if (to is null) return;
        transcriptTab.IsChecked = true;
        Seek(to.Time);
    }
}
