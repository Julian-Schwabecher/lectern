// Pictures are decoded and read on this PC, by Windows' own imaging and text recognition. A PDF's text comes from Python (PdfText);
// its pages without text are drawn by Windows and read like pictures. Nothing leaves the PC.
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.WindowsRuntime;
using Lectern.Core;
using Windows.Data.Pdf;
using Windows.Globalization;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;
using Windows.Storage;
using Windows.Storage.Streams;

namespace Lectern.Windows;

public sealed class PageReader(LecternPaths paths, IChildProcesses children) : IPageReader
{
    internal const string NoLanguage = "Windows has no language for reading text in pictures. In Windows Settings, open Time & language, then Language & region, "
        + "and add a language such as English with \"Optical character recognition\". Then try again.";
    internal const string NoText = "No text found in the image. If it shows a timetable, try again in a minute.";
    const string NotOpened = "That image couldn't be opened.";
    const string Unreadable = "That PDF is damaged, or is no PDF, so it can't be read.";
    const string Locked = "That PDF is locked with a password. Save a copy without one, and add that.";
    const int Pages = 12;
    /// <summary>Windows reads letters of 20 to 40 pixels best, and a screenshot's are often 11: a picture is enlarged until its
    /// longer side is about this.</summary>
    const int ReadableSide = 3200;
    /// <summary>No picture is held larger than this: a photo has more pixels than any step needs.</summary>
    const int LargestSide = 4000;

    public Task<ReadPage> PictureAsync(string file, CancellationToken stop = default) => Task.Run(async () =>
    {
        var image = await DecodeAsync(file, stop).ConfigureAwait(false);
        return await ReadWithTextAsync(image, stop).ConfigureAwait(false);
    }, stop);

    public Task<ReadPage> PictureAsync(CopiedPicture picture, CancellationToken stop = default) => Task.Run(async () =>
    {
        if (picture.Width < 1 || picture.Height < 1 || picture.Bgra.Length < (long)picture.Width * picture.Height * 4) throw new NotSupportedException(NotOpened);
        var rgba = new byte[picture.Width * picture.Height * 4];
        for (var i = 0; i < rgba.Length; i += 4)
        {
            // The clipboard often says nothing with its fourth byte, so every pixel is taken as solid.
            (rgba[i], rgba[i + 1], rgba[i + 2], rgba[i + 3]) = (picture.Bgra[i + 2], picture.Bgra[i + 1], picture.Bgra[i], 255);
        }
        return await ReadWithTextAsync(new Picture(picture.Width, picture.Height, rgba), stop).ConfigureAwait(false);
    }, stop);

    public Task<IReadOnlyList<ReadPage>> PdfAsync(string file, CancellationToken stop = default) => Task.Run<IReadOnlyList<ReadPage>>(async () =>
    {
        // Windows opens it first: it knows a locked file from a damaged one.
        PdfDocument document;
        try
        {
            var stored = await StorageFile.GetFileFromPathAsync(Path.GetFullPath(file)).AsTask(stop).ConfigureAwait(false);
            document = await PdfDocument.LoadFromFileAsync(stored).AsTask(stop).ConfigureAwait(false);
        }
        catch (Exception e) when (e is not OperationCanceledException)
        {
            Log.Write($"could not open the PDF: {e.Message}");
            const int wrongPassword = unchecked((int)0x8007052B);
            throw new NotSupportedException(e is FileNotFoundException ? "That PDF is no longer there." : e.HResult == wrongPassword ? Locked : Unreadable, e);
        }
        IReadOnlyList<ReadPage>? texts = null;
        try { texts = await PdfText.ReadAsync(file, paths, children, stop).ConfigureAwait(false); }
        catch (NotSupportedException e) { Log.Write($"the PDF's text could not be read: {e.Message}"); }   // Windows can open it, so its pages are read as pictures

        var pages = new List<ReadPage>();
        var count = (int)Math.Min(document.PageCount, Pages);
        NotSupportedException? failed = null;
        for (var i = 0; i < count; i++)
        {
            stop.ThrowIfCancellationRequested();
            var text = texts != null && i < texts.Count ? texts[i] : null;
            if (text != null && text.Text.Count(c => !char.IsWhiteSpace(c)) >= 40)
            {
                pages.Add(text);
                continue;
            }
            try { pages.Add(await ReadDrawnAsync(await DrawAsync(document, (uint)i, stop).ConfigureAwait(false), stop).ConfigureAwait(false)); }
            catch (NotSupportedException e)
            {
                failed = e;
                if (text != null) pages.Add(text);
            }
        }
        if (pages.All(p => string.IsNullOrWhiteSpace(p.Text))) throw failed ?? new NotSupportedException("No text found in the PDF.");
        return pages;
    }, stop);

