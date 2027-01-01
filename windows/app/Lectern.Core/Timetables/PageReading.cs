// A timetable in a photo, a screenshot or a PDF, as words with their places. Windows reads pictures (Lectern.Windows/PageReader.cs);
// what needs no Windows call is here: its words into boxes, straightening, and the PDF's text through Python.
using System.ComponentModel;
using System.Diagnostics;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Lectern.Core;

/// <summary>A page as it was read: the pieces of text and where they stand, the picture they were read from (null for the text of
/// a PDF), and the page's text in reading order.</summary>
public sealed record ReadPage(IReadOnlyList<OcrBox> Boxes, Picture? Picture, string Text);

/// <summary>Reads pictures and PDFs on this PC. All three throw NotSupportedException with a sentence for the user.</summary>
public interface IPageReader
{
    Task<ReadPage> PictureAsync(string file, CancellationToken stop = default);
    Task<ReadPage> PictureAsync(CopiedPicture picture, CancellationToken stop = default);
    Task<IReadOnlyList<ReadPage>> PdfAsync(string file, CancellationToken stop = default);
}

/// <summary>A word as Windows reads it: its rectangle in pixels, from the top left.</summary>
public sealed record PageWord(string Text, double X, double Y, double W, double H);

public static partial class PageReading
{
    /// <summary>A gap between two words that is wider than this many letter heights parts two columns: a space is well under one.</summary>
    const double ColumnGap = 1.2;

    /// <summary>The pieces of the recognized lines, as Vision would give them: Windows can run one line across several columns of a
    /// grid, so a line is split where its words stand clearly further apart than a space. Normalized, origin at the bottom left.</summary>
    public static List<OcrBox> Boxes(IEnumerable<IReadOnlyList<PageWord>> lines, int width, int height)
    {
        var boxes = new List<OcrBox>();
        foreach (var line in lines)
        {
            List<PageWord> words = [.. line.Where(w => !string.IsNullOrWhiteSpace(w.Text)).OrderBy(w => w.X)];
            if (words.Count == 0) continue;
            // The middle height: a dash is flat, and one tall sign must not glue the columns of the whole line.
            var high = words.Select(w => w.H).Order().ElementAt(words.Count / 2);
            var from = 0;
            var right = words[0].X + words[0].W;
            for (var i = 1; i <= words.Count; i++)
            {
                if (i < words.Count && words[i].X - right <= ColumnGap * high)
                {
                    right = Math.Max(right, words[i].X + words[i].W);
                    continue;
                }
                var part = words.GetRange(from, i - from);
                double left = part.Min(w => w.X), top = part.Min(w => w.Y), bottom = part.Max(w => w.Y + w.H);
                boxes.Add(new OcrBox(Repaired(string.Join(" ", part.Select(w => w.Text))), left / width, 1 - bottom / height, (right - left) / width, (bottom - top) / height));
                if (i == words.Count) break;
                from = i;
                right = words[i].X + words[i].W;
            }
        }
        return boxes;
    }

    /// <summary>Windows takes the 1 and the 0 of "MATH101" for letters, "MATHIOI", more often than not, and a time can read "1O:00".
    /// Only where a course code or a time stands, so that no word changes.</summary>
    public static string Repaired(string text)
    {
        text = Code().Replace(text, m => AsCode(m.Value) ?? m.Value);
        text = Clock().Replace(text, m => m.Value.Any(char.IsAsciiDigit) ? Digits(m.Groups[1].Value) + m.Groups[2].Value + Digits(m.Groups[3].Value) : m.Value);
        return Hour().Replace(text, m => Digits(m.Groups[1].Value) + m.Groups[2].Value);
    }

    // Also "PHYSI 10", where a gap was seen inside the number.
    [GeneratedRegex(@"(?<![\w-])[A-Za-z][A-Z]{1,8}[0-9IlO|]*(?: ?[0-9IlO|]{2,4})?[A-Z]?(?![\w-])")]
    private static partial Regex Code();
    [GeneratedRegex(@"(?<![\w:.])([0-9IlO|]{1,2})([:.])([0-9IlOo|]{2})(?!\w)")]
    private static partial Regex Clock();
    // Not "I am".
    [GeneratedRegex(@"(?<![\w:.])([Il|](?= ?[Pp])|[Il|1][0-2IlO|])( ?[AaPp]\.?[Mm]\b)")]
    private static partial Regex Hour();

    /// <summary>How many course codes and times a reading has, to choose the better of two.</summary>
    public static int Worth(string text) => Clock().Count(text) + Code().Matches(text).Count(m => char.IsAsciiDigit(m.Value.TrimEnd('H', 'Y')[^1]) && m.Value.Count(char.IsAsciiDigit) >= 3);

    static string Digits(string s) => s.Replace('I', '1').Replace('l', '1').Replace('|', '1').Replace('O', '0').Replace('o', '0');

