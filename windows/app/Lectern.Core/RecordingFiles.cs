using System.Buffers.Binary;
using System.Globalization;
using System.Text.Json.Nodes;

namespace Lectern.Core;

/// <summary>What has to be known to save a recording, should Lectern not get to it. It is beside the sound from the first second.</summary>
public sealed record RecordingTicket
{
    public string Name { get; init; } = "Meeting";
    public DateTimeOffset StartedAt { get; init; }
    /// <summary>A one-off, which has a folder of its own in the Inbox.</summary>
    public string? Event { get; init; }
    /// <summary>The name was typed for this recording. It is no class, so no word list is made for it.</summary>
    public bool Named { get; init; }
    public ClassSlot? Slot { get; init; }
    /// <summary>New recording was chosen while a class was on.</summary>
    public bool NotThisClass { get; init; }
    /// <summary>It ended as it should, and only the way to the Inbox was closed.</summary>
    public bool Stopped { get; init; }
    /// <summary>Where it is about to be. When the file is there after a crash, it must not be saved twice.</summary>
    public string? SavedAs { get; init; }

    /// <summary>"2026-11-04 14.10 Calculus"</summary>
    public string FileName => Files.SafeName(StartedAt.LocalDateTime.ToString("yyyy-MM-dd HH.mm", CultureInfo.InvariantCulture) + " " + Name);
}

public sealed record SilentSpan(double Start, double End);

/// <summary>How a recording was made, for the transcript's JSON.</summary>
public sealed record CaptureInfo(bool App, string? InputName, string? InputId, bool Automatic, IReadOnlyList<SilentSpan> Silent, int BitRate = 96_000)
{
    /// <summary>The level of the microphone when it began, 0 to 1.</summary>
    public double? Volume { get; init; }
    /// <summary>The id of the copy with softer typing, see SoftenedCopies.</summary>
    public string? Softened { get; init; }
}

/// <summary>The files of recordings on their way from the work folder to the Inbox.</summary>
public sealed class RecordingFiles(Func<LecternPaths> where, ISoundEncoder encoder)
{
    public RecordingFiles(LecternPaths paths, ISoundEncoder encoder) : this(() => paths, encoder) { }

    // Asked each time: another folder chosen in Settings counts for the recording that runs, or the engine would not find it.
    LecternPaths Paths => where();

    /// <summary>Held while decks are put beside a recording or taken from it, never while they are copied there.</summary>
    public Lock SlideGate { get; } = new();

    public string NewRecording()
    {
        Directory.CreateDirectory(Paths.Work());
        return Path.Combine(Paths.Work(), $"meeting-{Guid.NewGuid():N}.wav");
    }

    public static string Beside(string audio, string end) => Path.Combine(Path.GetDirectoryName(audio)!, Path.GetFileNameWithoutExtension(audio) + end);
    static string TicketFile(string wav) => Beside(wav, ".ticket.json");

    public static void WriteTicket(string wav, RecordingTicket ticket) => Files.WriteJson(TicketFile(wav), ticket);
    public static RecordingTicket? ReadTicket(string wav) => Files.ReadJson<RecordingTicket>(TicketFile(wav));

    public static void WriteMarks(string audio, IReadOnlyList<TimedNote> marks)
    {
        if (marks.Count == 0) return;
        Files.WriteJson(Beside(audio, MarksFile.Ending), new JsonObject
        {
            [MarksFile.Key.Marks] = new JsonArray([.. marks.Select(m => new JsonObject { [MarksFile.MarksKey.Label] = m.Label, [MarksFile.MarksKey.T] = m.Time })]),
        });
    }

    /// <summary>`elsewhere`: no word list has its class, and its lectures are filed under another one.</summary>
    public static void WriteSlot(string audio, RecordingTicket ticket, bool elsewhere)
    {
        var slot = ticket.Slot;
        if (slot is null)
        {
            if (ticket.NotThisClass) Files.WriteWhole(Beside(audio, SlotFile.Ending), $$"""{"{{SlotFile.Key.Kind}}": "{{SlotFile.KindValue.None}}"}""");
            return;
        }
        WriteSlot(audio, slot, elsewhere);
    }