    static async Task<Picture> DrawAsync(PdfDocument document, uint number, CancellationToken stop)
    {
        try
        {
            using var page = document.GetPage(number);
            using var stream = new InMemoryRandomAccessStream();
            var longer = Math.Max(page.Size.Width, page.Size.Height);
            var scale = Math.Min(ReadableSide, OcrEngine.MaxImageDimension) / Math.Max(1, longer);
            var options = new PdfPageRenderOptions
            {
                BitmapEncoderId = BitmapEncoder.BmpEncoderId,   // PNG takes longer to pack than the page to draw
                DestinationWidth = (uint)Math.Max(1, page.Size.Width * scale),
                DestinationHeight = (uint)Math.Max(1, page.Size.Height * scale),
            };
            await page.RenderToStreamAsync(stream, options).AsTask(stop).ConfigureAwait(false);
            stream.Seek(0);
            return await DecodeAsync(stream, "PNG", stop).ConfigureAwait(false);
        }
        catch (Exception e) when (e is not (OperationCanceledException or NotSupportedException))
        {
            Log.Write($"could not draw page {number + 1} of the PDF: {e.Message}");
            throw new NotSupportedException(Unreadable, e);
        }
    }

    static async Task<Picture> DecodeAsync(string file, CancellationToken stop)
    {
        var kind = Path.GetExtension(file).TrimStart('.').ToUpperInvariant();
        FileStream opened;
        try { opened = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            throw new NotSupportedException(NotOpened, e);
        }
        using var stream = opened.AsRandomAccessStream();
        return await DecodeAsync(stream, kind, stop).ConfigureAwait(false);
    }

    /// <summary>The pixels, turned as the camera held it (EXIF), with transparent parts on white so that black letters stay readable.</summary>
    static async Task<Picture> DecodeAsync(IRandomAccessStream stream, string kind, CancellationToken stop)
    {
        try
        {
            var decoder = await BitmapDecoder.CreateAsync(stream).AsTask(stop).ConfigureAwait(false);
            var scale = Math.Min(1.0, (double)LargestSide / Math.Max(decoder.PixelWidth, decoder.PixelHeight));
            var transform = new BitmapTransform
            {
                ScaledWidth = (uint)Math.Max(1, Math.Round(decoder.PixelWidth * scale)),
                ScaledHeight = (uint)Math.Max(1, Math.Round(decoder.PixelHeight * scale)),
                InterpolationMode = BitmapInterpolationMode.Fant,
            };
            var data = await decoder.GetPixelDataAsync(BitmapPixelFormat.Rgba8, BitmapAlphaMode.Premultiplied, transform,
                ExifOrientationMode.RespectExifOrientation, ColorManagementMode.ColorManageToSRgb).AsTask(stop).ConfigureAwait(false);
            // The size after turning: the oriented one, scaled as asked.
            var width = (int)transform.ScaledWidth;
            var height = (int)transform.ScaledHeight;
            if ((decoder.OrientedPixelWidth > decoder.OrientedPixelHeight) != (decoder.PixelWidth > decoder.PixelHeight)) (width, height) = (height, width);
            var rgba = data.DetachPixelData();
            for (var i = 0; i + 3 < rgba.Length; i += 4)
            {
                var clear = 255 - rgba[i + 3];
                if (clear == 0) continue;
                for (var c = 0; c < 3; c++) rgba[i + c] = (byte)Math.Min(255, rgba[i + c] + clear);
                rgba[i + 3] = 255;
            }
            return new Picture(width, height, rgba);
        }
        catch (Exception e) when (e is not OperationCanceledException)
        {
            Log.Write($"could not decode a picture: {e.Message}");
            // HEIC and WebP come with extensions from the Store that not every PC has.
            const int noCodec = unchecked((int)0x88982F50);
            throw new NotSupportedException(kind is "HEIC" or "HEIF" or "WEBP" || e.HResult == noCodec && kind is not ("" or "PNG" or "JPG" or "JPEG" or "BMP" or "GIF")
                ? $"Windows can't open this {kind} picture here. Save it as PNG or JPEG, and add that." : NotOpened, e);
        }
    }

