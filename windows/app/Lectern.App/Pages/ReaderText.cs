// A transcript as rows short enough to draw one by one: paragraphs of about eighty words, marks and slides between them.
// Two hours of speech are some 250 rows, and only those on screen exist as controls.
using System.Text;
using System.Text.RegularExpressions;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Pages;

public enum RowKind { Text, Mark, Slide }

/// <summary>A stretch of a paragraph: plain words, a formula (its LaTeX), or words the engine is not sure of.</summary>
public readonly record struct Stretch(int At, string Text, string? Latex, bool Unsure);

/// <summary>What was said from Start to End is at At in the paragraph's text.</summary>
public readonly record struct Said(int At, int Length, double Start, double End);

public sealed record ReaderRow(RowKind Kind, double Time, string Speaker, bool NewSpeaker, string Text, IReadOnlyList<Stretch> Stretches, IReadOnlyList<Said> Words)
{
    /// <summary>The turn it is a part of, and which words of the turn's text: FirstToken up to, not including, EndToken.</summary>
    public Turn? From { get; init; }
    public int FirstToken { get; init; }
    public int EndToken { get; init; }
    /// <summary>By Lectern's own label, so a student who got a name is still one.</summary>
    public bool Student => ReaderText.IsStudent(From?.Own ?? Speaker);
    public double End => Words.Count > 0 ? Words[^1].End : Time;
    // The list asks for this all the time, and the hash of a record reads its whole text. A row is only ever the same as itself.
    public bool Equals(ReaderRow? other) => ReferenceEquals(this, other);
    public override int GetHashCode() => System.Runtime.CompilerServices.RuntimeHelpers.GetHashCode(this);
    /// <summary>What a screen reader says for the row.</summary>
    public override string ToString() => Kind == RowKind.Text ? $"{Speaker}, {Format.SpokenTime(Time)}: {Text}" : $"{Text}, {Format.SpokenTime(Time)}";
}

public sealed partial class ReaderText
{
    private const int Long = 80, TooLong = 130;

    public Transcript Transcript { get; }
    public IReadOnlyList<ReaderRow> Rows { get; }
    public IReadOnlyList<(double Start, double End, string Text)> Questions { get; }

    public static bool IsStudent(string speaker) => speaker.StartsWith("Student", StringComparison.OrdinalIgnoreCase);

    [GeneratedRegex(@"\S+")] private static partial Regex Token();
    [GeneratedRegex(@"[.,;:!?…""”)]+$")] private static partial Regex Ending();

    private readonly record struct Piece(string Text, string? Latex, double Start, double End, bool Unsure, bool Sentence, int Token, int Tokens = 1);

    /// <summary>Off the window's thread: a long lecture takes a moment.</summary>
    public ReaderText(Transcript transcript)
    {
        Transcript = transcript;
        var formulas = Notation.Of(transcript);
        List<ReaderRow> rows = [];
        // What stands between the paragraphs, by time. A mark comes after the words it was made at.
        var between = transcript.Marks.Select(m => (m.Time, Kind: RowKind.Mark, m.Label)).Concat(transcript.Slides.Select(s => (s.Time, Kind: RowKind.Slide, s.Label))).OrderBy(b => b.Time).ToList();
        var breaks = transcript.Chapters.Select(c => c.Time).Concat(between.Select(b => b.Time)).Order().ToList();
        int next = 0, cut = 0;
        void Between(double until)
        {
            for (; next < between.Count && between[next].Time <= until; next++)
                rows.Add(new(between[next].Kind, between[next].Time, "", false, between[next].Label, [], []));
        }
        for (var t = 0; t < transcript.Turns.Count; t++)
        {
            var turn = transcript.Turns[t];
            var pieces = Pieces(turn, formulas.GetValueOrDefault(t));
            var from = 0;
            var talking = rows.LastOrDefault(r => r.Kind == RowKind.Text)?.Speaker == turn.Speaker;
            for (var i = 0; i < pieces.Count; i++)
            {
                var last = i == pieces.Count - 1;
                var count = i - from + 1;
                while (cut < breaks.Count && breaks[cut] <= pieces[from].Start) cut++;
                // A chapter, a mark or a slide starts a new paragraph, at the end of the sentence if that is near.
                var due = cut < breaks.Count && !last && pieces[i + 1].Start >= breaks[cut] && (pieces[i].Sentence || pieces[i + 1].Start > breaks[cut] + 12);
                if (!last && !due && !(count >= Long && pieces[i].Sentence) && count < TooLong) continue;
                Between(pieces[from].Start);
                rows.Add(Paragraph(turn.Speaker, !talking || rows[^1].Kind == RowKind.Mark, pieces, from, i) with { From = turn, FirstToken = pieces[from].Token, EndToken = pieces[i].Token + pieces[i].Tokens });
                talking = true;
                from = i + 1;
            }
        }
        Between(double.MaxValue);
        Rows = rows;
        Questions = [.. transcript.Turns.Where(t => IsStudent(t.Own)).Select(t => (t.Start, t.End, t.Text))];
    }

