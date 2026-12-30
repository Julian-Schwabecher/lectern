// The field that takes a shortcut to record from anywhere: press it, then press the keys. Kept as "Ctrl+Alt+R".
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;

namespace Lectern.App.Pages;

internal sealed class ShortcutField : Button
{
    private string? value;
    public bool Listening { get; private set; }
    /// <summary>A new shortcut, or null: taken away.</summary>
    public event Action<string?>? Picked;
    /// <summary>Why the keys just pressed are no shortcut, or "" when that no longer counts.</summary>
    public event Action<string>? Hint;

    public ShortcutField()
    {
        SetResourceReference(StyleProperty, typeof(Button));   // a subclass doesn't get Windows' look by itself
        MinHeight = 32;
        MinWidth = 140;
        Click += (_, _) => Listen();
        LostKeyboardFocus += (_, _) => Stop();
        Unloaded += (_, _) => Stop();
        Show();
    }

    public string? Value
    {
        get => value;
        set { this.value = value; Show(); }
    }

    private void Show()
    {
        Content = Listening ? "Press the keys…" : value ?? "Set shortcut…";
        AutomationProperties.SetName(this, $"Shortcut to record from anywhere: {(Listening ? "press the keys" : value ?? "none")}");
    }

    private void Listen()
    {
        if (Listening) return;
        Listening = true;
        Show();
        Focus();
        // Before the window's own keys, or Ctrl+R would start a recording instead of being picked.
        InputManager.Current.PreProcessInput += Take;
    }

    private void Stop()
    {
        if (!Listening) return;
        InputManager.Current.PreProcessInput -= Take;
        Listening = false;
        Show();
        Hint?.Invoke("");
    }

    private void Take(object sender, PreProcessInputEventArgs e)
    {
        if (e.StagingItem.Input is not KeyEventArgs pressed || pressed.RoutedEvent != Keyboard.PreviewKeyDownEvent) return;
        if (!IsKeyboardFocused) { Stop(); return; }
        var key = pressed.Key switch { Key.System => pressed.SystemKey, Key.ImeProcessed => pressed.ImeProcessedKey, var k => k };
        var held = Keyboard.Modifiers;
        if (Keyboard.IsKeyDown(Key.LWin) || Keyboard.IsKeyDown(Key.RWin)) held |= ModifierKeys.Windows;
        // Tab moves on and Alt+F4 closes, as everywhere.
        if ((key == Key.Tab && held is ModifierKeys.None or ModifierKeys.Shift) || (key == Key.F4 && held == ModifierKeys.Alt)) { Stop(); return; }
        e.Cancel();
        if (key is Key.LeftCtrl or Key.RightCtrl or Key.LeftAlt or Key.RightAlt or Key.LeftShift or Key.RightShift or Key.LWin or Key.RWin) return;
        if (held == ModifierKeys.None && key == Key.Escape) { Stop(); return; }
        if (held == ModifierKeys.None && key is Key.Back or Key.Delete) { Stop(); Picked?.Invoke(null); return; }
        Offer(key, held);
    }

    internal void Offer(Key key, ModifierKeys held)
    {
        if (Read(key, held) is { } shortcut) { Stop(); Picked?.Invoke(shortcut); }
        else Hint?.Invoke(KeyName(key) is null ? "Use a letter, a number, F1 to F24, an arrow or Space." : "Add Ctrl, Alt or the Windows key to it.");
    }

    /// <summary>The keys as Settings keeps them, or null. Without Ctrl, Alt or Win a shortcut would take a key away
    /// from every other app.</summary>
    internal static string? Read(Key key, ModifierKeys held)
    {
        if ((held & (ModifierKeys.Control | ModifierKeys.Alt | ModifierKeys.Windows)) == 0 || KeyName(key) is not { } name) return null;
        return (held.HasFlag(ModifierKeys.Control) ? "Ctrl+" : "") + (held.HasFlag(ModifierKeys.Alt) ? "Alt+" : "")
            + (held.HasFlag(ModifierKeys.Shift) ? "Shift+" : "") + (held.HasFlag(ModifierKeys.Windows) ? "Win+" : "") + name;
    }

    private static string? KeyName(Key key) => key switch
    {
        >= Key.A and <= Key.Z => key.ToString(),
        >= Key.D0 and <= Key.D9 => ((char)('0' + (key - Key.D0))).ToString(),
        >= Key.F1 and <= Key.F24 => key.ToString(),
        Key.Space => "Space", Key.PageUp => "PageUp", Key.PageDown => "PageDown", Key.End => "End", Key.Home => "Home",
        Key.Left => "Left", Key.Up => "Up", Key.Right => "Right", Key.Down => "Down", Key.Insert => "Insert", Key.Delete => "Delete", Key.Pause => "Pause",
        _ => null,
    };
}
