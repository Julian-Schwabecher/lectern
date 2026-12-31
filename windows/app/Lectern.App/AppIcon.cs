// The app's icon in the colours of app/icon/palettes.tsv, as on the Mac: on the window and its taskbar button, on the icon
// in the notification area, and on the shortcuts in the Start menu and on the taskbar. Amber on a light tile is Lectern.ico.
using System.IO;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Lectern.Core;
using Lectern.Windows;

namespace Lectern.App;

public static class AppIcon
{
    /// <summary>Only the real app sets this: nothing outside the process is touched in a test.</summary>
    public static bool Shortcuts { get; set; }
    /// <summary>The icon is another one than before.</summary>
    public static event Action? Changed;

    private const string Own = "pack://application:,,,/Lectern;component/";
    private static IReadOnlyList<(string Id, string Name)>? palettes;

    /// <summary>The first is the one the app ships with.</summary>
    public static IReadOnlyList<(string Id, string Name)> Palettes => palettes ??= Read();

    private static IReadOnlyList<(string, string)> Read()
    {
        using var text = new StreamReader(Application.GetResourceStream(new Uri(Own + "icon/palettes.tsv")).Stream);
        return [.. text.ReadToEnd().Split('\n').Where(l => l.Trim() is { Length: > 0 } && !l.StartsWith('#'))
            .Select(l => l.TrimEnd('\r').Split('\t')).Select(f => (f[0], f[1]))];
    }

    public static string Colour(string? id) => Palettes.Any(p => p.Id == id) ? id! : Palettes[0].Id;

    /// <summary>"auto" follows the mode Windows uses for apps.</summary>
    public static bool Dark(string? look) => look == "dark" || (look != "light" && Theme.Dark);

    private static bool Shipped(string colour, bool dark) => colour == Palettes[0].Id && !dark;

    private static readonly Dictionary<string, BitmapSource> drawings = [];