    public static void WriteSlot(string audio, ClassSlot slot, bool elsewhere)
    {
        var json = new JsonObject
        {
            [SlotFile.Key.Class] = slot.ClassName, [SlotFile.Key.Course] = slot.Course, [SlotFile.Key.Kind] = slot.Kind, [SlotFile.Key.Room] = slot.Room,
            [SlotFile.Key.ScheduledStart] = new DateTimeOffset(DateTime.SpecifyKind(slot.Start, DateTimeKind.Local)).ToString("yyyy-MM-ddTHH:mm:sszzz", CultureInfo.InvariantCulture),
        };
        if (elsewhere) json[SlotFile.Key.Filed] = SlotFile.FiledValue.Elsewhere;
        Files.WriteJson(Beside(audio, SlotFile.Ending), json);
    }

    public static void WriteCapture(string audio, CaptureInfo info)
    {
        var json = CaptureJson(info);
        if (info.Softened is { } copy) json[CaptureFile.Key.Softened] = copy;
        Files.WriteJson(Beside(audio, CaptureFile.Ending), json);
    }

    static JsonObject CaptureJson(CaptureInfo info) => new()
    {
        [CaptureFile.Key.Mode] = info.App ? CaptureFile.ModeValue.SystemAudio : CaptureFile.ModeValue.Mic,
        [CaptureFile.Key.Input] = info.App || info.InputName is null ? null
            : new JsonObject { [CaptureFile.InputKey.Name] = info.InputName, [CaptureFile.InputKey.Uid] = info.InputId ?? "", [CaptureFile.InputKey.Automatic] = info.Automatic },
        [CaptureFile.Key.Bitrate] = info.BitRate,
        [CaptureFile.Key.Volume] = info.Volume,
        [CaptureFile.Key.SilentSpans] = new JsonArray([.. info.Silent.Select(s => new JsonObject { [CaptureFile.SilentSpansKey.Start] = s.Start, [CaptureFile.SilentSpansKey.End] = s.End })]),
    };

    /// <summary>
    /// Puts a recording into the Inbox: the sound, then what belongs to it, then the sign that all of it is there. When
    /// this throws, the recording is where it was and can be tried again. `take` may have the raw sound once all else is saved.
    /// `early`: the m4a that was made while it recorded.
    /// </summary>
    public string Save(string wav, RecordingTicket ticket, bool convert, CancellationToken stop = default, Action<string>? take = null, EarlyM4a? early = null)
    {
        if (AlreadySaved(wav, ticket) is { } there) return Finish(wav, there);
        Wav.Repair(wav);
        var folder = ticket.Event is { } name ? Path.Combine(Paths.Inbox, Files.SafeName(name)) : Paths.Inbox;
        Directory.CreateDirectory(folder);

        var sound = wav;
        var m4a = Beside(wav, ".saving.m4a");
        if (early is null) TryDelete(EarlyM4a.FileOf(wav));   // from before a crash: nobody knows how much is in it
        // An m4a when one can be made, else the sound as it was recorded: the engine reads both.
        if (convert && early?.Finish(stop) == true && IsOnDisk(EarlyM4a.FileOf(wav))) sound = EarlyM4a.FileOf(wav);
        else if (convert && encoder.ToM4a(wav, m4a, stop) && Mp4Seconds(m4a) > Wav.Seconds(wav) - 2 && IsOnDisk(m4a)) sound = m4a;
        else TryDelete(m4a);
        try
        {
            var dest = Place(sound, folder, ticket.FileName, d =>
            {
                // On a disk without a byte of room the move still works. Then a crash right now would save it twice, not lose it.
                try { WriteTicket(wav, ticket with { Stopped = true, SavedAs = d }); } catch (Exception e) when (Files.IsBusy(e)) { }
            });
            return Finish(wav, dest, take);
        }
        catch
        {
            TryDelete(m4a);
            throw;
        }
    }

