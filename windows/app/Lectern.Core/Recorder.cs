using System.Collections.Immutable;

namespace Lectern.Core;

/// <summary>A recording that something else than the user ended while its class can still be on.</summary>
public sealed record CutShort(string Why, RecordingRequest Again, ClassSlot? Slot);

/// <summary>
/// Records a lecture. The sound goes to the disk as it is heard, with a ticket beside it, so that whatever ends this
/// process, the next start can save it. Nothing here may lose sound: when in doubt it keeps recording, or keeps the file.
/// </summary>
public sealed partial class Recorder : IRecorder, IDisposable
{
    /// <summary>Digital silence. A quiet room is far above it.</summary>
    const double Silence = -100;
    static readonly TimeSpan SilenceSaid = TimeSpan.FromSeconds(10), Often = TimeSpan.FromMilliseconds(100);

    sealed class Running
    {
        public required string Wav;
        public required SoundWriter Writer;
        public required ICapture Capture;
        public required RecordingTicket Ticket;
        public required RecordingRequest Request;
        public required SoundLevel Level;
        public required IDisposable Awake;
        public required bool App;
        public string? InputId;
        public bool Automatic;
        public ImmutableList<TimedNote> Marks = [];
        public IReadOnlyList<string> Slides = [];
        public List<SilentSpan> Silent = [];
        public double? SilentFrom;
        public bool HadFault;
        public string? Said;
        public string? Room;
        public long Began, LastRoom, LastTick;
        /// <summary>Which capture is meant when an old one still calls.</summary>
        public int Turn;
        public bool Reopening;
        public double? Volume;
        public IKeyTimes? Keys;
        public EarlyM4a? Early;
        public RecordingClock Place = new();
        /// <summary>The copy with softer typing that is made of this one, and where in it keys were pressed.</summary>
        public string? Softened;
        public IReadOnlyList<double> Typed = [];
    }

    readonly Func<LecternPaths> _where;
    LecternPaths _paths => _where();
    readonly ISoundDevices _devices;
    readonly IPower _power;
    readonly RecordingFiles _files;
    readonly ISoundEncoder _encoder;
    readonly ITimetable _timetable;
    readonly Func<string?> _chosenMicrophone;
    readonly TimeProvider _clock;
    readonly Lock _gate = new();
    readonly ITimer _ticker;
    readonly Dictionary<string, string?> _saving = [];   // by file; the value is why it failed, null while it is being saved
    readonly CancellationTokenSource _quit = new();
    Running? _now;
    bool _starting;
    string? _message;
    RecorderStatus _status = new(RecorderState.Idle, null, TimeSpan.Zero, 0, null);
    ImmutableList<UnsavedRecording> _unsaved = [];

    public event Action<RecorderStatus>? Changed;
    /// <summary>A recording is in the Inbox: the engine can start. The file in the work folder it was, and where it is.</summary>
    public event Action<string, string>? Saved;
    /// <summary>For the live draft: this file is being written, with what is known about it.</summary>
    public event Action<string, RecordingTicket>? Started;
    /// <summary>Nothing more comes into this file.</summary>
    public event Action<string>? Ended;
    public event Action<CutShort>? WasCutShort;

    public Recorder(LecternPaths paths, ISoundDevices devices, IPower power, ISoundEncoder encoder, ITimetable timetable,
        Func<string?>? chosenMicrophone = null, TimeProvider? clock = null, Func<LecternPaths>? where = null)
    {
        (_where, _devices, _power, _timetable) = (where ?? (() => paths), devices, power, timetable);
        _encoder = encoder;
        _files = new RecordingFiles(_where, encoder);
        _chosenMicrophone = chosenMicrophone ?? (() => null);
        _clock = clock ?? TimeProvider.System;
        _power.Changed += PowerChanged;
        _ticker = _clock.CreateTimer(_ => Tick(), null, Timeout.InfiniteTimeSpan, Timeout.InfiniteTimeSpan);
    }

    public RecorderStatus Status { get { lock (_gate) return _status; } }
    public bool IsRecording { get { lock (_gate) return _now is not null || _starting; } }
    public IReadOnlyList<TimedNote> Marks { get { lock (_gate) return _now?.Marks ?? []; } }
    public IReadOnlyList<UnsavedRecording> Unsaved { get { lock (_gate) return _unsaved; } }
    public IReadOnlyList<string> Slides { get { lock (_gate) return _now?.Slides ?? []; } }

