// A paragraph while somebody corrects it.
namespace Lectern.Core;

/// <summary>What somebody typed for a paragraph: which words of the turn it takes the place of, From up to To. The page
/// breaks a long turn into paragraphs, and the engine corrects whole turns.</summary>
public sealed record Typed(Turn Turn, int From, int To, double Time, string Text)
{
    private static string[] Tokens(string text) => text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
    public static string Tidy(string text) => string.Join(' ', Tokens(text));

    /// <summary>The words `first` up to, not including, `end` of the turn's text as the page has it.</summary>
    public static Typed Of(Turn turn, int first, int end, double time)
    {
        var stored = Tokens(turn.Stored);
        // The page writes [unclear] before a turn that the file only marks.
        var extra = Tokens(turn.Text).Length - stored.Length;
        var (from, to) = (Math.Clamp(first - extra, 0, stored.Length), Math.Clamp(end - extra, 0, stored.Length));
        return new(turn, from, to, time, string.Join(' ', stored[from..to]));
    }

    public string Before => string.Join(' ', Tokens(Turn.Stored)[From..To]);
    public bool Changed => Tidy(Text) != Before;
    /// <summary>The turn with this in it.</summary>
    public string Whole => string.Join(' ', [.. Tokens(Turn.Stored)[..From], .. Tokens(Text), .. Tokens(Turn.Stored)[To..]]);
    /// <summary>A turn needs one word that was said.</summary>
    public bool Says => Tokens(Whole).Any(w => w != "[unclear]");
    public bool Same(Typed other) => Turn.Start == other.Turn.Start && Turn.Own == other.Turn.Own && From == other.From;

    /// <summary>The same place after the turn got another text, by what is still the same before and behind the change.</summary>
    public Typed After(Turn before, Turn now)
    {
        if (Turn.Start != before.Start || Turn.Own != before.Own || Turn.Stored != before.Stored) return this;
        string[] old = Tokens(before.Stored), fresh = Tokens(now.Stored);
        int head = 0, tail = 0, most = Math.Min(old.Length, fresh.Length);
        while (head < most && old[head] == fresh[head]) head++;
        while (tail < most - head && old[^(tail + 1)] == fresh[^(tail + 1)]) tail++;
        var by = fresh.Length - old.Length;
        if (To <= head) return this with { Turn = now };
        if (From >= old.Length - tail) return this with { Turn = now, From = From + by, To = To + by };
        return this with { Turn = now, From = Math.Min(From, head), To = Math.Max(To, old.Length - tail) + by };
    }
}
