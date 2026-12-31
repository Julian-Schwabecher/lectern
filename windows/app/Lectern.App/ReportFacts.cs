// What the form for a problem may be told about this PC. Not its name, and nothing about the person.
using System.Runtime.InteropServices;
using Lectern.Core;
using Microsoft.Win32;

namespace Lectern.App;

static class ReportFacts
{
    /// <summary>For pictures and tests.</summary>
    public static FeedbackFacts? Pretend { get; set; }

    [DllImport("kernel32.dll")] private static extern bool GetPhysicallyInstalledSystemMemory(out long kilobytes);

    public static string Version => typeof(ReportFacts).Assembly.GetName().Version?.ToString(3) ?? "";

    public static FeedbackFacts Facts()
    {
        if (Pretend is { } pretend) return pretend;
        const string windows = @"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion";
        var build = Environment.OSVersion.Version.Build;
        // Windows 11 still calls itself 10 there.
        var name = $"Windows {(build >= 22000 ? 11 : 10)} {Registry.GetValue(windows, "DisplayVersion", "")}".TrimEnd();
        var chip = (Registry.GetValue(@"HKEY_LOCAL_MACHINE\HARDWARE\DESCRIPTION\System\CentralProcessor\0", "ProcessorNameString", "") as string ?? "").Trim();
        var memory = GetPhysicallyInstalledSystemMemory(out var kb) ? $"{Math.Round(kb / 1048576.0)} GB" : "";
        return new(Version, $"{name} ({build}.{Registry.GetValue(windows, "UBR", 0)})", string.Join(", ", new[] { chip, memory }.Where(s => s != "")));
    }
}
