// What search keeps of a lecture: its words as two runs of bytes and where each turn starts in them. No object per
// word or turn, so that a semester of lectures stays small and one query reads through all of it in milliseconds.
using System.Buffers;
using System.Text;
using System.Text.Json;

namespace Lectern.Core;

internal sealed class TranscriptSearch
{
    /// <summary>More than this of one lecture is no help to anyone who reads the list.</summary>
    public const int HitsPerLecture = 20;

    byte[] _folded = [], _original = [];
    int[] _foldedAt = [0], _originalAt = [0];   // where each turn begins; one more than there are turns
    double[] _turnStart = [];
    int[] _wordAt = [0];
    float[] _wordStart = [];   // only of turns whose words are the words of their text

    static readonly char[] Folds = BuildFolds();

    /// <summary>One character for one, so that a place in the folded text is the same place in the text as written.</summary>
    static char[] BuildFolds()
    {
        var folds = new char[char.MaxValue + 1];
        for (var i = 0; i <= char.MaxValue; i++)
        {
            var c = char.ToLowerInvariant((char)i);
            // Accents of Latin, Greek and Cyrillic only: the marks of kana change the word.
            if (c >= 0x80 && (c < 0x530 || c is >= '\u1E00' and <= '\u1FFF') && !char.IsSurrogate(c))
            {
                try { if (c.ToString().Normalize(NormalizationForm.FormD) is { Length: > 1 } d && !char.IsAscii(c)) c = d[0]; }
                catch (ArgumentException) { }   // a code that is no character
            }
            folds[i] = c switch
            {
                '\u2018' or '\u2019' => '\'', '\u201C' or '\u201D' => '"',
                _ when char.IsWhiteSpace(c) => ' ', _ => c,
            };
        }
        return folds;
    }

    public static string Fold(string text) => string.Create(text.Length, text, static (to, from) =>
    {
        for (var i = 0; i < from.Length; i++) to[i] = Folds[from[i]];
    });

