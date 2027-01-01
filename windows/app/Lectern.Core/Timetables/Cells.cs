// Screenshot timetables: recover each visual cell, then read the text inside it (app/schedule_ocr.swift, from hasMeridiem on).
// The Mac's document table is only there on macOS 26, and nothing is cached here.
using System.Globalization;

namespace Lectern.Core;

internal static partial class TimetableText
{
    internal sealed record CellRect(int Day, Box Box);   // normalized, origin at the bottom left

    internal sealed record TimeMark(double Y, Hm Time, bool Marked);

    internal static bool HasMeridiem(string text) => Has(text, """(?i)\b(?:a\.?m\.?|p\.?m\.?)\b|[0-9]\s*(?:a\.?m\.?|p\.?m\.?)""");

    internal static List<TimeMark> AfternoonMarks(IReadOnlyList<TimeMark> marks)
    {
        var seenLate = false;
        var result = new List<TimeMark>();
        foreach (var each in marks.OrderByDescending(m => m.Y))
        {
            var mark = each;
            if (mark.Time.H >= 11) seenLate = true;
            if (seenLate && !mark.Marked && mark.Time.H is >= 1 and <= 7) mark = mark with { Time = mark.Time with { H = mark.Time.H + 12 } };
            result.Add(mark);
        }
        return result;
    }

    internal static bool Pale((int R, int G, int B) p) => p.R > 242 && p.G > 242 && p.B > 242;
    internal static bool Colored((int R, int G, int B) p) => Math.Max(p.R, Math.Max(p.G, p.B)) - Math.Min(p.R, Math.Min(p.G, p.B)) > 28 && !Pale(p);
    internal static bool Similar((int R, int G, int B) a, (int R, int G, int B) b, int tol = 38) =>
        Math.Abs(a.R - b.R) < tol && Math.Abs(a.G - b.G) < tol && Math.Abs(a.B - b.B) < tol;

    internal static int Luminance((int R, int G, int B) p) => (p.R + p.G + p.B) / 3;

    internal static List<(int Day, double X, double Y)>? WeekdayHeaders(IReadOnlyList<OcrBox> items)
    {
        var rows = new List<List<OcrBox>>();
        foreach (var item in items.OrderByDescending(i => i.MidY))
        {
            if (rows.Count > 0 && Math.Abs(rows[^1][0].MidY - item.MidY) < 0.02) rows[^1].Add(item);
            else rows.Add([item]);
        }
        if (rows.FirstOrDefault(row => row.Count(i => WeekdayToken(i.Text) != null) >= 3) is not { } header) return null;
        List<(int Day, double X, double Y)> headers = [.. header.Where(i => WeekdayToken(i.Text) != null)
            .Select(i => (WeekdayToken(i.Text)!.Value, i.MidX, i.MidY)).OrderBy(h => h.MidX)];
        return headers.Count >= 3 ? headers : null;
    }

    internal static bool IsTimeLabel(string s)
    {
        var t = TrimSpaces(s).Replace(" ", "");
        if (!(t.Length <= 10 && StartTime(t) != null)) return false;
        return t.All(c => char.IsNumber(c) || ":.-apmAPM".Contains(c));
    }

    internal static List<(int Day, double Left, double Right)> ColumnBounds(List<(int Day, double X, double Y)> headers)
    {
        var gap = headers.Count > 1 ? Enumerable.Range(0, headers.Count - 1).Min(i => headers[i + 1].X - headers[i].X) : 0.2;
        return [.. Enumerable.Range(0, headers.Count).Select(i =>
        {
            var left = i == 0 ? headers[0].X - gap / 2 : (headers[i - 1].X + headers[i].X) / 2;
            var right = i + 1 == headers.Count ? Math.Min(1, headers[i].X + gap / 2) : (headers[i].X + headers[i + 1].X) / 2;
            return (headers[i].Day, left, right);
        })];
    }

