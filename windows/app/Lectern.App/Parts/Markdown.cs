// The study notes as a page: the Markdown the engine writes (see notes.py), with what a person may add by hand. Text
// stays text: HTML and links are shown as they were written, and nothing is ever loaded.
using System.Globalization;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;

namespace Lectern.App.Parts;

public static class Markdown
{
    private enum Kind { Heading, Paragraph, Item, Quote, Code, Rule, Table }
    private sealed record Block(Kind Kind, string Text, int Level = 0, string Marker = "", List<string[]>? Rows = null);

    public static FrameworkElement Build(string markdown)
    {
        var panel = new StackPanel { Focusable = true, Background = Brushes.Transparent };
        panel.SetResourceReference(FrameworkElement.FocusVisualStyleProperty, "DefaultControlFocusVisualStyle");
        AutomationProperties.SetName(panel, "Study notes");
        Fill(panel, Read(markdown));

        // The page is not one text box, so the whole of it is what can be copied.
        var copy = new MenuItem { Header = "Copy notes", InputGestureText = "Ctrl+C" };
        void Copy()
        {
            try { Clipboard.SetDataObject(markdown, true); }
            catch (ExternalException) { new ToolTip { Content = "Couldn’t copy the notes. Try again.", PlacementTarget = panel, Placement = PlacementMode.Mouse, StaysOpen = false, IsOpen = true }.Focus(); }
        }
        copy.Click += (_, _) => Copy();
        panel.ContextMenu = new ContextMenu { Items = { copy } };
        panel.CommandBindings.Add(new CommandBinding(ApplicationCommands.Copy, (_, _) => Copy()));
        panel.MouseLeftButtonDown += (_, _) => panel.Focus();
        return panel;
    }

    /// <summary>A formula among other words: italic, its scripts smaller and above or below the line.</summary>
    public static IEnumerable<Inline> Formula(string latex, double size)
    {
        foreach (var (text, script) in Latex.Pieces(latex))
            foreach (var (part, arrow) in Arrows(text))
            {
                var run = new Run(part) { FontStyle = FontStyles.Italic, FontFamily = arrow ? symbols : slanted };
                if (script != Latex.Script.None)
                {
                    run.FontSize = size * 0.72;
                    // WPF's own Superscript hangs far above the line.
                    run.BaselineAlignment = script == Latex.Script.Up ? BaselineAlignment.TextTop : BaselineAlignment.Subscript;
                }
                yield return run;
            }
    }

    // The theme's font has no italic of its own, and a slanted upright one runs into the word after it.
    private static readonly FontFamily slanted = new("Segoe UI, Segoe UI Symbol"), symbols = new("Segoe UI Symbol, Segoe UI");

    /// <summary>The letters with the arrow of a vector over them, apart from the rest: only the symbol font can draw it.</summary>
    private static IEnumerable<(string Text, bool Arrow)> Arrows(string text)
    {
        var from = 0;
        var arrow = false;
        for (var i = 0; i < text.Length;)
        {
            var length = StringInfo.GetNextTextElementLength(text.AsSpan(i));
            var here = text.AsSpan(i, length).ContainsAnyInRange('\u20D0', '\u20FF');
            if (here != arrow && i > from) { yield return (text[from..i], arrow); from = i; }
            arrow = here;
            i += length;
        }
        if (from < text.Length) yield return (text[from..], arrow);
    }

    // The lines.

    private static readonly Regex item = new(@"^( *)([-*+]|\d{1,3}[.)])\s+(.*)$");
    private static readonly Regex heading = new(@"^(#{1,6})\s+(.*?)(\s+#+)?$");
    private static readonly Regex rule = new(@"^([-*_])( *\1){2,}$");
    private static readonly Regex divider = new(@"^\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?$");

