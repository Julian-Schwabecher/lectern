using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Lectern.Windows;

static class PcInUse
{
    [StructLayout(LayoutKind.Sequential)] struct LastInput { public uint Size, Time; }
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LastInput info);
    [DllImport("user32.dll")] static extern nint OpenInputDesktop(uint flags, bool inherit, uint access);
    [DllImport("user32.dll")] static extern bool CloseDesktop(nint desktop);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "GetUserObjectInformationW")]
    static extern bool GetName(nint thing, int index, [Out] char[] name, int bytes, out int needed);

    /// <summary>Somebody typed or moved the mouse in the last two minutes, and the screen is not locked.</summary>
    public static bool Now()
    {
        var last = new LastInput { Size = 8 };
        if (!GetLastInputInfo(ref last) || unchecked((uint)Environment.TickCount - last.Time) > 120_000) return false;
        var desktop = OpenInputDesktop(0, false, 1);   // a locked screen is another desktop
        if (desktop == 0) return false;
        var name = new char[64];
        var known = GetName(desktop, 2, name, name.Length * 2, out _);
        CloseDesktop(desktop);
        return known && new string(name).TrimEnd('\0').Equals("Default", StringComparison.OrdinalIgnoreCase);
    }
}