    internal static List<TimeMark> TimeMarks(IReadOnlyList<OcrBox> items, double gutter)
    {
        var marks = new List<TimeMark>();
        foreach (var item in items.Where(i => i.MidX < gutter && IsTimeLabel(i.Text)))
            if (StartTime(item.Text) is { } t) marks.Add(new TimeMark(item.MidY, t, HasMeridiem(item.Text)));
        return AfternoonMarks(marks);
    }

    internal static Hm? NearestTime(IReadOnlyList<TimeMark> marks, double y) => marks.MinBy(m => Math.Abs(m.Y - y))?.Time;

    /// <summary>The distance from one hour label to the next, in the middle of them all.</summary>
    static double MarkPitch(List<TimeMark> ordered)
    {
        List<double> gaps = [.. ordered.Zip(ordered.Skip(1), (a, b) => a.Y - b.Y).Where(d => d > 0.01)];
        return gaps.Count > 0 ? gaps.Order().ElementAt(gaps.Count / 2) : 0.08;
    }

    /// <summary>Hour labels usually sit in the middle of the row, so a cell's top is mapped to the
    /// hour band around the nearest label rather than to the label above the top.</summary>
    internal static Hm? TimeForCellTop(IReadOnlyList<TimeMark> marks, double top)
    {
        List<TimeMark> ordered = [.. marks.OrderByDescending(m => m.Y)];
        if (ordered.Count == 0) return null;
        var pitch = MarkPitch(ordered);
        for (var i = 0; i < ordered.Count - 1; i++)
        {
            var boundary = (ordered[i].Y + ordered[i + 1].Y) / 2;
            if (top < boundary && boundary - top < 0.008) return ordered[i + 1].Time;
        }
        for (var i = 0; i < ordered.Count; i++)
        {
            var upper = i == 0 ? ordered[i].Y + pitch / 2 : (ordered[i - 1].Y + ordered[i].Y) / 2;
            var lower = i + 1 == ordered.Count ? ordered[i].Y - pitch / 2 : (ordered[i].Y + ordered[i + 1].Y) / 2;
            if (top <= upper && top > lower) return ordered[i].Time;
        }
        return NearestTime(marks, top);
    }

    /// <summary>A two-hour block can start just below the hour line, so its top sits halfway between
    /// two labels. If the block also runs past the next hour, the earlier label is the start.</summary>
    internal static Hm? TimeForSpan(IReadOnlyList<TimeMark> marks, double top, double? bottom)
    {
        if (TimeForCellTop(marks, top) is not { } chosen) return null;
        List<TimeMark> ordered = [.. marks.OrderByDescending(m => m.Y)];
        var idx = ordered.FindIndex(m => m.Time.H == chosen.H && m.Time.M == chosen.M);
        if (!(idx > 0 && idx + 1 < ordered.Count && bottom is { } end)) return chosen;
        var label = ordered[idx];
        var previous = ordered[idx - 1];
        var next = ordered[idx + 1];
        var below = label.Y < top && top - label.Y < 0.0455;
        if (below && end < next.Y - 0.02 && Math.Abs(previous.Y - top) <= Math.Abs(label.Y - top) + 0.001) chosen = previous.Time;
        return chosen;
    }

    /// <summary>Hour a coloured block ends. A bottom that sits a hair into the next hour still belongs
    /// to the hour above, so the following class can start on that hour.</summary>
    internal static Hm? TimeForCellEnd(IReadOnlyList<TimeMark> marks, double bottom)
    {
        if (TimeForCellTop(marks, bottom) is not { } chosen) return null;
        List<TimeMark> ordered = [.. marks.OrderByDescending(m => m.Y)];
        var idx = ordered.FindIndex(m => m.Time.H == chosen.H && m.Time.M == chosen.M);
        if (!(idx > 0)) return chosen;
        var boundary = (ordered[idx - 1].Y + ordered[idx].Y) / 2;
        if (bottom < boundary && boundary - bottom < 0.012) chosen = ordered[idx - 1].Time;
        return chosen;
    }

    internal static Box VisionRect(int left, int top, int right, int bottom, int width, int height)
    {
        var x = (double)left / width;
        var w = (double)Math.Max(1, right - left) / width;
        var y = 1 - (double)bottom / height;
        var h = (double)Math.Max(1, bottom - top) / height;
        return new Box(x, y, w, h);
    }

