using System.Runtime.InteropServices;
using Lectern.Core;

namespace Lectern.Windows;

/// <summary>Through IFileOperation, which refuses where there is no Recycle Bin, instead of deleting for good.</summary>
public sealed class RecycleBin : IRecycleBin, IQuietBin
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
        void DeleteItem(IShellItem item, [MarshalAs(UnmanagedType.Interface)] IProgressSink? sink);
        void DeleteItems(); void NewItem();
        void PerformOperations();
        [return: MarshalAs(UnmanagedType.Bool)] bool GetAnyOperationsAborted();
    }

    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("04B0F1A7-9490-44BC-96E1-4296A31252E2")]
    interface IProgressSink
    {
        [PreserveSig] int StartOperations();
        [PreserveSig] int FinishOperations(int result);
        [PreserveSig] int PreRenameItem(uint flags, IntPtr item, IntPtr name);
        [PreserveSig] int PostRenameItem(uint flags, IntPtr item, IntPtr name, int result, IntPtr made);
        [PreserveSig] int PreMoveItem(uint flags, IntPtr item, IntPtr to, IntPtr name);
        [PreserveSig] int PostMoveItem(uint flags, IntPtr item, IntPtr to, IntPtr name, int result, IntPtr made);
        [PreserveSig] int PreCopyItem(uint flags, IntPtr item, IntPtr to, IntPtr name);
        [PreserveSig] int PostCopyItem(uint flags, IntPtr item, IntPtr to, IntPtr name, int result, IntPtr made);
        [PreserveSig] int PreDeleteItem(uint flags, IntPtr item);
        [PreserveSig] int PostDeleteItem(uint flags, IntPtr item, int result, IntPtr made);
        [PreserveSig] int PreNewItem(uint flags, IntPtr to, IntPtr name);
        [PreserveSig] int PostNewItem(uint flags, IntPtr to, IntPtr name, IntPtr template, uint attributes, int result, IntPtr made);
        [PreserveSig] int UpdateProgress(uint total, uint done);
        [PreserveSig] int ResetTimer();
        [PreserveSig] int PauseTimer();
        [PreserveSig] int ResumeTimer();
    }

    /// <summary>Windows says before each deletion whether it is one into the Recycle Bin. Any other is refused.</summary>
    [ComVisible(true), ClassInterface(ClassInterfaceType.None)]
    sealed class OnlyIntoTheBin : IProgressSink
    {
        public int PreDeleteItem(uint flags, IntPtr item) => (flags & 0x80) != 0 ? 0 : unchecked((int)0x80004004);   // TSF_DELETE_RECYCLE_IF_POSSIBLE, E_ABORT
        public int StartOperations() => 0;
        public int FinishOperations(int result) => 0;
        public int PreRenameItem(uint flags, IntPtr item, IntPtr name) => 0;
        public int PostRenameItem(uint flags, IntPtr item, IntPtr name, int result, IntPtr made) => 0;
        public int PreMoveItem(uint flags, IntPtr item, IntPtr to, IntPtr name) => 0;
        public int PostMoveItem(uint flags, IntPtr item, IntPtr to, IntPtr name, int result, IntPtr made) => 0;
        public int PreCopyItem(uint flags, IntPtr item, IntPtr to, IntPtr name) => 0;
        public int PostCopyItem(uint flags, IntPtr item, IntPtr to, IntPtr name, int result, IntPtr made) => 0;
        public int PostDeleteItem(uint flags, IntPtr item, int result, IntPtr made) => 0;
        public int PreNewItem(uint flags, IntPtr to, IntPtr name) => 0;
        public int PostNewItem(uint flags, IntPtr to, IntPtr name, IntPtr template, uint attributes, int result, IntPtr made) => 0;
        public int UpdateProgress(uint total, uint done) => 0;
        public int ResetTimer() => 0;
        public int PauseTimer() => 0;
        public int ResumeTimer() => 0;
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
    static extern void SHCreateItemFromParsingName(string path, IntPtr context, in Guid iid, out IShellItem item);

    public void Recycle(IReadOnlyList<string> files) => Recycle(files, quietly: false);

    public void RecycleQuietly(string path)
    {
        Recycle([path], quietly: true);
        if (Path.Exists(path)) throw new IOException("Windows did not move it to the Recycle Bin.");
    }

    static void Recycle(IReadOnlyList<string> files, bool quietly)
    {
        Exception? error = null;
        var thread = new Thread(() =>
        {
            try
            {
                var operation = (IFileOperation)new FileOperationClass();
                // No questions, and into the bin. Where a drive has none, Windows asks before it deletes for good (0x4000).
                // Quietly it asks nothing at all, and OnlyIntoTheBin says no.
                operation.SetOperationFlags(0x0004 | 0x0010 | 0x0400 | 0x0200 | 0x0040 | (quietly ? 0u : 0x4000) | 0x00080000);
                foreach (var file in files.Where(Path.Exists))   // a folder goes with all that is in it
                {
                    SHCreateItemFromParsingName(Path.GetFullPath(file), 0, typeof(IShellItem).GUID, out var item);
                    operation.DeleteItem(item, quietly ? new OnlyIntoTheBin() : null);
                }
                operation.PerformOperations();
                if (operation.GetAnyOperationsAborted()) throw new IOException("Windows did not move it to the Recycle Bin.");
            }
            catch (Exception e) { error = e; }
        }) { IsBackground = true };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        thread.Join();
        if (error is not null) throw new IOException($"Could not move it to the Recycle Bin: {error.Message}", error);
    }
}
