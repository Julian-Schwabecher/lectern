// A weekly grid in a picture or a PDF, from the boxes of its words (schedule.swift, gridLines … UploadedText).
using System.Text.RegularExpressions;

namespace Lectern.Core;

/// <summary>A picture's pixels, four bytes each (red, green, blue, alpha), from the top left.</summary>
public sealed record Picture(int Width, int Height, byte[] Rgba)
{
    /// <summary>The red, green and blue of a pixel, 0 to 255, or null outside the picture.</summary>
    public (int R, int G, int B)? Rgb(int x, int y)
    {
        if (!(x >= 0 && y >= 0 && x < Width && y < Height)) return null;
        var i = (y * Width + x) * 4;
        return (Rgba[i], Rgba[i + 1], Rgba[i + 2]);
    }
}

/// <summary>A rectangle from 0 to 1, origin at the bottom left.</summary>
internal readonly record struct Box(double X, double Y, double W, double H)
{
    public double MidX => X + W / 2;
    public double MidY => Y + H / 2;
    public double MinX => X;
    public double MaxX => X + W;
    public double MinY => Y;
    public double MaxY => Y + H;
}

internal static partial class TimetableText
{
    internal sealed record GridPiece(int Day, OcrBox Item);

    internal static List<string>? GridLines(IReadOnlyList<OcrBox> items, Picture? image = null)
    {
        if (items.Count < 4) return null;
        var rows = new List<List<OcrBox>>();
        foreach (var item in items.OrderByDescending(i => i.MidY))
        {
            if (rows.Count > 0 && Math.Abs(rows[^1][0].MidY - item.MidY) < 0.02) rows[^1].Add(item);
            else rows.Add([item]);
        }
        if (rows.FirstOrDefault(row => row.Count(i => WeekdayToken(i.Text) != null) >= 3) is not { } header) return null;
        List<(int Day, double X)> headers = [.. header.Where(i => WeekdayToken(i.Text) != null).Select(i => (WeekdayToken(i.Text)!.Value, i.MidX)).OrderBy(h => h.MidX)];
        if (headers.Count < 3) return null;
        var gap = Enumerable.Range(0, headers.Count - 1).Min(i => headers[i + 1].X - headers[i].X);
        int? Column(double x)
        {
            for (var i = 0; i < headers.Count; i++)
            {
                var left = i == 0 ? headers[0].X - gap / 2 : (headers[i - 1].X + headers[i].X) / 2;
                var right = i + 1 == headers.Count ? 1 : (headers[i].X + headers[i + 1].X) / 2;
                if (x >= left && x < right) return headers[i].Day;
            }
            return null;
        }
        static bool IsTimeLabel(string s)
        {
            var t = TrimSpaces(s).Replace(" ", "");
            if (!(t.Length <= 10 && StartTime(t) != null)) return false;
            return t.All(c => char.IsNumber(c) || ":.-apmAPM".Contains(c));
        }
        var gutter = headers[0].X - gap / 2;
        var times = new List<(double Y, Hm T)>();
        foreach (var item in items.Where(i => i.MidX < gutter && IsTimeLabel(i.Text)))
            if (StartTime(item.Text) is { } t) times.Add((item.MidY, t));
        // The row label sits at the top of its band. A room printed at the bottom of the cell is
        // closer to the next hour than to its own class, so nearest-neighbour puts it on the wrong row.
        Hm? RowTime(double y)
        {
            // A title can sit a little above its hour label when the label is centred in the row.
            List<(double Y, Hm T)> over = [.. times.Where(time => time.Y >= y - 0.025).OrderBy(time => time.Y).Take(1)];
            return over.Count > 0 ? over[0].T : null;
        }
        var sortedY = times.Select(t => t.Y).Order().ToList();
        var steps = sortedY.Zip(sortedY.Skip(1), (a, b) => b - a).Where(d => d > 0.015).ToList();
        var pitch = steps.Count > 0 ? steps.Min() : 0.08;
        var pieces = new List<GridPiece>();
        foreach (var item in items)
        {
            if (WeekdayToken(item.Text) != null && item.Text.Length < 14) continue;
            if (item.MidX < gutter && IsTimeLabel(item.Text)) continue;
            if (Column(item.MidX) is not { } day) continue;
            pieces.Add(new GridPiece(day, item));
        }
        // "CIVE 319" and the "Tut" under it are one class. A gap smaller than half an hour keeps them together.
        var clusters = new List<List<GridPiece>>();
        // The days in their order: the Mac takes them as its set has them, which is another order each time.
        foreach (var day in pieces.Select(p => p.Day).Distinct().Order())
        {
            var current = new List<GridPiece>();
            foreach (var piece in pieces.Where(p => p.Day == day).OrderByDescending(p => p.Item.MidY))
            {
                if (current.Count > 0 && piece.Item.MaxY >= current.Min(p => p.Item.MinY) - pitch * 0.45) current.Add(piece);
                else
                {
                    if (current.Count > 0) clusters.Add(current);
                    current = [piece];
                }
            }
            if (current.Count > 0) clusters.Add(current);
        }
        var lines = new List<string>();
        foreach (var cluster in clusters)
        {
            var day = cluster[0].Day;
            var ordered = cluster.OrderByDescending(p => p.Item.MidY).ThenBy(p => p.Item.MinX);
            var blob = string.Join(" ", ordered.Select(p => p.Item.Text));
            var own = cluster.Select(p => TimeRange(p.Item.Text)).FirstOrDefault(t => t != null);
            var top = cluster.Max(p => p.Item.MaxY);
            var mid = cluster.Max(p => p.Item.MidY);
            // A two-hour block has its title in the middle, so the hour it starts is the top of the colour, not the title.
            var span = image == null ? null : BlockSpan(image, [.. cluster.Select(p => new Box(p.Item.X, p.Item.Y, p.Item.W, p.Item.H))], day, headers, gap);
            List<(double Y, Hm T)> hoursDown = [.. times.OrderByDescending(t => t.Y)];
            // Without a coloured block, the title's centre sits on its hour. The top of the text can sit above that hour's label.
            var placed = own ?? RowTime(span == null ? mid : top);
            if (own == null && span is { } block && hoursDown.Count > 0)
            {
                var chosen = hoursDown.OrderBy(t => Math.Abs(t.Y - block.Top)).First();
                var nearest = chosen;
                var lower = hoursDown.FindIndex(t => t.Y < nearest.Y);
                if (lower >= 0 && Math.Abs(hoursDown[lower].Y - block.Top) <= Math.Abs(nearest.Y - block.Top) + 0.003) chosen = hoursDown[lower];
                placed = chosen.T;
                var idx = hoursDown.FindIndex(t => t.Y == chosen.Y);
                if (idx > 0 && idx + 1 < hoursDown.Count)
                {
                    var previous = hoursDown[idx - 1];
                    var next = hoursDown[idx + 1];
                    var titleHour = RowTime(top);
                    var below = chosen.Y < block.Top && block.Top - chosen.Y < 0.0455;
                    if (titleHour?.H == chosen.T.H && titleHour?.M == chosen.T.M && below && block.Bottom < next.Y - 0.02 && Math.Abs(previous.Y - block.Top) <= Math.Abs(chosen.Y - block.Top) + 0.001)
                        placed = previous.T;
                }
            }
            if (placed is not { } time) continue;
            lines.Add(string.Create(System.Globalization.CultureInfo.InvariantCulture, $"{WeekdayName(day)} {time.H:00}:{time.M:00} {blob}"));
        }
        return lines.Count == 0 ? null : lines;
    }