    public IReadOnlyList<AudioSource> Microphones() =>
        [.. Microphone.Ranked(_devices.Microphones(), null).Select(m => new AudioSource(m.Id, m.Name, false))];

    public IReadOnlyList<AudioSource> Apps() => _devices.Apps();

    // MARK: start

    public Task StartAsync(RecordingRequest request) => Task.Run(() => Start(request));

    void Start(RecordingRequest request)
    {
        lock (_gate)
        {
            if (_now is not null || _starting) return;
            _starting = true;
            _message = null;
        }
        Show(RecorderState.Starting);
        try
        {
            var began = _clock.GetLocalNow();
            var ticket = TicketFor(request, began);
            var app = request.Source is { IsApp: true };
            var chosen = request.Source?.Id ?? _chosenMicrophone();
            IReadOnlyList<(string Id, Func<ICapture> Open)> ways = app
                ? [(chosen!, () => _devices.OpenApp(chosen!))]
                : [.. Microphone.Ranked(_devices.Microphones(), chosen).Select(m => (m.Id, (Func<ICapture>)(() => _devices.OpenMicrophone(m.Id))))];
            if (ways.Count == 0) throw new InvalidOperationException("No microphone found");

            var wav = _files.NewRecording();
            var writer = new SoundWriter(wav);
            try
            {
                RecordingFiles.WriteTicket(wav, ticket);
                var run = new Running
                {
                    Wav = wav, Writer = writer, Ticket = ticket, Request = request, App = app, Capture = null!,
                    Level = new SoundLevel(_clock), Awake = _power.KeepAwake("Lectern is recording"),
                    Automatic = !app && string.IsNullOrEmpty(chosen), Began = _clock.GetTimestamp(), LastTick = _clock.GetTimestamp(),
                };
                if (!app) run.Keys = WatchKeys();
                try { Open(run, ways); }
                catch { run.Awake.Dispose(); run.Keys?.Stop(); throw; }
                if (!app) run.Volume = VolumeOf(run.InputId);
                RecordingFiles.WriteCapture(wav, Capture(run));
                try { if (ticket.Event is { } name) _timetable.EnsureEvent(name); }
                catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"record: no word list for the one-off: {e.Message}"); }
                run.Early = MakeEarly(wav, writer);
                lock (_gate) { _now = run; _starting = false; _ticker.Change(Often, Often); }
                _timetable.RecordingIs(ticket.StartedAt.LocalDateTime, ticket.Name, ticket.Slot);
                Log.Write($"record: started “{ticket.Name}” from {run.Capture.Name}");
                Started?.Invoke(wav, ticket);
            }
            catch
            {
                writer.Dispose();
                _files.Unsaved();   // throws away the file that has no sound in it
                throw;
            }
            Tick();
        }
        catch (Exception e)
        {
            Log.Write($"record: could not start: {e}");
            lock (_gate)
            {
                _starting = false;
                _message = e is InvalidOperationException ? e.Message : $"Could not start recording: {e.Message}";
            }
            Show(RecorderState.Failed);
        }
    }

    RecordingTicket TicketFor(RecordingRequest request, DateTimeOffset now)
    {
        if (request.Title?.Trim() is { Length: > 0 } title) return new() { StartedAt = now, Name = title, Named = true };
        var at = now.LocalDateTime;
        var on = _timetable.OnNow(at);
        var ticket = new RecordingTicket { StartedAt = now };
        switch (request.Class?.Trim())
        {
            case null when on is null: return ticket;
            case null: return on.IsEvent ? ticket with { Name = on.ClassName, Event = on.ClassName } : ticket with { Name = on.ClassName, Slot = on };
            case "": return ticket with { NotThisClass = on is not null };
            case "One-off":
                var name = on is { IsEvent: true } ? on.ClassName : "One-off";
                return ticket with { Name = name, Event = name };
            case var picked when _timetable.IsEvent(picked): return ticket with { Name = picked, Event = picked };
            case var picked: return ticket with { Name = picked, Slot = _timetable.ForRecording(picked, at) };
        }
    }

    /// <summary>The first one that starts. Throws what the first one said when none does.</summary>
    void Open(Running run, IReadOnlyList<(string Id, Func<ICapture> Open)> ways)
    {
        Exception? first = null;
        foreach (var (id, open) in ways)
        {
            ICapture? capture = null;
            try
            {
                capture = open();
                int turn;
                lock (_gate)
                {
                    turn = ++run.Turn;
                    run.Capture = capture;
                    run.InputId = id;
                }
                capture.Start(
                    samples =>
                    {
                        if (Volatile.Read(ref run.Turn) != turn) return;
                        run.Level.Heard(samples);
                        if (run.Keys is not null) run.Place.Heard(capture!.HeardAt ?? Seconds(_clock.GetTimestamp()) - (double)samples.Length / Wav.Rate, run.Writer.Seconds);
                        run.Writer.Add(samples);
                    },
                    error => { if (Volatile.Read(ref run.Turn) == turn) Task.Run(() => CaptureEnded(run, turn, error)); });
                return;
            }
            catch (Exception e)
            {
                capture?.Dispose();
                first ??= e;
                Log.Write($"record: {id} did not start: {e.Message}");
            }
        }
        throw first ?? new InvalidOperationException("No microphone found");
    }

    // MARK: while it runs

    /// <summary>
    /// The microphone was unplugged, its driver started again, or the app was closed. Another microphone goes on in the same
    /// recording: a lecture with a second missing is better than half of one.
    /// </summary>
    void CaptureEnded(Running run, int turn, Exception? error)
    {
        while (true) { lock (_gate) if (!_starting) break; Thread.Sleep(20); }   // it can end while it starts
        lock (_gate)
        {
            if (_now != run || run.Turn != turn || run.Reopening) return;
            run.Reopening = true;
        }
        var was = run.Capture;
        var name = was.Name;
        Log.Write($"record: {name} stopped: {error?.Message ?? "it ended"}");
        was.Dispose();
        if (!run.App)
        {
            for (var tries = 0; tries < 12; tries++)
            {
                lock (_gate) if (_now != run) return;
                try
                {
                    // First only the same one again, for a second and a half: a new sample rate also throws everybody out.
                    var all = Microphone.Ranked(_devices.Microphones(), run.InputId);
                    var ways = all.Where(m => tries >= 3 || m.Id == run.InputId)
                        .Select(m => (m.Id, (Func<ICapture>)(() => _devices.OpenMicrophone(m.Id)))).ToList();
                    if (ways.Count > 0)
                    {
                        Open(run, ways);
                        lock (_gate)
                        {
                            run.Reopening = false;
                            if (_now != run) { run.Capture.Dispose(); return; }
                            if (run.Capture.Name != name) run.Said = $"{name} was disconnected. The recording goes on from {run.Capture.Name}.";
                        }
                        Log.Write($"record: goes on from {run.Capture.Name}");
                        return;
                    }
                }
                catch (Exception e) { Log.Write($"record: could not go on yet: {e.Message}"); }
                Thread.Sleep(500);
            }
        }
        var why = run.App ? $"{name} was closed, so the recording was stopped and saved." : $"Microphone stopped: {name} was disconnected.";
        if (End(run, convert: true, why) && !run.App)
            WasCutShort?.Invoke(new("the microphone was disconnected", run.Request with { Class = AgainAs(run.Ticket) }, run.Ticket.Slot));
    }

    static string AgainAs(RecordingTicket t) => t.Event ?? (t.Slot is null && t.Name == "Meeting" ? "" : t.Name);

    void Tick()
    {
        if (Interlocked.Exchange(ref _ticking, 1) == 1) return;   // the last one still waits for the disk
        try { TickOnce(); } finally { Volatile.Write(ref _ticking, 0); }
    }

    int _ticking;

    void TickOnce()
    {
        Running? run;
        lock (_gate) run = _now;
        if (run is null) return;
        FillPause(run);
        var seconds = run.Writer.Seconds;
        var level = run.Level.Take();
        string? warning;
        lock (_gate)
        {
            if (_now != run) return;
            var silent = run.Level.Now < Silence;
            if (silent) run.SilentFrom ??= seconds;
            else if (run.SilentFrom is { } from)
            {
                if (seconds - from >= 1) run.Silent.Add(new(from, seconds));
                run.SilentFrom = null;
            }
            if (_clock.GetElapsedTime(run.LastRoom) >= TimeSpan.FromSeconds(10) || run.LastRoom == 0)
            {
                run.LastRoom = _clock.GetTimestamp();
                // To the end of the class, or two hours, and a quarter of an hour more.
                var now = _clock.GetLocalNow().LocalDateTime;
                var end = run.Ticket.StartedAt.LocalDateTime + ClassSlot.DefaultLength;
                if (run.Ticket.Slot is { } slot && slot.Close > end) end = slot.Close;
                run.Room = RecordingFiles.RoomWarning(_files.RoomLeft(), Math.Max(0, (end - now).TotalSeconds) + 15 * 60);
            }
            var fault = run.Writer.Fault;
            if (fault is not null) run.HadFault = true;
            var quiet = run.SilentFrom is { } since && (seconds - since >= SilenceSaid.TotalSeconds || run.Level.Gap >= SilenceSaid);
            string? said =
                fault is not null ? $"Could not write the sound: {fault}"
                : run.Reopening ? $"No audio is coming from {run.Capture.Name}. Plug it in again, or stop and record with another input."
                : quiet && run.App ? $"No audio is playing in {run.Capture.Name}"
                : quiet && run.Level.Gap > TimeSpan.FromSeconds(5) ? $"No audio is coming from {run.Capture.Name}. Plug it in again, or stop and record with another input."
                : quiet ? "No audio is reaching the microphone: is it muted?"
                : run.HadFault && run.Writer.SecondsLost > 0 ? "Recording again. Some of the sound is missing."
                : run.Said;
            warning = string.Join("\n", new[] { fault is null ? run.Room : null, said }.Where(s => s is not null));
        }
        Show(RecorderState.Recording, run, seconds, level, warning.Length == 0 ? null : warning);
    }

    /// <summary>An app that plays nothing sends nothing. The silence is written, so that a mark stays at its place.</summary>
    void FillPause(Running run)
    {
        var since = _clock.GetElapsedTime(run.LastTick);
        run.LastTick = _clock.GetTimestamp();
        if (!run.Capture.CanPause || run.Level.Gap < TimeSpan.FromMilliseconds(400)) return;
        var missing = _clock.GetElapsedTime(run.Began).TotalSeconds - run.Writer.Seconds - 0.3;
        // Not for the time the PC was asleep: nobody was in class then.
        if (since > TimeSpan.FromSeconds(5) && missing > 5) { run.Began += (long)((missing - 0.3) * _clock.TimestampFrequency); return; }
        if (missing <= 0) return;
        run.Writer.Add(new short[(int)(Math.Min(missing, 5) * Wav.Rate)]);
    }

    public void Mark(MarkKind kind)
    {
        Running? run;
        lock (_gate)
        {
            if ((run = _now) is null) return;
            run.Marks = run.Marks.Add(new(Math.Round(run.Writer.Seconds, 3), kind switch
            {
                MarkKind.DidntFollow => "didn't follow", MarkKind.Matters => "this matters", _ => "deadline",
            }));
            try { RecordingFiles.WriteMarks(run.Wav, run.Marks); }
            catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"record: could not write the marks: {e.Message}"); }
        }
    }

    /// <summary>Beside the sound in the work folder, and with it into the Inbox.</summary>
    public Task AddSlidesAsync(IReadOnlyList<string> decks) => Task.Run(() =>
    {
        Running? run;
        lock (_gate) run = _now;
        const string ended = "The recording has ended. Add the slides to the lecture instead.";
        if (run is null) throw new InvalidOperationException(ended);
        SlideDecks.Add(run.Wav, decks, place =>
        {
            lock (_files.SlideGate)
            {
                lock (_gate) if (_now != run) throw new InvalidOperationException(ended);
                place();
                var names = SlideDecks.Names(run.Wav);
                lock (_gate) run.Slides = names;
            }
        });
        Changed?.Invoke(Status);
    });

    CaptureInfo Capture(Running run) => new(run.App, run.App ? null : run.Capture.Name, run.InputId, run.Automatic, run.Silent, BitRate())
        { Volume = run.Volume, Softened = run.Softened };

    // MARK: the end

    public Task<string?> StopAsync() => Task.Run(() =>
    {
        Running? run;
        lock (_gate) run = _now;
        if (run is null) return null;
        End(run, convert: true, null, out var dest);
        return dest;
    });

    bool End(Running run, bool convert, string? why) => End(run, convert, why, out _);

    /// <summary>False when it had ended already.</summary>
    bool End(Running run, bool convert, string? why, out string? dest)
    {
        dest = null;
        if (!Close(run, soften: convert && !_ending)) return false;
        dest = Save(run.Wav, run.Ticket, convert, why, run);
        return true;
    }

    /// <summary>After this the sound and all that belongs to it are on the disk, whatever happens next.</summary>
    bool Close(Running run, bool soften = false)
    {
        lock (_gate)
        {
            if (_now != run) return false;
            _now = null;
            _ticker.Change(Timeout.InfiniteTimeSpan, Timeout.InfiniteTimeSpan);   // ten times a second only while it records
            _saving[run.Wav] = null;
            run.Turn++;   // what still comes from the sound card is too late
        }
        try { run.Capture.Dispose(); } catch (Exception e) { Log.Write($"record: {e.Message}"); }
        var whole = run.Writer.Close();
        if (run.SilentFrom is { } from && run.Writer.Seconds > from) run.Silent.Add(new(from, run.Writer.Seconds));
        run.Awake.Dispose();
        TakeKeys(run, soften);
        if (!whole) Log.Write($"record: {run.Writer.SecondsLost:0} s of {Path.GetFileName(run.Wav)} could not be written");
        try
        {
            RecordingFiles.WriteTicket(run.Wav, run.Ticket with { Stopped = true });
            RecordingFiles.WriteMarks(run.Wav, run.Marks);
            RecordingFiles.WriteCapture(run.Wav, Capture(run));
        }
        catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"record: could not write what belongs to the recording: {e.Message}"); }
        _timetable.RecordingIs(null, null, null);
        Ended?.Invoke(run.Wav);
        return true;
    }

    string? Save(string wav, RecordingTicket ticket, bool convert, string? why, Running? run = null)
    {
        lock (_gate) _saving[wav] = null;
        ShowIdle();
        try
        {
            var elsewhere = false;
            try
            {
                // Before the file lands in the Inbox: the engine can start on it at once, and sorts by these lists.
                if (ticket.Event is { } name) _timetable.EnsureEvent(name);
                else if (ticket.Name != "Meeting" && !ticket.Named) elsewhere = _timetable.EnsureClass(ticket.Name, ticket.Slot?.Course);
                RecordingFiles.WriteSlot(wav, ticket, elsewhere);
            }
            catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"record: could not write the class of the recording: {e.Message}"); }
            var taken = false;
            var dest = _files.Save(wav, ticket, convert, _quit.Token, run?.Softened is { } copy ? sound => taken = Softened!.Take(sound, copy) : null, run?.Early);
            if (taken) Softened!.Make(run!.Softened!, run.Typed);
            Log.Write($"record: saved {Path.GetFileName(dest)}");
            var left = File.Exists(SlideDecks.ListOf(wav)) ? $"There was no room for its slides: they are still in {_paths.Work()}." : null;
            var said = string.Join(" ", new[] { why, left }.Where(s => s != null));
            lock (_gate) { _saving.Remove(wav); _message = said.Length > 0 ? said : null; }
            ReadUnsaved();
            ShowIdle();
            Saved?.Invoke(wav, dest);
            return dest;
        }
        catch (Exception e)
        {
            Log.Write($"record: could not save {Path.GetFileName(wav)}: {e}");
            run?.Early?.Dispose();   // it reads the sound, and what is being read does not count as left over
            lock (_gate)
            {
                _saving[wav] = e.Message;
                _message = $"Could not save: {e.Message} The recording is kept, and Today can try again.";
            }
            ReadUnsaved();
            ShowIdle();
            return null;
        }
        finally { run?.Early?.Dispose(); }
    }

    // MARK: recordings that are not in the Inbox yet

    /// <summary>At the start: what a crash, a power cut or a full disk left behind goes into the Inbox.</summary>
    public Task SaveLeftoversAsync() => Task.Run(() =>
    {
        EarlyM4a.Tidy(_paths.Work());
        ReadUnsaved();
        foreach (var left in Unsaved) SaveLeftover(left.Id);
    });

    public Task SaveUnsavedAsync(string id) => Task.Run(() => SaveLeftover(id));

    void SaveLeftover(string id)
    {
        var wav = Path.Combine(_paths.Work(), id + ".wav");
        lock (_gate)
        {
            if (_now?.Wav == wav || _saving.TryGetValue(wav, out var why) && why is null || !File.Exists(wav)) return;
            _saving[wav] = null;
        }
        var ticket = RecordingFiles.ReadTicket(wav) ?? Guessed(wav);
        Save(wav, ticket, convert: true, null);
    }

    /// <summary>Its ticket is gone. The timetable says which class was on.</summary>
    RecordingTicket Guessed(string wav)
    {
        var began = File.GetCreationTime(wav);
        var slot = _timetable.OnNow(began);
        return new()
        {
            StartedAt = began, Name = slot?.ClassName ?? "Meeting", Event = slot is { IsEvent: true } ? slot.ClassName : null,
            Slot = slot is { IsEvent: true } ? null : slot,
        };
    }

    void ReadUnsaved()
    {
        IReadOnlyList<(string Wav, RecordingTicket Ticket, double Seconds)> found;
        try { found = _files.Unsaved(); }
        catch (Exception e) when (Files.IsBusy(e)) { return; }
        lock (_gate)
        {
            _unsaved = [.. found.Where(f => f.Wav != _now?.Wav).Select(f =>
            {
                var known = _saving.TryGetValue(f.Wav, out var why);
                return new UnsavedRecording(Path.GetFileNameWithoutExtension(f.Wav), f.Ticket.Name == "Meeting" ? "Recording" : f.Ticket.Name,
                    f.Ticket.StartedAt.LocalDateTime, f.Seconds, known && why is null, why);
            })];
        }
    }

    // MARK: sleep, sign out, quit

    void PowerChanged(PowerChange change)
    {
        Running? run;
        lock (_gate) run = _now;
        if (run is null || change == PowerChange.Wake) return;
        if (change == PowerChange.SessionEnd)
        {
            // No time to make an m4a. On the same disk the move takes a moment; else the next start saves it.
            if (!Close(run)) return;
            run.Early?.Drop();
            if (SameDisk()) Save(run.Wav, run.Ticket, convert: false, null, run);
            else
            {
                lock (_gate) _saving[run.Wav] = "Windows was shutting down.";
                run.Early?.Dispose();
            }
            return;
        }
        // Close it now; making the m4a can go on when the PC wakes up.
        if (!Close(run, soften: true)) return;
        Task.Run(() =>
        {
            Save(run.Wav, run.Ticket, convert: true, "The PC went to sleep, so the recording was stopped and saved.", run);
            WasCutShort?.Invoke(new("the PC went to sleep", run.Request with { Class = AgainAs(run.Ticket) }, run.Ticket.Slot));
        });
    }

    bool SameDisk() => string.Equals(Path.GetPathRoot(Path.GetFullPath(_paths.Work())), Path.GetPathRoot(Path.GetFullPath(_paths.Inbox)), StringComparison.OrdinalIgnoreCase);

    /// <summary>Stops and saves before Lectern ends, and waits for what is still being saved. After `patience` the sound goes
    /// into the Inbox as it was recorded.</summary>
    public void Finish(TimeSpan patience)
    {
        _ending = true;
        _quit.CancelAfter(patience);
        Running? run;
        while (true)
        {
            lock (_gate) if (!_starting) { run = _now; break; }
            Thread.Sleep(50);
        }
        if (run is not null) End(run, convert: true, null);
        var until = Environment.TickCount64 + (long)patience.TotalMilliseconds + 10_000;
        while (Environment.TickCount64 < until)
        {
            lock (_gate) if (!_saving.Values.Any(why => why is null)) return;
            Thread.Sleep(50);
        }
    }

    public void Dispose()
    {
        _power.Changed -= PowerChanged;
        Finish(TimeSpan.FromSeconds(60));
        _ticker.Dispose();
    }

    // MARK: status

    void ShowIdle()
    {
        bool saving;
        lock (_gate)
        {
            if (_now is not null || _starting) return;
            saving = _saving.Values.Any(why => why is null);
        }
        Show(saving ? RecorderState.Saving : RecorderState.Idle);
    }

    void Show(RecorderState state, Running? run = null, double seconds = 0, double level = -160, string? warning = null)
    {
        RecorderStatus status;
        lock (_gate)
        {
            // From -60 dB, a quiet room, to full scale.
            status = new(state, run?.Ticket.Name is "Meeting" ? "Recording" : run?.Ticket.Name, TimeSpan.FromSeconds(seconds),
                Math.Clamp((level + 60) / 60, 0, 1), run is null ? _message : warning);
            if (status == _status) return;
            _status = status;
        }
        Changed?.Invoke(status);
    }
}
