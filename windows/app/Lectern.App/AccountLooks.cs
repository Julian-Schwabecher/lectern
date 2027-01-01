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
    // While several changes come together: each is saved at once, and the window is drawn again once, after the last.
    bool together, redraws;

    /// <summary>Not for ever: a window that is stuck must not hold up the account, and Lectern may be ending.</summary>
    public T Alone<T>(Func<T> work)
    {
        if (window.CheckAccess()) return Together(work);
        T made = default!;
        // The first exception is the one that counts, not that of the dispatcher around it.
        System.Runtime.ExceptionServices.ExceptionDispatchInfo? failed = null;
        window.Invoke(() =>
        {
            try { made = Together(work); } catch (Exception e) { failed = System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(e); }
        }, DispatcherPriority.Normal, default, TimeSpan.FromSeconds(30));
        failed?.Throw();
        return made;
    }

    T Together<T>(Func<T> work)
    {
        if (together) return work();
        together = true;
        try { return work(); }
        finally
        {
            var drawn = redraws;
            together = redraws = false;
            if (drawn) ClassColours.Repaint();
        }
    }

    /// <summary>A colour or an icon is in `state` now.</summary>
    bool Marked()
    {
        state.Save();
        if (together) redraws = true; else ClassColours.Repaint();
        return true;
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
            var cls = name["colour:".Length..];
            state.ClassColours[cls] = i;
            state.AutomaticColours.Remove(cls);
            return Marked();
        }
        if (name.StartsWith("icon:"))
        {
            var icon = value.ValueKind == JsonValueKind.String ? ClassIcons.Groups.SelectMany(g => g).FirstOrDefault(x => x.Symbol == value.GetString()) : null;
            if (icon is null && value.ValueKind != JsonValueKind.Null) return false;
            state.ClassIcons[name["icon:".Length..]] = icon?.Symbol ?? ClassMarks.NoIcon;
            return Marked();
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
