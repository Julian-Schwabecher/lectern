namespace Lectern.Core;

/// <summary>A global shortcut as Settings keeps it: "Ctrl+Alt+R". Key is Windows' virtual key.</summary>
public sealed record Shortcut(bool Ctrl, bool Alt, bool Shift, bool Win, int Key, string KeyName)
{
    static readonly Dictionary<string, int> Named = new(StringComparer.OrdinalIgnoreCase)
    {
        ["Space"] = 0x20, ["PageUp"] = 0x21, ["PageDown"] = 0x22, ["End"] = 0x23, ["Home"] = 0x24, ["Left"] = 0x25, ["Up"] = 0x26,
        ["Right"] = 0x27, ["Down"] = 0x28, ["Insert"] = 0x2D, ["Delete"] = 0x2E, ["Pause"] = 0x13,
    };

    /// <summary>Null when it is none, or has no Ctrl, Alt or Win: it would take a letter away from every other app.</summary>
    public static Shortcut? Parse(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return null;
        bool ctrl = false, alt = false, shift = false, win = false;
        (int Key, string Name)? key = null;
        foreach (var part in text.Split('+', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
        {
            switch (part.ToLowerInvariant())
            {
                case "ctrl" or "control": ctrl = true; continue;
                case "alt": alt = true; continue;
                case "shift": shift = true; continue;
                case "win" or "windows": win = true; continue;
            }
            if (key is not null) return null;
            if (part.Length == 1 && char.IsAsciiLetterOrDigit(part[0])) key = (char.ToUpperInvariant(part[0]), part.ToUpperInvariant());
            else if (part[0] is 'F' or 'f' && int.TryParse(part[1..], out var f) && f is >= 1 and <= 24) key = (0x6F + f, $"F{f}");
            else if (Named.TryGetValue(part, out var code)) key = (code, Named.Keys.First(k => k.Equals(part, StringComparison.OrdinalIgnoreCase)));
            else return null;
        }
        return key is { } k && (ctrl || alt || win) ? new(ctrl, alt, shift, win, k.Key, k.Name) : null;
    }

    public override string ToString() => string.Concat(Ctrl ? "Ctrl+" : "", Alt ? "Alt+" : "", Shift ? "Shift+" : "", Win ? "Win+" : "", KeyName);
}