    /// <summary>Windows keeps what was written in memory for a while. The raw recording goes right after this, so a
    /// power cut in that time would leave neither.</summary>
    static bool IsOnDisk(string file)
    {
        try
        {
            using var written = new FileStream(file, FileMode.Open, FileAccess.ReadWrite, FileShare.Read);
            written.Flush(flushToDisk: true);
            return true;
        }
        catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"record: {Path.GetFileName(file)} stays a .wav: {e.Message}"); return false; }
    }

    string Finish(string wav, string dest, Action<string>? take = null)
    {
        foreach (var end in RecorderFiles.Endings)
        {
            var from = Beside(wav, end);
            if (!File.Exists(from)) continue;
            try { Files.Retry(() => File.Move(from, Beside(dest, end), overwrite: true)); }
            catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"record: could not take {Path.GetFileName(from)} along: {e.Message}"); }
        }
        // Slides that find no room stay in the work folder, and the sound is saved all the same.
        lock (SlideGate) SlideDecks.Move(wav, dest);
        // The engine waits a minute for a file that is still arriving. This one is whole.
        try { if (dest.StartsWith(Paths.Inbox, StringComparison.OrdinalIgnoreCase) && File.Exists(dest)) File.WriteAllBytes(dest + ".ready", []); }
        catch (Exception e) when (Files.IsBusy(e)) { }
        // The sound goes last but for its ticket: without the ticket a left-over sound would be saved again. When the live
        // draft or a virus scanner holds it, the ticket stays too, and it is thrown away later.
        try { if (File.Exists(wav)) { take?.Invoke(wav); Files.Retry(() => File.Delete(wav)); } }
        catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"record: {Path.GetFileName(wav)} is saved and goes later: {e.Message}"); return dest; }
        foreach (var end in RecorderFiles.Endings.Append(".saving.m4a").Append(EarlyM4a.Ending).Append(".ticket.json")) TryDelete(Beside(wav, end));
        return dest;
    }

    /// <summary>Moves a file under a free name. On another disk it only gets its name when all of it has arrived.</summary>
    static string Place(string sound, string folder, string stem, Action<string> about)
    {
        var end = Path.GetExtension(sound);
        var copy = false;
        for (var n = 1; ; n++)
        {
            var free = n == 1 ? stem : $"{stem} ({n})";
            // .origin.json: a recording from an iPhone or iPad is on its way to that name, in a folder a Mac uses too.
            if (new[] { ".m4a", ".wav", ".caf", OriginFile.Ending }.Any(e => File.Exists(Path.Combine(folder, free + e)))) continue;
            var dest = Path.Combine(folder, free + end);
            var from = sound;
            string? part = null;
            if (copy || !string.Equals(Path.GetPathRoot(Path.GetFullPath(sound)), Path.GetPathRoot(Path.GetFullPath(folder)), StringComparison.OrdinalIgnoreCase))
            {
                part = Path.Combine(folder, $".{Path.GetFileNameWithoutExtension(sound)}.part");
                TryDelete(part);
                try
                {
                    File.Copy(sound, part);
                    using (var copied = new FileStream(part, FileMode.Open, FileAccess.ReadWrite)) copied.Flush(flushToDisk: true);
                }
                catch { TryDelete(part); throw; }
                from = part;
            }
            about(dest);
            try { Files.Retry(() => { if (File.Exists(dest)) throw new FileTaken(); File.Move(from, dest); }); return dest; }
            catch (FileTaken) { if (part is not null) TryDelete(part); }
            catch (Exception e) when (part is null && Files.IsBusy(e)) { copy = true; n--; }   // somebody reads it: a copy can still be made
            catch { if (part is not null) TryDelete(part); throw; }
        }
    }

    sealed class FileTaken : Exception;

    /// <summary>Lectern ended between the move and the tidying up. The engine may have taken the file since.</summary>
    string? AlreadySaved(string wav, RecordingTicket ticket)
    {
        if (ticket.SavedAs is not { } dest) return null;
        var name = Path.GetFileName(dest);
        bool Whole(string file) => (Path.GetExtension(file) == ".wav" ? Wav.Seconds(file) : Mp4Seconds(file)) > Wav.Seconds(wav) - 2;
        if (File.Exists(dest)) return Whole(dest) ? dest : null;
        if (!Directory.Exists(Paths.Processed)) return null;
        return Directory.EnumerateFiles(Paths.Processed, name, SearchOption.AllDirectories).FirstOrDefault(Whole);
    }

    /// <summary>Every recording in the work folder that no Lectern is writing. One without any sound is thrown away.</summary>
    public IReadOnlyList<(string Wav, RecordingTicket Ticket, double Seconds)> Unsaved()
    {
        var found = new List<(string, RecordingTicket, double)>();
        if (!Directory.Exists(Paths.Work())) return found;
        foreach (var wav in Directory.EnumerateFiles(Paths.Work(), "*.wav"))
        {
            if (IsHeld(wav)) continue;
            var ticket = ReadTicket(wav) ?? new RecordingTicket { StartedAt = File.GetCreationTime(wav) };
            var seconds = Wav.Seconds(wav);
            if (seconds > 0 && AlreadySaved(wav, ticket) is { } there) { Finish(wav, there); continue; }
            if (seconds <= 0)
            {
                TryDelete(wav);
                SlideDecks.Discard(wav);
                foreach (var end in RecorderFiles.Endings.Append(EarlyM4a.Ending).Append(".ticket.json")) TryDelete(Beside(wav, end));
                continue;
            }
            found.Add((wav, ticket, seconds));
        }
        return [.. found.OrderBy(f => f.Item2.StartedAt)];
    }

    static bool IsHeld(string wav)
    {
        try { using var file = new FileStream(wav, FileMode.Open, FileAccess.ReadWrite, FileShare.None); return false; }
        catch (Exception e) when (Files.IsBusy(e)) { return true; }
    }

    static void TryDelete(string path)
    {
        try { File.Delete(path); } catch (Exception e) when (Files.IsBusy(e)) { }
    }

    /// <summary>The length an m4a gives in its header; 0 when it is cut off or none.</summary>
    public static double Mp4Seconds(string path)
    {
        try
        {
            using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            return Mp4Seconds(file, file.Length);
        }
        catch (Exception e) when (Files.IsBusy(e)) { return 0; }
    }

    static double Mp4Seconds(Stream file, long end)
    {
        Span<byte> head = stackalloc byte[32];
        while (file.Position + 8 <= end)
        {
            var at = file.Position;
            file.ReadExactly(head[..8]);
            long size = BinaryPrimitives.ReadUInt32BigEndian(head);
            var body = at + 8;
            if (size == 1) { file.ReadExactly(head[8..16]); size = BinaryPrimitives.ReadInt64BigEndian(head[8..]); body += 8; }
            if (size == 0) size = end - at;
            if (size < 8 || at + size > end) return 0;
            if (head[4..8].SequenceEqual("moov"u8)) return Mp4Seconds(file, at + size);
            if (head[4..8].SequenceEqual("mvhd"u8))
            {
                if (at + size - body < 32) return 0;
                file.Position = body;
                file.ReadExactly(head);
                var (scale, length) = head[0] == 1
                    ? (BinaryPrimitives.ReadUInt32BigEndian(head[20..]), BinaryPrimitives.ReadUInt64BigEndian(head[24..]))
                    : (BinaryPrimitives.ReadUInt32BigEndian(head[12..]), BinaryPrimitives.ReadUInt32BigEndian(head[16..]));
                return scale == 0 ? 0 : (double)length / scale;
            }
            file.Position = at + size;
        }
        return 0;
    }

    // MARK: room on the disk

    /// <summary>How long the disk can take sound: as it is recorded, and its m4a at the end. 200 MB stay for Windows and the draft.</summary>
    public static double SecondsThatFit(long free) => Math.Max(0, (free - 200_000_000) / 112_000.0);

    public double RoomLeft()
    {
        try
        {
            Directory.CreateDirectory(Paths.Work());
            return SecondsThatFit(new DriveInfo(Path.GetFullPath(Paths.Work())).AvailableFreeSpace);
        }
        catch (Exception e) when (Files.IsBusy(e) || e is ArgumentException) { return double.PositiveInfinity; }
    }

    public static string? RoomWarning(double fits, double needed) =>
        fits < 60 ? "This disk is full. Make room now, or the rest of the recording is lost."
        : fits < 20 * 60 ? $"This disk is almost full: {InWords(fits)} of sound still fit. Make room, or the end of the recording is lost."
        : fits < needed ? $"Only {InWords(fits)} of sound fit on this disk. Make room if the recording takes longer." : null;

    /// <summary>"52 min", "1 h 5 min", "40 s"</summary>
    public static string InWords(double seconds)
    {
        var s = (long)Math.Round(seconds);
        return s < 60 ? $"{s} s" : s < 3600 ? $"{s / 60} min" : $"{s / 3600} h" + (s / 60 % 60 > 0 ? $" {s / 60 % 60} min" : "");
    }
}
