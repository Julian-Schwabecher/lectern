// The rule of the record reminder: a while into a class that nobody records, ask once whether to record it.
using System.Text.Json;

namespace Lectern.Core;

public sealed class RecordReminder
{
    public static readonly TimeSpan DefaultAfter = TimeSpan.FromMinutes(10);
    /// <summary>What Settings offers, in minutes.</summary>
    public static readonly int[] Delays = [0, 2, 5, 10, 15];
    /// <summary>How long after that it is still worth asking. The question is taken away then.</summary>
    public static readonly TimeSpan Stays = TimeSpan.FromMinutes(7);

    readonly Lock _gate = new();
    readonly string? _file;
    readonly Dictionary<string, DateTime> _asked;

    /// <summary>With a file, a class that was asked about stays asked after a restart.</summary>
    public RecordReminder(string? file = null)
    {
        _file = file;
        _asked = (file is null ? null : Files.ReadJson<Dictionary<string, DateTime>>(file)) ?? [];
    }

    /// <summary>The class to ask about now, or null. It is given once: the next call passes over it. `inUse`: somebody is at
    /// the PC. A question that nobody would see is kept for later.</summary>
    public ClassSlot? Due(DateTime now, IReadOnlyList<ClassSlot> slots, bool recording, bool inUse,
        Func<ClassSlot, bool>? recorded = null, TimeSpan? after = null)
    {
        if (recording || !inUse) return null;
        var delay = after ?? DefaultAfter;
        // `recorded` is asked outside the lock: it can tell the window that something changed.
        var open = slots.Where(s => now >= s.Start + delay && now <= s.Start + delay + Stays).Where(s => recorded?.Invoke(s) != true).ToList();
        lock (_gate)
        {
            var due = open.OrderBy(s => s.Start).FirstOrDefault(s => !_asked.ContainsKey(s.Key));
            if (due is null) return null;
            foreach (var old in _asked.Where(a => now - a.Value > TimeSpan.FromDays(3)).Select(a => a.Key).ToList()) _asked.Remove(old);
            _asked[due.Key] = now;
            if (_file is not null)
            {
                try { Files.WriteJson(_file, _asked); }
                catch (Exception e) when (Files.IsBusy(e) || e is JsonException) { Log.Write($"record-reminder: not remembered: {e.Message}"); }
            }
            return due;
        }
    }
}