    private static List<Block> Read(string markdown)
    {
        var lines = markdown.Replace("\r\n", "\n").Replace('\r', '\n').Replace("\t", "    ").Split('\n');
        List<Block> blocks = [];
        var more = false;   // the next line may carry on the block above
        for (var i = 0; i < lines.Length; i++)
        {
            var line = lines[i].Trim();
            if (line.Length == 0) { more = false; continue; }
            if (line.StartsWith("```"))
            {
                var code = new List<string>();
                while (++i < lines.Length && !lines[i].Trim().StartsWith("```")) code.Add(lines[i]);
                blocks.Add(new(Kind.Code, string.Join("\n", code)));
                more = false;
            }
            else if (line.StartsWith('>'))
            {
                var quoted = new List<string>();
                for (; i < lines.Length && lines[i].TrimStart().StartsWith('>'); i++)
                {
                    var inner = lines[i].TrimStart()[1..];
                    quoted.Add(inner.StartsWith(' ') ? inner[1..] : inner);
                }
                i--;
                blocks.Add(new(Kind.Quote, string.Join("\n", quoted)));
                more = false;
            }
            else if (heading.Match(line) is { Success: true } h)
            {
                // The page has the lecture's name above it already.
                if (!(blocks.Count == 0 && line.StartsWith("# Notes"))) blocks.Add(new(Kind.Heading, h.Groups[2].Value, Math.Min(3, h.Groups[1].Length)));
                more = false;
            }
            else if (rule.IsMatch(line)) { blocks.Add(new(Kind.Rule, "")); more = false; }
            else if (line.Contains('|') && i + 1 < lines.Length && lines[i + 1].Contains('|') && divider.IsMatch(lines[i + 1].Trim()))
            {
                List<string[]> rows = [Cells(line)];
                for (i += 2; i < lines.Length && lines[i].Contains('|') && lines[i].Trim().Length > 0; i++) rows.Add(Cells(lines[i].Trim()));
                i--;
                blocks.Add(new(Kind.Table, "", Rows: rows));
                more = false;
            }
            else if (item.Match(lines[i].TrimEnd()) is { Success: true } m)
            {
                var marker = m.Groups[2].Value;
                var level = m.Groups[1].Length >= 2 && blocks.Count > 0 && blocks[^1].Kind == Kind.Item ? 1 : 0;
                blocks.Add(new(Kind.Item, Whole(lines, ref i, m.Groups[3].Value), level, marker.Length > 1 || char.IsAsciiDigit(marker[0]) ? marker.TrimEnd('.', ')') + "." : level == 0 ? "•" : "◦"));
                more = true;
            }
            else
            {
                var whole = Whole(lines, ref i, line);
                if (more && blocks[^1].Kind is Kind.Paragraph or Kind.Item) blocks[^1] = blocks[^1] with { Text = blocks[^1].Text + " " + whole };
                else blocks.Add(new(Kind.Paragraph, whole));
                more = true;
            }
        }
        return blocks;
    }

    /// <summary>A formula that runs over several lines is put on one.</summary>
    private static string Whole(string[] lines, ref int i, string line)
    {
        static bool Odd(string s) => s.Count(c => c == '$') % 2 == 1;
        if (!Odd(line) && !(line.StartsWith("$$") && line.LastIndexOf("$$", StringComparison.Ordinal) == 0)) return line;
        var whole = new StringBuilder(line);
        var at = i;
        while (++at < lines.Length)
        {
            var next = lines[at].Trim();
            if (next.Length == 0 || item.IsMatch(next) || heading.IsMatch(next)) break;
            whole.Append(' ').Append(next);
            // The partner: a single $ for a single one, $$ for a block that opened with it.
            if (line == "$$" ? next.EndsWith("$$") : Odd(next)) { i = at; return whole.ToString(); }
        }
        return line;   // a dollar sign that is just a dollar sign
    }

    /// <summary>A row of a table, cut at each | that is not in code or in a formula.</summary>
    private static string[] Cells(string line)
    {
        line = line.Trim();
        if (line.StartsWith('|')) line = line[1..];
        if (line.EndsWith('|') && !line.EndsWith("\\|")) line = line[..^1];
        List<string> cells = [];
        var cell = new StringBuilder();
        var inside = '\0';
        for (var i = 0; i < line.Length; i++)
        {
            var c = line[i];
            if (c == '\\' && i + 1 < line.Length && inside == '\0' && line[i + 1] == '|') { cell.Append('|'); i++; continue; }
            if (c is '$' or '`') inside = inside == c ? '\0' : inside == '\0' ? c : inside;
            if (c == '|' && inside == '\0') { cells.Add(cell.ToString().Trim()); cell.Clear(); }
            else cell.Append(c);
        }
        cells.Add(cell.ToString().Trim());
        return [.. cells];
    }