    static OcrEngine Engine()
    {
        var english = OcrEngine.AvailableRecognizerLanguages.FirstOrDefault(l => l.LanguageTag.StartsWith("en", StringComparison.OrdinalIgnoreCase));
        return (english == null ? null : OcrEngine.TryCreateFromLanguage(new Language(english.LanguageTag)))
            ?? OcrEngine.TryCreateFromUserProfileLanguages()
            ?? OcrEngine.AvailableRecognizerLanguages.Select(OcrEngine.TryCreateFromLanguage).FirstOrDefault(e => e != null)
            ?? throw new NotSupportedException(NoLanguage);
    }

    static async Task<ReadPage> ReadWithTextAsync(Picture image, CancellationToken stop)
    {
        var page = await ReadAsync(image, stop).ConfigureAwait(false);
        return page.Boxes.Count > 0 ? page : throw new NotSupportedException(NoText);
    }

    /// <summary>A page that was drawn has letters of any size, and too large ones are read badly: it is read once more at two thirds.</summary>
    static async Task<ReadPage> ReadDrawnAsync(Picture image, CancellationToken stop)
    {
        var large = await ReadAsync(image, stop).ConfigureAwait(false);
        var small = await ReadAsync(PageReading.Resize(image, Math.Max(1, image.Width * 2 / 3), Math.Max(1, image.Height * 2 / 3)), stop, enlarge: false).ConfigureAwait(false);
        return PageReading.Worth(small.Text) > PageReading.Worth(large.Text) ? small : large;
    }

    /// <summary>Reads the picture, straightens it when its text is tilted, and reads it again.</summary>
    static async Task<ReadPage> ReadAsync(Picture image, CancellationToken stop, bool enlarge = true)
    {
        var engine = Engine();
        var (lines, angle, width, height) = await RecognizeAsync(engine, image, enlarge, stop).ConfigureAwait(false);
        if (lines.Count > 0 && PageReading.Straightening(angle, lines) is { } radians)
        {
            var upright = PageReading.Rotate(image, radians);
            var straight = await RecognizeAsync(engine, upright, enlarge, stop).ConfigureAwait(false);
            if (straight.Lines.Count > 0) (image, lines, width, height) = (upright, straight.Lines, straight.Width, straight.Height);
        }
        var boxes = PageReading.Boxes(lines, width, height);
        return new ReadPage(boxes, image, PageReading.Text(boxes));
    }

    /// <summary>The words Windows finds, in the pixels of the size it was given, which is returned with them.</summary>
    static async Task<(List<IReadOnlyList<PageWord>> Lines, double? Angle, int Width, int Height)> RecognizeAsync(OcrEngine engine, Picture image, bool enlarge, CancellationToken stop)
    {
        stop.ThrowIfCancellationRequested();
        var longer = Math.Max(image.Width, image.Height);
        // Larger up to three times for small letters, smaller when the engine takes no more.
        var scale = Math.Min(enlarge ? Math.Max(1.0, Math.Min(3.0, (double)ReadableSide / longer)) : 1.0, (double)OcrEngine.MaxImageDimension / longer);
        int width = Math.Max(1, (int)(image.Width * scale)), height = Math.Max(1, (int)(image.Height * scale));
        try
        {
            var sized = width == image.Width && height == image.Height ? image : PageReading.Resize(image, width, height);
            using var source = SoftwareBitmap.CreateCopyFromBuffer(sized.Rgba.AsBuffer(), BitmapPixelFormat.Rgba8, width, height, BitmapAlphaMode.Ignore);
            using var bitmap = SoftwareBitmap.Convert(source, BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore);
            var result = await engine.RecognizeAsync(bitmap).AsTask(stop).ConfigureAwait(false);
            List<IReadOnlyList<PageWord>> lines = [.. result.Lines.Select(line => (IReadOnlyList<PageWord>)[.. line.Words.Select(w =>
                new PageWord(w.Text, w.BoundingRect.X, w.BoundingRect.Y, w.BoundingRect.Width, w.BoundingRect.Height))])];
            return (lines, result.TextAngle, width, height);
        }
        catch (Exception e) when (e is COMException or ArgumentException or OutOfMemoryException)
        {
            Log.Write($"could not read the text in a picture: {e.Message}");
            throw new NotSupportedException("Windows couldn't read the text in that picture. Try again, or use a smaller one.", e);
        }
    }
}
