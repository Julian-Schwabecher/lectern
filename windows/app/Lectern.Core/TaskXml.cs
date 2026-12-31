using System.Xml.Linq;

namespace Lectern.Core;

/// <summary>The scheduled tasks in Task Scheduler's own XML: the current user's, no administrator. A logon trigger
/// would need one, so each goes by the clock and catches up on what it missed.</summary>
public static class TaskXml
{
    static readonly XNamespace Ns = "http://schemas.microsoft.com/windows/2004/02/mit/task";

    // Any day in the past: the repetition counts from here.
    const string Since = "2026-01-01T";

    /// <summary>Every 10 minutes: drafts for what is in the Inbox.</summary>
    public static string Draft(string lecternExe, Settings settings) =>
        Document(lecternExe, "draft", "Drafts for new recordings", Every(10), onBattery: settings.Draft != DraftWhen.Plugged, wakes: false);

    /// <summary>Every 30 minutes: the accurate pass, which looks at the hours and the power itself.</summary>
    public static string Nightly(string lecternExe) =>
        Document(lecternExe, "nightly", "The accurate pass", Every(30), onBattery: true, wakes: false);

    /// <summary>Waking the PC is a setting of a whole task, so the one run that does has its own. Null when it is off,
    /// or when there are no night hours. Half an hour into them, 1:30 by default. Drafts that wait for the night come first.</summary>
    public static string? Wake(string lecternExe, Settings settings) =>
        !settings.WakeAtNight || settings.Draft != DraftWhen.Overnight && settings.NightStart == settings.NightEnd ? null :
        Document(lecternExe, settings.Draft == DraftWhen.Overnight ? "night" : "nightly", "Wakes the PC for the night's transcripts",
            new XElement(Ns + "CalendarTrigger",
                new XElement(Ns + "StartBoundary", $"{Since}{Math.Clamp(AgentFiles.DraftNight(settings).From, 0, 23):00}:30:00"),
                new XElement(Ns + "Enabled", "true"),
                new XElement(Ns + "ScheduleByDay", new XElement(Ns + "DaysInterval", 1))),
            onBattery: true, wakes: true);

    static XElement Every(int minutes) => new(Ns + "TimeTrigger",
        new XElement(Ns + "Repetition",
            new XElement(Ns + "Interval", $"PT{minutes}M"),
            new XElement(Ns + "StopAtDurationEnd", "false")),
        new XElement(Ns + "StartBoundary", $"{Since}00:00:00"),
        new XElement(Ns + "Enabled", "true"));

    static string Document(string exe, string agent, string description, XElement trigger, bool onBattery, bool wakes)
    {
        static XElement E(string name, params object[] content) => new(Ns + name, content);
        var task = new XElement(Ns + "Task", new XAttribute("version", "1.4"),
            E("RegistrationInfo", E("Description", $"Lectern. {description}.")),
            E("Triggers", trigger),
            E("Principals", E("Principal", new XAttribute("id", "Author"),
                E("LogonType", "InteractiveToken"),
                E("RunLevel", "LeastPrivilege"))),
            E("Settings",
                E("MultipleInstancesPolicy", "IgnoreNew"),
                E("DisallowStartIfOnBatteries", !onBattery),
                E("StopIfGoingOnBatteries", false),
                E("AllowHardTerminate", true),
                E("StartWhenAvailable", true),
                E("RunOnlyIfNetworkAvailable", false),
                E("IdleSettings", E("StopOnIdleEnd", false), E("RestartOnIdle", false)),
                E("AllowStartOnDemand", true),
                E("Enabled", true),
                E("Hidden", true),
                E("RunOnlyIfIdle", false),
                E("WakeToRun", wakes),
                E("ExecutionTimeLimit", "PT0S"),   // none: a long day's lectures take hours
                E("Priority", 7)),                 // below normal
            new XElement(Ns + "Actions", new XAttribute("Context", "Author"),
                E("Exec", E("Command", exe), E("Arguments", $"--agent {agent}"))));
        return "<?xml version=\"1.0\" encoding=\"UTF-16\"?>\n" + task;
    }
}
