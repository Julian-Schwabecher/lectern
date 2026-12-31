// A recording for a class that was missed: a classmate's file, say. Its name and its slot.json say which class it is of, so
// the class is no longer missed before there is a transcript (importRecording in app/main.swift).
using System.Globalization;

namespace Lectern.Core;

public sealed partial class Library
{
    public Task ImportForAsync(string file, ClassSlot slot, bool elsewhere) => Task.Run(() =>
    {
        var name = Path.GetFileName(file);
        if (!File.Exists(file)) throw new InvalidOperationException($"{name} is no longer there.");
        if (!RecordingExts.Contains(Path.GetExtension(file))) throw new InvalidOperationException($"{name} is no recording.");
        try { Directory.CreateDirectory(_paths.Inbox); }
        catch (Exception e) when (Files.IsBusy(e)) { throw new InvalidOperationException("The recordings folder can't be reached. Is its disk connected?", e); }
        if (FreeBytes(_paths.Inbox) is { } free && free < new FileInfo(file).Length + 200_000_000)
            throw new InvalidOperationException("There is not enough room on this disk for this file.");
        // A name that begins with a date keeps it: it says when the recording was made.
        var called = ScheduleRecordings.StartFromName(name) is not null ? null
            : string.Create(CultureInfo.InvariantCulture, $"{slot.Start:yyyy-MM-dd HH.mm} {slot.ClassName}");
        try { Copy(file, _paths.Inbox, called, audio => RecordingFiles.WriteSlot(audio, slot, elsewhere)); }
        catch (Exception e) when (Files.IsBusy(e))
        {
            Log.Write($"could not import {file}: {e.Message}");
            throw new InvalidOperationException($"{name} could not be copied into the Inbox.", e);
        }
        Log.Write($"inbox: added {name} for {slot.Key}");
        try { Imported?.Invoke(); }
        catch (Exception e) { Log.Write($"library: {e}"); }
    });
}
