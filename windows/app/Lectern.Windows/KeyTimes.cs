using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using Lectern.Core;

namespace Lectern.Windows;

/// <summary>
/// When keys go down or up, while a microphone records and only if Settings says so. Windows sends this window a message for
/// each. The key itself would have to be asked for with GetRawInputData, and Lectern never does.
/// </summary>
sealed class KeyTimes : IKeyTimes
{
    const uint WM_DESTROY = 2, WM_CLOSE = 0x10, WM_INPUT = 0xFF;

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

    [StructLayout(LayoutKind.Sequential)] struct Message { public nint Window; public uint Id; public nint W, L; public uint Time; public int X, Y; public uint Private; }
    [StructLayout(LayoutKind.Sequential)] struct RawDevice { public ushort Page, Usage; public uint Flags; public nint Window; }

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern ushort RegisterClassExW(in WindowClass c);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool UnregisterClassW(string name, nint instance);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern nint CreateWindowExW(uint ex, string name, string title, uint style, int x, int y, int w, int h, nint parent, nint menu, nint instance, nint param);
    [DllImport("user32.dll")] static extern nint DefWindowProcW(nint window, uint message, nint w, nint l);
    [DllImport("user32.dll")] static extern int GetMessageW(out Message message, nint window, uint from, uint to);
    [DllImport("user32.dll")] static extern nint DispatchMessageW(in Message message);
    [DllImport("user32.dll")] static extern bool PostMessageW(nint window, uint message, nint w, nint l);
    [DllImport("user32.dll")] static extern bool DestroyWindow(nint window);
    [DllImport("user32.dll")] static extern void PostQuitMessage(int code);
    [DllImport("user32.dll", SetLastError = true)] static extern bool RegisterRawInputDevices(in RawDevice device, uint count, uint size);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern nint GetModuleHandleW(string? name);

    readonly List<double> _times = [];
    WindowProc? _proc;   // held here: Windows keeps only its address
    Thread? _thread;
    nint _window;

    public void Start()
    {
        var ready = new TaskCompletionSource();
        _thread = new Thread(() => Run(ready)) { IsBackground = true, Name = "Lectern key times", Priority = ThreadPriority.AboveNormal };
        _thread.Start();
        ready.Task.GetAwaiter().GetResult();
    }

    void Run(TaskCompletionSource ready)
    {
        var module = GetModuleHandleW(null);
        var name = $"LecternKeys{Guid.NewGuid():N}";
        try
        {
            _proc = Handle;
            var c = new WindowClass { Size = (uint)Marshal.SizeOf<WindowClass>(), Proc = Marshal.GetFunctionPointerForDelegate(_proc), Instance = module, Name = name };
            if (RegisterClassExW(c) == 0) throw new Win32Exception();
            _window = CreateWindowExW(0, name, "", 0, 0, 0, 0, 0, -3, 0, module, 0);   // for messages only
            if (_window == 0) throw new Win32Exception();
            // Keyboards, also while another app is in front.
            if (!RegisterRawInputDevices(new RawDevice { Page = 1, Usage = 6, Flags = 0x100, Window = _window }, 1, (uint)Marshal.SizeOf<RawDevice>())) throw new Win32Exception();
        }
        catch (Exception e)
        {
            if (_window != 0) DestroyWindow(_window);
            ready.SetException(e);
            return;
        }
        ready.SetResult();
        while (GetMessageW(out var message, 0, 0, 0) > 0) DispatchMessageW(message);
        UnregisterClassW(name, module);
    }

    nint Handle(nint window, uint message, nint w, nint l)
    {
        switch (message)
        {
            case WM_INPUT: _times.Add((double)Stopwatch.GetTimestamp() / Stopwatch.Frequency); break;   // Windows tidies up below
            case WM_CLOSE:
                RegisterRawInputDevices(new RawDevice { Page = 1, Usage = 6, Flags = 1 }, 1, (uint)Marshal.SizeOf<RawDevice>());   // no more
                DestroyWindow(window);
                return 0;
            case WM_DESTROY: PostQuitMessage(0); return 0;
        }
        return DefWindowProcW(window, message, w, l);
    }

    public IReadOnlyList<double> Stop()
    {
        if (_thread is not { } thread) return [];
        _thread = null;
        PostMessageW(_window, WM_CLOSE, 0, 0);
        return thread.Join(2000) ? [.. _times] : [];
    }
}
