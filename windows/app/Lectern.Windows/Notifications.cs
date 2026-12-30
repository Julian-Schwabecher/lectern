using System.Runtime.InteropServices;
using System.Security;
using global::Windows.Data.Xml.Dom;
using global::Windows.UI.Notifications;
using Lectern.Core;
using Microsoft.Win32;

namespace Lectern.Windows;

/// <summary>Windows' own notifications, with buttons. Lectern is in the tray when they are clicked, so no program has to be started.</summary>
sealed class Notifications(string name)
{
    readonly Dictionary<string, ToastNotification> _shown = [];

    /// <summary>An app that is not from the Store is known by this name, and Windows shows what stands there.</summary>
    void Register()
    {
        using var key = Registry.CurrentUser.CreateSubKey($@"Software\Classes\AppUserModelId\{name}");
        key.SetValue("DisplayName", "Lectern");
        if (Environment.ProcessPath is { } exe && Path.Combine(Path.GetDirectoryName(exe)!, "Lectern.png") is var icon && File.Exists(icon)) key.SetValue("IconUri", icon);
    }

    /// <summary>False when Windows shows none, for example because they are turned off for Lectern.</summary>
    public bool Show(string tag, string title, string text, TimeSpan stays, Action clicked, params (string Label, Action Do)[] buttons)
    {
        try
        {
            Register();
            static string Safe(string s) => SecurityElement.Escape(s)!;
            var xml = new XmlDocument();
            // "reminder" stays on the screen until it is answered. It makes no sound: a class is on.
            xml.LoadXml($"""<toast{(buttons.Length > 0 ? " scenario=\"reminder\"" : "")} launch="open"><visual><binding template="ToastGeneric"><text>{Safe(title)}</text><text>{Safe(text)}</text></binding></visual><audio silent="true"/><actions>{string.Concat(buttons.Select((b, i) => $"<action content=\"{Safe(b.Label)}\" arguments=\"{i}\"/>"))}</actions></toast>""");
            var toast = new ToastNotification(xml) { Tag = tag, ExpirationTime = DateTimeOffset.Now + stays };
            toast.Activated += (_, e) =>
            {
                Forget(tag);
                if (int.TryParse((e as ToastActivatedEventArgs)?.Arguments, out var i) && i < buttons.Length) buttons[i].Do();
                else clicked();
            };
            toast.Dismissed += (_, _) => Forget(tag);
            var notifier = ToastNotificationManager.CreateToastNotifier(name);
            Hide(tag);
            lock (_shown) _shown[tag] = toast;   // the clicks come only as long as somebody holds it
            notifier.Show(toast);
            return notifier.Setting == NotificationSetting.Enabled;
        }
        catch (Exception e) when (e is COMException or UnauthorizedAccessException or IOException)
        {
            Log.Write($"notification: {e.Message}");
            return false;
        }
    }

    void Forget(string tag) { lock (_shown) _shown.Remove(tag); }

    public void Hide(string tag)
    {
        ToastNotification? toast;
        lock (_shown) if (!_shown.Remove(tag, out toast)) return;
        try { ToastNotificationManager.CreateToastNotifier(name).Hide(toast); } catch (COMException) { }
    }
}
