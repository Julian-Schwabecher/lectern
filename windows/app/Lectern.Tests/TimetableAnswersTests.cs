using Lectern.Core;
using Xunit;

/// <summary>The parser keeps what it found in a line while it reads. An answer that is kept is the one that it finds.</summary>
public sealed class TimetableAnswersTests
{
    static readonly string[] Lines =
    [
        "MATH 101 Calculus MWF 9:00-9:50 Hall 1130", "Tue 2:00 PM - 3:15 PM PHYS 110 Lecture", "9.30-10.20 CHEM 100", "W 6:00 PM - 8:45 PM Olin 192 Wei Sun",
        "Total credits: 15", "MWF 205 SCI", "", "TTh 2-3pm BIO 101 Lab 102",
    ];

    static string Said(string line) => string.Join(" / ",
        TimetableText.ClockSpan(line), TimetableText.Scrub(line), TimetableText.Scrub(line, "|"), TimetableText.IsFrameLine(line),
        string.Join(",", TimetableText.FirstMatch("""(\d+)(x)?""", line) ?? ["none"]), TimetableText.Replace("""\d""", line, "#"), TimetableText.Replace("""\d""", line, ""),
        string.Join(";", from alone in (bool[])[true, false] from under in (bool[])[true, false] from behind in (bool[])[true, false]
            select string.Join(",", TimetableText.WeekdaySpans(line, alone, under, behind).Select(s => $"{s.Range} {string.Join("", s.Days)}"))));

    [Fact]
    public void TheSecondAnswerIsTheFirst()
    {
        foreach (var line in Lines)
        {
            var first = Said(line);
            // Who asks may add to the list of days.
            TimetableText.WeekdaySpans(line).Add((new(0, 1), [1]));
            Assert.Equal(first, Said(line));
            TimetableText.Forget();
            Assert.Equal(first, Said(line));
        }
    }
}
