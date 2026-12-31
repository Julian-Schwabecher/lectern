// The parts of Windows' Core Audio that a recording needs, as the SDK's mmdeviceapi.h, audioclient.h and audiopolicy.h have them.
// The order of the methods is the contract; the ones Lectern does not call only keep their place.
using System.Runtime.InteropServices;

namespace Lectern.Windows;

[ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
class MMDeviceEnumeratorClass;

[ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("A95664D2-9614-4F35-A746-DE8DB63617E6")]
interface IMMDeviceEnumerator
{
    [PreserveSig] int EnumAudioEndpoints(int flow, int states, out IMMDeviceCollection devices);
    [PreserveSig] int GetDefaultAudioEndpoint(int flow, int role, out IMMDevice device);
    [PreserveSig] int GetDevice([MarshalAs(UnmanagedType.LPWStr)] string id, out IMMDevice device);
}

[ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E")]
interface IMMDeviceCollection
{
    [PreserveSig] int GetCount(out int count);
    [PreserveSig] int Item(int index, out IMMDevice device);
}

[ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("D666063F-1587-4E43-81F1-B948E807363F")]
interface IMMDevice
{
    [PreserveSig] int Activate(in Guid iid, int context, IntPtr parameters, [MarshalAs(UnmanagedType.IUnknown)] out object made);
    [PreserveSig] int OpenPropertyStore(int access, out IPropertyStore properties);
    [PreserveSig] int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
    [PreserveSig] int GetState(out int state);
}

[StructLayout(LayoutKind.Sequential, Pack = 4)]
struct PropertyKey(string format, int id)
{
    public Guid Format = new(format);
    public int Id = id;
}

/// <summary>PROPVARIANT, 24 bytes on x64.</summary>
[StructLayout(LayoutKind.Explicit, Size = 24)]
struct PropVariant
{
    [FieldOffset(0)] public ushort Type;
    [FieldOffset(8)] public uint Number;
    [FieldOffset(8)] public IntPtr Pointer;
    [FieldOffset(16)] public IntPtr BlobData;
}

[ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99")]
interface IPropertyStore
{
    [PreserveSig] int GetCount(out int count);
    [PreserveSig] int GetAt(int index, out PropertyKey key);
    [PreserveSig] int GetValue(in PropertyKey key, out PropVariant value);
}

[StructLayout(LayoutKind.Sequential, Pack = 2)]
struct WaveFormat
{
    public ushort Tag, Channels;
    public uint Rate, BytesPerSecond;
    public ushort BlockAlign, Bits, Extra;

    public static WaveFormat Pcm16(int channels, int rate) => new()
    {
        Tag = 1, Channels = (ushort)channels, Rate = (uint)rate, BytesPerSecond = (uint)(rate * channels * 2), BlockAlign = (ushort)(channels * 2), Bits = 16,
    };
}

[ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("1CB9AD4C-DBFA-4C32-B178-C2F568A703B2")]
interface IAudioClient
{
    [PreserveSig] int Initialize(int shareMode, uint flags, long bufferDuration, long period, in WaveFormat format, IntPtr session);
    [PreserveSig] int GetBufferSize(out uint frames);
    [PreserveSig] int GetStreamLatency(out long latency);
    [PreserveSig] int GetCurrentPadding(out uint frames);
    [PreserveSig] int IsFormatSupported(int shareMode, in WaveFormat format, out IntPtr closest);
    [PreserveSig] int GetMixFormat(out IntPtr format);
    [PreserveSig] int GetDevicePeriod(out long period, out long least);
    [PreserveSig] int Start();
    [PreserveSig] int Stop();
    [PreserveSig] int Reset();
    [PreserveSig] int SetEventHandle(IntPtr handle);
    [PreserveSig] int GetService(in Guid iid, [MarshalAs(UnmanagedType.IUnknown)] out object service);
}

[ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("C8ADBD64-E71E-48A0-A4DE-185C395CD317")]
interface IAudioCaptureClient
{
    [PreserveSig] int GetBuffer(out IntPtr data, out uint frames, out uint flags, out ulong devicePosition, out ulong time);
    [PreserveSig] int ReleaseBuffer(uint frames);
    [PreserveSig] int GetNextPacketSize(out uint frames);
}

[ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("5CDF2C82-841E-4546-9722-0CF74078229A")]
interface IAudioEndpointVolume
{
    [PreserveSig] int RegisterControlChangeNotify(IntPtr notify);
    [PreserveSig] int UnregisterControlChangeNotify(IntPtr notify);
    [PreserveSig] int GetChannelCount(out uint channels);
    [PreserveSig] int SetMasterVolumeLevel(float decibels, IntPtr context);
    [PreserveSig] int SetMasterVolumeLevelScalar(float level, IntPtr context);
    [PreserveSig] int GetMasterVolumeLevel(out float decibels);
    [PreserveSig] int GetMasterVolumeLevelScalar(out float level);
}

[ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F")]
interface IAudioSessionManager2
{
    [PreserveSig] int GetAudioSessionControl(IntPtr session, int flags, out IntPtr control);
    [PreserveSig] int GetSimpleAudioVolume(IntPtr session, int flags, out IntPtr volume);
    [PreserveSig] int GetSessionEnumerator(out IAudioSessionEnumerator sessions);
}

[ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("E2F5BB11-0570-40CA-ACDD-3AA01277DEE8")]
interface IAudioSessionEnumerator
{
    [PreserveSig] int GetCount(out int count);
    [PreserveSig] int GetSession(int index, [MarshalAs(UnmanagedType.IUnknown)] out object session);
}

[ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("BFB7FF88-7239-4FC9-8FA2-07C950BE9C6D")]
interface IAudioSessionControl2
{
    [PreserveSig] int GetState(out int state);
    [PreserveSig] int GetDisplayName(out IntPtr name);
    [PreserveSig] int SetDisplayName(IntPtr name, IntPtr context);
    [PreserveSig] int GetIconPath(out IntPtr path);
    [PreserveSig] int SetIconPath(IntPtr path, IntPtr context);
    [PreserveSig] int GetGroupingParam(out Guid group);
    [PreserveSig] int SetGroupingParam(in Guid group, IntPtr context);
    [PreserveSig] int RegisterAudioSessionNotification(IntPtr events);
    [PreserveSig] int UnregisterAudioSessionNotification(IntPtr events);
    [PreserveSig] int GetSessionIdentifier(out IntPtr id);
    [PreserveSig] int GetSessionInstanceIdentifier(out IntPtr id);
    [PreserveSig] int GetProcessId(out uint pid);
    [PreserveSig] int IsSystemSoundsSession();
}

[ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("72A22D78-CDE4-431D-B8CC-843A71199B6D")]
interface IActivateAudioInterfaceAsyncOperation
{
    [PreserveSig] int GetActivateResult(out int result, [MarshalAs(UnmanagedType.IUnknown)] out object? made);
}

[ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("41D949AB-9862-444A-80F6-C261334DA5EB")]
interface IActivateAudioInterfaceCompletionHandler
{
    void ActivateCompleted(IActivateAudioInterfaceAsyncOperation operation);
}

/// <summary>Says that any thread may call the handler. Without it the activation is refused.</summary>
[ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("94EA2B94-E9CC-49E0-C0FF-EE64CA8F5B90")]
interface IAgileObject;

/// <summary>AUDIOCLIENT_ACTIVATION_PARAMS for the sound of one process and its children.</summary>
[StructLayout(LayoutKind.Sequential)]
struct ProcessLoopbackParams
{
    public int ActivationType;   // 1: process loopback
    public uint Process;
    public int Mode;             // 0: with its children
}

static class CoreAudio
{
    public const int Capture = 1, Render = 0, Active = 1, ClsCtxAll = 23;
    public const uint Loopback = 0x20000, EventCallback = 0x40000, AutoConvert = 0x80000000, GoodQuality = 0x08000000;
    public const int AccessDenied = unchecked((int)0x80070005), DeviceGone = unchecked((int)0x88890004);

    public static readonly PropertyKey FriendlyName = new("A45C254E-DF1C-4EFD-8020-67D146A850E0", 14);
    public static readonly PropertyKey Bus = new("A45C254E-DF1C-4EFD-8020-67D146A850E0", 24);
    public static readonly PropertyKey FormFactor = new("1DA5D803-D492-4EDD-8C23-E0C0FFEE7F0E", 0);

    [DllImport("mmdevapi.dll", ExactSpelling = true)]
    public static extern int ActivateAudioInterfaceAsync([MarshalAs(UnmanagedType.LPWStr)] string device, in Guid iid, in PropVariant parameters,
        IActivateAudioInterfaceCompletionHandler done, out IActivateAudioInterfaceAsyncOperation operation);

    [DllImport("ole32.dll")] static extern int PropVariantClear(ref PropVariant value);
    [DllImport("avrt.dll", CharSet = CharSet.Unicode, EntryPoint = "AvSetMmThreadCharacteristicsW")] public static extern IntPtr JoinAudioThreads(string task, ref uint index);
    [DllImport("avrt.dll", EntryPoint = "AvRevertMmThreadCharacteristics")] public static extern bool LeaveAudioThreads(IntPtr handle);

    public static void Check(int hr) { if (hr < 0) Marshal.ThrowExceptionForHR(hr, new IntPtr(-1)); }

    public static IMMDeviceEnumerator Enumerator() => (IMMDeviceEnumerator)new MMDeviceEnumeratorClass();

    public static IEnumerable<IMMDevice> Devices(int flow)
    {
        var all = Enumerator();
        if (all.EnumAudioEndpoints(flow, Active, out var found) < 0 || found.GetCount(out var count) < 0) yield break;
        for (var i = 0; i < count; i++) if (found.Item(i, out var device) >= 0) yield return device;
    }

    public static string Text(IPropertyStore store, PropertyKey key)
    {
        if (store.GetValue(key, out var value) < 0) return "";
        try { return value.Type == 31 && value.Pointer != 0 ? Marshal.PtrToStringUni(value.Pointer) ?? "" : ""; }
        finally { _ = PropVariantClear(ref value); }
    }

    public static uint? Number(IPropertyStore store, PropertyKey key)
    {
        if (store.GetValue(key, out var value) < 0) return null;
        try { return value.Type == 19 ? value.Number : null; }
        finally { _ = PropVariantClear(ref value); }
    }
}