    private static ReaderRow Paragraph(string speaker, bool fresh, List<Piece> pieces, int from, int to)
    {
        var text = new StringBuilder();
        List<Stretch> stretches = [];
        List<Said> words = [];
        for (var i = from; i <= to; i++)
        {
            var p = pieces[i];
            var at = text.Length;
            text.Append(p.Text);
            words.Add(new(at, p.Text.Length, p.Start, p.End));
            var space = i < to ? " " : "";
            text.Append(space);
            if (p.Latex is not null)
            {
                stretches.Add(new(at, p.Text, p.Latex, false));
                if (space != "") stretches.Add(new(at + p.Text.Length, space, null, false));
            }
            else if (stretches is [.., { Latex: null } before] && before.Unsure == p.Unsure) stretches[^1] = before with { Text = before.Text + p.Text + space };
            else stretches.Add(new(at, p.Text + space, null, p.Unsure));
        }
        return new(RowKind.Text, pieces[from].Start, speaker, fresh, text.ToString(), stretches, words);
    }

    /// <summary>The words of a turn's text with their times. A formula is one piece, and so is the comma after it.</summary>
    private static List<Piece> Pieces(Turn turn, IReadOnlyList<MathSpan>? spans)
    {
        var tokens = Token().Matches(turn.Text).Select(m => m.Value).ToList();
        var times = Times(tokens, turn);
        List<Piece> pieces = [];
        for (var i = 0; i < tokens.Count; i++)
        {
            if (spans?.FirstOrDefault(s => s.From == i && s.To <= tokens.Count) is { } span)
            {
                var last = tokens[span.To - 1];
                var shown = string.Concat(Latex.Pieces(span.Latex).Select(p => p.Text));
                pieces.Add(new(shown, span.Latex, times[i].Start, times[span.To - 1].End, false, false, i, span.To - i));
                var ending = Ending().Match(last).Value;
                if (ending != "") pieces[^1] = pieces[^1] with { Text = shown + ending, Sentence = ending.IndexOfAny(['.', '?', '!']) >= 0 };
                i = span.To - 1;
                continue;
            }
            pieces.Add(new(tokens[i], null, times[i].Start, times[i].End, times[i].Unsure || tokens[i] == "[unclear]", tokens[i][^1] is '.' or '?' or '!', i));
        }
        return pieces;
    }

    /// <summary>The words can differ from the text by a few, after a correction from the word list for example. A token
    /// without a word of its own takes the time around it.</summary>
    private static (double Start, double End, bool Unsure)[] Times(List<string> tokens, Turn turn)
    {
        var times = new (double Start, double End, bool Unsure)[tokens.Count];
        var words = turn.Words;
        if (words.Count == 0)
        {
            var each = (turn.End - turn.Start) / Math.Max(1, tokens.Count);
            for (var i = 0; i < tokens.Count; i++) times[i] = (turn.Start + i * each, turn.Start + (i + 1) * each, false);
            return times;
        }
        var w = 0;
        var at = turn.Start;
        for (var i = 0; i < tokens.Count; i++)
        {
            var found = -1;
            for (var ahead = 0; ahead < 6 && w + ahead < words.Count; ahead++)
                if (Same(words[w + ahead].Text, tokens[i])) { found = w + ahead; break; }
            if (found < 0 && words.Count == tokens.Count) found = i;   // one for one, only written differently
            if (found < 0 || found < w) { times[i] = (at, at, false); continue; }
            times[i] = (words[found].Start, words[found].End, words[found].Uncertain);
            at = words[found].End;
            w = found + 1;
        }
        return times;
    }