    /// <summary>Coloured blocks grown from the OCR text inside each weekday column. Row majorities
    /// bridge the holes that white or black letters leave in a filled cell.</summary>
    internal static List<CellRect> ColorCells(Picture image, IReadOnlyList<OcrBox> items, List<(int Day, double X, double Y)> headers, List<(int Day, double Left, double Right)> columns)
    {
        if (!(image.Width > 8 && image.Height > 8)) return [];
        int w = image.Width, h = image.Height;
        var headerY = headers.Count > 0 ? headers.Min(x => x.Y) : 0.9;
        (int Day, double Left, double Right)? column(double x)
        {
            foreach (var c in columns)
                if (x >= c.Left && x < c.Right) return c;
            return null;
        }
        (int R, int G, int B)? seedColor(int left, int right, int y)
        {
            var cols = new List<(int R, int G, int B)>();
            for (var x = left; x < right; x += 2)
                if (image.Rgb(x, y) is { } p && Colored(p)) cols.Add(p);
            if (cols.Count < 8) return null;
            var n = cols.Count;
            return (cols.Sum(c => c.R) / n, cols.Sum(c => c.G) / n, cols.Sum(c => c.B) / n);
        }
        bool rowHits(int y, int left, int right, (int R, int G, int B) seed)
        {
            if (!(y >= 0 && y < h && right > left)) return false;
            int hit = 0, total = 0;
            var row = image.Rgba.AsSpan(y * w * 4, w * 4);
            for (var x = left; x < right; x += 2)
            {
                var p = ((int)row[x * 4], (int)row[x * 4 + 1], (int)row[x * 4 + 2]);
                total += 1;
                if (Similar(p, seed, 42) && Colored(p)) hit += 1;
            }
            return total > 0 && hit * 100 >= total * 22;
        }
        var cells = new List<CellRect>();
        foreach (var item in items)
        {
            if (WeekdayToken(item.Text) != null && item.Text.Length < 14) continue;
            if (IsTimeLabel(item.Text)) continue;
            if (!(item.MidY < headerY - 0.01) || column(item.MidX) is not { } at) continue;
            var left = Math.Max(0, (int)(at.Left * w));
            var right = Math.Min(w - 1, (int)(at.Right * w));
            var startY = Math.Min(h - 1, Math.Max(0, (int)((1 - item.MidY) * h)));
            if (seedColor(left, right, startY) is not { } seed) continue;
            if (!rowHits(startY, left, right, seed)) continue;
            int top = startY, bottom = startY;
            var gap = 0;
            while (top > 0)
            {
                if (rowHits(top - 1, left, right, seed))
                {
                    top -= 1;
                    gap = 0;
                }
                else if (gap < 4)
                {
                    top -= 1;
                    gap += 1;
                }
                else
                {
                    top += gap;
                    break;
                }
            }
            gap = 0;
            while (bottom + 1 < h)
            {
                if (rowHits(bottom + 1, left, right, seed))
                {
                    bottom += 1;
                    gap = 0;
                }
                else if (gap < 4)
                {
                    bottom += 1;
                    gap += 1;
                }
                else
                {
                    bottom -= gap;
                    break;
                }
            }
            if (!(bottom - top > h / 45)) continue;
            var box = VisionRect(left, top, right, bottom + 1, w, h);
            if (cells.Any(c => c.Day == at.Day && Math.Abs(c.Box.MinY - box.MinY) < 0.01 && Math.Abs(c.Box.H - box.H) < 0.015)) continue;
            cells.Add(new CellRect(at.Day, box));
        }
        return cells;
    }

