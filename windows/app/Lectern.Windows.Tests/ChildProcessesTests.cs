using System.Diagnostics;
using Lectern.Windows;
using Xunit;

public class ChildProcessesTests
{
    /// <summary>PowerShell that starts a ping of its own and says its number, then waits.</summary>
    static (Process Child, Process Grandchild) Start(ChildProcesses children)
    {
        var start = new ProcessStartInfo("powershell.exe") { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true };
        foreach (var argument in new[] { "-NoProfile", "-Command",
            "Start-Sleep 1; $p = Start-Process ping -ArgumentList '-n','60','127.0.0.1' -NoNewWindow -PassThru -RedirectStandardOutput nul:; $p.Id; Start-Sleep 60" })
            start.ArgumentList.Add(argument);
        var child = Process.Start(start)!;
        children.Adopt(child);
        return (child, Process.GetProcessById(int.Parse(child.StandardOutput.ReadLine()!)));
    }

    [Fact]
    public void WhatWasAdoptedDiesWithItsJob()
    {
        var children = ChildProcesses.Separate();
        var (child, grandchild) = Start(children);
        children.Dispose();   // what Windows does when Lectern is killed
        Assert.True(child.WaitForExit(10_000));
        Assert.True(grandchild.WaitForExit(10_000));
    }

    [Fact]
    public void AskToStopEndsItAndWhatItStarted()
    {
        using var children = ChildProcesses.Separate();
        var (child, grandchild) = Start(children);
        Assert.True(children.AskToStop(child));
        Assert.True(child.WaitForExit(10_000));
        Assert.True(grandchild.WaitForExit(10_000));
        Assert.True(children.AskToStop(child));   // it has ended already
    }
}
