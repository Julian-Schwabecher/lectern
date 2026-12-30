using System.ComponentModel;
using System.Runtime.InteropServices;
using Lectern.Core;

namespace Lectern.Windows;

/// <summary>
/// A window that is never shown, on a thread of its own: Windows says there that the PC goes to sleep, that the user signs
/// out, and that the shortcut was pressed. The real window is not always there, and it can be busy.
/// </summary>
sealed class HiddenWindow : IPower, IDisposable
{
    const uint WM_DESTROY = 2, WM_CLOSE = 0x10, WM_QUERYENDSESSION = 0x11, WM_ENDSESSION = 0x16, WM_POWERBROADCAST = 0x218, WM_HOTKEY = 0x312, WM_APP = 0x8000;
    const string ClassName = "LecternHidden";

    delegate nint WindowProc(nint window, uint message, nint w, nint l);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct WindowClass
    {
        public uint Size, Style;
        public nint Proc;
        public int ClassExtra, WindowExtra;
        public nint Instance, Icon, Cursor, Background;
        public string? Menu;
        public string Name;
        public nint SmallIcon;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct Message { public nint Window; public uint Id; public nint W, L; public uint Time; public int X, Y; public uint Private; }

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern ushort RegisterClassExW(in WindowClass c);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern nint CreateWindowExW(uint ex, string name, string title, uint style, int x, int y, int w, int h, nint parent, nint menu, nint instance, nint param);
    [DllImport("user32.dll")] static extern nint DefWindowProcW(nint window, uint message, nint w, nint l);
    [DllImport("user32.dll")] static extern int GetMessageW(out Message message, nint window, uint from, uint to);
    [DllImport("user32.dll")] static extern nint DispatchMessageW(in Message message);
    [DllImport("user32.dll")] static extern bool PostMessageW(nint window, uint message, nint w, nint l);
    [DllImport("user32.dll")] static extern nint SendMessageW(nint window, uint message, nint w, nint l);
    [DllImport("user32.dll")] static extern bool DestroyWindow(nint window);
    [DllImport("user32.dll")] static extern void PostQuitMessage(int code);
    [DllImport("user32.dll", SetLastError = true)] static extern bool RegisterHotKey(nint window, int id, uint modifiers, uint key);
    [DllImport("user32.dll")] static extern bool UnregisterHotKey(nint window, int id);
    [DllImport("user32.dll")] static extern nint RegisterSuspendResumeNotification(nint window, uint flags);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool ShutdownBlockReasonCreate(nint window, string reason);
    [DllImport("user32.dll")] static extern bool ShutdownBlockReasonDestroy(nint window);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern nint GetModuleHandleW(string? name);

    readonly WindowProc _proc;   // held here: Windows keeps only its address
    readonly Thread _thread;
    readonly string _name = $"{ClassName}{Guid.NewGuid():N}";
    nint _window;
    Shortcut? _wanted;

    public event Action<PowerChange>? Changed;
    public event Action? ShortcutPressed;

    public HiddenWindow()
    {
        _proc = Handle;
        var ready = new TaskCompletionSource();
        _thread = new Thread(() => Run(ready)) { IsBackground = true, Name = "Lectern hidden window" };
        _thread.SetApartmentState(ApartmentState.STA);
        _thread.Start();
        ready.Task.GetAwaiter().GetResult();
    }

    void Run(TaskCompletionSource ready)
    {
        try
        {
            var module = GetModuleHandleW(null);
            var c = new WindowClass { Size = (uint)Marshal.SizeOf<WindowClass>(), Proc = Marshal.GetFunctionPointerForDelegate(_proc), Instance = module, Name = _name };
            if (RegisterClassExW(c) == 0) throw new Win32Exception();
            // A real top-level window: one for messages only is told neither of sleep nor of a sign-out.
            _window = CreateWindowExW(0, _name, "Lectern", 0, 0, 0, 0, 0, 0, 0, module, 0);
            if (_window == 0) throw new Win32Exception();
            RegisterSuspendResumeNotification(_window, 0);   // also on PCs that never quite sleep
            ready.SetResult();
        }
        catch (Exception e) { ready.SetException(e); return; }
        while (GetMessageW(out var message, 0, 0, 0) > 0) DispatchMessageW(message);
    }

    nint Handle(nint window, uint message, nint w, nint l)
    {
        try
        {
            switch (message)
            {
                case WM_POWERBROADCAST:
                    if (w == 4) Changed?.Invoke(PowerChange.Sleep);
                    else if (w is 7 or 0x12) Changed?.Invoke(PowerChange.Wake);
                    return 1;
                case WM_QUERYENDSESSION: return 1;
                case WM_ENDSESSION when w != 0:
                    ShutdownBlockReasonCreate(window, "Lectern is saving the recording.");
                    try { Changed?.Invoke(PowerChange.SessionEnd); } finally { ShutdownBlockReasonDestroy(window); }
                    return 0;
                case WM_HOTKEY: ThreadPool.QueueUserWorkItem(_ => ShortcutPressed?.Invoke()); return 0;
                case WM_APP:
                    UnregisterHotKey(window, 1);
                    if (_wanted is not { } k) return 1;
                    return RegisterHotKey(window, 1, (k.Alt ? 1u : 0) | (k.Ctrl ? 2u : 0) | (k.Shift ? 4u : 0) | (k.Win ? 8u : 0) | 0x4000, (uint)k.Key) ? 1 : 0;
                case WM_CLOSE: DestroyWindow(window); return 0;
                case WM_DESTROY: PostQuitMessage(0); return 0;
            }
        }
        catch (Exception e) { Log.Write($"hidden window: {e}"); return 0; }   // an exception may not cross into Windows
        return DefWindowProcW(window, message, w, l);
    }

    /// <summary>False when another app holds it. Null takes it away.</summary>
    public bool SetShortcut(Shortcut? shortcut)
    {
        _wanted = shortcut;
        return SendMessageW(_window, WM_APP, 0, 0) != 0;
    }

    /// <summary>For the tests: what Windows would send.</summary>
    internal void Pretend(uint message, nint w) => SendMessageW(_window, message, w, 0);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct Reason { public uint Version, Flags; [MarshalAs(UnmanagedType.LPWStr)] public string Text; }
    [DllImport("kernel32.dll", SetLastError = true)] static extern nint PowerCreateRequest(in Reason reason);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool PowerSetRequest(nint request, int type);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(nint handle);

    sealed class Awake(nint request) : IDisposable
    {
        nint _request = request;
        public void Dispose() { if (Interlocked.Exchange(ref _request, 0) is var r && r is not (0 or -1)) CloseHandle(r); }
    }

    public IDisposable KeepAwake(string why)
    {
        var request = PowerCreateRequest(new Reason { Version = 0, Flags = 1, Text = why });
        if (request is not (0 or -1))
        {
            PowerSetRequest(request, 1);   // the system stays awake; the screen may go dark
            PowerSetRequest(request, 3);   // and this process goes on where Windows would pause it
        }
        return new Awake(request);
    }

    public void Dispose()
    {
        PostMessageW(_window, WM_CLOSE, 0, 0);
        _thread.Join(2000);
    }
}
