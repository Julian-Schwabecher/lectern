// `record-meeting`: records from a terminal. Lectern.exe is a window program, so it has no console of its own and a terminal
// doesn't wait for it. record-meeting.cmd beside it does wait, and this takes that terminal's console for its words.
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using Lectern.Core;
using Lectern.Windows;

namespace Lectern.App;

static class Terminal
{
    [DllImport("kernel32.dll")] private static extern bool AttachConsole(int process);
    [DllImport("kernel32.dll")] private static extern nint GetStdHandle(int which);

    private static readonly string support = PathsOf.Support();

    public static int Run(string[] args)
    {
        // Not when its output goes into a file or another program: that way is open already.
        if (GetStdHandle(-11) is 0 or -1) AttachConsole(-1);
        try
        {
            var command = TerminalCommand.Parse(args);
            switch (command.Verb)
            {
                case TerminalVerb.Help: Console.WriteLine(TerminalCommand.Help); return 0;
                case TerminalVerb.List: return List();
                case TerminalVerb.Status:
                    var now = Ask(command);
                    Console.WriteLine(now is null ? "Lectern is not running." : now.State is "Recording" ? $"Recording {Name(now)}, {Format.Time(now.Seconds)}." : now.State is "Saving" ? "Saving a recording." : "Nothing is being recorded.");
                    if (now is { State: "Recording", Warning: { } careful }) Console.WriteLine(careful);
                    return 0;
                case TerminalVerb.Stop: return Stop();
                default: return Record(command);
            }
        }
        catch (ArgumentException e) { return Fail(e.Message); }
        catch (IOException e) { return Fail(e.Message); }
    }

    private static int Fail(string why) { Console.Error.WriteLine(why); return 1; }
    private static string Name(TerminalReply now) => string.IsNullOrEmpty(now.Title) || now.Title == "Recording" ? "a new lecture" : $"“{now.Title}”";

    private static TerminalReply? Ask(TerminalCommand what, int milliseconds = 5000) =>
        OneLectern.Ask(support, "terminal " + TerminalHost.Write(what), milliseconds) is { } line
            ? TerminalHost.Read<TerminalReply>(line) ?? throw new IOException("The Lectern that is running is another version. Quit it and try again.") : null;

    private static int List()
    {
        var names = Ask(new(TerminalVerb.List), 1500)?.Microphones
            ?? [.. Core.Microphone.Ranked(new WasapiDevices().Microphones(), null).Select(m => m.Name)];
        if (names.Count == 0) return Fail("No microphone found.");
        for (var i = 0; i < names.Count; i++) Console.WriteLine($"{i + 1,3}  {names[i]}");
        return 0;
    }

    private static int Record(TerminalCommand command)
    {
        if (Ask(new(TerminalVerb.Status), 1500) is null)
        {
            // Through Windows and not as a child, which would hold on to this terminal's output.
            Process.Start(new ProcessStartInfo(Environment.ProcessPath!, "--background") { UseShellExecute = true })?.Dispose();
            var waited = Stopwatch.StartNew();
            while (Ask(new(TerminalVerb.Status), 500) is null) if (waited.Elapsed > TimeSpan.FromSeconds(30)) return Fail("Lectern did not start.");
        }
        var now = Ask(command) ?? throw new IOException("Lectern did not answer.");
        while (now is { State: "Starting", Error: null }) { Thread.Sleep(200); now = Ask(new(TerminalVerb.Status)) ?? throw new IOException("Lectern has ended."); }
        if (now.Error is { } error) return Fail(error);
        if (now.State != "Recording") return Fail(now.Warning ?? "The recording did not start.");
        if (command.Verb == TerminalVerb.Start) { Console.WriteLine($"Recording {Name(now)}. record-meeting --stop saves it."); return 0; }

        Console.WriteLine($"Recording {Name(now)}. Press Ctrl+C or Enter to stop and save.");
        using var stop = new ManualResetEventSlim();
        Console.CancelKeyPress += (_, e) => { e.Cancel = true; stop.Set(); };
        // The terminal is being closed: Lectern saves by itself, it only has to be told.
        using var closed = PosixSignalRegistration.Create(PosixSignal.SIGHUP, _ => Ask(new(TerminalVerb.Stop)));
        var typed = !Console.IsInputRedirected;
        var shown = !Console.IsOutputRedirected;
        string? said = null;
        var misses = 0;
        while (!stop.IsSet)
        {
            stop.Wait(200);
            while (typed && Console.KeyAvailable) if (Console.ReadKey(intercept: true).Key == ConsoleKey.Enter) stop.Set();
            if (Ask(new(TerminalVerb.Status)) is not { } at) { if (++misses < 3) continue; return Fail("\nLectern has ended. What it recorded is saved when it starts again."); }
            misses = 0;
            if (at.State != "Recording")
            {
                // Somebody pressed Stop in the window, or the microphone went away.
                if (shown) Console.WriteLine();
                Console.WriteLine(at.Warning ?? "The recording was stopped in Lectern, and saved.");
                return 0;
            }
            if (at.Warning != said && (said = at.Warning) is not null) Console.WriteLine((shown ? "\r" : "") + said);
            if (shown) Console.Write($"\r{Format.Time(at.Seconds)}  ");
        }
        if (shown) Console.WriteLine();
        return Stop();
    }

    private static int Stop()
    {
        var now = Ask(new(TerminalVerb.Stop));
        if (now is null) return Fail("Lectern is not running, so nothing is being recorded.");
        if (now.Error is { } error) return Fail(error);
        // An hour of sound takes some seconds.
        while (now is { State: "Saving" }) { Thread.Sleep(300); now = Ask(new(TerminalVerb.Status)); }
        if (now?.Saved is not { } file) return Fail(now?.Warning ?? "The recording could not be saved yet. Lectern keeps it, and Today can try again.");
        Console.WriteLine($"Saved to Inbox: {file}");
        return 0;
    }
}
