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
    public void SaysWhetherATaskIsThereAndOn()
    {
        var tasks = new ScheduledTasks();
        var name = $"Test-{Guid.NewGuid():N}";
        var xml = TaskXml.Draft(@"C:\Program Files\Lectern & Ümlaut\Lectern.exe", new Settings());
        Assert.False(tasks.Works(name));
        try
        {
            tasks.Register(name, xml);
            Assert.True(tasks.Works(name));
            tasks.Register(name, xml.Replace("<Enabled>true</Enabled>\r\n    <Hidden>", "<Enabled>false</Enabled>\r\n    <Hidden>")
                .Replace("<Enabled>true</Enabled>\n    <Hidden>", "<Enabled>false</Enabled>\n    <Hidden>"));
            Assert.False(tasks.Works(name));
        }
        finally { tasks.Remove(name); }
    }

    [Fact]
    public void SaysWhyATaskWasNotTaken()
    {
        var error = Assert.Throws<InvalidOperationException>(() => new ScheduledTasks().Register($"Test-{Guid.NewGuid():N}", "<no/>"));
        Assert.Contains("Task Scheduler", error.Message);
    }
}
