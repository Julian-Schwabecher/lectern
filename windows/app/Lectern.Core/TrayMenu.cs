// The menu of the icon in the notification area: which commands it offers, and in which order. Settings keeps them as one
// string of ids with commas, "" for the menu as Lectern comes. The ids are those of the Mac's menu bar.
namespace Lectern.Core;

public static class TrayMenu
{
    public enum When { Idle, Recording, Both }
    /// <summary>A line stands between two groups.</summary>
    public enum Group { Commands, Rest, Quit }
    public sealed record Command(string Id, string Title, string Subtitle, When When, Group Group = Group.Commands, bool Locked = false);

    public const string Stop = "stop", Record = "record", SystemAudio = "systemAudio", Class = "class", OneOff = "oneOff",
        MarkFollow = "markFollow", MarkMatters = "markMatters", MarkDeadline = "markDeadline", Problem = "problem", Open = "open",
        Settings = "settings", Guide = "guide", Quit = "quit";

    /// <summary>In the order of the menu as Lectern comes. Stop is first, so a recording starts with it.</summary>
    public static readonly IReadOnlyList<Command> Commands =
    [
        new(Stop, "Stop & save", "Always on the menu while recording.", When.Recording, Locked: true),
        new(Record, "Record", "Start the microphone. The name comes from the class on now, or from what was said.", When.Idle),
        new(SystemAudio, "Record sound from an app", "Record one app, such as a browser or a call.", When.Idle),
        new(Class, "Record for class", "One click, named after a class.", When.Idle),
        new(OneOff, "One-off recording", "Start at once. Kept out of the course folders, and named from what was said.", When.Idle),
        new(MarkFollow, "Didn't follow", "A mark while recording.", When.Recording),
        new(MarkMatters, "This matters", "A mark while recording.", When.Recording),
        new(MarkDeadline, "Deadline", "A mark while recording.", When.Recording),
        new(Problem, "Problem warning", "A ⚠ item when something needs seeing.", When.Both, Group.Rest),
        new(Open, "Open Lectern", "Opens the app window.", When.Both, Group.Rest),
        new(Settings, "Settings…", "Opens Settings in the app window.", When.Both, Group.Rest),
        new(Guide, "Guide", "Opens the guide on the website.", When.Both, Group.Rest),
        new(Quit, "Quit", "Always on the menu: it is the way to quit Lectern.", When.Both, Group.Quit, Locked: true),
    ];

    /// <summary>What the icon can look like while nothing records.</summary>
    public static readonly IReadOnlyList<(string Id, string Title)> Icons =
    [
        ("app", "App icon"), ("mic", "Microphone"), ("mic.fill", "Filled microphone"), ("waveform", "Waveform"),
        ("record.circle", "Record circle"), ("graduationcap", "Graduation cap"), ("book.closed", "Book"),
    ];

    public static string Icon(string? id) => Icons.Any(i => i.Id == id) ? id! : "app";

    public static Command? Find(string id) => Commands.FirstOrDefault(c => c.Id == id);

    private static readonly string[] usual = [.. Commands.Select(c => c.Id)];

    /// <summary>What is on the menu, idle and recording together. Ids nobody knows are dropped, and what can't be taken off is there.</summary>
    public static IReadOnlyList<string> Members(string? saved)
    {
        var ids = (saved ?? "").Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)
            .Where(id => Find(id) is not null).Distinct().ToList();
        if (ids.Count == 0) return usual;
        if (!ids.Contains(Stop)) ids.Insert(0, Stop);
        if (!ids.Contains(Quit)) ids.Add(Quit);
        return ids;
    }

    public static IReadOnlyList<string> Shown(string? saved, bool recording) =>
        [.. Members(saved).Where(id => Find(id)!.When is var when && (when == When.Both || when == (recording ? When.Recording : When.Idle)))];

    /// <summary>What was taken off the menu.</summary>
    public static IReadOnlyList<string> Palette(string? saved)
    {
        var on = Members(saved);
        return [.. usual.Where(id => !on.Contains(id))];
    }

    private static string Keep(IEnumerable<string> ids)
    {
        var list = ids.ToList();
        return list.SequenceEqual(usual) ? "" : string.Join(",", list);
    }

    /// <summary>At the end, but before Quit where that is last.</summary>
    public static string Add(string? saved, string id)
    {
        var ids = Members(saved).ToList();
        if (Find(id) is null || ids.Contains(id)) return saved ?? "";
        ids.Insert(ids[^1] == Quit ? ids.Count - 1 : ids.Count, id);
        return Keep(ids);
    }

    public static string Remove(string? saved, string id) =>
        Find(id) is not { Locked: false } ? saved ?? "" : Keep(Members(saved).Where(m => m != id));

    /// <summary>One place up (-1) or down (1) among what one state shows. The other state's items keep their places.</summary>
    public static string Move(string? saved, string id, bool recording, int by)
    {
        var shown = Shown(saved, recording).ToList();
        var from = shown.IndexOf(id);
        var to = from + by;
        if (from < 0 || to < 0 || to >= shown.Count) return saved ?? "";
        var moving = shown.ToHashSet();
        shown.RemoveAt(from);
        shown.Insert(to, id);
        var next = 0;
        return Keep(Members(saved).Select(m => moving.Contains(m) ? shown[next++] : m));
    }
}
