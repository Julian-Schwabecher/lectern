using Lectern.Core;
using Lectern.Windows;
using Xunit;

public class ScheduledTasksTests
{
    [Fact]
    public void RegistersAndRemovesRealTasks()
    {
        var tasks = new ScheduledTasks();
        var name = $"Test-{Guid.NewGuid():N}";
        var exe = @"C:\Program Files\Lectern & Ümlaut\Lectern.exe";
        var settings = new Settings { WakeAtNight = true };
        try
        {
            foreach (var xml in new[] { TaskXml.Draft(exe, settings), TaskXml.Nightly(exe), TaskXml.Wake(exe, settings)! })
            {
                tasks.Register(name, xml);   // the second and third replace the one before
                Assert.True(tasks.Exists(name));
            }
        }
        finally { tasks.Remove(name); }
        Assert.False(tasks.Exists(name));
        tasks.Remove(name);   // one that is not there is no error
    }

    [Fact]
    public void SaysWhyATaskWasNotTaken()
    {
        var error = Assert.Throws<InvalidOperationException>(() => new ScheduledTasks().Register($"Test-{Guid.NewGuid():N}", "<no/>"));
        Assert.Contains("Task Scheduler", error.Message);
    }
}