    /// <summary>Ruled cells, for a printed grid whose blocks are not filled with colour.</summary>
    internal static List<CellRect> RuledCells(Picture image, List<(int Day, double Left, double Right)> columns, double gutter, double headerY)
    {
        if (!(image.Width > 8 && image.Height > 8)) return [];
        int w = image.Width, h = image.Height;
        var left = Math.Max(0, (int)(gutter * w));
        var top = Math.Max(0, (int)((1 - headerY + 0.015) * h));
        bool dark(int x, int y)
        {
            if (image.Rgb(x, y) is not { } p) return false;
            var sat = Math.Max(p.R, Math.Max(p.G, p.B)) - Math.Min(p.R, Math.Min(p.G, p.B));
            return sat < 28 && Luminance(p) < 210;
        }
        var rowHits = new int[h];
        for (var y = top; y < h; y++)
        {
            var n = 0;
            for (var x = left; x < w; x++)
                if (dark(x, y)) n += 1;
            rowHits[y] = n;
        }
        var colHits = new int[w];
        for (var x = left; x < w; x++)
        {
            var n = 0;
            for (var y = top; y < h; y++)
                if (dark(x, y)) n += 1;
            colHits[x] = n;
        }
        var rowNeed = Math.Max(12, (w - left) * 45 / 100);
        var colNeed = Math.Max(12, (h - top) * 45 / 100);
        static List<int> bands(int[] hits, int need, int start)
        {
            var found = new List<int>();
            var i = start;
            while (i < hits.Length)
            {
                if (hits[i] >= need)
                {
                    var j = i;
                    while (j + 1 < hits.Length && hits[j + 1] >= need) j += 1;
                    found.Add((i + j) / 2);
                    i = j + 1;
                }
                else i += 1;
            }
            return found;
        }
        var rows = bands(rowHits, rowNeed, top);
        var cols = bands(colHits, colNeed, left);
        if (cols.Count < 3) cols = [.. columns.Select(c => (int)((c.Left + c.Right) / 2 * w))];
        if (!(rows.Count >= 3 && cols.Count >= 3)) return [];
        var cells = new List<CellRect>();
        for (var r = 0; r < rows.Count - 1; r++)
        {
            int y0 = rows[r], y1 = rows[r + 1];
            if (!(y1 - y0 > h / 50)) continue;
            foreach (var column in columns)
            {
                int x0 = (int)(column.Left * w), x1 = (int)(column.Right * w);
                if (!(x1 - x0 > w / 30)) continue;
                cells.Add(new CellRect(column.Day, VisionRect(x0, y0, x1, y1, w, h)));
            }
        }
        return cells;
    }

    /// <summary>The words of a cell and its padding, without day names and hour labels.</summary>
    static List<OcrBox> ItemsInside(CellRect cell, IReadOnlyList<OcrBox> items)
    {
        const double pad = 0.008;
        double minX = cell.Box.MinX - pad, maxX = cell.Box.MaxX + pad, minY = cell.Box.MinY - pad, maxY = cell.Box.MaxY + pad;
        return [.. items.Where(item => item.MidX >= minX && item.MidX < maxX && item.MidY >= minY && item.MidY < maxY
            && WeekdayToken(item.Text) == null && !IsTimeLabel(item.Text))];
    }

    internal static string TextInside(CellRect cell, IReadOnlyList<OcrBox> items) => string.Join(" ",
        SortedAsOnTheMac(ItemsInside(cell, items), (a, b) => Math.Abs(a.MidY - b.MidY) > 0.012 ? a.MidY > b.MidY : a.MinX < b.MinX).Select(i => i.Text));

    internal static List<Box> BoxesInside(CellRect cell, IReadOnlyList<OcrBox> items) => [.. ItemsInside(cell, items).Select(i => new Box(i.X, i.Y, i.W, i.H))];

