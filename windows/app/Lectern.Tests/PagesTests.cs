using Lectern.Core;
using Xunit;
using static Lectern.Core.TimetableText;

namespace Lectern.Tests;

public class PagesTests
{
    static OcrBox At(string text, double x, double y) => new(text, x - 0.04, y - 0.01, 0.08, 0.02);

    /// <summary>Three days, hours from 9 to 12, a class in two of the columns.</summary>
    static List<OcrBox> Week() =>
    [
        At("Mon", 0.25, 0.95), At("Tue", 0.5, 0.95), At("Wed", 0.75, 0.95),
        At("9:00", 0.05, 0.8), At("10:00", 0.05, 0.6), At("11:00", 0.05, 0.4), At("12:00", 0.05, 0.2),
        At("MATH101", 0.25, 0.8), At("Lec", 0.25, 0.77), At("PHYS110", 0.75, 0.4), At("Lec", 0.75, 0.37),
    ];

    /// <summary>White, with a filled block where each class is: rows are counted from the top.</summary>
    static Picture Paper(params (int Left, int Top, int Right, int Bottom)[] blocks)
    {
        var rgba = new byte[400 * 400 * 4];
        Array.Fill(rgba, (byte)255);
        foreach (var (left, top, right, bottom) in blocks)
            for (var y = top; y < bottom; y++)
                for (var x = left; x < right; x++)
                    (rgba[(y * 400 + x) * 4], rgba[(y * 400 + x) * 4 + 1]) = (190, 215);
        return new Picture(400, 400, rgba);
    }

    [Fact]
    public void TheReadingWithMoreCodesAndTimesIsWorthMore()
    {
        Assert.Equal(3, PageReading.Worth("Monday 09:00-10:00 MATH101 lecture Hall 1130"));
        Assert.Equal(0, PageReading.Worth("Monday lecture World History II"));
    }

    [Theory]
    [InlineData("MATHIOI Lec", "MATH101 Lec")]
    [InlineData("MATHIOI", "MATH101")]
    [InlineData("PHYSI 10 lecture Sci 102", "PHYS110 lecture Sci 102")]
    [InlineData("pHYS110", "PHYS110")]
    [InlineData("CHEM I300", "CHEM1300")]
    [InlineData("CIVE3I8", "CIVE318")]
    [InlineData("CSIIOA", "CS110A")]
    [InlineData("BIOIOI", "BIO101")]
    [InlineData("1O:3O - ll:OO", "10:30 - ll:OO")]
    [InlineData("I pm", "1 pm")]
    [InlineData("IO am", "10 am")]
    // Nothing here was misread.
    [InlineData("PHYS 110 Hall 1130", "PHYS 110 Hall 1130")]
    [InlineData("STUDIO 150", "STUDIO 150")]
    [InlineData("MATH101H1 LEC0101", "MATH101H1 LEC0101")]
    [InlineData("AUDITORIO Hall I", "AUDITORIO Hall I")]
    [InlineData("SCI 205", "SCI 205")]
    [InlineData("I am at SOLO", "I am at SOLO")]
    [InlineData("World History II", "World History II")]
    public void MisreadDigitsOfCodesAndTimesAreRepaired(string read, string want) => Assert.Equal(want, PageReading.Repaired(read));

    [Fact]
    public void AColouredBlockIsOneClass()
    {
        // Monday's block from the 9 o'clock line, Wednesday's from 11.
        var lines = TimetableLines(Week(), Paper((55, 70, 145, 150), (255, 230, 345, 310)));
        Assert.Equal(["Monday 09:00 MATH101 Lec", "Wednesday 11:00 PHYS110 Lec"], lines!);
        Assert.Equal(2, ColorCells(Paper((55, 70, 145, 150), (255, 230, 345, 310)), Week(), WeekdayHeaders(Week())!, ColumnBounds(WeekdayHeaders(Week())!)).Count);
    }

