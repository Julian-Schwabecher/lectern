// The picture of a shortcut of Lectern, in the Start menu and on the taskbar. The file is loaded and saved again, so what
// else is in it stays, such as the id notifications are shown under.
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Text;

namespace Lectern.Windows;

public static class ShortcutIcon
{
    /// <summary>Gives the shortcut this icon, or with null the program's own. Only one that starts `exe`. True when it was written.
    /// On a thread in a single-threaded apartment.</summary>
    public static bool Point(string shortcut, string exe, string? icon)
    {
        if (!File.Exists(shortcut)) return false;
        var link = (IShellLinkW)new ShellLink();
        try
        {
            var file = (IPersistFile)link;
            file.Load(shortcut, 2);   // to read and write
            var text = new StringBuilder(1024);
            link.GetPath(text, text.Capacity, 0, 0);
            if (!Same(text.ToString(), exe)) return false;
            text.Clear();
            link.GetIconLocation(text, text.Capacity, out var index);
            var now = text.Length == 0 ? exe : text.ToString();
            var want = icon ?? exe;
            if (index == 0 && Same(now, want)) return false;
            link.SetIconLocation(want, 0);
            file.Save(shortcut, true);
            SHChangeNotify(0x2000, 0x0005, shortcut, 0);   // this file changed
            return true;
        }
        finally { Marshal.FinalReleaseComObject(link); }
    }

    /// <summary>Explorer keeps icons it has drawn. This makes it look again.</summary>
    public static void Refresh() => SHChangeNotify(0x08000000, 0, null, 0);

    private static bool Same(string a, string b) => string.Equals(a, b, StringComparison.OrdinalIgnoreCase);

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] private static extern void SHChangeNotify(int what, uint flags, string? item, nint other);

    [ComImport, Guid("00021401-0000-0000-C000-000000000046")] private class ShellLink;

    // The methods in the order Windows has them. The ones not used are only there to keep the places.
    [ComImport, Guid("000214F9-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellLinkW
    {
        void GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder file, int length, nint found, int flags);
        void GetIDList(out nint list);
        void SetIDList(nint list);
        void GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder text, int length);
        void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string text);
        void GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder folder, int length);
        void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string folder);
        void GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder arguments, int length);
        void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string arguments);
        void GetHotkey(out short key);
        void SetHotkey(short key);
        void GetShowCmd(out int show);
        void SetShowCmd(int show);
        void GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder file, int length, out int index);
        void SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string file, int index);
    }
}
