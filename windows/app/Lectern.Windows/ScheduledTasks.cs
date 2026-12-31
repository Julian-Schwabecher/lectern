using System.Diagnostics;
using System.Text;
using System.Xml.Linq;
using Lectern.Core;

namespace Lectern.Windows;

/// <summary>Tasks in Task Scheduler's folder \Lectern, through schtasks.exe. The current user's need no administrator.</summary>
public sealed class ScheduledTasks(string folder = "Lectern") : IScheduledTasks
{
    static readonly TimeSpan Patience = TimeSpan.FromSeconds(30);

    string Named(string name) => $@"\{folder}\{name}";

    public void Register(string name, string xml)
    {
        var file = Path.Combine(Path.GetTempPath(), $"lectern-task-{Guid.NewGuid():N}.xml");
        try
        {
            File.WriteAllText(file, xml, Encoding.Unicode);   // UTF-16 with its mark, as the XML says
            Must("/Create", "/TN", Named(name), "/XML", file, "/F");
        }
        finally { File.Delete(file); }
    }

    public void Remove(string name)
    {
        // Its error for a task that is not there is in the language of Windows, so ask first.
        if (Exists(name)) Must("/Delete", "/TN", Named(name), "/F");
    }

    public bool Exists(string name) => Run("/Query", "/TN", Named(name)).Code == 0;

    /// <summary>From the task's XML, whose words are not translated as the rest of what schtasks says is.</summary>
    public bool? Works(string name)
    {
        try
        {
            var (code, said) = Run("/Query", "/TN", Named(name), "/XML");
            if (code != 0) return false;
            var task = XDocument.Parse(said.TrimStart('\uFEFF')).Root!;
            return task.Element(task.Name.Namespace + "Settings")?.Element(task.Name.Namespace + "Enabled")?.Value != "false";
        }
        catch (Exception e) when (e is System.Xml.XmlException or TimeoutException or System.ComponentModel.Win32Exception or IOException)
        {
            Log.Write($"Task Scheduler could not be asked: {e.Message}");
            return null;
        }
    }

    void Must(params string[] arguments)
    {
        var (code, said) = Run(arguments);
        if (code != 0) throw new InvalidOperationException($"Task Scheduler did not take {arguments[2]}: {said}");
    }

    static (int Code, string Said) Run(params string[] arguments)
    {
        var start = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "schtasks.exe"))
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
        };
        foreach (var argument in arguments) start.ArgumentList.Add(argument);
        using var process = Process.Start(start)!;
        // Both are read while it runs, or a full pipe would hold it.
        var output = process.StandardOutput.ReadToEndAsync();
        var error = process.StandardError.ReadToEndAsync();
        if (!process.WaitForExit(Patience))
        {
            process.Kill();
            throw new TimeoutException("Task Scheduler did not answer.");
        }
        process.WaitForExit();
        var said = error.GetAwaiter().GetResult().Trim();
        return (process.ExitCode, said.Length > 0 ? said : output.GetAwaiter().GetResult().Trim());
    }
}