    internal static List<string>? CellLines(IReadOnlyList<CellRect> cells, IReadOnlyList<OcrBox> items, IReadOnlyList<TimeMark> marks, Picture? image,
        List<(int Day, double X)> headers, double gap)
    {
        var placed = new List<(int Day, double Top, double Bottom, Hm Time, string Blob, bool Own)>();
        foreach (var cell in cells)
        {
            var blob = TextInside(cell, items);
            if (blob.Length == 0) continue;
            var span = image == null ? null : BlockSpan(image, BoxesInside(cell, items), cell.Day, headers, gap);
            var top = span?.Top ?? cell.Box.MaxY;
            var bottom = span?.Bottom ?? cell.Box.MinY;
            Hm? own = TimeRange(blob);
            if (own is { } time && TimeForSpan(marks, top, bottom) is { } near && near.H == time.H + 12) own = time with { H = near.H };
            if ((own ?? TimeForSpan(marks, top, bottom)) is not { } start) continue;
            placed.Add((cell.Day, top, bottom, start, blob, own != null));
        }
        var lines = new List<string>();
        var pitch = MarkPitch([.. marks.OrderByDescending(m => m.Y)]);
        (int Day, double Bottom, int EndHour)? previous = null;
        foreach (var item in placed.OrderBy(p => p.Day).ThenByDescending(p => p.Top))
        {
            var time = item.Time;
            if (!item.Own && item.Top - item.Bottom > pitch * 1.45 && previous is { } before && before.Day == item.Day
                && before.Bottom <= item.Top + 0.03 && before.EndHour <= time.H && time.H - before.EndHour <= 1)
                time = new Hm(before.EndHour, time.M);
            if (TimeForCellEnd(marks, item.Bottom) is { } end) previous = (item.Day, item.Bottom, end.H);
            lines.Add(string.Create(CultureInfo.InvariantCulture, $"{WeekdayName(item.Day)} {time.H:00}:{time.M:00} {item.Blob}"));
        }
        return lines.Count == 0 ? null : lines;
    }

    internal static List<string>? VisualCellLines(IReadOnlyList<OcrBox> items, Picture image)
    {
        if (WeekdayHeaders(items) is not { } headers) return null;
        var columns = ColumnBounds(headers);
        var gap = headers.Count > 1 ? Enumerable.Range(0, headers.Count - 1).Min(i => headers[i + 1].X - headers[i].X) : 0.2;
        var gutter = headers[0].X - gap / 2;
        var marks = TimeMarks(items, gutter);
        if (marks.Count < 2) return null;
        List<(int Day, double X)> flat = [.. headers.Select(h => (h.Day, h.X))];
        var colored = ColorCells(image, items, headers, columns);
        if (CellLines(colored, items, marks, image, flat, gap) is { Count: >= 2 } lines) return lines;
        var headerY = headers.Max(h => h.Y);
        var ruled = RuledCells(image, columns, gutter, headerY);
        return CellLines(ruled, items, marks, image, flat, gap);
    }

    internal static bool LooksLikeCourse(string text) =>
        Re("""\b([A-Z]{3,5})\s?\d{2,4}[A-Z]?\d?\b""").Matches(text).Any(m => m.Groups[1].Value is not ("LEC" or "TUT" or "PRA" or "LAB" or "SEM"));

    internal static int LineScore(IReadOnlyList<string> lines, Func<string, bool> isCourse)
    {
        var score = 0;
        var courses = 0;
        foreach (var line in lines)
        {
            if (StartTime(line) is { H: >= 7 and <= 21 }) score += 3;
            else score -= 6;
            if (isCourse(line))
            {
                courses += 1;
                score += 10;
            }
            if (Has(line, """(?i)\b(?:lec|tut|pra|lab|lecture|tutorial)\b""")) score += 1;
        }
        if (courses * 2 < lines.Count) score -= 20;
        return score;
    }

    /// <summary>The weekly lines of a photographed timetable. Visual cells win when they can be found;
    /// otherwise the older reading that clusters OCR boxes by column.</summary>
    internal static List<string>? TimetableLines(IReadOnlyList<OcrBox> items, Picture? image)
    {
        var candidates = new List<List<string>>();
        if (image != null && VisualCellLines(items, image) is { } visual) candidates.Add(visual);
        if (GridLines(items, image) is { } grid) candidates.Add(grid);
        // "18.06" and "MATH 1A" count as courses where no line has a usual code.
        Func<string, bool> isCourse = candidates.SelectMany(c => c).Any(LooksLikeCourse) ? LooksLikeCourse : HasOtherCode;
        return candidates.MaxBy(c => LineScore(c, isCourse));
    }
}