    /// <summary>"MATHIOI" as MATH101, or null when it is no code that was misread. Without one real digit the letters have to be a
    /// known subject.</summary>
    static string? AsCode(string word)
    {
        if (word.LastIndexOf(' ') is var blank and > 0 && word.Length - blank > 3 && word[(blank + 1)..].All(char.IsAsciiDigit)) return null;   // "STUDIO 150"
        var tight = word.Replace(" ", "");
        var tail = tight.Length > 4 && char.IsAsciiLetterUpper(tight[^1]) && tight[^1] is not ('I' or 'O') ? tight[^1..] : "";
        var stem = tight[..^tail.Length];
        foreach (var known in (bool[])[true, false])
            foreach (var length in (int[])[3, 4])
            {
                if (stem.Length < length + 2) continue;
                var letters = stem[..^length].ToUpperInvariant();
                var number = stem[^length..];
                if (letters.Length > (known ? 8 : 5) || !letters.All(char.IsAsciiLetterUpper) || !number.All(c => char.IsAsciiDigit(c) || c is 'I' or 'l' or 'O' or '|')) continue;
                if (known ? !TimetableText.IsKnownSubject(letters) : !number.Any(char.IsAsciiDigit)) continue;
                // "PHYS 110" is right as it is, and so is its blank.
                var read = Digits(number);
                return read == number && letters == stem[..^length] ? null : letters + read + tail;
            }
        return null;
    }

    /// <summary>The text of the boxes, row by row from the top.</summary>
    public static string Text(IReadOnlyList<OcrBox> boxes) => TimetableText.ReadingOrder(boxes);

    /// <summary>How far to turn a tilted picture, counterclockwise in radians, or null when it is straight enough (0.3 degrees).
    /// textAngle is Windows' own answer in degrees, how far the text is turned clockwise; where it gives one, its word rectangles
    /// are those of the straightened picture and say nothing about the tilt. Else the slope of the lines says it, as on the Mac.</summary>
    public static double? Straightening(double? textAngle, IEnumerable<IReadOnlyList<PageWord>> lines)
    {
        const double enough = 0.3 * Math.PI / 180;
        if (textAngle is { } degrees && Math.Abs(degrees * Math.PI / 180) > enough) return degrees * Math.PI / 180;
        var angles = new List<double>();
        foreach (var line in lines)
        {
            if (line.Sum(w => w.Text.Length + 1) - 1 < 6) continue;
            var first = line.MinBy(w => w.X)!;
            var last = line.MaxBy(w => w.X)!;
            var dx = last.X + last.W / 2 - (first.X + first.W / 2);
            var dy = first.Y + first.H / 2 - (last.Y + last.H / 2);   // up is positive
            if (!(dx > 4 * Math.Max(first.H, last.H))) continue;   // too short to tell a slope
            angles.Add(Math.Atan2(dy, dx));
        }
        if (angles.Count < 8) return null;
        var mid = angles.Order().ElementAt(angles.Count / 2);
        return Math.Abs(mid) > enough ? -mid : null;
    }

    /// <summary>The picture at another size, each pixel between the four that are nearest to it.</summary>
    public static Picture Resize(Picture image, int width, int height)
    {
        int w = image.Width, h = image.Height;
        var from = image.Rgba;
        var rgba = new byte[checked(width * height * 4)];
        // Where a column comes from is the same in every row.
        var columns = new (int Left, int Right, double Part)[width];
        for (var u = 0; u < width; u++)
        {
            var x = Math.Clamp((u + 0.5) * w / width - 0.5, 0, w - 1);
            columns[u] = ((int)x * 4, Math.Min(w - 1, (int)x + 1) * 4, x - (int)x);
        }
        Parallel.For(0, height, v =>
        {
            var y = Math.Clamp((v + 0.5) * h / height - 0.5, 0, h - 1);
            var fy = y - (int)y;
            var upper = from.AsSpan((int)y * w * 4, w * 4);
            var lower = from.AsSpan(Math.Min(h - 1, (int)y + 1) * w * 4, w * 4);
            var row = rgba.AsSpan(v * width * 4, width * 4);
            for (var u = 0; u < columns.Length; u++)
            {
                var (left, right, fx) = columns[u];
                for (var c = 0; c < 4; c++)
                {
                    var top = upper[left + c] * (1 - fx) + upper[right + c] * fx;
                    var bottom = lower[left + c] * (1 - fx) + lower[right + c] * fx;
                    row[u * 4 + c] = (byte)Math.Round(top * (1 - fy) + bottom * fy);
                }
            }
        });
        return new Picture(width, height, rgba);
    }