    /// <summary>The pixels of one colour that hang together with the class's own, within its column: their highest and lowest row. The seed is
    /// looked for around the first box, `aside` pixels left of its middle.</summary>
    internal static (int Min, int Max)? BlockRows(Picture image, IReadOnlyList<Box> boxes, int day, List<(int Day, double X)> headers, double gap, int aside)
    {
        static bool Pale((int R, int G, int B) p) => p.R > 242 && p.G > 242 && p.B > 242;
        static bool Ink((int R, int G, int B) p) => (p.R + p.G + p.B) / 3 < 150;
        static bool Colored((int R, int G, int B) p) => Math.Max(p.R, Math.Max(p.G, p.B)) - Math.Min(p.R, Math.Min(p.G, p.B)) > 28 && !Pale(p) && !Ink(p);
        var at = headers.FindIndex(h => h.Day == day);
        if (at < 0 || boxes.Count == 0) return null;
        var header = headers[at];
        var seedBox = boxes[0];
        int w = image.Width, h = image.Height;
        var left = Math.Max(0, (int)((header.X - gap / 2) * w));
        var right = Math.Min(w - 1, (int)((header.X + gap / 2) * w));
        var sx = Math.Min(right - 2, Math.Max(left + 2, (int)(seedBox.MidX * w) - aside));
        var sy = Math.Min(h - 2, Math.Max(1, (int)((1 - seedBox.MidY) * h)));
        (int R, int G, int B)? found = null;
        var start = (X: sx, Y: sy);
        var best = -1;
        for (var dy = -16; dy <= 16; dy++)
            for (var dx = -28; dx <= 28; dx++)
            {
                if (image.Rgb(sx + dx, sy + dy) is not { } p || !Colored(p)) continue;
                var light = p.R + p.G + p.B;
                if (light > best) { best = light; found = p; start = (sx + dx, sy + dy); }
            }
        if (found is not { } seed) return null;
        var rgba = image.Rgba;
        bool Same(int x, int y)
        {
            var i = (y * w + x) * 4;
            var p = (R: (int)rgba[i], G: (int)rgba[i + 1], B: (int)rgba[i + 2]);
            return Math.Abs(p.R - seed.R) < 32 && Math.Abs(p.G - seed.G) < 32 && Math.Abs(p.B - seed.B) < 32 && Colored(p);
        }
        // Only the column is looked through, and the picture can have twelve million pixels. A whole run of a row is taken at once;
        // a pixel of the block is the same one whichever way it is reached.
        int edge = Math.Min(left, start.X), across = Math.Max(right, start.X) - edge + 1;
        var block = new bool[across * h];
        var stack = new Stack<(int X, int Y)>();
        stack.Push(start);
        int minPixelY = start.Y, maxPixelY = start.Y;
        var filled = 0;
        while (stack.Count > 0)
        {
            var (x, y) = stack.Pop();
            if (block[y * across + x - edge]) continue;
            int from = x, to = x;
            while (from > left && Same(from - 1, y)) from--;
            while (to < right && Same(to + 1, y)) to++;
            foreach (ref var inside in block.AsSpan(y * across + from - edge, to - from + 1))
            {
                if (!inside) filled += 1;
                inside = true;
            }
            if (filled > 80_000) return null;
            minPixelY = Math.Min(minPixelY, y);
            maxPixelY = Math.Max(maxPixelY, y);
            for (var next = y - 1; next <= y + 1; next += 2)
            {
                if (next < 0 || next >= h) continue;
                var open = false;
                for (var px = from; px <= to; px++)
                {
                    var goesOn = !block[next * across + px - edge] && Same(px, next);
                    if (goesOn && !open) stack.Push((px, next));
                    // The lightest pixel can lie right of a narrow column, and from there the way only goes to the left.
                    if (goesOn && px > right) stack.Push((px, next));
                    open = goesOn;
                }
            }
        }
        return filled > 40 ? (minPixelY, maxPixelY) : null;
    }

