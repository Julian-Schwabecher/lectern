// The name of a lecture as a line of text with blocks in it: type what stays the same, click or drag a block in. With
// the keyboard: Ctrl and an arrow move a block, Delete removes it.
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Pages;

public sealed class NamingEditor : StackPanel
{
    private sealed record Dragged(string Block, int From);   // From: its place in the name, or -1 out of the list below

    private readonly ComboBox presets = new() { HorizontalAlignment = HorizontalAlignment.Stretch };
    private readonly TextBlock preview = Ui.Text("", "Strong");
    private readonly WrapPanel line = new(), blocks = new();
    private readonly Border box = new() { MinHeight = 56, CornerRadius = new(4), BorderThickness = new(1), Padding = new(8, 6, 8, 6) };
    private readonly List<TextBox> texts = [];
    private NamingLine name;
    private string preset;
    private IReadOnlyList<string>? custom;   // comes back when another scheme was only looked at
    private int gap;
    private bool filling;

    public NamingEditor(NamingScheme from)
    {
        MaxWidth = 620;
        preset = from.Preset;
        name = new(from.ForEditor());
        gap = name.Blocks.Count;
        if (preset == "custom") custom = name.Tokens;
        foreach (var one in NamingScheme.Presets) presets.Items.Add(new ComboBoxItem { Content = one.Name, Tag = one.Id });
        presets.Named("Naming scheme");
        presets.SelectionChanged += (_, _) => { if (!filling && presets.SelectedItem is ComboBoxItem { Tag: string id }) Pick(id); };
        AutomationProperties.SetLiveSetting(preview, AutomationLiveSetting.Polite);
        box.SetResourceReference(Border.BackgroundProperty, "ControlFillColorDefaultBrush");
        box.SetResourceReference(Border.BorderBrushProperty, "ControlStrongStrokeColorDefaultBrush");
        box.Child = line;
        box.AllowDrop = true;
        box.DragOver += Over;
        box.Drop += Dropped;

        Children.Add(presets);
        Children.Add(Ui.Text("Example", "Quiet").With(new(0, 16, 0, 2)));
        Children.Add(preview);
        Children.Add(Ui.Text("Name", "Quiet").With(new(0, 16, 0, 4)));
        Children.Add(box);
        Children.Add(Ui.Text("Type what stays the same between the blocks. Click a block below to add it where you typed last, or drag it in. Drag a block to move it, or use Ctrl and an arrow key.", "Quiet").With(new(0, 4, 0, 0)));
        Children.Add(Ui.Text("Blocks", "Quiet").With(new(0, 16, 0, 4)));
        Children.Add(blocks);
        Fill();
    }

    /// <summary>What is on the screen.</summary>
    public NamingScheme Scheme => preset == "custom" ? new("custom", NamingScheme.Clean(name.Tokens)) : new(preset, NamingScheme.PresetOf(preset).Tokens);

    /// <summary>Why this can't be the name, or null.</summary>
    public string? Problem() => name.Blocks.Any(NamingScheme.IsField) ? null : "Add at least one block, or every lecture has the same name.";

    private void Pick(string id)
    {
        if (preset == "custom") custom = name.Tokens;
        preset = id;
        if (id != "custom") name = new(new NamingScheme(id, NamingScheme.PresetOf(id).Tokens).ForEditor());
        else if (custom is not null) name = new(custom);   // else the custom one starts from the name that is there
        gap = name.Blocks.Count;
        Fill();
    }

    /// <summary>Another name than any scheme's is a custom one.</summary>
    private void Changed()
    {
        preset = "custom";
        Say();
    }

    private void Say()
    {
        filling = true;
        presets.SelectedItem = presets.Items.OfType<ComboBoxItem>().First(i => (string)i.Tag == preset);
        filling = false;
        preview.Text = name.Blocks.Count == 0 && name.Texts[0].Trim() == "" ? "Nothing yet" : Scheme.Preview();
        blocks.Children.Clear();
        foreach (var (id, called) in NamingScheme.Fields.Concat(NamingScheme.Formats))
        {
            var used = name.Uses(id);
            var add = Ui.Button(called, () => Put(id, gap)).With(new(0, 0, 8, 8));
            add.IsEnabled = !used;
            AutomationProperties.SetName(add, used ? $"{called}, already in the name" : $"Add {called}");
            Drags(add, new(id, -1));
            blocks.Children.Add(add);
        }
    }

    private void Fill(int focusBlock = -1, int focusText = -1)
    {
        line.Children.Clear();
        texts.Clear();
        FrameworkElement? focus = null;
        for (var i = 0; i < name.Texts.Count; i++)
        {
            var at = i;
            var last = i == name.Texts.Count - 1;
            var text = new TextBox { Text = name.Texts[i], MinWidth = last ? 60 : 24, MinHeight = 28, Padding = new(4, 3, 4, 3), Margin = new(0, 2, 0, 2) }
                .Named(name.Blocks.Count == 0 ? "Text of the name" : i == 0 ? $"Text before {Called(0)}" : $"Text after {Called(i - 1)}");
            text.GotKeyboardFocus += (_, _) => gap = at;
            text.TextChanged += (_, _) =>
            {
                name.Type(at, text.Text);
                if (text.Text != name.Texts[at])
                {
                    var caret = text.CaretIndex;
                    text.Text = name.Texts[at];   // a character that no file name can have
                    text.CaretIndex = Math.Min(caret, text.Text.Length);
                    return;
                }
                gap = at;
                Changed();
            };
            texts.Add(text);
            line.Children.Add(text);
            if (i == focusText) focus = text;
            if (last) break;
            var chip = Chip(i);
            line.Children.Add(chip);
            if (i == focusBlock) focus = chip;
        }
        Say();
        if (focus is not null) Dispatcher.BeginInvoke(() => focus.Focus(), DispatcherPriority.Input);
    }