    // The page.

    private static void Fill(Panel panel, List<Block> blocks, string? brush = null)
    {
        for (var i = 0; i < blocks.Count; i++)
        {
            var b = blocks[i];
            var last = i == blocks.Count - 1;
            FrameworkElement one = b.Kind switch
            {
                Kind.Heading => Heading(b),
                Kind.Item => Item(b, brush),
                Kind.Quote => Quote(b),
                Kind.Code => Code(b.Text),
                Kind.Rule => Ui.Line(),
                Kind.Table => Table(b.Rows!),
                _ => Paragraph(b.Text, brush),
            };
            var below = last ? 0 : b.Kind == Kind.Item && blocks[i + 1].Kind == Kind.Item ? 4 : 10;
            var above = i == 0 ? 0 : b.Kind switch { Kind.Heading => b.Level == 1 ? 14 : 10, Kind.Rule => 2, _ => 0 };
            one.Margin = new(one.Margin.Left, above, 0, b.Kind == Kind.Heading && !last ? 8 : below);
            panel.Children.Add(one);
        }
    }

    private static TextBlock Heading(Block b)
    {
        var block = Words(b.Text, b.Level == 1 ? "PageTitle" : "SectionTitle", null, b.Level == 1 ? 20 : b.Level == 2 ? 16 : 14);
        block.TextWrapping = TextWrapping.Wrap;
        if (b.Level == 2) block.FontSize = 16;
        AutomationProperties.SetHeadingLevel(block, b.Level switch { 1 => AutomationHeadingLevel.Level1, 2 => AutomationHeadingLevel.Level2, _ => AutomationHeadingLevel.Level3 });
        return block;
    }

    private static TextBlock Paragraph(string text, string? brush)
    {
        // Who wrote the notes is said quietly, and without the file's name.
        var about = text.StartsWith("Written by Claude from `", StringComparison.Ordinal);
        if (about) text = new Regex("`[^`]+`").Replace(text, "the transcript", 1);
        var block = Words(text, about ? "Quiet" : "Body", about ? null : brush, about ? 12 : 14);
        if (!about) block.LineHeight = 21;
        return block;
    }

    private static Grid Item(Block b, string? brush)
    {
        var line = new Grid { ColumnDefinitions = { new() { Width = GridLength.Auto }, new() }, Margin = new(b.Level * 22, 0, 0, 0) };
        var marker = Ui.Text(b.Marker, "Body", "TextFillColorSecondaryBrush");
        marker.MinWidth = 16;
        marker.LineHeight = 21;
        marker.Margin = new(2, 0, 6, 0);
        line.Children.Add(marker);
        var words = Words(b.Text, "Body", brush, 14);
        words.LineHeight = 21;
        line.Children.Add(words.At(1));
        return line;
    }

    private static Border Quote(Block b)
    {
        var inside = new StackPanel();
        Fill(inside, Read(b.Text), "TextFillColorSecondaryBrush");
        var box = new Border { Child = inside, BorderThickness = new(3, 0, 0, 0), Padding = new(12, 2, 0, 2) };
        box.SetResourceReference(Border.BorderBrushProperty, "ControlStrongStrokeColorDefaultBrush");
        return box;
    }

    private static Border Code(string text)
    {
        var block = Ui.Text(text, "Body");
        block.FontFamily = mono;
        block.FontSize = 13;
        var box = new Border { Child = block };
        box.SetResourceReference(FrameworkElement.StyleProperty, "Card");
        box.Padding = new(12, 8, 12, 8);
        return box;
    }

    private static Border Table(List<string[]> rows)
    {
        var columns = rows.Max(r => r.Length);
        var grid = new Grid();
        // A column with more in it gets more of the width, and all of them wrap.
        for (var c = 0; c < columns; c++)
            grid.ColumnDefinitions.Add(new() { Width = new(Math.Clamp(rows.Max(r => c < r.Length ? r[c].Length : 0), 6, 36), GridUnitType.Star) });
        for (var r = 0; r < rows.Count; r++)
        {
            grid.RowDefinitions.Add(new() { Height = GridLength.Auto });
            for (var c = 0; c < rows[r].Length; c++)
            {
                var cell = Words(rows[r][c], r == 0 ? "Strong" : "Body", null, 14);
                cell.Margin = new(12, 6, 12, 6);
                grid.Children.Add(cell.At(c, r));
            }
            if (r == 0) continue;
            var line = Ui.Line();
            line.VerticalAlignment = VerticalAlignment.Top;
            Grid.SetColumnSpan(line, columns);
            grid.Children.Add(line.At(0, r));
        }
        var box = new Border { Child = grid };
        box.SetResourceReference(FrameworkElement.StyleProperty, "Card");
        box.Padding = new(0, 2, 0, 2);
        return box;
    }

