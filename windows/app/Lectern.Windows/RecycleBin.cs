using System.Runtime.InteropServices;
using Lectern.Core;

namespace Lectern.Windows;

/// <summary>Through IFileOperation, which refuses where there is no Recycle Bin, instead of deleting for good.</summary>
public sealed class RecycleBin : IRecycleBin
{
    [ComImport, Guid("3AD05575-8857-4850-9277-11B85BDB8E09")]
    class FileOperationClass;

    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE")]
    interface IShellItem;

    // Only the methods that are called have their real parameters; the others keep their place.
    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("947AAB5F-0A5C-4C13-B4D6-4BF7836FC9F8")]
    interface IFileOperation
    {
        void Advise(); void Unadvise();
        void SetOperationFlags(uint flags);
        void SetProgressMessage(); void SetProgressDialog(); void SetProperties(); void SetOwnerWindow();
        void ApplyPropertiesToItem(); void ApplyPropertiesToItems();
        void RenameItem(); void RenameItems(); void MoveItem(); void MoveItems(); void CopyItem(); void CopyItems();
        void DeleteItem(IShellItem item, IntPtr sink);
        void DeleteItems(); void NewItem();
        void PerformOperations();
        [return: MarshalAs(UnmanagedType.Bool)] bool GetAnyOperationsAborted();
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
    static extern void SHCreateItemFromParsingName(string path, IntPtr context, in Guid iid, out IShellItem item);

    public void Recycle(IReadOnlyList<string> files)
    {
        Exception? error = null;
        var thread = new Thread(() =>
        {
            try
            {
                var operation = (IFileOperation)new FileOperationClass();
                // No questions, and into the bin. Where a drive has none, Windows asks before it deletes for good (0x4000).
                operation.SetOperationFlags(0x0004 | 0x0010 | 0x0400 | 0x0200 | 0x0040 | 0x4000 | 0x00080000);
                foreach (var file in files.Where(Path.Exists))   // a folder goes with all that is in it
                {
                    SHCreateItemFromParsingName(Path.GetFullPath(file), 0, typeof(IShellItem).GUID, out var item);
                    operation.DeleteItem(item, 0);
                }
                operation.PerformOperations();
                if (operation.GetAnyOperationsAborted()) throw new IOException("Windows did not move the lecture to the Recycle Bin.");
            }
            catch (Exception e) { error = e; }
        }) { IsBackground = true };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        thread.Join();
        if (error is not null) throw new IOException($"Could not move the lecture to the Recycle Bin: {error.Message}", error);
    }
}
