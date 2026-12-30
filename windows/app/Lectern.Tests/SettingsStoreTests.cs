using System.Text.Json.Nodes;
using Lectern.Core;
using Xunit;

/// <summary>A support and a Meetings folder of its own, gone after the test.</summary>
public sealed class Folders : IDisposable
{
    readonly string _root = Directory.CreateTempSubdirectory("lectern test ä & ").FullName;
    public LecternPaths Paths { get; }

    public Folders()
    {
        Paths = new(Path.Combine(_root, "support"), Path.Combine(_root, "meetings"), Path.Combine(_root, "engine"));
        // With a runtime folder of its own, or a test would write its stand-in for Python into the one of this PC.
        foreach (var folder in new[] { Paths.Meetings, Paths.Engine, Path.Combine(Paths.Support, "runtime") })
            Directory.CreateDirectory(folder);
    }

    public static string Put(string path, string text = "")
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, text);
        return path;
    }

    public void Dispose() => Directory.Delete(_root, recursive: true);
}

public sealed class FakeTasks : IScheduledTasks
{
    public readonly Dictionary<string, string> Registered = [];
    public readonly List<string> Calls = [];
    public void Register(string name, string xml) { Registered[name] = xml; Calls.Add("+" + name); }
    public void Remove(string name) { Registered.Remove(name); Calls.Add("-" + name); }
}

public sealed class SettingsStoreTests : IDisposable
{
    readonly Folders _f = new();
    readonly FakeTasks _tasks = new();
    public void Dispose() => _f.Dispose();

    SettingsStore Store() => new(_f.Paths, _tasks, "Lectern.exe");
    string Settings => _f.Paths.SettingsFile();

    [Fact]
    public void WhatIsSavedIsReadAgain()
    {
        var store = Store();
        Settings? told = null;
        store.Changed += s => told = s;
        store.Save(new() { DraftModel = "v2", ClaudeNotes = true, NightStart = 2, MeetingsFolder = _f.Paths.Meetings });
        Assert.Equal(store.Current, told);
        Assert.Equal(store.Current, Store().Current);
        Assert.Equal(_f.Paths.Meetings, SettingsStore.ChosenMeetings(_f.Paths.Support));
    }

    [Fact]
    public void UnknownFieldsStay()
    {
        Folders.Put(Settings, """{"fromALaterVersion": [1, 2], "Reminders": false}""");
        var store = Store();
        Assert.False(store.Current.Reminders);
        store.Save(store.Current with { Reminders = true });
        var saved = Files.ReadObject(Settings)!;
        Assert.Equal(2, saved["fromALaterVersion"]!.AsArray().Count);
        Assert.False(saved.ContainsKey("Reminders"));
        Assert.True(Store().Current.Reminders);
    }

    [Theory]
    [InlineData("{ half a file")]
    [InlineData("[1]")]
    [InlineData("""{"draftModel": 5}""")]
    public void ABrokenFileIsKeptAsideAndClaudeIsOff(string broken)
    {
        Folders.Put(Settings, broken);
        Folders.Put(AgentFiles.Draft(_f.Paths), """{"EnvironmentVariables": {"CLASSIFIER": "haiku", "NOTES": "1"}}""");
        var store = Store();
        Assert.False(store.Current.ClaudeNotes);
        Assert.False(File.Exists(Settings));
        var aside = Assert.Single(Directory.GetFiles(_f.Paths.Support, "settings.json.*.broken"));
        Assert.Equal(broken, File.ReadAllText(aside));
        var agent = AgentFiles.Read(AgentFiles.Draft(_f.Paths))!;
        Assert.Equal(("rules", "0"), (agent["CLASSIFIER"], agent["NOTES"]));
    }

    [Fact]
    public void OnlyTasksThatChangedAreTouched()
    {
        var store = Store();
        store.Save(new());
        Assert.Equal(["+Draft", "+Nightly"], _tasks.Calls);

        _tasks.Calls.Clear();
        store.Save(store.Current with { Reminders = false });
        Assert.Empty(_tasks.Calls);

        store.Save(store.Current with { WakeAtNight = true });
        store.Save(store.Current with { OnlyOnPower = true });
        store.Save(store.Current with { WakeAtNight = false });
        Assert.Equal(["+Wake", "+Draft", "-Wake"], _tasks.Calls);

        _tasks.Calls.Clear();
        store.Sync();   // at the start: also a task somebody deleted comes back
        Assert.Equal(["+Draft", "+Nightly", "-Wake"], _tasks.Calls);
    }

    [Fact]
    public void SettingsHeldAtTheStartAreNotWrittenOver()
    {
        var mine = Path.Combine(_f.Paths.Support, "mine");
        Store().Save(new() { MeetingsFolder = mine, DraftModel = "v2", SetUp = true, NightStart = 3 });
        var before = File.ReadAllText(Settings);
        SettingsStore store;
        using (new FileStream(Settings, FileMode.Open, FileAccess.ReadWrite, FileShare.None))
        {
            Assert.Equal(mine, SettingsStore.ChosenMeetings(_f.Paths.Support));
            store = Store();
            Assert.True(store.Current.SetUp);   // or the first-run setup would open
            Assert.Equal(mine, store.Current.MeetingsFolder);
            Assert.Throws<IOException>(() => store.Save(store.Current with { Reminders = false }));
            store.Sync();
        }
        Assert.Equal(before, File.ReadAllText(Settings));
        // The change was made to what stood in for the settings, so it is asked for again, and only then saved.
        Assert.Throws<IOException>(() => store.Save(store.Current with { Reminders = false }));
        Assert.Equal(("v2", 3, true), (store.Current.DraftModel, store.Current.NightStart, store.Current.Reminders));
        store.Save(store.Current with { Reminders = false });
        Assert.Equal(("v2", 3, false), (Store().Current.DraftModel, Store().Current.NightStart, Store().Current.Reminders));
    }

    [Fact]
    public void AFailedSaveDoesNotLeaveClaudeOn()
    {
        var store = Store();
        store.Save(new() { SetUp = true });
        using (new FileStream(Settings, FileMode.Open, FileAccess.ReadWrite, FileShare.None))
            Assert.ThrowsAny<Exception>(() => store.Save(store.Current with { ClaudeNotes = true, ClaudeSorts = true }));
        Assert.False(store.Current.ClaudeNotes);
        foreach (var file in new[] { AgentFiles.Draft(_f.Paths), AgentFiles.Nightly(_f.Paths) })
            Assert.Equal(("rules", "0"), (AgentFiles.Read(file)!["CLASSIFIER"], AgentFiles.Read(file)!["NOTES"]));
    }

    [Fact]
    public void ATaskThatFailedIsTriedAgain()
    {
        var failing = new Failing();
        var store = new SettingsStore(_f.Paths, failing, "Lectern.exe");
        Assert.Throws<InvalidOperationException>(() => store.Save(new() { Reminders = false }));
        Assert.False(store.Current.Reminders);   // the settings themselves are saved
        failing.Fails = false;
        store.Save(store.Current);
        Assert.Equal(["Draft", "Nightly"], failing.Done);
    }

    sealed class Failing : IScheduledTasks
    {
        public bool Fails = true;
        public readonly List<string> Done = [];
        public void Register(string name, string xml)
        {
            if (Fails) throw new InvalidOperationException("no");
            Done.Add(name);
        }
        public void Remove(string name) { }
    }
}
