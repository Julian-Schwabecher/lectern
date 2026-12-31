// How one row of the transcript is drawn. A list gives the same control to another row while it scrolls.
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using Lectern.App.Parts;

namespace Lectern.App.Pages;

/// <summary>What the rows ask of the reader they are in.</summary>
public interface IReaderState
{
    double TextSize { get; }
    /// <summary>The word being said, or -1.</summary>
    int SaidIn(ReaderRow row);
    IEnumerable<(int At, int Length, bool Current)> FoundIn(ReaderRow row);
    void Hear(double time);
    /// <summary>The field in which this paragraph is being corrected, or null.</summary>
    FrameworkElement? EditorIn(ReaderRow row);
    void NameSpeaker(ReaderRow row);
}

/// <summary>A paragraph. The word that is said and what a search found are drawn behind it, and a click on a word plays it.</summary>
public sealed class WordText : FrameworkElement
{
    private readonly TextBlock block = new() { TextWrapping = TextWrapping.Wrap };
    private readonly List<(Run Run, int At)> runs = [];
    private readonly IReaderState reader;
    private readonly ReaderRow row;
    private Point? pressed;

    public WordText(IReaderState reader, ReaderRow row)
    {
        (this.reader, this.row) = (reader, row);
        block.FontSize = reader.TextSize;
        block.LineHeight = Math.Round(reader.TextSize * 1.6);
        block.SetResourceReference(TextBlock.ForegroundProperty, "TextFillColorPrimaryBrush");
        foreach (var s in row.Stretches)
        {
            if (s.Latex is null)
            {
                var run = new Run(s.Text);
                if (s.Unsure) { run.SetResourceReference(TextElement.ForegroundProperty, "TextFillColorSecondaryBrush"); block.ToolTip ??= "Lectern is not sure of the grey words. Listen again."; }
                Add(run, s.At);
                continue;
            }
            var at = s.At;
            foreach (var part in Markdown.Formula(s.Latex, reader.TextSize).OfType<Run>()) 
            {
                // A short formula stays on one line.
                if (s.Text.Length <= 24) part.Text = part.Text.Replace(' ', '\u00a0');
                Add(part, at);
                at += part.Text.Length;
            }
            // The comma or full stop after it.
            if (at < s.At + s.Text.Length) Add(new(s.Text[(at - s.At)..]), at);
        }
        AddVisualChild(block);
        Cursor = Cursors.Hand;
        void Add(Run run, int at) { block.Inlines.Add(run); runs.Add((run, at)); }
    }

    protected override int VisualChildrenCount => 1;
    protected override Visual GetVisualChild(int index) => block;
    protected override Size MeasureOverride(Size room) { block.Measure(room); return block.DesiredSize; }
    protected override Size ArrangeOverride(Size size) { block.Arrange(new(size)); return size; }

    private TextPointer? Pointer(int at)
    {
        for (var i = runs.Count - 1; i >= 0; i--) if (runs[i].At <= at) return runs[i].Run.ContentStart.GetPositionAtOffset(Math.Min(at - runs[i].At, runs[i].Run.Text.Length));
        return null;
    }

    protected override void OnRender(DrawingContext draw)
    {
        draw.DrawRectangle(Brushes.Transparent, null, new(RenderSize));   // so a click between two lines counts as well
        foreach (var (at, length, current) in reader.FoundIn(row)) Behind(draw, at, length, "FoundBackBrush", current ? "AccentFillColorDefaultBrush" : null);
        if (reader.SaidIn(row) is >= 0 and var word && word < row.Words.Count) Behind(draw, row.Words[word].At, row.Words[word].Length, "SaidBackBrush", null);
    }

    /// <summary>A box behind these letters, on each line they are on.</summary>
    private void Behind(DrawingContext draw, int at, int length, string brush, string? edge)
    {
        // High contrast has one colour for text, so it gets a frame there and not a colour behind it.
        var contrast = Theme.HighContrast;
        var pen = contrast ? new Pen(Theme.Get(brush), edge is null && brush == "FoundBackBrush" ? 1 : 2.5) : edge is null ? null : new Pen(Theme.Get(edge), 1.5);
        Rect? line = null;
        for (var i = at; i < at + length; i++)
        {
            if (Pointer(i)?.GetCharacterRect(LogicalDirection.Forward) is not { IsEmpty: false } a || Pointer(i + 1)?.GetCharacterRect(LogicalDirection.Backward) is not { IsEmpty: false } b) continue;
            var box = new Rect(new Point(a.Left, a.Top), new Point(Math.Max(a.Left, b.Right), a.Bottom));
            if (line is { } l && box.Left >= l.Left - 1 && box.Top < l.Bottom - l.Height / 3) { line = Rect.Union(l, box); continue; }
            Draw();
            line = box;
        }
        Draw();
        void Draw()
        {
            if (line is not { } l) return;
            draw.DrawRoundedRectangle(contrast ? null : Theme.Get(brush), pen, new(l.Left - 1, l.Top + 1, l.Width + 2, Math.Max(1, l.Height - 2)), 3, 3);
        }
    }

