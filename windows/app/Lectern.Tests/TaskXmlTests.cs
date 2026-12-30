using System.Xml.Linq;
using Lectern.Core;
using Xunit;

public class TaskXmlTests
{
    const string Exe = @"C:\Users\Jörg & <Co>\AppData\Local\Programs\Lectern\Lectern.exe";
    static readonly XNamespace Ns = "http://schemas.microsoft.com/windows/2004/02/mit/task";

    static string One(string xml, string name) => XDocument.Parse(xml).Descendants(Ns + name).Single().Value;

    [Fact]
    public void Draft()
    {
        var xml = TaskXml.Draft(Exe, new());
        Assert.Equal(Exe, One(xml, "Command"));
        Assert.Equal("--agent draft", One(xml, "Arguments"));
        Assert.Equal("PT10M", One(xml, "Interval"));
        Assert.Empty(XDocument.Parse(xml).Descendants(Ns + "Duration"));       // no end
        Assert.Empty(XDocument.Parse(xml).Descendants(Ns + "LogonTrigger"));   // needs an administrator
        Assert.Equal("true", One(xml, "StartWhenAvailable"));
        Assert.Equal("IgnoreNew", One(xml, "MultipleInstancesPolicy"));
        Assert.Equal("false", One(xml, "DisallowStartIfOnBatteries"));
        Assert.Equal("true", One(xml, "Hidden"));
        Assert.Equal("false", One(xml, "WakeToRun"));
        Assert.Equal("PT0S", One(xml, "ExecutionTimeLimit"));
        Assert.Equal("LeastPrivilege", One(xml, "RunLevel"));
        Assert.Equal("InteractiveToken", One(xml, "LogonType"));
        Assert.Equal("7", One(xml, "Priority"));
        Assert.Equal("true", One(TaskXml.Draft(Exe, new() { OnlyOnPower = true }), "DisallowStartIfOnBatteries"));
    }

    [Fact]
    public void NightlyAndWake()
    {
        Assert.Equal("PT30M", One(TaskXml.Nightly(Exe), "Interval"));
        Assert.Equal("false", One(TaskXml.Nightly(Exe), "WakeToRun"));
        Assert.Null(TaskXml.Wake(Exe, new()));
        Assert.Null(TaskXml.Wake(Exe, new() { WakeAtNight = true, NightStart = 0, NightEnd = 0 }));

        var wake = TaskXml.Wake(Exe, new() { WakeAtNight = true })!;
        Assert.Equal("true", One(wake, "WakeToRun"));
        Assert.Equal("2026-01-01T01:30:00", One(wake, "StartBoundary"));
        Assert.Equal("--agent nightly", One(wake, "Arguments"));
    }
}
