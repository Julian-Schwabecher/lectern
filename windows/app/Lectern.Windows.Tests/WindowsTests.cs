using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using Lectern.Core;
using Lectern.Windows;
using Xunit;

public class WindowsTests
{
    [Fact]
    public void WindowsSaysSleepAndSignOut()
    {
        using var window = new HiddenWindow();
        var heard = new List<PowerChange>();
        window.Changed += heard.Add;
        window.Pretend(0x218, 4);
        window.Pretend(0x218, 0x12);
        window.Pretend(0x11, 0);
        window.Pretend(0x16, 0);   // the user cancelled it
        window.Pretend(0x16, 1);
        Assert.Equal([PowerChange.Sleep, PowerChange.Wake, PowerChange.SessionEnd], heard);
    }

    [Fact]
    public void AShortcutIsHeldByOneOnly()
    {
        using var first = new HiddenWindow();
        using var second = new HiddenWindow();
        var wanted = Shortcut.Parse("Ctrl+Alt+Shift+F11");
        Assert.True(first.SetShortcut(wanted));
        Assert.False(second.SetShortcut(wanted));
        Assert.True(first.SetShortcut(null));
        Assert.True(second.SetShortcut(wanted));
        using var pressed = new ManualResetEventSlim();
        second.ShortcutPressed += pressed.Set;
        second.Pretend(0x312, 1);
        Assert.True(pressed.Wait(20_000));   // the machine is busy with the other tests
    }

    [Fact]
    public void ThePcIsKeptAwakeAndLetGo()
    {
        using var window = new HiddenWindow();
        var awake = window.KeepAwake("a test");
        awake.Dispose();
        awake.Dispose();
    }

    [Fact]
    public void ThereIsOneLecternForEachFolder()
    {
        var folder = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N"));
        using var one = OneLectern.Take(folder);
        Assert.NotNull(one);
        OneLectern? second = null;
        var thread = new Thread(() => second = OneLectern.Take(folder));   // a mutex is one thread's
        thread.Start();
        thread.Join();
        Assert.Null(second);
        one.Listen(asked => asked + "!");
        Assert.Equal("show!", OneLectern.Ask(folder, "show"));
        Assert.Equal("quit save!", OneLectern.Ask(folder, "quit save"));
        Assert.Null(OneLectern.Ask(folder + "x", "show", 200));
    }

    [DllImport("user32.dll")] static extern void keybd_event(byte key, byte scan, uint flags, nint extra);

    [Fact]
    public void KeysAreCountedWhileItListens()
    {
        var keys = new KeyTimes();
        keys.Start();
        var before = (double)Stopwatch.GetTimestamp() / Stopwatch.Frequency;
        for (var i = 0; i < 3; i++)
        {
            keybd_event(0x87, 0, 0, 0);   // F24, which does nothing
            keybd_event(0x87, 0, 2, 0);
            Thread.Sleep(30);
        }
        Thread.Sleep(200);
        var times = keys.Stop();
        Assert.Equal(6, times.Count);
        Assert.All(times, t => Assert.InRange(t - before, -0.01, 2));
        keybd_event(0x87, 0, 0, 0);
        keybd_event(0x87, 0, 2, 0);
        Assert.Empty(keys.Stop());
    }

    [Fact]
    public void AnUpdateIsKeptWhereNobodyElseCanWrite()
    {
        var folder = Path.Combine(Path.GetTempPath(), $"lectern-{Guid.NewGuid():N}", "Updates");
        Directory.CreateDirectory(folder);
        File.WriteAllText(Path.Combine(folder, "planted.dll"), "x");
        LecternServices.MakePrivate(folder);
        Assert.Empty(Directory.GetFiles(folder));
        var rights = new DirectoryInfo(folder).GetAccessControl();
        Assert.True(rights.AreAccessRulesProtected);
        var who = rights.GetAccessRules(true, true, typeof(SecurityIdentifier)).Cast<FileSystemAccessRule>().Select(r => r.IdentityReference.Value).ToHashSet();
        Assert.Equal(new HashSet<string> { WindowsIdentity.GetCurrent().User!.Value, "S-1-5-18", "S-1-5-32-544" }, who);
        File.WriteAllText(Path.Combine(folder, "Setup.exe"), "x");
        Directory.Delete(Path.GetDirectoryName(folder)!, recursive: true);
    }

    [Fact]
    public void ALectureGoesToTheRecycleBin()
    {
        var file = Path.Combine(Path.GetTempPath(), $"lectern-test-{Guid.NewGuid():N}.txt");
        File.WriteAllText(file, "x");
        new RecycleBin().Recycle([file, file + ".not-there"]);
        Assert.False(File.Exists(file));
        var bin = Path.Combine(Path.GetPathRoot(file)!, "$Recycle.Bin");
        Assert.Contains(Directory.EnumerateFiles(bin, "$R*.txt", new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true, AttributesToSkip = 0 }),
            f => File.ReadAllText(f) == "x");
    }

    /// <summary>What the account deletes on this PC comes in folders, a lecture in each.</summary>
    [Fact]
    public void AFolderGoesToTheRecycleBinWithAllThatIsInIt()
    {
        var folder = Path.Combine(Path.GetTempPath(), $"lectern-test-{Guid.NewGuid():N}");
        Directory.CreateDirectory(Path.Combine(folder, "a.slides"));
        File.WriteAllText(Path.Combine(folder, "a.json"), folder);
        File.WriteAllText(Path.Combine(folder, "a.slides", "1.png"), "y");
        new RecycleBin().Recycle([folder]);
        Assert.False(Directory.Exists(folder));
        var bin = Path.Combine(Path.GetPathRoot(folder)!, "$Recycle.Bin");
        Assert.Contains(Directory.EnumerateFiles(bin, "a.json", new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true, AttributesToSkip = 0 }),
            f => File.ReadAllText(f) == folder && File.Exists(Path.Combine(Path.GetDirectoryName(f)!, "a.slides", "1.png")));
    }

    /// <summary>A share has no Recycle Bin. During a sync Windows would ask there whether to delete for good, and nobody may be asked.</summary>
    [Fact]
    public async Task WithoutARecycleBinNothingIsErasedAndNobodyIsAsked()
    {
        var folder = Path.Combine(Path.GetTempPath(), $"lectern-test-{Guid.NewGuid():N}");
        Directory.CreateDirectory(folder);
        File.WriteAllText(Path.Combine(folder, "a.json"), "x");
        try
        {
            var full = Path.GetFullPath(folder);
            var share = $@"\\localhost\{full[0]}$\{full[3..]}";
            if (!Directory.Exists(share)) return;   // whoever runs this is no administrator
            var asked = Task.Run(() => Assert.Throws<IOException>(() => new RecycleBin().RecycleQuietly(share)));
            await asked.WaitAsync(TimeSpan.FromSeconds(30));   // longer: it waits for an answer
            Assert.Equal("x", File.ReadAllText(Path.Combine(folder, "a.json")));
            // Here there is one.
            new RecycleBin().RecycleQuietly(folder);
            Assert.False(Directory.Exists(folder));
        }
        finally { if (Directory.Exists(folder)) Directory.Delete(folder, true); }
    }
}
