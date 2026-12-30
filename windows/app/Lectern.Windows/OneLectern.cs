using System.Diagnostics;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using Lectern.Core;

namespace Lectern.Windows;

/// <summary>
/// One Lectern at a time for each support folder. The first one listens; a second one asks it to show its window, and
/// `--quit` asks it to end. A second Lectern would take the recordings of the first for leftovers.
/// </summary>
public sealed class OneLectern : IDisposable
{
    static string Name(string support) =>
        "Lectern-" + Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(Environment.UserName + "|" + support.ToUpperInvariant())))[..16];

    readonly string _name;
    readonly Mutex _mutex;
    readonly CancellationTokenSource _stop = new();

    OneLectern(string name, Mutex mutex) => (_name, _mutex) = (name, mutex);

    /// <summary>Null when another one runs.</summary>
    public static OneLectern? Take(string support)
    {
        var name = Name(support);
        var mutex = new Mutex(false, @"Local\" + name, out _);
        try { if (mutex.WaitOne(0)) return new(name, mutex); }
        catch (AbandonedMutexException) { return new(name, mutex); }   // the last one crashed
        mutex.Dispose();
        return null;
    }

    /// <summary>`answer` gets "show", "quit" or "quit save" and returns the reply, from a thread of its own.</summary>
    public void Listen(Func<string, string> answer) => new Thread(() =>
    {
        while (!_stop.IsCancellationRequested)
        {
            try
            {
                using var pipe = new NamedPipeServerStream(_name, PipeDirection.InOut, NamedPipeServerStream.MaxAllowedServerInstances,
                    PipeTransmissionMode.Byte, PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
                pipe.WaitForConnectionAsync(_stop.Token).GetAwaiter().GetResult();
                using var limit = new CancellationTokenSource(5000);
                using var reader = new StreamReader(pipe, leaveOpen: true);
                using var writer = new StreamWriter(pipe, leaveOpen: true) { AutoFlush = true };
                if (reader.ReadLineAsync(limit.Token).AsTask().GetAwaiter().GetResult() is { } asked) writer.WriteLine(answer(asked));
            }
            catch (OperationCanceledException) { }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or ObjectDisposedException) { Log.Write($"listen: {e.Message}"); Thread.Sleep(200); }
        }
    }) { IsBackground = true, Name = "Lectern listener" }.Start();

    [DllImport("user32.dll")] static extern bool AllowSetForegroundWindow(int process);

    /// <summary>Null when no Lectern answers.</summary>
    public static string? Ask(string support, string what, int milliseconds = 5000)
    {
        try
        {
            AllowSetForegroundWindow(-1);   // else its window comes up behind the others
            using var pipe = new NamedPipeClientStream(".", Name(support), PipeDirection.InOut, PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
            pipe.Connect(milliseconds);
            using var limit = new CancellationTokenSource(milliseconds);
            using var writer = new StreamWriter(pipe, leaveOpen: true) { AutoFlush = true };
            using var reader = new StreamReader(pipe, leaveOpen: true);
            writer.WriteLine(what);
            return reader.ReadLineAsync(limit.Token).AsTask().GetAwaiter().GetResult();
        }
        catch (Exception e) when (e is IOException or TimeoutException or OperationCanceledException or UnauthorizedAccessException) { return null; }
    }

    // MARK: --quit

    /// <summary>The agents of Task Scheduler listen for nothing. They wait for this event beside their work.</summary>
    static EventWaitHandle AgentsStop(string support) => new(false, EventResetMode.ManualReset, @"Local\" + Name(support) + "-agents");

    /// <summary>Calls `stop` once when somebody runs `Lectern.exe --quit`.</summary>
    public static IDisposable WhenAgentsStop(string support, Action stop)
    {
        var told = AgentsStop(support);
        var wait = ThreadPool.RegisterWaitForSingleObject(told, (_, _) => stop(), null, Timeout.Infinite, executeOnlyOnce: true);
        return new Waiting(told, wait);
    }

    sealed class Waiting(EventWaitHandle told, RegisteredWaitHandle wait) : IDisposable
    {
        public void Dispose() { wait.Unregister(null); told.Dispose(); }
    }

    /// <summary>
    /// 0: nothing of Lectern runs any more. 3: a recording is running, and nothing was changed. 4: the same, for
    /// something typed that is not saved. 1: it did not end in time.
    /// The engine ends with the Lectern that started it, so only Lecterns are counted.
    /// </summary>
    public static int Quit(string support, bool save, TimeSpan patience)
    {
        var clock = Stopwatch.StartNew();
        var asked = false;
        using var agents = AgentsStop(support);
        while (clock.Elapsed < patience)
        {
            if (!asked)
            {
                switch (Ask(support, save ? "quit save" : "quit", 1000))
                {
                    case "recording": return 3;
                    case "unsaved": return 4;
                    case "quitting": asked = true; break;
                }
            }
            // Not before the window's Lectern has answered: a recording that runs leaves everything as it is.
            using (var one = asked ? null : Take(support)) if (asked || one is not null) agents.Set();
            if (!Others()) return 0;
            Thread.Sleep(250);
        }
        return 1;
    }

    /// <summary>Another process of the same program, of this user.</summary>
    static bool Others()
    {
        using var me = Process.GetCurrentProcess();
        foreach (var other in Process.GetProcessesByName(me.ProcessName))
            using (other)
            {
                try { if (other.Id != me.Id && other.SessionId == me.SessionId && string.Equals(other.MainModule?.FileName, Environment.ProcessPath, StringComparison.OrdinalIgnoreCase)) return true; }
                catch (Exception e) when (e is InvalidOperationException or System.ComponentModel.Win32Exception) { }   // it just ended, or is somebody else's
            }
        return false;
    }

    public void Dispose()
    {
        _stop.Cancel();
        try { _mutex.ReleaseMutex(); } catch (ApplicationException) { }   // from another thread: it goes with the process
        _mutex.Dispose();
    }
}
