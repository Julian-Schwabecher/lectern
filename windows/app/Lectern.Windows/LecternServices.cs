using Lectern.Core;

namespace Lectern.Windows;

/// <summary>FileMicrophone plays a sound file in place of a microphone. Test: no tasks, no registry, no notifications.</summary>
public sealed record LecternOptions(string? FileMicrophone = null, bool Test = false);

/// <summary>Everything behind the window. One per process, made by Program.</summary>
public sealed partial class LecternServices : IDisposable
{
    const string AppId = "Schwabecher.Lectern";

    public Services Services { get; private set; }
    /// <summary>The shortcut of Settings was pressed, or a notification without a button was clicked.</summary>
    public event Action? ShowWindow;

    readonly LecternOptions _options;
    readonly HiddenWindow _window = new();
    readonly ChildProcesses _children = new();
    readonly Notifications _notifications = new(AppId);
    readonly Schedule _schedule;
    readonly Library _library;
    readonly Engine _engine;
    readonly SettingsStore _settings;
    readonly RecordReminder _reminder;
    readonly LiveDraft _live;
    readonly Timer _minute;
    readonly FolderMoves _moves;
    readonly string _exe = Environment.ProcessPath!;
    bool _signIn;
    string? _shortcut;

    public Recorder Recorder { get; }

    public static LecternServices Create(LecternOptions? options = null) => new(options ?? new());

    LecternServices(LecternOptions options)
    {
        _options = options;
        var paths = PathsOf.Resolve(SettingsStore.ChosenMeetings(PathsOf.Support()));
        Log.File = paths.LogFile();
        _settings = new SettingsStore(paths, options.Test ? new NoTasks() : new ScheduledTasks(), _exe);
        _schedule = new Schedule(paths, pages: new PageReader(paths, _children), bin: new RecycleBin());
        var devices = options.FileMicrophone is { } file ? (ISoundDevices)new FileDevices(file) : new WasapiDevices();
        // First of all: from here on a leftover of the last time is on its way to the Inbox.
        Recorder = new Recorder(paths, devices, _window, Encoder(paths), _schedule,
            () => _settings.Current.MicrophoneId, where: () => PathsOf.Resolve(_settings.Current.MeetingsFolder))
        {
            BitRate = () => SoundQuality.BitRate(_settings.Current.AudioQuality), Keys = Keys, Softened = Softened(paths), PluggedIn = () => !Watching.OnBattery(),
        };
        _library = new Library(paths, new RecycleBin(), _children);
        _engine = new Engine(paths, _settings, _children, _exe);
        _reminder = new RecordReminder(Path.Combine(paths.Support, "asked.json"));
        _moves = new FolderMoves(paths, () => PathsOf.Resolve(_settings.Current.MeetingsFolder).Meetings);
        Services = new Services(paths, Recorder, _library, _schedule, _engine, _settings) { FolderMoves = _moves };

        _live = new LiveDraft(paths, _children);
        if (!options.Test)
        {
            Recorder.Started += (wav, ticket) => Task.Run(() => _live.Start(wav, ticket));
            Recorder.Ended += _live.Ending;
            Recorder.Saved += (wav, dest) =>
            {
                if (!_live.Hand(wav, dest, _engine.RunNow)) _engine.RunNow();
            };
        }
        Recorder.WasCutShort += OfferRest;
        Recorder.Changed += s => { if (s.State == RecorderState.Recording) { _notifications.Hide("reminder"); _notifications.Hide("rest"); } };
        _library.Imported += () => { if (!options.Test) _engine.RunNow(); };
        _library.Changed += _schedule.Refresh;   // a lecture that was moved or renamed can be the recording of another class
        StartCalendars();
        StartClasses();
        StartStudy();
        StartModels();
        StartApp();
        StartLibrary();
        StartAccount();
        _settings.Changed += Apply;
        _window.ShortcutPressed += Shortcut;
        _settings.Changed += _ => { _moves.Note(); Task.Run(TakeAlong); };
        _minute = new Timer(_ => { Remind(); TakeAlong(); }, null, TimeSpan.FromSeconds(10), TimeSpan.FromSeconds(15));
        if (options.Test) return;
        Apply(_settings.Current);
        _ = Recorder.SaveLeftoversAsync();
        Task.Run(TakeAlong);
        // Not before the first-run setup: until then there is nothing to run, and nobody agreed to anything.
        if (_settings.Current.SetUp) Task.Run(() =>
        {
            try { _settings.Sync(); } catch (Exception e) { Log.Write($"tasks: {e.Message}"); }
            _ = _engine.ResumeAsync();
        });
    }

    // Parts with a file of their own, LecternServices.<name>.cs. Each may add to Services: `Services = Services with { … }`.
    partial void StartCalendars();
    partial void StopCalendars();
    partial void StartClasses();
    partial void StopClasses();
    partial void StartStudy();
    partial void StopStudy();
    partial void StartModels();
    partial void StopModels();
    partial void StartApp();
    partial void StopApp();
    partial void StartLibrary();
    partial void StopLibrary();
    partial void StartAccount();
    partial void StopAccount();