    /// <summary>The word under this point, or -1.</summary>
    public int WordAt(Point point)
    {
        if (block.GetPositionFromPoint(point, snapToText: true) is not { } pointer) return -1;
        var at = -1;
        foreach (var (run, start) in runs)
            if (pointer.CompareTo(run.ContentStart) >= 0 && pointer.CompareTo(run.ContentEnd) <= 0) at = start + run.ContentStart.GetOffsetToPosition(pointer);
        if (at < 0) return -1;
        var word = -1;
        for (var i = 0; i < row.Words.Count && row.Words[i].At <= at; i++) word = i;
        return word;
    }

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e) => pressed = Keyboard.Modifiers == ModifierKeys.None ? e.GetPosition(this) : null;
    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        // Not at the end of a drag, and with Ctrl or Shift the row is only picked.
        if (pressed is { } from && (e.GetPosition(this) - from).Length < 4 && WordAt(from) is >= 0 and var word) reader.Hear(row.Words[word].Start);
        pressed = null;
    }
}

/// <summary>Any row: the time at the left, then the speaker and the words, or the mark, or the slide.</summary>
public sealed class ReaderRowView : ContentControl
{
    /// <summary>Set on the list, and every row in it has it.</summary>
    public static readonly DependencyProperty ReaderProperty = DependencyProperty.RegisterAttached("Reader", typeof(IReaderState), typeof(ReaderRowView),
        new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.Inherits, (d, _) => (d as ReaderRowView)?.Build()));
    private WordText? words;

    public ReaderRowView()
    {
        Focusable = false;
        DataContextChanged += (_, _) => Build();
    }

    public void Redraw() => words?.InvalidateVisual();

    public void Build()
    {
        words = null;
        if (DataContext is not ReaderRow row || GetValue(ReaderProperty) is not IReaderState reader) { Content = null; return; }
        var grid = new Grid { ColumnDefinitions = { new() { Width = new(60) }, new() } };
        var time = Ui.Text(Format.Time(row.Time), "Quiet");
        time.TextWrapping = TextWrapping.NoWrap;
        Typography.SetNumeralAlignment(time, FontNumeralAlignment.Tabular);
        Border box = new() { Padding = new(12, 2, 12, 2), CornerRadius = new(6), Child = grid };
        if (row.Kind == RowKind.Mark)
        {
            var (_, title, icon, brush) = Marks.Of(row.Text);
            time.VerticalAlignment = VerticalAlignment.Center;
            grid.Children.Add(time);
            grid.Children.Add(Ui.Across(10, Ui.Icon(icon, 16, brush), Ui.Text(title, "Strong", brush)).At(1));
            box.Padding = new(12, 8, 12, 8);
            box.Margin = new(0, 6, 0, 6);
            box.SetResourceReference(Border.BackgroundProperty, brush.Replace("Brush", "BackBrush"));
        }
        else if (row.Kind == RowKind.Slide)
        {
            box.Margin = new(0, 4, 0, 4);
            grid.Children.Add(Ui.Text("Slides: " + row.Text, "Quiet").At(1));
        }
        else
        {
            var stack = new StackPanel();
            if (row.NewSpeaker || row.Student) stack.Children.Add(Ui.Text(row.Speaker, "Strong", row.Student ? "StudentBrush" : "TextFillColorSecondaryBrush").With(new(0, 0, 0, 0)));
            if (stack.Children.Count > 0)
            {
                var name = (TextBlock)stack.Children[0];
                name.FontSize = 13;
                name.HorizontalAlignment = HorizontalAlignment.Left;
                name.Cursor = Cursors.Hand;
                name.ToolTip = "Change this name";
                name.MouseEnter += (_, _) => name.TextDecorations = TextDecorations.Underline;
                name.MouseLeave += (_, _) => name.TextDecorations = null;
                name.MouseLeftButtonUp += (_, e) => { e.Handled = true; reader.NameSpeaker(row); };
            }
            if (reader.EditorIn(row) is { } editor)
            {
                // The list can give the paragraph to another control, and the field with what is typed goes along.
                (editor.Parent as Panel)?.Children.Remove(editor);
                stack.Children.Add(editor);
            }
            else
            {
                words = new WordText(reader, row);
                stack.Children.Add(words);
            }
            var top = row.NewSpeaker || row.Student ? 18.0 : 0;
            // On the first line of the words, whatever their size.
            time.Margin = new(0, top + Math.Max(0, reader.TextSize * 0.8 - 8), 0, 0);
            grid.Children.Add(time);
            grid.Children.Add(stack.At(1));
            box.Margin = new(0, row.NewSpeaker ? 8 : 2, 0, row.Student ? 8 : 2);
            if (row.Student) { box.Padding = new(12, 8, 12, 8); box.SetResourceReference(Border.BackgroundProperty, "StudentBackBrush"); }
        }
        Content = box;
        AutomationProperties.SetName(this, row.ToString());
    }
}