    private static bool Same(string a, string b) => a == b || string.Equals(Bare(a), Bare(b), StringComparison.OrdinalIgnoreCase);
    private static string Bare(string s) => string.Concat(s.Where(char.IsLetterOrDigit)) is { Length: > 0 } bare ? bare : s;

    /// <summary>The row and the word that is said at this time, or was last.</summary>
    public (int Row, int Word) At(double time)
    {
        int low = 0, high = Rows.Count - 1, row = -1;
        while (low <= high)
        {
            var middle = (low + high) / 2;
            if (Rows[middle].Time <= time) { row = middle; low = middle + 1; } else high = middle - 1;
        }
        while (row >= 0 && Rows[row].Kind != RowKind.Text) row--;
        if (row < 0) return (-1, -1);
        var words = Rows[row].Words;
        var word = -1;
        for (var i = 0; i < words.Count && words[i].Start <= time + 0.02; i++) word = i;
        return (row, word);
    }

    /// <summary>The row to show for a moment: a mark or a slide at it counts too.</summary>
    public int RowAt(double time)
    {
        for (var i = 0; i < Rows.Count; i++)
            if (Rows[i].Kind != RowKind.Text ? Rows[i].Time >= time - 0.5 && Rows[i].Time <= time + 0.5 : Rows[i].End > time) return i;
        return Rows.Count - 1;
    }

    /// <summary>Where any of these stand, in order. Accents and capitals don't count, as in the search of all lectures.</summary>
    public IReadOnlyList<(int Row, int At, int Length)> Find(IReadOnlyList<string> terms)
    {
        var compare = System.Globalization.CultureInfo.InvariantCulture.CompareInfo;
        const System.Globalization.CompareOptions loose = System.Globalization.CompareOptions.IgnoreCase | System.Globalization.CompareOptions.IgnoreNonSpace;
        List<(int Row, int At, int Length)> all = [];
        for (var r = 0; r < Rows.Count; r++)
        {
            if (Rows[r].Kind != RowKind.Text) continue;
            var text = Rows[r].Text.Replace('’', '\'');
            foreach (var term in terms.Select(t => t.Replace('’', '\'')).Where(t => t != ""))
                for (var from = 0; from < text.Length;)
                {
                    var at = compare.IndexOf(text.AsSpan(from), term, loose, out var length);
                    if (at < 0 || length == 0) break;
                    all.Add((r, from + at, length));
                    from += at + length;
                }
        }
        return [.. all.OrderBy(m => m.Row).ThenBy(m => m.At)];
    }

    /// <summary>The words of a query, and "a phrase in quotes" as one.</summary>
    public static IReadOnlyList<string> Terms(string query) =>
        [.. query.Replace('“', '"').Replace('”', '"').Split('"').SelectMany((p, i) => i % 2 == 1 ? [p.Trim()] : p.Split(' ', StringSplitOptions.RemoveEmptyEntries)).Where(t => t != "")];

    /// <summary>To paste elsewhere: the times, who speaks, and what was said.</summary>
    public static string Copy(IEnumerable<ReaderRow> rows)
    {
        var text = new StringBuilder();
        var speaking = "";   // the first paragraph says who and when, wherever in a turn the selection begins
        foreach (var row in rows)
        {
            var fresh = row.NewSpeaker || row.Kind == RowKind.Text && row.Speaker != speaking;
            if (row.Kind == RowKind.Text) speaking = row.Speaker;
            text.Append(row.Kind switch
            {
                RowKind.Mark => $"[{Format.Time(row.Time)}] {Marks.Of(row.Text).Title}\n\n",
                RowKind.Slide => $"Slides: {row.Text}\n\n",
                _ => fresh ? $"{row.Speaker} [{Format.Time(row.Time)}]: {row.Text}\n\n" : $"{row.Text}\n\n",
            });
        }
        return text.ToString().TrimEnd() + "\n";
    }
}
