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
        Assert.True(pressed.Wait(2000));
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
}
