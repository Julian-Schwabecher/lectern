using Lectern.Core;
using Xunit;

/// <summary>Resize and Rotate work on many rows at once. What they give is compared with the plain rule for each pixel: text
/// recognition reads other words when a pixel differs.</summary>
public sealed class PictureSizesTests
{
    static Picture Made(int width, int height)
    {
        var rgba = new byte[width * height * 4];
        new Random(width * 1000 + height).NextBytes(rgba);
        return new(width, height, rgba);
    }

    static double At(Picture p, int x, int y, int channel) => p.Rgba[(y * p.Width + x) * 4 + channel];

    [Theory]
    [InlineData(90, 41, 270, 123)]
    [InlineData(120, 91, 80, 60)]
    [InlineData(1, 1, 7, 5)]
    [InlineData(7, 5, 1, 1)]
    [InlineData(1, 33, 1, 99)]
    [InlineData(57, 1, 19, 1)]
    public void EachPixelLiesBetweenItsFourNearest(int w, int h, int width, int height)
    {
        var from = Made(w, h);
        var want = new byte[width * height * 4];
        for (var v = 0; v < height; v++)
            for (var u = 0; u < width; u++)
                for (var c = 0; c < 4; c++)
                {
                    double x = Math.Clamp((u + 0.5) * w / width - 0.5, 0, w - 1), y = Math.Clamp((v + 0.5) * h / height - 0.5, 0, h - 1);
                    int x0 = (int)x, y0 = (int)y, x1 = Math.Min(w - 1, x0 + 1), y1 = Math.Min(h - 1, y0 + 1);
                    double fx = x - x0, fy = y - y0;
                    var top = At(from, x0, y0, c) * (1 - fx) + At(from, x1, y0, c) * fx;
                    var bottom = At(from, x0, y1, c) * (1 - fx) + At(from, x1, y1, c) * fx;
                    want[(v * width + u) * 4 + c] = (byte)Math.Round(top * (1 - fy) + bottom * fy);
                }
        var made = PageReading.Resize(from, width, height);
        Assert.Equal((width, height), (made.Width, made.Height));
        Assert.Equal(want, made.Rgba);
    }

    [Theory]
    [InlineData(90, 61, 4)]
    [InlineData(61, 90, -4)]
    [InlineData(40, 30, 0.5)]
    [InlineData(40, 30, 90)]
    [InlineData(17, 13, -33)]
    [InlineData(1, 1, 4)]
    [InlineData(57, 1, 180)]
    public void ATurnedPictureIsWhiteWhereThereWasNone(int w, int h, double degrees)
    {
        var from = Made(w, h);
        var radians = degrees * Math.PI / 180;
        double cos = Math.Cos(radians), sin = Math.Sin(radians);
        var made = PageReading.Rotate(from, radians);
        double Seen(int x, int y, int c) => x >= 0 && y >= 0 && x < w && y < h ? At(from, x, y, c) : 255;
        var want = new byte[made.Width * made.Height * 4];
        for (var v = 0; v < made.Height; v++)
            for (var u = 0; u < made.Width; u++)
                for (var c = 0; c < 4; c++)
                {
                    double dx = u + 0.5 - made.Width / 2.0, dy = v + 0.5 - made.Height / 2.0;
                    double x = dx * cos - dy * sin + w / 2.0 - 0.5, y = dx * sin + dy * cos + h / 2.0 - 0.5;
                    int x0 = (int)Math.Floor(x), y0 = (int)Math.Floor(y);
                    double fx = x - x0, fy = y - y0;
                    var top = Seen(x0, y0, c) * (1 - fx) + Seen(x0 + 1, y0, c) * fx;
                    var bottom = Seen(x0, y0 + 1, c) * (1 - fx) + Seen(x0 + 1, y0 + 1, c) * fx;
                    want[(v * made.Width + u) * 4 + c] = c == 3 ? (byte)255 : (byte)Math.Round(top * (1 - fy) + bottom * fy);
                }
        Assert.Equal(want, made.Rgba);
    }
}