    static string Tidy(string text)
    {
        try { text = text.Normalize(NormalizationForm.FormC); }
        catch (ArgumentException) { }
        return string.Join(' ', text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
    }

    /// <summary>The words of a query, and each "phrase in quotes" as one.</summary>
    public static List<string> Terms(string query)
    {
        var terms = new List<string>();
        var parts = query.Replace('\u201C', '"').Replace('\u201D', '"').Split('"');
        for (var i = 0; i < parts.Length; i++)
        {
            var folded = Fold(Tidy(parts[i]));
            // Between the first quote and the second is a phrase. A quote without its partner is none.
            if (i % 2 == 1 && i < parts.Length - 1) terms.Add(folded);
            else terms.AddRange(folded.Split(' ', StringSplitOptions.RemoveEmptyEntries));
        }
        return terms.Where(t => t.Length > 0).Distinct().ToList();
    }

    /// <summary>Token by token and without a document in between: at each start this goes through all transcripts.
    /// Of a name that is there twice the last one counts, as in the rest of Lectern.</summary>
    public static TranscriptSearch Read(ReadOnlySpan<byte> json)
    {
        var reader = new Utf8JsonReader(json.StartsWith("\uFEFF"u8) ? json[3..] : json);
        if (!reader.Read()) throw new JsonException("empty");
        var made = new Maker();
        if (reader.TokenType != JsonTokenType.StartObject) reader.Skip();
        else
            while (reader.Read() && reader.TokenType == JsonTokenType.PropertyName)
            {
                var turns = reader.ValueTextEquals("turns"u8);
                reader.Read();
                if (turns) made = new();
                if (!turns || reader.TokenType != JsonTokenType.StartArray) reader.Skip();
                else while (reader.Read() && reader.TokenType != JsonTokenType.EndArray) made.Turn(ref reader);
            }
        if (reader.Read()) throw new JsonException("not whole");
        return made.Done();
    }

    sealed class Maker
    {
        readonly ArrayBufferWriter<byte> _folded = new(64 << 10), _original = new(64 << 10);
        readonly List<int> _foldedAt = [0], _originalAt = [0], _wordAt = [0];
        readonly List<double> _turnStart = [];
        readonly List<float> _wordStart = [], _times = [];

        public void Turn(ref Utf8JsonReader reader)
        {
            if (reader.TokenType != JsonTokenType.StartObject) { reader.Skip(); return; }
            var (said, kept, start) = ("", false, 0.0);
            _times.Clear();
            while (reader.Read() && reader.TokenType == JsonTokenType.PropertyName)
            {
                if (reader.ValueTextEquals("words"u8))
                {
                    reader.Read();
                    _times.Clear();
                    if (reader.TokenType != JsonTokenType.StartArray) reader.Skip();
                    else while (reader.Read() && reader.TokenType != JsonTokenType.EndArray) Word(ref reader);
                }
                else if (reader.ValueTextEquals("text"u8))
                {
                    reader.Read();
                    said = reader.TokenType == JsonTokenType.String ? reader.GetString()! : "";
                    reader.Skip();
                }
                else if (reader.ValueTextEquals("start"u8))
                {
                    reader.Read();
                    start = reader.TokenType == JsonTokenType.Number ? reader.GetDouble() : 0;
                    reader.Skip();
                }
                else if (reader.ValueTextEquals("kept_draft"u8))
                {
                    reader.Read();
                    kept = reader.TokenType == JsonTokenType.True;
                    reader.Skip();
                }
                else { reader.Read(); reader.Skip(); }
            }
            var (text, unclear) = TranscriptReader.TurnText(said, kept);
            text = Tidy(text);
            if (text.Length == 0) return;
            if (unclear) _times.Insert(0, (float)start);
            if (_times.Count == text.AsSpan().Count(' ') + 1) _wordStart.AddRange(_times);
            _wordAt.Add(_wordStart.Count);
            _turnStart.Add(start);
            Write(_original, _originalAt, text);
            Write(_folded, _foldedAt, Fold(text));
        }

        void Word(ref Utf8JsonReader reader)
        {
            if (reader.TokenType != JsonTokenType.StartObject) { reader.Skip(); return; }
            double? at = null;
            var unclear = false;
            while (reader.Read() && reader.TokenType == JsonTokenType.PropertyName)
            {
                if (reader.ValueTextEquals("start"u8))
                {
                    reader.Read();
                    at = reader.TokenType == JsonTokenType.Number ? reader.GetDouble() : null;
                }
                else if (reader.ValueTextEquals("text"u8))
                {
                    reader.Read();
                    unclear = reader.TokenType == JsonTokenType.String && reader.ValueTextEquals("[unclear]"u8);
                }
                else reader.Read();
                reader.Skip();
            }
            if (at is { } time && !unclear) _times.Add((float)time);
        }

        /// <summary>With a new line behind it, so that no phrase runs from one turn into the next.</summary>
        static void Write(ArrayBufferWriter<byte> to, List<int> ends, string text)
        {
            to.Advance(Encoding.UTF8.GetBytes(text, to.GetSpan(Encoding.UTF8.GetMaxByteCount(text.Length))));
            to.Write("\n"u8);
            ends.Add(to.WrittenCount);
        }

        public TranscriptSearch Done() => new()
        {
            _folded = _folded.WrittenSpan.ToArray(), _original = _original.WrittenSpan.ToArray(), _foldedAt = [.. _foldedAt], _originalAt = [.. _originalAt],
            _wordAt = [.. _wordAt], _turnStart = [.. _turnStart], _wordStart = [.. _wordStart],
        };
    }

    public bool Has(byte[] term) => _folded.AsSpan().IndexOf(term) >= 0;

    /// <summary>The turns that say any of the terms, in the order they were said, with the time of the first one.</summary>
    public IEnumerable<(double Time, string Snippet)> Hits(IReadOnlyList<string> terms, IReadOnlyList<byte[]> bytes)
    {
        var turns = new SortedSet<int>();
        foreach (var term in bytes)
        {
            for (int from = 0, found = 0; found < HitsPerLecture && from < _folded.Length; found++)
            {
                var at = _folded.AsSpan(from).IndexOf(term);
                if (at < 0) break;
                var turn = Array.BinarySearch(_foldedAt, from + at);
                if (turn < 0) turn = ~turn - 1;
                turns.Add(turn);
                from = _foldedAt[turn + 1];
            }
        }
        foreach (var turn in turns.Take(HitsPerLecture))
        {
            var text = Encoding.UTF8.GetString(_original, _originalAt[turn], _originalAt[turn + 1] - _originalAt[turn] - 1);
            var folded = Fold(text);
            int place = int.MaxValue, length = 0;
            foreach (var term in terms)
                if (folded.IndexOf(term, StringComparison.Ordinal) is >= 0 and var i && i < place) (place, length) = (i, term.Length);
            if (place == int.MaxValue) continue;
            var word = folded.AsSpan(0, place).Count(' ');
            var time = word < _wordAt[turn + 1] - _wordAt[turn] ? _wordStart[_wordAt[turn] + word] : _turnStart[turn];
            yield return (time, Around(text, place, length));
        }
    }

    /// <summary>The words around a match, cut between words.</summary>
    static string Around(string text, int at, int length)
    {
        var from = Math.Max(0, at - 40);
        var to = Math.Min(text.Length, at + length + 80);
        if (from > 0 && text.IndexOf(' ', from, at - from) is >= 0 and var space) from = space + 1;
        if (to < text.Length && text.LastIndexOf(' ', to - 1, to - at - length) is >= 0 and var last) to = last;
        if (from > 0 && char.IsLowSurrogate(text[from])) from--;
        if (to < text.Length && char.IsLowSurrogate(text[to])) to++;
        return (from > 0 ? "…" : "") + text[from..to] + (to < text.Length ? "…" : "");
    }
}
