using System.Runtime.InteropServices;
using Lectern.Core;
using Microsoft.Win32;

namespace Lectern.Windows;

/// <summary>What the models page says about this PC. Asked of Windows itself, without WMI.</summary>
public static class PcFacts
{
    [StructLayout(LayoutKind.Sequential)]
    struct Memory { public uint Length, Load; public ulong TotalPhys, AvailPhys, TotalPage, AvailPage, TotalVirtual, AvailVirtual, Extended; }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct Display
    {
        public uint Size;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Name;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Card;
        public uint Flags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Id;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Key;
    }

    [DllImport("kernel32.dll")] static extern bool GlobalMemoryStatusEx(ref Memory memory);
    [DllImport("kernel32.dll")] static extern bool GetLogicalProcessorInformationEx(int relation, nint buffer, ref uint length);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool EnumDisplayDevicesW(string? device, uint number, ref Display display, uint flags);

    public static ThisPc Read() => new(Processor(), Cores(), MemoryGb(), Card(), null);

    static string Processor()
    {
        using var key = Registry.LocalMachine.OpenSubKey(@"HARDWARE\DESCRIPTION\System\CentralProcessor\0");
        return (key?.GetValue("ProcessorNameString") as string)?.Trim() ?? "";
    }

    /// <summary>The cores, not the threads.</summary>
    static int Cores()
    {
        const int processorCore = 0;
        uint length = 0;
        GetLogicalProcessorInformationEx(processorCore, 0, ref length);
        var buffer = Marshal.AllocHGlobal((int)length);
        try
        {
            if (!GetLogicalProcessorInformationEx(processorCore, buffer, ref length)) return Environment.ProcessorCount;
            var (cores, at) = (0, 0);
            while (at < length)   // one entry for each core, and each says how long it is after its kind
            {
                cores++;
                var size = Marshal.ReadInt32(buffer, at + 4);
                if (size <= 0) break;
                at += size;
            }
            return cores > 0 ? cores : Environment.ProcessorCount;
        }
        finally { Marshal.FreeHGlobal(buffer); }
    }

    static double MemoryGb()
    {
        var memory = new Memory { Length = (uint)Marshal.SizeOf<Memory>() };
        return GlobalMemoryStatusEx(ref memory) ? Math.Round(memory.TotalPhys / (double)(1UL << 30), 1) : 0;
    }

    /// <summary>An NVIDIA card before the one that drives the screen: a laptop has both.</summary>
    static string? Card()
    {
        var cards = new List<(string Name, bool Primary)>();
        for (uint i = 0; ; i++)
        {
            var display = new Display { Size = (uint)Marshal.SizeOf<Display>() };
            if (!EnumDisplayDevicesW(null, i, ref display, 0)) break;
            if (display.Card.Length > 0) cards.Add((display.Card, (display.Flags & 4) != 0));
        }
        return cards.OrderByDescending(c => c.Name.Contains("NVIDIA", StringComparison.OrdinalIgnoreCase))
            .ThenByDescending(c => c.Primary).Select(c => c.Name).FirstOrDefault();
    }
}
