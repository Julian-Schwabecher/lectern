// Correcting a paragraph of the transcript where it stands: the box, and the card below the page that says it is saved
// and offers the changed word to the class's word list.
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed class CorrectionEditor : Border
{
    private const string Help = "Enter saves, Esc cancels";
    private readonly TextBox box = new() { TextWrapping = TextWrapping.Wrap, AcceptsReturn = true, MaxHeight = 260, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
    private readonly TextBlock hint = Ui.Text(Help, "Quiet");
    private readonly Button save, cancel;
    private readonly Typed about;
    private bool saving;

    public event Action<Typed>? Save;
    public event Action? Cancel;

    public CorrectionEditor(Typed typed)
    {
        about = typed;
        box.Text = typed.Text;
        box.Named($"Paragraph at {Format.SpokenTime(typed.Time)}");
        // English only, as Windows has it: the red line is a hint, and what is typed is what is saved.
        box.SpellCheck.IsEnabled = false;
        save = Ui.Button("Save", Send, "AccentButtonStyle");
        cancel = Ui.Button("Cancel", () => Cancel?.Invoke());
        hint.VerticalAlignment = VerticalAlignment.Center;
        AutomationProperties.SetLiveSetting(hint, AutomationLiveSetting.Polite);
        var foot = new DockPanel { Margin = new(0, 8, 0, 0) };
        var buttons = Ui.Across(8, cancel, save);
        DockPanel.SetDock(buttons, Dock.Right);
        foot.Children.Add(buttons);
        foot.Children.Add(hint);
        Child = new StackPanel { Children = { box, foot } };
        Margin = new(0, 4, 0, 4);
        box.TextChanged += (_, _) => Refresh();
        PreviewKeyDown += OnKey;
        Refresh();
    }

    public Typed Now => about with { Text = box.Text };
    public double TextSize { set => box.FontSize = value; }

    public bool Saving
    {
        get => saving;
        set
        {
            saving = value;
            box.IsReadOnly = value;
            cancel.IsEnabled = !value;
            Hint(value ? "Saving…" : Help, false);
            Refresh();
        }
    }

    private void Hint(string text, bool bad)
    {
        hint.Text = text;
        hint.SetResourceReference(TextBlock.ForegroundProperty, bad ? "SystemFillColorCriticalBrush" : "TextFillColorSecondaryBrush");
    }

    /// <summary>It was not saved. What was typed stays.</summary>
    public void Fail(string why)
    {
        Saving = false;
        Hint(why, true);
        Take();
    }

    /// <summary>For a test, and for the text of another version.</summary>
    public string Text { get => box.Text; set => box.Text = value; }

    public void Take(int word = -1)
    {
        // Not in the tree yet when the row has just been made.
        Dispatcher.BeginInvoke(() =>
        {
            box.Focus();
            if (word < 0) return;
            var at = 0;
            foreach (var token in box.Text.Split(' '))
            {
                if (word-- == 0) { box.Select(at, token.Length); return; }
                at += token.Length + 1;
            }
        }, System.Windows.Threading.DispatcherPriority.Input);
    }

    private void Refresh() => save.IsEnabled = !saving && Now is { Changed: true, Says: true };

    private void Send()
    {
        if (save.IsEnabled) Save?.Invoke(Now);
        else if (!saving && !Now.Changed) Cancel?.Invoke();
        else if (!saving) Hint("A paragraph needs at least one word.", true);
    }

    private void OnKey(object sender, KeyEventArgs e)
    {
        // Not while an input method has the key, which then arrives as another one.
        if (e.Key == Key.Enter && e.OriginalSource == box) { Send(); e.Handled = true; }   // a paragraph has no lines of its own
        else if (e.Key == Key.Escape && !saving) { Cancel?.Invoke(); e.Handled = true; }
    }
}

/// <summary>At the foot of the page after a correction: that it is saved, and what the word list could get.</summary>
public sealed class CorrectionCard : Border
{
    private readonly LecternPaths paths;
    private readonly StackPanel stack = new();
    private readonly List<WordOffer> offers;
    private WordListChange? change;

    public CorrectionCard(LecternPaths paths, string said, Action? undo, IReadOnlyList<WordOffer> offers, Action close)
    {
        (this.paths, this.offers) = (paths, [.. offers]);
        SetResourceReference(StyleProperty, "Card");
        Padding = new(16, 10, 12, 12);
        Margin = new(16, 0, 16, 12);
        var x = Ui.IconButton(Icons.Close, "Close", close);
        x.FontSize = 12;
        var line = Line(Ui.Text(said), undo is null ? [x] : [Ui.Button("Undo", undo), x]);
        AutomationProperties.SetLiveSetting(line.Children[1], AutomationLiveSetting.Polite);
        stack.Children.Add(line);
        Child = new ScrollViewer { Content = stack, MaxHeight = 230, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false };
        ShowOffer();
    }

    /// <summary>Text at the left, buttons at the right.</summary>
    private static DockPanel Line(TextBlock text, params Button[] buttons)
    {
        var line = new DockPanel();
        var right = Ui.Across(8, [.. buttons]);
        right.Margin = new(12, 0, 0, 0);
        DockPanel.SetDock(right, Dock.Right);
        text.VerticalAlignment = VerticalAlignment.Center;
        line.Children.Add(right);
        line.Children.Add(text);
        return line;
    }

    private void Add(FrameworkElement part, double gap = 6) => stack.Children.Add(part.With(new(0, gap, 0, 0)));
    /// <summary>Only the first line, which says that the correction is saved.</summary>
    private void Clear() => stack.Children.RemoveRange(1, stack.Children.Count - 1);

    private void ShowOffer()
    {
        Clear();
        if (offers.Count == 0) return;
        var offer = offers[0];
        Add(Ui.Line(), 10);
        Add(Ui.Text(offer.Replaces is null ? $"Add this to the {offer.Class} word list?" : $"Change this line in the {offer.Class} word list?", "Strong"), 10);
        var written = Ui.Text(offer.Both ?? offer.TermOnly ?? "");
        written.FontFamily = new("Cascadia Mono, Consolas");
        Add(written);
        if (offer.Replaces is { } before) Add(Ui.Text($"Now: {before}", "Quiet"));
        Add(Ui.Text(offer.Note, "Quiet"));
        var buttons = new WrapPanel();
        if (offer.Both is { } both) buttons.Children.Add(Ui.Button(offer.Replaces is null ? "Add" : "Change", () => Write(both, offer.Replaces), "AccentButtonStyle").With(new(0, 4, 8, 0)));
        if (offer.TermOnly is { } term) buttons.Children.Add(Ui.Button(offer.Both is null ? "Add" : $"Only “{offer.Term}”", () => Write(term, null), offer.Both is null ? "AccentButtonStyle" : null).With(new(0, 4, 8, 0)));
        buttons.Children.Add(Ui.Button("Not now", () => { offers.RemoveAt(0); ShowOffer(); }).With(new(0, 4, 0, 0)));
        Add(buttons);
    }

    private void Write(string line, string? replacing)
    {
        var cls = offers[0].Class;
        Clear();
        try { change = WordOffers.Add(paths, cls, line, replacing); }
        catch (Exception e) when (e is InvalidOperationException || Files.IsBusy(e)) { Add(Ui.Text(e.Message, "Body", "SystemFillColorCriticalBrush")); return; }
        offers.RemoveAt(0);
        var back = Ui.Button("Take back", TakeBack);
        Add(Line(Ui.Text($"In the {cls} word list now: {line}"), offers.Count == 0 ? [back] : [back, Next()]), 10);
    }

    private Button Next() => Ui.Button("Next word", ShowOffer, "AccentButtonStyle");

    private void TakeBack()
    {
        if (change is not { } made) return;
        change = null;
        Clear();
        var text = Ui.Text(WordOffers.TakeBack(made) ? "Taken out of the word list again." : $"The word list was changed since. Take the line out by hand: {made.Line}");
        Add(Line(text, offers.Count == 0 ? [] : [Next()]), 10);
    }
}
