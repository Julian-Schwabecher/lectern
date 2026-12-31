using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;
using Lectern.Core;

namespace Lectern.Windows;

/// <summary>Keys as Windows keeps secrets (DPAPI): only this user of this PC reads them back. The same form as
/// osdep.protect in the engine, which reads what is written here.</summary>
public sealed class WindowsKeys : IKeyProtection
{
    const string Mark = "dpapi:";
    const int NoUi = 1;   // CRYPTPROTECT_UI_FORBIDDEN

    [StructLayout(LayoutKind.Sequential)] struct Blob { public int Size; public nint Data; }

    [DllImport("crypt32.dll", SetLastError = true)]
    static extern bool CryptProtectData(in Blob data, nint description, nint entropy, nint reserved, nint prompt, int flags, out Blob result);
    [DllImport("crypt32.dll", SetLastError = true)]
    static extern bool CryptUnprotectData(in Blob data, nint description, nint entropy, nint reserved, nint prompt, int flags, out Blob result);

    public string Protect(string key) =>
        Mark + Convert.ToBase64String(Turn(Encoding.UTF8.GetBytes(key), protect: true));

    public string? Unprotect(string text)
    {
        if (!text.StartsWith(Mark, StringComparison.Ordinal)) return text;
        try { return Encoding.UTF8.GetString(Turn(Convert.FromBase64String(text[Mark.Length..]), protect: false)); }
        catch (Exception e) when (e is FormatException or Win32Exception) { return null; }
    }

    static byte[] Turn(byte[] data, bool protect)
    {
        var pinned = GCHandle.Alloc(data, GCHandleType.Pinned);
        try
        {
            var given = new Blob { Size = data.Length, Data = pinned.AddrOfPinnedObject() };
            Blob made;
            var done = protect ? CryptProtectData(given, 0, 0, 0, 0, NoUi, out made) : CryptUnprotectData(given, 0, 0, 0, 0, NoUi, out made);
            if (!done) throw new Win32Exception(Marshal.GetLastPInvokeError());
            try
            {
                var result = new byte[made.Size];
                Marshal.Copy(made.Data, result, 0, made.Size);
                return result;
            }
            finally { Marshal.FreeHGlobal(made.Data); }   // LocalFree
        }
        finally { pinned.Free(); }
    }
}