    private static BitmapSource Drawing(string colour, bool dark)
    {
        var name = $"{colour}-{(dark ? "dark" : "light")}";
        if (drawings.TryGetValue(name, out var kept)) return kept;
        using var stream = Application.GetResourceStream(new Uri($"{Own}icon/{name}.png")).Stream;
        var whole = BitmapFrame.Create(stream, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
        // The Mac leaves a margin around the tile; Lectern.ico fills 242 of 256. The same here.
        var w = whole.PixelWidth;
        var cut = new CroppedBitmap(whole, new((int)Math.Round(w * 0.0744), (int)Math.Round(w * 0.0844), (int)Math.Round(w * 0.8514), (int)Math.Round(w * 0.8514)));
        cut.Freeze();
        return drawings[name] = cut;
    }

    /// <summary>The icon at this many pixels.</summary>
    public static BitmapSource Picture(string? colour, bool dark, int pixels)
    {
        var id = Colour(colour);
        BitmapSource from;
        if (Shipped(id, dark))
        {
            var frames = new IconBitmapDecoder(new Uri(Own + "Lectern.ico"), BitmapCreateOptions.None, BitmapCacheOption.OnLoad).Frames;
            from = frames.OrderBy(f => f.PixelWidth).FirstOrDefault(f => f.PixelWidth >= pixels) ?? frames[^1];
        }
        else from = Drawing(id, dark);
        var visual = new DrawingVisual();
        RenderOptions.SetBitmapScalingMode(visual, BitmapScalingMode.HighQuality);
        using (var draw = visual.RenderOpen()) draw.DrawImage(from, new(0, 0, pixels, pixels));
        var bitmap = new RenderTargetBitmap(pixels, pixels, 96, 96, PixelFormats.Pbgra32);
        bitmap.Render(visual);
        var straight = new FormatConvertedBitmap(bitmap, PixelFormats.Bgra32, null, 0);
        straight.Freeze();
        return straight;
    }

    public static byte[] Png(BitmapSource picture)
    {
        var encoder = new PngBitmapEncoder { Frames = { BitmapFrame.Create(picture) } };
        using var png = new MemoryStream();
        encoder.Save(png);
        return png.ToArray();
    }

    /// <summary>An .ico with every size Windows asks for, each a PNG.</summary>
    private static byte[] Ico(string colour, bool dark)
    {
        int[] sizes = [16, 20, 24, 32, 40, 48, 64, 256];
        var pictures = sizes.Select(s => Png(Picture(colour, dark, s))).ToList();
        using var all = new MemoryStream();
        using var write = new BinaryWriter(all);
        write.Write((short)0);
        write.Write((short)1);
        write.Write((short)sizes.Length);
        var at = 6 + 16 * sizes.Length;
        for (var i = 0; i < sizes.Length; i++)
        {
            write.Write((byte)sizes[i]);   // 0 means 256
            write.Write((byte)sizes[i]);
            write.Write((byte)0);
            write.Write((byte)0);
            write.Write((short)1);
            write.Write((short)32);
            write.Write(pictures[i].Length);
            write.Write(at);
            at += pictures[i].Length;
        }
        foreach (var picture in pictures) write.Write(picture);
        write.Flush();
        return all.ToArray();
    }

    /// <summary>Gives the window the chosen icon, and again whenever the choice or Windows' mode changes, until it closes.</summary>
    public static void Follow(Window window, Services services)
    {
        var applied = "";
        void Apply()
        {
            try
            {
                var now = services.Settings.Current;
                var (colour, dark) = (Colour(now.IconColour), Dark(now.IconLook));
                if ($"{colour} {dark}" == applied) return;
                var ico = Shipped(colour, dark) ? null : Ico(colour, dark);
                window.Icon = ico is null ? BitmapFrame.Create(new Uri(Own + "Lectern.ico"))
                    : BitmapFrame.Create(new MemoryStream(ico), BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
                applied = $"{colour} {dark}";
                if (Shortcuts) Point(Path.Combine(services.Paths.Support, "Lectern.ico"), ico);
                Changed?.Invoke();
            }
            // Only a picture: nothing else may stop over it.
            catch (Exception e) { Log.Write($"icon: {e.Message}"); }
        }
        void Saved(Settings _) => window.Dispatcher.BeginInvoke(Apply);
        services.Settings.Changed += Saved;
        Theme.Changed += Apply;
        window.Closed += (_, _) => { services.Settings.Changed -= Saved; Theme.Changed -= Apply; };
        Apply();
    }

    private static readonly Lock writing = new();
    private static int asked;

    /// <summary>The shortcuts, in the background. `ico` null: back to the program's own icon.</summary>
    private static void Point(string file, byte[]? ico)
    {
        var mine = Interlocked.Increment(ref asked);
        var thread = new Thread(() =>
        {
            try
            {
                lock (writing)
                {
                    if (mine != Volatile.Read(ref asked) || Environment.ProcessPath is not { } exe) return;   // a newer choice came
                    var changed = false;
                    if (ico is not null && !(File.Exists(file) && File.ReadAllBytes(file).AsSpan().SequenceEqual(ico)))
                    {
                        Directory.CreateDirectory(Path.GetDirectoryName(file)!);
                        File.WriteAllBytes(file + ".new", ico);
                        File.Move(file + ".new", file, overwrite: true);
                        changed = true;
                    }
                    foreach (var shortcut in new[]
                    {
                        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Programs), "Lectern.lnk"),
                        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), @"Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar\Lectern.lnk"),
                    })
                    {
                        try { changed |= ShortcutIcon.Point(shortcut, exe, ico is null ? null : file); }
                        catch (Exception e) { Log.Write($"icon of {shortcut}: {e.Message}"); }
                    }
                    if (changed) ShortcutIcon.Refresh();
                }
            }
            catch (Exception e) { Log.Write($"icon: {e.Message}"); }
        }) { IsBackground = true };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
    }
}
