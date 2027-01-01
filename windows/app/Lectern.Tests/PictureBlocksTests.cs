using Lectern.Core;
using Xunit;

/// <summary>The coloured block of a class, filled a run of a row at a time, has the same highest and lowest row as when it is filled
/// pixel by pixel.</summary>
public sealed class PictureBlocksTests
{
    static bool Colored((int R, int G, int B) p) =>
        Math.Max(p.R, Math.Max(p.G, p.B)) - Math.Min(p.R, Math.Min(p.G, p.B)) > 28 && !(p.R > 242 && p.G > 242 && p.B > 242) && (p.R + p.G + p.B) / 3 >= 150;

    /// <summary>The plain rule: from the lightest coloured pixel near the middle of the box to every neighbour of nearly the same colour.</summary>
    static (int Min, int Max)? Plain(Picture image, Box box, double x, double gap, int aside)
    {
        int w = image.Width, h = image.Height;
        int left = Math.Max(0, (int)((x - gap / 2) * w)), right = Math.Min(w - 1, (int)((x + gap / 2) * w));
        var sx = Math.Min(right - 2, Math.Max(left + 2, (int)(box.MidX * w) - aside));
        var sy = Math.Min(h - 2, Math.Max(1, (int)((1 - box.MidY) * h)));
        (int R, int G, int B)? seed = null;
        var start = (X: sx, Y: sy);
        var best = -1;
        for (var dy = -16; dy <= 16; dy++)
            for (var dx = -28; dx <= 28; dx++)
                if (image.Rgb(sx + dx, sy + dy) is { } p && Colored(p) && p.R + p.G + p.B > best) (best, seed, start) = (p.R + p.G + p.B, p, (sx + dx, sy + dy));
        if (seed is not { } s) return null;
        var seen = new HashSet<(int, int)>();
        var stack = new Stack<(int X, int Y)>();
        stack.Push(start);
        int low = start.Y, high = start.Y, filled = 0;
        while (stack.TryPop(out var at))
        {
            if (!seen.Add(at) || image.Rgb(at.X, at.Y) is not { } p || !Colored(p) || Math.Abs(p.R - s.R) >= 32 || Math.Abs(p.G - s.G) >= 32 || Math.Abs(p.B - s.B) >= 32) continue;
            if (++filled > 80_000) return null;
            (low, high) = (Math.Min(low, at.Y), Math.Max(high, at.Y));
            if (at.X > left) stack.Push((at.X - 1, at.Y));
            if (at.X < right) stack.Push((at.X + 1, at.Y));
            if (at.Y > 0) stack.Push((at.X, at.Y - 1));
            if (at.Y < h - 1) stack.Push((at.X, at.Y + 1));
        }
        return filled > 40 ? (low, high) : null;
    }

    /// <summary>White paper with coloured blocks, holes in them, and single pixels of another shade.</summary>
    static Picture Paper(Random random, int w, int h)
    {
        var rgba = new byte[w * h * 4];
        Array.Fill(rgba, (byte)255);
        for (var n = 0; n < 14; n++)
        {
            var white = n % 3 == 2;
            int red = white ? 255 : random.Next(120, 256), green = white ? 255 : random.Next(120, 256), blue = white ? 255 : random.Next(120, 256);
            int left = random.Next(w), top = random.Next(h), right = Math.Min(w, left + random.Next(4, w)), bottom = Math.Min(h, top + random.Next(4, h / 2));
            for (var y = top; y < bottom; y++)
                for (var x = left; x < right; x++)
                {
                    if (random.Next(5) == 0) continue;
                    var i = (y * w + x) * 4;
                    (rgba[i], rgba[i + 1], rgba[i + 2]) = ((byte)Math.Max(0, red - random.Next(12)), (byte)green, (byte)blue);
                }
        }
        return new(w, h, rgba);
    }

    [Fact]
    public void ABlockHasTheSameRowsHoweverItIsFilled()
    {
        var random = new Random(7);
        int found = 0, tooLarge = 0;
        for (var n = 0; n < 400; n++)
        {
            var image = n < 380 ? Paper(random, random.Next(12, 160), random.Next(12, 160)) : Paper(random, 1000, 900);
            var box = new Box(random.NextDouble() * 0.9, random.NextDouble() * 0.9, 0.08, 0.03);
            // A narrow column too, where the lightest pixel can lie outside it.
            double x = random.NextDouble(), gap = n % 4 == 0 ? 0.05 : 0.2 + random.NextDouble() * 0.7;
            var aside = n % 2 * 8;
            var want = Plain(image, box, x, gap, aside);
            Assert.Equal(want, TimetableText.BlockRows(image, [box], 2, [(2, x)], gap, aside));
            if (want is not null) found++; else if (image.Width == 1000) tooLarge++;
        }
        Assert.True(found > 100 && tooLarge > 0, $"{found} blocks, {tooLarge} without an answer in large pictures");
    }
}
