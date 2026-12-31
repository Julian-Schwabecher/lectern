using System.Globalization;
using System.Text.Encodings.Web;
using System.Text.Json;

namespace Lectern.Core;

public enum TerminalVerb { Help, List, Record, Start, Stop, Status }

/// <summary>What was typed behind `record-meeting`.</summary>
public sealed record TerminalCommand(TerminalVerb Verb, string? Name = null, string? Microphone = null)
{
    public const string Help = """
        Records from a microphone into Lectern, as the window does.

          record-meeting ["name"]         records until you press Ctrl+C or Enter, then saves
          record-meeting --start ["name"] starts and returns at once
          record-meeting --stop           stops and saves the recording that runs
          record-meeting --status         says what is being recorded
          record-meeting --list           lists the microphones

          --mic "part of its name"        records from this one, or from its number in the list

        The name can be one of your classes. Without a name it is the class that is on now, or what was said names it.
        """;

    /// <summary>Throws ArgumentException with a sentence for whoever typed it.</summary>
    public static TerminalCommand Parse(IReadOnlyList<string> args)
    {
        TerminalVerb? verb = null;
        string? name = null, mic = null;
        void Is(TerminalVerb v) => verb = verb is null || verb == v ? v : throw new ArgumentException("Only one of --list, --start, --stop and --status at a time.");
        for (var i = 0; i < args.Count; i++)
            switch (args[i])
            {
                case "--help" or "-h" or "/?": return new(TerminalVerb.Help);
                case "--list": Is(TerminalVerb.List); break;
                case "--start": Is(TerminalVerb.Start); break;
                case "--stop": Is(TerminalVerb.Stop); break;
                case "--status": Is(TerminalVerb.Status); break;
                case "--mic":
                    if (++i >= args.Count || args[i].Trim() == "") throw new ArgumentException("--mic needs a part of the microphone's name. record-meeting --list shows them.");
                    mic = args[i].Trim();
                    break;
                case var other when other.StartsWith("--"): throw new ArgumentException($"There is no {other}. record-meeting --help shows what there is.");
                case var words when name is null && words.Trim() != "": name = words.Trim(); break;
                case var words when words.Trim() == "": break;
                default: throw new ArgumentException("Put a name of several words in quotes.");
            }
        verb ??= TerminalVerb.Record;
        if (verb is not (TerminalVerb.Record or TerminalVerb.Start) && (name ?? mic) is not null) throw new ArgumentException("A name and --mic are only for a new recording.");
        if (name is { Length: > 100 }) throw new ArgumentException("That name is too long.");
        return new(verb.Value, name, mic);
    }

    /// <summary>By its number in the list, its whole name, or a part of it that only one has.</summary>
    public static AudioSource Choose(IReadOnlyList<AudioSource> all, string wanted)
    {
        if (all.Where(m => m.Name.Equals(wanted, StringComparison.OrdinalIgnoreCase)).ToList() is [var whole]) return whole;
        if (int.TryParse(wanted, NumberStyles.None, CultureInfo.InvariantCulture, out var number) && number >= 1 && number <= all.Count) return all[number - 1];
        return all.Where(m => m.Name.Contains(wanted, StringComparison.OrdinalIgnoreCase)).ToList() switch
        {
            [var one] => one,
            [] => throw new ArgumentException($"No microphone is called “{wanted}”. record-meeting --list shows them."),
            var some => throw new ArgumentException($"“{wanted}” fits {some.Count} microphones: {string.Join(", ", some.Select(m => m.Name))}."),
        };
    }
}

/// <summary>What the running Lectern answers, one line of JSON.</summary>
public sealed record TerminalReply(string State, string? Title = null, double Seconds = 0, string? Warning = null, string? Error = null, string? Saved = null,
    IReadOnlyList<string>? Microphones = null);

/// <summary>
/// The running Lectern's side of `record-meeting`. The recording is an ordinary one, so whatever happens to the terminal,
/// it is saved. Every answer comes at once: whoever waits asks again.
/// </summary>
public sealed class TerminalHost(IRecorder recorder, Func<string, bool> isClass)
{
    static readonly JsonSerializerOptions Line = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase, Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping };
    public static string Write<T>(T value) => JsonSerializer.Serialize(value, Line);
    public static T? Read<T>(string line) where T : class { try { return JsonSerializer.Deserialize<T>(line, Line); } catch (JsonException) { return null; } }

    readonly Lock _gate = new();
    Task<string?>? _stopping;
    Task? _starting;

    public string Answer(string asked)
    {
        try { return Write(Do(Read<TerminalCommand>(asked) ?? throw new ArgumentException("Lectern did not understand that."))); }
        catch (Exception e) { return Write(new TerminalReply("error", Error: e.Message)); }
    }

    TerminalReply Do(TerminalCommand c)
    {
        lock (_gate)
        {
            switch (c.Verb)
            {
                case TerminalVerb.List: return Now() with { Microphones = [.. recorder.Microphones().Select(m => m.Name)] };
                case TerminalVerb.Start or TerminalVerb.Record:
                    if (recorder.Status.State is not (RecorderState.Idle or RecorderState.Failed) || _starting is { IsCompleted: false }) return Now() with { Error = "Lectern is recording already." };
                    var source = c.Microphone is { } wanted ? TerminalCommand.Choose(recorder.Microphones(), wanted) : null;
                    _stopping = null;
                    _starting = recorder.StartAsync(c.Name is { } name && !isClass(name) ? new(null, source) { Title = name } : new(c.Name, source));
                    return new("Starting");
                case TerminalVerb.Stop:
                    if (recorder.Status.State != RecorderState.Recording) return Now() with { Error = "Nothing is being recorded." };
                    _stopping = recorder.StopAsync();
                    return new("Saving");
                default: return Now();
            }
        }
    }

    TerminalReply Now()
    {
        var s = recorder.Status;
        var state = _stopping is { IsCompleted: false } ? RecorderState.Saving : _starting is { IsCompleted: false } ? RecorderState.Starting : s.State;
        return new(state.ToString(), s.Title, s.Elapsed.TotalSeconds, s.Warning,
            Saved: _stopping is { IsCompletedSuccessfully: true, Result: { } file } && state is RecorderState.Idle ? Path.GetFileName(file) : null);
    }
}
