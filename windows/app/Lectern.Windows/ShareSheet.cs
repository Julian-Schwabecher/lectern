// Windows' own share sheet, for a window of an app without a package.
using Lectern.Core;
using Windows.ApplicationModel.DataTransfer;
using Windows.Foundation;
using Windows.Storage;

namespace Lectern.Windows;

public static class ShareSheet
{
    static DataTransferManager? _manager;
    static TypedEventHandler<DataTransferManager, DataRequestedEventArgs>? _waiting;

    /// <summary>Hands these files over. False when Windows can't. Call it on the thread of the window.</summary>
    public static bool Show(IntPtr window, IReadOnlyList<string> files, string title)
    {
        try
        {
            var there = files.Where(File.Exists).Select(Path.GetFullPath).ToList();
            if (there.Count == 0 || !DataTransferManager.IsSupported()) return false;
            Forget();   // one that was asked for and never used
            var manager = DataTransferManagerInterop.GetForWindow(window);
            TypedEventHandler<DataTransferManager, DataRequestedEventArgs> asked = async (_, e) =>
            {
                Forget();
                var deferral = e.Request.GetDeferral();
                try
                {
                    var items = new List<IStorageItem>();
                    foreach (var file in there) items.Add(await StorageFile.GetFileFromPathAsync(file));
                    e.Request.Data.Properties.Title = title;
                    e.Request.Data.SetStorageItems(items);
                }
                catch (Exception error)   // an async handler must not take the app with it
                {
                    Log.Write($"share: {error.Message}");
                    e.Request.FailWithDisplayText("Lectern could not read the files.");
                }
                finally { deferral.Complete(); }
            };
            manager.DataRequested += asked;
            (_manager, _waiting) = (manager, asked);
            DataTransferManagerInterop.ShowShareUIForWindow(window);
            return true;
        }
        catch (Exception e)
        {
            Log.Write($"share: Windows can't show the share sheet: {e.Message}");
            Forget();
            return false;
        }
    }

    static void Forget()
    {
        if (_manager is { } manager && _waiting is { } waiting) manager.DataRequested -= waiting;
        (_manager, _waiting) = (null, null);
    }
}