    /// <summary>Top edge of the coloured block around a class, from the bottom of the picture. Null when the page has no block there.</summary>
    internal static double? BlockTop(Picture image, IReadOnlyList<Box> boxes, int day, List<(int Day, double X)> headers, double gap)
    {
        if (!(image.Width > 8 && image.Height > 8)) return null;
        return BlockRows(image, boxes, day, headers, gap, 8) is { } rows ? 1 - (double)rows.Min / image.Height : null;
    }

    /// <summary>Top and bottom of the coloured block. Null when the page has no block there.</summary>
    internal static (double Top, double Bottom)? BlockSpan(Picture image, IReadOnlyList<Box> boxes, int day, List<(int Day, double X)> headers, double gap)
    {
        if (BlockTop(image, boxes, day, headers, gap) == null) return null;
        return BlockRows(image, boxes, day, headers, gap, 0) is { } rows ? (1 - (double)rows.Min / image.Height, 1 - (double)rows.Max / image.Height) : null;
    }

    internal sealed record CellBit(string Line, string Time, string Room, string? Course);

    /// <summary>A cell whose course title the photo missed ("LEC 0101", "4:00 - 5:00", "SF 1105") takes the
    /// course from the one other cell at that time in that room. Two different courses, and it stays blank.</summary>
    internal static List<string> FillMissingCourses(IReadOnlyList<string> lines, IReadOnlyDictionary<string, string> classes)
    {
        List<CellBit> bits = [.. lines.Select(line =>
        {
            var time = StartTime(line) is { } t ? string.Create(System.Globalization.CultureInfo.InvariantCulture, $"{t.H:00}:{t.M:00}") : "";
            var course = CourseCode(line, classes)?.Code;
            return new CellBit(line, time, Room(line, course ?? ""), course);
        })];
        // "SCI 2050" alone reads like a course. Where it is the room of another cell, this cell's course is what the photo missed.
        var rooms = bits.Select(b => b.Room).ToHashSet();
        for (var i = 0; i < bits.Count; i++)
        {
            if (!(bits[i].Course != null && bits[i].Room.Length == 0)) continue;
            var alone = Room(bits[i].Line, "");
            if (rooms.Contains(alone) && alone.Length > 0) bits[i] = bits[i] with { Course = null, Room = alone };
        }
        return [.. bits.Select(bit =>
        {
            if (!(bit.Course == null && bit.Room.Length > 0 && bit.Time.Length > 0)) return bit.Line;
            var codes = bits.Where(b => b.Time == bit.Time && b.Room == bit.Room).Select(b => b.Course).OfType<string>().Distinct().ToList();
            var span = bit.Line.IndexOf(bit.Time, StringComparison.Ordinal);
            if (codes.Count != 1 || span < 0) return bit.Line;
            return bit.Line[..span] + $"{bit.Time} {codes[0]}" + bit.Line[(span + bit.Time.Length)..];
        })];
    }