    private string Called(int block) => NamingScheme.NameOf(name.Blocks[block]);

    /// <summary>A border that a screen reader can see.</summary>
    private sealed class Block : Border
    {
        protected override System.Windows.Automation.Peers.AutomationPeer OnCreateAutomationPeer() => new System.Windows.Automation.Peers.FrameworkElementAutomationPeer(this);
    }

    private Block Chip(int at)
    {
        var words = new TextBlock { Text = Called(at), VerticalAlignment = VerticalAlignment.Center };
        words.SetResourceReference(TextBlock.ForegroundProperty, "TextFillColorPrimaryBrush");
        var remove = Ui.IconButton(Icons.Close, $"Remove {Called(at)}", () => Remove(at));
        (remove.FontSize, remove.Width, remove.Height, remove.MinHeight, remove.MinWidth, remove.Padding, remove.IsTabStop) = (9, 20, 20, 0, 0, new(0), false);
        var chip = new Block
        {
            Child = Ui.Across(4, words, remove), CornerRadius = new(4), BorderThickness = new(1), Padding = new(8, 2, 2, 2), Margin = new(2), MinHeight = 28,
            Focusable = true, Cursor = Cursors.SizeAll, ToolTip = "Drag to move, Delete to remove",
        };
        chip.SetResourceReference(Border.BackgroundProperty, "SelectedBackBrush");
        chip.SetResourceReference(Border.BorderBrushProperty, "AccentFillColorDefaultBrush");
        chip.SetResourceReference(FocusVisualStyleProperty, "DefaultControlFocusVisualStyle");
        chip.Named($"{Called(at)}, block {at + 1} of {name.Blocks.Count}");
        KeyboardNavigation.SetIsTabStop(chip, true);
        chip.KeyDown += (_, e) =>
        {
            var ctrl = Keyboard.Modifiers == ModifierKeys.Control;
            if (e.Key is Key.Delete or Key.Back) Remove(at);
            else if (ctrl && e.Key == Key.Left && at > 0) Move(at, at - 1, at - 1);
            else if (ctrl && e.Key == Key.Right && at < name.Blocks.Count - 1) Move(at, at + 2, at + 1);
            else return;
            e.Handled = true;
        };
        Drags(chip, new(name.Blocks[at], at));
        return chip;
    }

    private void Put(string block, int where)
    {
        if (!name.Insert(block, where)) return;
        gap = Math.Min(where, name.Blocks.Count - 1) + 1;
        Changed();
        Fill(focusText: gap);
    }

    private void Remove(int block)
    {
        name.Remove(block);
        gap = block;
        Changed();
        Fill(focusText: block);
    }

    private void Move(int block, int to, int focus)
    {
        name.Move(block, to);
        gap = Math.Min(gap, name.Blocks.Count);
        Changed();
        Fill(focusBlock: focus);
    }

    // MARK: dragging

    private static void Drags(FrameworkElement from, Dragged what)
    {
        Point? start = null;
        // Preview: a button takes the mouse for itself.
        from.PreviewMouseLeftButtonDown += (_, e) => start = e.GetPosition(from);
        from.PreviewMouseLeftButtonUp += (_, _) => start = null;
        from.PreviewMouseMove += (_, e) =>
        {
            if (start is not { } s || e.LeftButton != MouseButtonState.Pressed) return;
            var now = e.GetPosition(from);
            if (Math.Abs(now.X - s.X) < SystemParameters.MinimumHorizontalDragDistance && Math.Abs(now.Y - s.Y) < SystemParameters.MinimumVerticalDragDistance) return;
            start = null;
            Mouse.Capture(null);
            DragDrop.DoDragDrop(from, new DataObject(typeof(Dragged), what), DragDropEffects.Move);
        };
    }

    private static Dragged? What(DragEventArgs e) => e.Data.GetData(typeof(Dragged)) as Dragged;

    private void Over(object sender, DragEventArgs e)
    {
        if (What(e) is null) return;
        e.Effects = DragDropEffects.Move;
        e.Handled = true;
        // Where it would go: the field there gets the caret.
        texts[Nearest(e.GetPosition(line))].Focus();
    }

    private void Dropped(object sender, DragEventArgs e)
    {
        if (What(e) is not { } what) return;
        e.Handled = true;
        var to = Nearest(e.GetPosition(line));
        // After the drag has ended: this makes the block it began on anew.
        Dispatcher.BeginInvoke(() =>
        {
            if (what.From < 0) Put(what.Block, to);
            else if (what.From < name.Blocks.Count) Move(what.From, to, to > what.From ? to - 1 : to);
        });
    }

    private int Nearest(Point at)
    {
        double Away(TextBox text)
        {
            var place = text.TransformToAncestor(line).TransformBounds(new(0, 0, text.ActualWidth, text.ActualHeight));
            return Math.Max(0, Math.Max(place.Left - at.X, at.X - place.Right)) + 20 * Math.Max(0, Math.Max(place.Top - at.Y, at.Y - place.Bottom));
        }
        return Enumerable.Range(0, texts.Count).MinBy(i => Away(texts[i]));
    }
}