    // Inside a line.

    private static readonly FontFamily mono = new("Cascadia Mono, Consolas");

    private static TextBlock Words(string text, string style, string? brush, double size)
    {
        var block = Ui.Text("", style, brush);
        var bold = false;
        var italic = false;
        var plain = new StringBuilder();
        void Add(Inline run)
        {
            if (bold) run.FontWeight = FontWeights.SemiBold;
            if (italic)
            {
                run.FontStyle = FontStyles.Italic;
                if (run.ReadLocalValue(TextElement.FontFamilyProperty) == DependencyProperty.UnsetValue) run.FontFamily = slanted;
            }
            block.Inlines.Add(run);
        }
        void Flush()
        {
            if (plain.Length == 0) return;
            Add(new Run(plain.ToString()));
            plain.Clear();
        }
        // Code and formulas first: what is between their marks is not Markdown.
        var stretches = Latex.Stretches(text);
        var mask = Masked(text);
        for (var i = 0; i < text.Length;)
        {
            var c = text[i];
            if (c == '\\' && i + 1 < text.Length && text[i + 1] is '*' or '_' or '`' or '$' or '\\' or '#' or '[' or ']') { plain.Append(text[i + 1]); i += 2; continue; }
            if (c == '`' && text.IndexOf('`', i + 1) is var tick && tick > i + 1)
            {
                Flush();
                var code = new Run(text[(i + 1)..tick]) { FontFamily = mono, FontSize = size - 1 };
                code.SetResourceReference(TextElement.BackgroundProperty, "SubtleFillColorSecondaryBrush");
                Add(code);
                i = tick + 1;
                continue;
            }
            if (c == '$' && stretches.Any(s => s.IsMath))
            {
                var two = i + 1 < text.Length && text[i + 1] == '$';
                var open = two ? "$$" : "$";
                var close = text.IndexOf(open, i + open.Length, StringComparison.Ordinal);
                var inside = close < 0 ? "" : text[(i + open.Length)..close];
                // A mark joined to a dollar sign makes it none, which Stretches knows.
                if (close > 0 && inside.Trim().Length > 0 && (two || stretches.Any(s => s.IsMath && s.Text == inside)))
                {
                    Flush();
                    foreach (var run in Formula(inside.Trim(), size)) Add(run);
                    i = close + open.Length;
                    continue;
                }
            }
            if (c == '*')
            {
                var two = i + 1 < text.Length && text[i + 1] == '*';
                var length = two ? 2 : 1;
                var on = two ? bold : italic;
                // It opens before a word that has a partner later, and closes after a word. "a * b" stays.
                var good = on ? i > 0 && !char.IsWhiteSpace(text[i - 1]) : i + length < text.Length && !char.IsWhiteSpace(text[i + length]) && Closes(mask, i + length, length);
                if (good)
                {
                    Flush();
                    if (two) bold = !bold; else italic = !italic;
                    i += length;
                    continue;
                }
                plain.Append(text, i, length);
                i += length;
                continue;
            }
            plain.Append(c);
            i++;
        }
        Flush();
        return block;
    }

    /// <summary>The text with code and formulas blanked, to look for the partner of a star.</summary>
    private static string Masked(string text) => Regex.Replace(text, @"`[^`]*`|\$[^$]*\$|\\.", m => new string('x', m.Length));

    private static bool Closes(string mask, int from, int length)
    {
        for (var i = from; i < mask.Length; i++)
        {
            if (mask[i] != '*') continue;
            var run = 1;
            while (i + run < mask.Length && mask[i + run] == '*') run++;
            if ((length == 2 ? run >= 2 : run != 2) && !char.IsWhiteSpace(mask[i - 1])) return true;
            i += run - 1;
        }
        return false;
    }
}