    internal static int? WeekdayToken(string text)
    {
        var t = text.Trim();
        int from = 0, to = t.Length;
        while (from < to && char.IsPunctuation(t[from])) from++;
        while (to > from && char.IsPunctuation(t[to - 1])) to--;
        return t[from..to].ToLowerInvariant() switch
        {
            "sunday" or "sun" => 1, "monday" or "mon" => 2, "tuesday" or "tue" or "tues" => 3, "wednesday" or "wed" => 4,
            "thursday" or "thu" or "thur" or "thurs" => 5, "friday" or "fri" => 6, "saturday" or "sat" => 7, _ => null,
        };
    }

    internal static string ReadingOrder(IReadOnlyList<OcrBox> items)
    {
        var sorted = SortedAsOnTheMac(items, (a, b) => Math.Abs(a.MidY - b.MidY) > 0.015 ? a.MidY > b.MidY : a.MinX < b.MinX);
        var lines = new List<string>();
        var current = new List<OcrBox>();
        void Flush()
        {
            if (current.Count == 0) return;
            lines.Add(string.Join(" ", current.Select(i => i.Text)));
            current = [];
        }
        foreach (var item in sorted)
        {
            if (current.Count > 0 && Math.Abs(current[^1].MidY - item.MidY) > 0.015) Flush();
            current.Add(item);
        }
        Flush();
        return string.Join("\n", lines);
    }

