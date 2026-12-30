using System.Diagnostics;
using Lectern.Windows;
using Xunit;

public class ChildProcessesTests
{
    [Fact]
    public async Task WhatWasAdoptedDiesWithItsJob()
    {
        var children = ChildProcesses.Separate();
        // PowerShell starts a ping of its own, says its number, and waits.
        var output = Path.Combine(Path.GetTempPath(), $"lectern-ping-{Guid.NewGuid():N}.txt");
        var start = new ProcessStartInfo("powershell.exe") { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true };
        foreach (var argument in new[] { "-NoProfile", "-Command",
            "Start-Sleep 1; $p = Start-Process ping -ArgumentList '-n','60','127.0.0.1' -NoNewWindow -PassThru " +
            $"-RedirectStandardOutput '{output.Replace("'", "''")}'; $p.Id; Start-Sleep 60" })
            start.ArgumentList.Add(argument);
        using var child = Process.Start(start)!;
        try
        {
            children.Adopt(child);
            var said = await child.StandardOutput.ReadLineAsync().WaitAsync(TimeSpan.FromSeconds(20));
            using var grandchild = Process.GetProcessById(int.Parse(said!));

            children.Dispose();   // what Windows does when Lectern is killed
            Assert.True(child.WaitForExit(10_000));
            Assert.True(grandchild.WaitForExit(10_000));
        }
        finally
        {
            children.Dispose();
            if (!child.HasExited) child.Kill(entireProcessTree: true);
            try { File.Delete(output); }
            catch (IOException) { }   // a temporary file that is still held stays
        }
    }
}
