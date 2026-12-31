// Which of the files dropped on the window are a timetable, what was copied, and recordings for a class that was missed.
using System.IO;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Lectern.App.Pages;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App.Main;

public partial interface IShell
{
    /// <summary>Asks for the file of a timetable, and reads it.</summary>
    Task PickTimetable();
    /// <summary>Takes a timetable from the clipboard: a file, a picture or text.</summary>
    Task PasteTimetable();
    /// <summary>The repeating events of Google Calendar, and which are lectures.</summary>
    Task ShowGoogle();
    /// <summary>The classes without a recording, on Schedule.</summary>
    void ShowMissed();
    /// <summary>A recording for a class that has none. Without a file it asks for one.</summary>
    Task AddRecording(Session session, string? file = null);
}

public sealed partial class MainWindow
{
    private const string TimetableFilter = "Timetables|*.ics;*.pdf;*.png;*.jpg;*.jpeg;*.heic;*.webp;*.bmp;*.gif;*.tif;*.tiff;*.csv;*.tsv;*.json;*.txt;*.md;*.html;*.htm|Calendar files|*.ics|All files|*.*";

    /// <summary>Text and tables can also be a transcript from another app. On Schedule they are a timetable, elsewhere when
    /// they look like one.</summary>
    private bool IsTimetable(string file) => Path.GetExtension(file).ToLowerInvariant() switch
    {
        ".txt" or ".md" or ".csv" or ".tsv" or ".json" or ".html" or ".htm" => Current == PageKey.Schedule || LooksLikeOne(file),
        _ => Schedule.CanRead(file),
    };

    [GeneratedRegex(@"\b[A-Z]{2,5}[ -]?\d{2,4}\b")] private static partial Regex Code();
    [GeneratedRegex(@"\b(?:Mon|Tue|Wed|Thu|Fri)[a-z]*\b|\b(?:MWF|TTh|TuTh|MW|TR)\b")] private static partial Regex Weekday();
    [GeneratedRegex(@"\b\d{1,2}[:.]\d\d\b")] private static partial Regex Hour();

    private static bool LooksLikeOne(string file)
    {
        try
        {
            if (new FileInfo(file).Length > 60_000) return false;
            var text = Files.ReadText(file);
            return !text.Contains("-->") && Code().IsMatch(text) && Weekday().IsMatch(text) && Hour().IsMatch(text);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }
    }

    private async Task AddTimetable(IReadOnlyList<string> files)
    {
        // The school's own file says more than a picture of it.
        var plan = files.FirstOrDefault(f => Path.GetExtension(f).Equals(".ics", StringComparison.OrdinalIgnoreCase)) ?? files[0];
        Go(PageKey.Schedule);
        await ((SchedulePage)pages[PageKey.Schedule]).Add(plan);
        if (files.Count > 1) Say($"Lectern reads one timetable at a time: {Path.GetFileName(plan)}.", Tone.Info);
    }

    public async Task PickTimetable()
    {
        if (!FolderWaits() && PickFiles("Add timetable", true, several: false) is [var file, ..]) await AddTimetable([file]);
    }

    public async Task PasteTimetable()
    {
        if (FolderWaits()) return;
        if (Copied() is not { } copied) { Say("Nothing to paste. Copy a picture of your timetable, or its text, first.", Tone.Warning); return; }
        if (copied.File is { } file) { await AddTimetable([file]); return; }
        Go(PageKey.Schedule);
        await ((SchedulePage)pages[PageKey.Schedule]).Add(copied);
    }

    /// <summary>What is on the clipboard, or null when it can be no timetable.</summary>
    internal static CopiedTimetable? Copied()
    {
        try
        {
            if (Clipboard.ContainsFileDropList() && Clipboard.GetFileDropList() is { Count: > 0 } files && files[0] is { } file && Schedule.CanRead(file)) return new(file, null, null);
            // A table copied from Excel is there as a picture too, and its text is exact.
            if (Clipboard.ContainsText() && Clipboard.GetText() is { } text && text.Trim().Length > 12) return new(null, null, text);
            if (Clipboard.ContainsImage() && Clipboard.GetImage() is { } image) return new(null, Pixels(image), null);
        }
        catch (Exception e) when (e is ExternalException or OutOfMemoryException) { Log.Write($"window: the clipboard could not be read: {e.Message}"); }
        return null;
    }

    private static CopiedPicture Pixels(BitmapSource image)
    {
        // A copied picture often has nothing in its fourth channel, which would be see-through.
        var plain = new FormatConvertedBitmap(image, PixelFormats.Bgr32, null, 0);
        var (width, height) = (plain.PixelWidth, plain.PixelHeight);
        var pixels = new byte[width * height * 4];
        plain.CopyPixels(pixels, width * 4, 0);
        for (var i = 3; i < pixels.Length; i += 4) pixels[i] = 255;
        return new(width, height, pixels);
    }

    /// <summary>Ctrl+V outside of a field, on the pages with classes.</summary>
    private bool MayPaste => Current is PageKey.Schedule or PageKey.Today && Keyboard.FocusedElement is not System.Windows.Controls.Primitives.TextBoxBase
        && pages.GetValueOrDefault(PageKey.Schedule) is not SchedulePage { Editing: true };

    public async Task ShowGoogle()
    {
        if (S.Google is not { } google) return;
        await Show("Google Calendar", new GoogleCalendarForm(this, google), "Done", no: "");
    }

    public void ShowMissed()
    {
        Go(PageKey.Schedule);
        ((SchedulePage)pages[PageKey.Schedule]).ShowMissed();
    }

    public async Task AddRecording(Session session, string? file = null)
    {
        if (FolderWaits()) return;
        file ??= PickFiles($"Add a recording of {session.Class}", false, several: false).FirstOrDefault();
        if (file is null) return;
        if (Path.GetExtension(file).ToLowerInvariant() is ".srt" or ".vtt" or ".txt" or ".docx" or ".json") { await Import([file], session.Class); return; }
        try
        {
            await Task.Run(() =>
            {
                var (slot, elsewhere) = S.Schedule.Prepare(session);
                return S.Library.ImportForAsync(file, slot, elsewhere);
            });
            Say($"Added to {session.Class}, {Format.Stamp(session.Start, "ddd, MMM d")}. Its transcript is written next.", Tone.Good, "Activity", () => Go(PageKey.Activity));
        }
        catch (Exception e)
        {
            Log.Write($"window: {e}");
            Say($"The recording was not added: {e.Message}", Tone.Bad);
        }
    }

    /// <summary>With classes on the page that take a recording, only a strip at the bottom says what a drop does: the rows
    /// have to stay in sight. A row takes its drop itself; the window only takes the sign away then.</summary>
    private void WatchDrops()
    {
        DragOver += (_, _) =>
        {
            var rows = ClassDrop.AnyIn(host);
            drop.VerticalAlignment = rows ? VerticalAlignment.Bottom : VerticalAlignment.Stretch;
            drop.Padding = new(rows ? 8 : 0);
        };
        AddHandler(DropEvent, new DragEventHandler((_, _) => drop.Visibility = Visibility.Collapsed), handledEventsToo: true);
    }
}

/// <summary>What was copied: one of the three.</summary>
internal sealed record CopiedTimetable(string? File, CopiedPicture? Picture, string? Text);