    sealed class NoTasks : IScheduledTasks
    {
        public void Register(string name, string xml) { }
        public void Remove(string name) { }
    }

    void Apply(Settings s)
    {
        if (_options.Test) return;
        var wants = s.SetUp && s.RunAtSignIn;
        // Not taken away from somebody who never got to Settings, and written again when the app has moved.
        if (wants || _signIn)
        {
            try { StartAtSignIn.Set(wants, _exe); _signIn = wants; }
            catch (Exception e) when (e is UnauthorizedAccessException or IOException) { Log.Write($"start at sign-in: {e.Message}"); }
        }
        else if (s.SetUp) StartAtSignIn.Set(false, _exe);
        if (s.RecordShortcut == _shortcut) return;
        _shortcut = s.RecordShortcut;
        var parsed = Core.Shortcut.Parse(_shortcut);
        _settings.ShortcutProblem = string.IsNullOrWhiteSpace(_shortcut) ? null : parsed is null ? "A shortcut needs Ctrl, Alt or Win, and one more key." : null;
        if (!_window.SetShortcut(parsed)) _settings.ShortcutProblem = $"Another app already uses {parsed}.";
    }

    /// <summary>What waits in a folder that was in use before comes along, and is transcribed.</summary>
    void TakeAlong()
    {
        // One that began to save before the change lands in the old folder, and its marks and class right after its sound.
        if (_options.Test || Recorder.Status.State == RecorderState.Saving || Recorder.Unsaved.Any(u => u.Saving)) return;
        if (_moves.Run() > 0) _engine.RunNow();
    }

    /// <summary>Starts a recording, and stops and saves the one that runs.</summary>
    void Shortcut()
    {
        if (Recorder.IsRecording) _ = Recorder.StopAsync(); else _ = Recorder.StartAsync(new(null, null));
    }

    /// <summary>What the engine has to say. It leaves a file for each, because it has no way to the screen itself.</summary>
    void ShowNotices()
    {
        var folder = Path.Combine(Services.Paths.Caches(), "notices");
        if (!Directory.Exists(folder)) return;
        foreach (var file in Directory.GetFiles(folder, "*.json").Order().Where(f => !Path.GetFileName(f).StartsWith('.')))
        {
            if (Files.ReadObject(file) is { } notice)
                _notifications.Show(Path.GetFileNameWithoutExtension(file)[..Math.Min(60, Path.GetFileNameWithoutExtension(file).Length)],
                    notice["title"]?.ToString() ?? "Lectern", notice["body"]?.ToString() ?? "", TimeSpan.FromHours(12), () => ShowWindow?.Invoke());
            try { File.Delete(file); } catch (Exception e) when (Files.IsBusy(e)) { return; }
        }
    }

    void Remind()
    {
        try
        {
            if (!_options.Test) ShowNotices();
            if (_options.Test || !_settings.Current.Reminders || !_settings.Current.SetUp) return;
            if (_schedule.Due(_reminder, Recorder.IsRecording, PcInUse.Now(), RemindAfter) is not { } slot) return;
            Log.Write($"record-reminder: asks about {slot.Key}");
            _notifications.Show("reminder", slot.IsEvent ? $"Record {slot.ClassName}?" : $"Record the {slot.ClassName} {slot.Kind}?",
                $"It started at {slot.Start:t}" + (slot.Room.Length > 0 ? $", {slot.Room}." : "."), RecordReminder.Stays,
                () => ShowWindow?.Invoke(), ("Record", () => Recorder.StartAsync(new(slot.ClassName, null))), ("Not now", () => { }));
        }
        catch (Exception e) { Log.Write($"record-reminder: {e}"); }   // a timer that throws ends the process, and a recording with it
    }

    void OfferRest(CutShort cut)
    {
        var now = DateTime.Now;
        if (_options.Test || cut.Slot is not { } slot || slot.Close <= now.AddMinutes(2)) return;
        _notifications.Show("rest", $"Record the rest of {slot.ClassName}?", $"The recording was saved because {cut.Why}.", slot.Close - now,
            () => ShowWindow?.Invoke(), ("Record", () => Recorder.StartAsync(cut.Again)), ("Not now", () => { }));
    }

    /// <summary>For --selftest: what Windows says when the PC goes to sleep.</summary>
    public void PretendSleep() => _window.Pretend(0x218, 4);

    /// <summary>Waits until a recording that runs is in the Inbox.</summary>
    public void Dispose()
    {
        _minute.Dispose();
        Recorder.Dispose();
        _live.Drop();
        StopAccount();   // first: it still reads and writes lectures
        StopCalendars();
        StopClasses();
        StopStudy();
        StopModels();
        StopApp();
        StopLibrary();
        _notifications.Hide("reminder");
        _notifications.Hide("rest");
        _engine.Dispose();
        _library.Dispose();
        _window.Dispose();
    }
}
