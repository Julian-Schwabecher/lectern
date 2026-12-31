using Lectern.Core;
using Lectern.Windows;
using Windows.Media.Ocr;
using Xunit;

/// <summary>A test that reads text in a picture: skipped where Windows has no language for that.</summary>
sealed class OcrFactAttribute : FactAttribute
{
    public OcrFactAttribute()
    {
        if (OcrEngine.AvailableRecognizerLanguages.Count == 0) Skip = "this PC has no OCR language (Windows Settings, Language & region, add English with Optical character recognition)";
    }
}

public class PageReaderTests
{
    static PageReader Reader() => new(new LecternPaths(NoEngine, NoEngine, NoEngine), ChildProcesses.Separate());
    /// <summary>No Python there, so a PDF's pages are drawn and read.</summary>
    static readonly string NoEngine = Path.Combine(Path.GetTempPath(), "lectern-no-engine");

    static string Source(string name)
    {
        for (var folder = new DirectoryInfo(AppContext.BaseDirectory); folder != null; folder = folder.Parent)
        {
            var file = Path.Combine(folder.FullName, "app", "testdata", "parser-db", "sources", name);
            if (File.Exists(file)) return file;
        }
        throw new FileNotFoundException(name);
    }

    static void Says(string text, params string[] codes)
    {
        var tight = text.Replace(" ", "").ToUpperInvariant();
        foreach (var code in codes) Assert.True(tight.Contains(code, StringComparison.Ordinal), $"no {code} in:\n{text}");
    }

    [OcrFact]
    public async Task AGridWithSmallLettersIsRead()
    {
        var page = await Reader().PictureAsync(Source("mock-grid-24h.png"));
        Says(page.Text, "MATH101", "PHYS110", "MON", "FRI");
        Assert.NotNull(page.Picture);
        var math = page.Boxes.First(b => b.Text.Contains("MATH", StringComparison.OrdinalIgnoreCase));
        Assert.InRange(math.MidX, 0.09, 0.2);
        Assert.InRange(math.MidY, 0.8, 0.9);
    }

    [OcrFact]
    public async Task ColumnsOfAGridStayApart()
    {
        var page = await Reader().PictureAsync(Source("civil-timetable.png"));
        Says(page.Text, "CIVE318", "CIVE327", "CIVE225", "CIVE319", "CIVE302");
        Assert.DoesNotContain(page.Boxes, b => b.W > 0.3);
    }

    [OcrFact]
    public async Task ATiltedCopiedPictureIsStraightened()
    {
        var reader = Reader();
        var page = await reader.PictureAsync(Source("civil-timetable.png"));
        var tilted = PageReading.Rotate(page.Picture!, 4 * Math.PI / 180);
        var bgra = (byte[])tilted.Rgba.Clone();
        for (var i = 0; i < bgra.Length; i += 4) (bgra[i], bgra[i + 2], bgra[i + 3]) = (bgra[i + 2], bgra[i], 0);
        var again = await reader.PictureAsync(new CopiedPicture(tilted.Width, tilted.Height, bgra));
        Says(again.Text, "CIVE318", "CIVE302");
    }

    [OcrFact]
    public async Task APdfWithoutPythonIsDrawnAndRead()
    {
        var pages = await Reader().PdfAsync(Source("mock.pdf"));
        Says(string.Join("\n", pages.Select(p => p.Text)), "MATH101", "PHYS110", "CIV102", "HALL1130");
    }

    [Fact]
    public async Task WhatIsNoPictureAndNoPdfSaysSo()
    {
        var file = Path.Combine(Path.GetTempPath(), $"lectern-test-{Guid.NewGuid():N}.png");
        await File.WriteAllTextAsync(file, "not a picture");
        try
        {
            var picture = await Assert.ThrowsAsync<NotSupportedException>(() => Reader().PictureAsync(file));
            Assert.Equal("That image couldn't be opened.", picture.Message);
            var pdf = await Assert.ThrowsAsync<NotSupportedException>(() => Reader().PdfAsync(file));
            Assert.Contains("damaged", pdf.Message);
        }
        finally
        {
            File.Delete(file);
        }
    }
}