    /// <summary>Swift's sort (a Timsort without galloping). Where "comes before" is no true order, as with boxes that are nearly on one line,
    /// only the same steps give the same result.</summary>
    internal static List<T> SortedAsOnTheMac<T>(IReadOnlyList<T> items, Func<T, T, bool> before)
    {
        List<T> a = [.. items];
        var n = a.Count;
        var minimum = n;
        if (n >= 64)
        {
            var shift = System.Numerics.BitOperations.Log2((uint)n) - 5;
            minimum = (n >> shift) + ((n & ((1 << shift) - 1)) == 0 ? 0 : 1);
        }
        var runs = new List<(int From, int To)>();
        void Merge(int i)
        {
            // Runs i - 1 and i become one.
            int low = runs[i - 1].From, mid = runs[i].From, high = runs[i].To;
            if (mid - low < high - mid)
            {
                var left = a.GetRange(low, mid - low);
                int l = 0, r = mid, to = low;
                while (l < left.Count && r < high) a[to++] = before(a[r], left[l]) ? a[r++] : left[l++];
                while (l < left.Count) a[to++] = left[l++];
            }
            else
            {
                var right = a.GetRange(mid, high - mid);
                int l = mid - 1, r = right.Count - 1, to = high - 1;
                while (r >= 0 && l >= low) a[to--] = before(right[r], a[l]) ? a[l--] : right[r--];
                while (r >= 0) a[to--] = right[r--];
            }
            runs[i - 1] = (low, high);
            runs.RemoveAt(i);
        }
        int Count(int i) => runs[i].To - runs[i].From;
        var start = 0;
        while (start < n)
        {
            var end = start + 1;
            if (end < n)
            {
                var descending = before(a[end], a[start]);
                while (++end < n && before(a[end], a[end - 1]) == descending) { }
                if (descending) a.Reverse(start, end - start);
            }
            if (end < n && end - start < minimum)
            {
                var limit = Math.Min(n, start + minimum);
                for (var i = end; i < limit; i++)
                    for (var j = i; j > start && before(a[j], a[j - 1]); j--) (a[j], a[j - 1]) = (a[j - 1], a[j]);
                end = limit;
            }
            runs.Add((start, end));
            while (runs.Count > 1)
            {
                var i = runs.Count - 1;
                if (i >= 3 && Count(i - 3) <= Count(i - 2) + Count(i - 1) || i >= 2 && Count(i - 2) <= Count(i - 1) + Count(i))
                {
                    if (Count(i - 2) < Count(i)) i -= 1;
                }
                else if (Count(i - 1) > Count(i)) break;
                Merge(i);
            }
            start = end;
        }
        while (runs.Count > 1) Merge(runs.Count - 1);
        return a;
    }

    /// <summary>The day the 14-day window opens. A start of classes still ahead moves that window forward,
    /// so a timetable imported before term shows the first classes.</summary>
    internal static DateTime ScheduleAnchor(DateTime now, DateTime? firstDay)
    {
        if (firstDay is not { } day) return now;
        return day.Date > now.Date ? day.Date : now;
    }

    /// <summary>A weekly grid in a picture, as lines. They are the same for every start, and a large picture takes seconds.</summary>
    internal static string? GridText(IReadOnlyList<OcrBox> boxes, Picture? image, IReadOnlyDictionary<string, string> classes)
    {
        if (!(boxes.Count > 0 && TimetableLines(boxes, image) is { } lines)) return null;
        if (StandIns(new UploadedText(string.Join("\n", lines), null), null, DateTime.Now, [], classes) is not { } lent) return string.Join("\n", FillMissingCourses(lines, classes));
        return lent.Returned(string.Join("\n", FillMissingCourses([.. lines.Select(l => lent.Lent(l))], lent.Lent(classes))));
    }

    /// <summary>The text of a timetable, with what is the same in it for all weeks. A term is read two weeks at a time, and a calendar can have hundreds of events.
    /// Make one for each time a timetable is read and don't keep it: hours without a time zone are those of where the PC is now.</summary>
    internal sealed class UploadedText
    {
        public string Plain { get; }
        /// <summary>null when it is not a calendar.</summary>
        public List<CalendarEvent>? Calendar { get; }
        public KeptCodes Kept { get; } = new();

        public UploadedText(string text)
        {
            var plain = NormalizeSchedule(text);
            if (Regex.IsMatch(plain, """<(?:html|body|p|br|div|table|tr|h[1-6])\b""", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)
                && !plain.Contains("BEGIN:VEVENT", StringComparison.Ordinal))
                plain = StripHTML(plain);
            Plain = plain;
            Calendar = plain.Contains("BEGIN:VEVENT", StringComparison.Ordinal) ? CalendarEvents(plain) : null;
        }

        public UploadedText(string plain, List<CalendarEvent>? calendar)
        {
            Plain = plain;
            Calendar = calendar;
        }
    }
}
