using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using Lectern.Core;

namespace Lectern.Windows;

/// <summary>Windows' own protection (DPAPI) with the key of the signed-in user: another account, or the file on another
/// PC, gets nothing out of it.</summary>
public sealed partial class UserSecrets : ISecretKeeper
{
    [StructLayout(LayoutKind.Sequential)]
    struct Blob { public int Size; public nint Data; }

    const int NoWindow = 1;   // CRYPTPROTECT_UI_FORBIDDEN

    [LibraryImport("crypt32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool CryptProtectData(in Blob plain, nint name, nint entropy, nint reserved, nint prompt, int flags, out Blob kept);

    [LibraryImport("crypt32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool CryptUnprotectData(in Blob kept, nint name, nint entropy, nint reserved, nint prompt, int flags, out Blob plain);

    [LibraryImport("kernel32.dll")]
    private static partial nint LocalFree(nint memory);

    public byte[] Protect(byte[] plain) => Run(plain, protect: true);
    public byte[] Unprotect(byte[] kept) => Run(kept, protect: false);

    static byte[] Run(byte[] from, bool protect)
    {
        var memory = GCHandle.Alloc(from, GCHandleType.Pinned);
        var made = default(Blob);
        try
        {
            var blob = new Blob { Size = from.Length, Data = memory.AddrOfPinnedObject() };
            if (!(protect ? CryptProtectData(blob, 0, 0, 0, 0, NoWindow, out made) : CryptUnprotectData(blob, 0, 0, 0, 0, NoWindow, out made)))
                throw new CryptographicException(new Win32Exception(Marshal.GetLastPInvokeError()).Message);
            var to = new byte[made.Size];
            Marshal.Copy(made.Data, to, 0, made.Size);
            return to;
        }
        finally
        {
            memory.Free();
            if (made.Data != 0)
            {
                Marshal.Copy(new byte[made.Size], 0, made.Data, made.Size);   // the plain text must not stay in memory that is given back
                LocalFree(made.Data);
            }
        }
    }
}
