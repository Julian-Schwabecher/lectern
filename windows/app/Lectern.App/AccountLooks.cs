// The settings of this window that the optional account keeps the same on all computers of a person: the colours and icons of
// classes, and how a transcript is read. Names and values are the Mac's, see app/account_shelf.swift.
using System.Text.Json;
using System.Windows.Threading;
using Lectern.App.Parts;
using Lectern.Core;

namespace Lectern.App;

public sealed class AccountLooks(Dispatcher window, WindowState state) : IAccountLooks
{
    static readonly double[] Speeds = [0.75, 1, 1.25, 1.5, 1.75, 2];

    /// <summary>Not for ever: a window that is stuck must not hold up the account, and Lectern may be ending.</summary>
    public T Alone<T>(Func<T> work)
    {
        if (window.CheckAccess()) return work();
        T made = default!;
        // The first exception is the one that counts, not that of the dispatcher around it.
        System.Runtime.ExceptionServices.ExceptionDispatchInfo? failed = null;
        window.Invoke(() =>
        {
            try { made = work(); } catch (Exception e) { failed = System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(e); }
        }, DispatcherPriority.Normal, default, TimeSpan.FromSeconds(30));
        failed?.Throw();
        return made;
    }

    public Dictionary<string, string> Read()
    {
        var all = ClassMarks.Chosen(state.ClassColours, state.AutomaticColours, state.ClassIcons, [.. ClassColours.Palette.Select(p => p.Name)],
            symbol => ClassIcons.Groups.Any(g => g.Any(i => i.Symbol == symbol)));
        all["textSize"] = AccountShelf.Number(state.TextSize);
        all["contents"] = state.ContentsClosed ? "false" : "true";
        all["speed"] = AccountShelf.Number(state.Speed);
        return all;
    }

    public bool Apply(string name, string json)
    {
        using var read = JsonDocument.Parse(json);
        var value = read.RootElement;
        double? number = value.ValueKind == JsonValueKind.Number ? value.GetDouble() : null;
        if (name.StartsWith("colour:"))
        {
            var i = value.ValueKind == JsonValueKind.String ? Array.FindIndex(ClassColours.Palette, p => p.Name == value.GetString()) : -1;
            if (i < 0) return false;
            ClassColours.Set(name["colour:".Length..], i);
            return true;
        }
        if (name.StartsWith("icon:"))
        {
            var icon = value.ValueKind == JsonValueKind.String ? ClassIcons.Groups.SelectMany(g => g).FirstOrDefault(x => x.Symbol == value.GetString()) : null;
            if (icon is null && value.ValueKind != JsonValueKind.Null) return false;
            ClassIcons.Set(name["icon:".Length..], icon);
            return true;
        }
        switch (name)
        {
            // An open transcript takes these when it is opened the next time.
            case "textSize" when number is >= 12 and <= 28: state.TextSize = number.Value; break;
            case "contents" when value.ValueKind is JsonValueKind.True or JsonValueKind.False: state.ContentsClosed = value.ValueKind == JsonValueKind.False; break;
            case "speed" when number is { } speed && Speeds.Contains(speed): state.Speed = speed; break;
            default: return false;
        }
        state.Save();
        return true;
    }
}