    /// <summary>The picture turned counterclockwise about its middle, on white, as large as it then has to be.</summary>
    public static Picture Rotate(Picture image, double radians)
    {
        double cos = Math.Cos(radians), sin = Math.Sin(radians);
        int w = image.Width, h = image.Height;
        // A hair off before rounding up: a quarter turn is not a pixel larger for the cosine's last digits.
        var outW = (int)Math.Ceiling(Math.Abs(w * cos) + Math.Abs(h * sin) - 1e-6);
        var outH = (int)Math.Ceiling(Math.Abs(w * sin) + Math.Abs(h * cos) - 1e-6);
        var rgba = new byte[checked(outW * outH * 4)];
        var from = image.Rgba;
        double Sample(int x, int y, int channel) => x >= 0 && y >= 0 && x < w && y < h ? from[(y * w + x) * 4 + channel] : 255;
        Parallel.For(0, outH, v =>
        {
            for (var u = 0; u < outW; u++)
            {
                double dx = u + 0.5 - outW / 2.0, dy = v + 0.5 - outH / 2.0;
                double x = dx * cos - dy * sin + w / 2.0 - 0.5, y = dx * sin + dy * cos + h / 2.0 - 0.5;
                int x0 = (int)Math.Floor(x), y0 = (int)Math.Floor(y);
                double fx = x - x0, fy = y - y0;
                var at = (v * outW + u) * 4;
                var inside = x0 >= 0 && y0 >= 0 && x0 < w - 1 && y0 < h - 1;
                var upper = inside ? (y0 * w + x0) * 4 : 0;
                for (var c = 0; c < 3; c++)
                {
                    double top, bottom;
                    if (inside)
                    {
                        top = from[upper + c] * (1 - fx) + from[upper + 4 + c] * fx;
                        bottom = from[upper + w * 4 + c] * (1 - fx) + from[upper + w * 4 + 4 + c] * fx;
                    }
                    else
                    {
                        top = Sample(x0, y0, c) * (1 - fx) + Sample(x0 + 1, y0, c) * fx;
                        bottom = Sample(x0, y0 + 1, c) * (1 - fx) + Sample(x0 + 1, y0 + 1, c) * fx;
                    }
                    rgba[at + c] = (byte)Math.Round(top * (1 - fy) + bottom * fy);
                }
                rgba[at + 3] = 255;
            }
        });
        return new Picture(outW, outH, rgba);
    }
}

/// <summary>The text of a PDF and where it stands, by windows/engine/read_timetable.py and the installer's Python.</summary>
public static class PdfText
{
    /// <summary>One entry for each page, at most 12, without a picture. Null when Python can't be asked. Throws NotSupportedException
    /// with the script's sentence for a PDF it can't open.</summary>
    public static async Task<IReadOnlyList<ReadPage>?> ReadAsync(string file, LecternPaths paths, IChildProcesses children, CancellationToken stop = default)
    {
        var script = Path.Combine(paths.Engine, "read_timetable.py");
        if (!File.Exists(paths.Python()) || !File.Exists(script)) return null;
        var start = AgentRun.Python(paths, script, [Path.GetFullPath(file)]);
        AgentRun.Prepare(start, "draft", paths);
        using var within = CancellationTokenSource.CreateLinkedTokenSource(stop);
        within.CancelAfter(TimeSpan.FromMinutes(1));
        try
        {
            using var python = Process.Start(start)!;
            children.Adopt(python);
            var said = python.StandardOutput.ReadToEndAsync(CancellationToken.None);
            var log = python.StandardError.ReadToEndAsync(CancellationToken.None);
            try { await python.WaitForExitAsync(within.Token).ConfigureAwait(false); }
            catch (OperationCanceledException)
            {
                AgentRun.End(python);
                stop.ThrowIfCancellationRequested();
                Log.Write("reading the PDF took too long and was stopped");
                return null;
            }
            foreach (var line in (await log.ConfigureAwait(false)).Split('\n', StringSplitOptions.RemoveEmptyEntries)) Log.Write(line.TrimEnd());
            return Parse(await said.ConfigureAwait(false));
        }
        catch (Win32Exception e)
        {
            Log.Write($"the PDF reader could not be started: {e.Message}");
            return null;
        }
    }

    /// <summary>What the script prints. Null when it is not that.</summary>
    public static IReadOnlyList<ReadPage>? Parse(string json)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            if (root.TryGetProperty("error", out var error)) throw new NotSupportedException(error.GetString());
            return [.. root.GetProperty("pages").EnumerateArray().Select(page =>
            {
                List<OcrBox> boxes = [.. page.GetProperty("items").EnumerateArray().Select(i => new OcrBox(i.GetProperty("text").GetString() ?? "",
                    i.GetProperty("x").GetDouble(), i.GetProperty("y").GetDouble(), i.GetProperty("w").GetDouble(), i.GetProperty("h").GetDouble()))];
                // The text as the PDF has it, as PDFKit gives it on the Mac: lines set close together would run into one in reading order.
                var text = page.GetProperty("text").GetString() ?? "";
                return new ReadPage(boxes, null, string.IsNullOrWhiteSpace(text) ? PageReading.Text(boxes) : text);
            })];
        }
        catch (Exception e) when (e is JsonException or KeyNotFoundException or InvalidOperationException)
        {
            Log.Write($"the PDF reader's answer could not be read: {e.Message}");
            return null;
        }
    }
}