    [Fact]
    public void WithoutAPictureTheWordsMakeTheGrid()
    {
        Assert.Equal(["Monday 09:00 MATH101 Lec", "Wednesday 11:00 PHYS110 Lec"], TimetableLines(Week(), null)!);
        Assert.Null(TimetableLines(Week().Skip(3).ToList(), null));
    }

    [Fact]
    public void HoursAfterNoonNeedNoPm()
    {
        var marks = AfternoonMarks([new(0.4, new Hm(12, 0), false), new(0.6, new Hm(11, 0), false), new(0.2, new Hm(1, 0), false)]);
        Assert.Equal([11, 12, 13], marks.Select(m => m.Time.H));
    }

    [Fact]
    public void ALineAcrossTwoColumnsIsTwoBoxes()
    {
        List<PageWord> line = [new("CIVE", 100, 50, 40, 12), new("327", 146, 50, 28, 12), new("CIVE", 300, 50, 40, 12), new("302", 346, 50, 28, 12)];
        var boxes = PageReading.Boxes([line], 1000, 500);
        Assert.Equal(["CIVE 327", "CIVE 302"], boxes.Select(b => b.Text));
        Assert.Equal(0.1, boxes[0].X, 9);
        Assert.Equal(1 - 62.0 / 500, boxes[0].Y, 9);
        Assert.Equal(0.074, boxes[0].W, 9);
        Assert.Equal(12.0 / 500, boxes[0].H, 9);
        Assert.Equal("CIVE 327 CIVE 302", PageReading.Text(boxes));
    }

    [Fact]
    public void ATiltIsSeenInTheLinesOrInWhatWindowsSays()
    {
        // Falling to the right by 2 degrees: clockwise, so it is turned back counterclockwise.
        var drop = 200 * Math.Tan(2 * Math.PI / 180);
        var lines = Enumerable.Range(0, 8).Select(i => (IReadOnlyList<PageWord>)[new PageWord("Monday", 0, i * 30, 40, 12), new PageWord("lecture", 200, i * 30 + drop, 40, 12)]).ToList();
        Assert.Equal(2, PageReading.Straightening(null, lines)!.Value * 180 / Math.PI, 3);
        Assert.Equal(3, PageReading.Straightening(3, lines)!.Value * 180 / Math.PI, 3);
        Assert.Null(PageReading.Straightening(0.1, lines.Take(7)));
    }

    [Fact]
    public void RotatingTurnsCounterclockwiseOnWhite()
    {
        var rgba = new byte[3 * 3 * 4];
        Array.Fill(rgba, (byte)255);
        Array.Fill(rgba, (byte)0, (1 * 3 + 2) * 4, 3);   // black at the right of the middle row
        var turned = PageReading.Rotate(new Picture(3, 3, rgba), Math.PI / 2);
        Assert.Equal((3, 3), (turned.Width, turned.Height));
        Assert.Equal((0, 0, 0), turned.Rgb(1, 0));   // now at the top
        Assert.Equal((255, 255, 255), turned.Rgb(2, 1));
        var slanted = PageReading.Rotate(new Picture(3, 3, rgba), 0.3);
        Assert.Equal((255, 255, 255), slanted.Rgb(0, 0));   // a corner that the picture left free
    }

    [Fact]
    public void WhatThePdfScriptPrintsIsRead()
    {
        var pages = PdfText.Parse("""{"pages": [{"text": "", "items": [{"text": "MATH101", "x": 0.1, "y": 0.5, "w": 0.2, "h": 0.02}]}]}""")!;
        Assert.Equal("MATH101", pages[0].Text);
        Assert.Null(pages[0].Picture);
        Assert.Equal(0.2, pages[0].Boxes[0].W);
        Assert.Null(PdfText.Parse("Traceback"));
        Assert.Equal("Locked.", Assert.Throws<NotSupportedException>(() => PdfText.Parse("""{"error": "Locked."}""")).Message);
    }
}
