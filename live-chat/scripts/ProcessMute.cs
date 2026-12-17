// Mutes or unmutes every audio session that belongs to one process (the speech child process of Speak-InPill.ps1).
// Interop definitions are the same Core Audio contracts used by the read-aloud skill's AudioDucker.cs.
// Compiled in memory by Add-Type (Windows PowerShell 5.1 = C# 5): keep the syntax conservative. Never throws; returns the number of sessions changed or -1.
using System;
using System.Runtime.InteropServices;

public static class ProcessMute
{
    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    private class MMDeviceEnumeratorComObject { }

    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMMDeviceEnumerator
    {
        [PreserveSig] int EnumAudioEndpoints(int dataFlow, int stateMask, out IntPtr devices);
        [PreserveSig] int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice device);
    }

    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMMDevice
    {
        [PreserveSig] int Activate(ref Guid iid, int clsCtx, IntPtr activationParams, [MarshalAs(UnmanagedType.IUnknown)] out object iface);
    }

    [ComImport, Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAudioSessionManager2
    {
        [PreserveSig] int GetAudioSessionControl(IntPtr groupingParam, uint streamFlags, out IntPtr sessionControl);
        [PreserveSig] int GetSimpleAudioVolume(IntPtr groupingParam, uint streamFlags, out IntPtr audioVolume);
        [PreserveSig] int GetSessionEnumerator(out IAudioSessionEnumerator sessionEnum);
    }

    [ComImport, Guid("E2F5BB11-0570-40CA-ACDD-3AA01277DEE8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAudioSessionEnumerator
    {
        [PreserveSig] int GetCount(out int sessionCount);
        [PreserveSig] int GetSession(int sessionCount, out IAudioSessionControl2 session);
    }

    [ComImport, Guid("BFB7FF88-7239-4FC9-8FA2-07C950BE9C6D"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAudioSessionControl2
    {
        [PreserveSig] int GetState(out int state);
        [PreserveSig] int GetDisplayName([MarshalAs(UnmanagedType.LPWStr)] out string name);
        [PreserveSig] int SetDisplayName([MarshalAs(UnmanagedType.LPWStr)] string value, ref Guid eventContext);
        [PreserveSig] int GetIconPath([MarshalAs(UnmanagedType.LPWStr)] out string path);
        [PreserveSig] int SetIconPath([MarshalAs(UnmanagedType.LPWStr)] string value, ref Guid eventContext);
        [PreserveSig] int GetGroupingParam(out Guid groupingParam);
        [PreserveSig] int SetGroupingParam(ref Guid groupingParam, ref Guid eventContext);
        [PreserveSig] int RegisterAudioSessionNotification(IntPtr client);
        [PreserveSig] int UnregisterAudioSessionNotification(IntPtr client);
        [PreserveSig] int GetSessionIdentifier([MarshalAs(UnmanagedType.LPWStr)] out string id);
        [PreserveSig] int GetSessionInstanceIdentifier([MarshalAs(UnmanagedType.LPWStr)] out string id);
        [PreserveSig] int GetProcessId(out uint processId);
        [PreserveSig] int IsSystemSoundsSession();
        [PreserveSig] int SetDuckingPreference(bool optOut);
    }

    [ComImport, Guid("87CE5498-68D6-44E5-9215-6DA47EF883D8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface ISimpleAudioVolume
    {
        [PreserveSig] int SetMasterVolume(float level, ref Guid eventContext);
        [PreserveSig] int GetMasterVolume(out float level);
        [PreserveSig] int SetMute(bool mute, ref Guid eventContext);
        [PreserveSig] int GetMute(out bool mute);
    }

    public static int SetMute(int processId, bool mute)
    {
        try
        {
            IMMDeviceEnumerator enumerator = (IMMDeviceEnumerator)new MMDeviceEnumeratorComObject();
            IMMDevice device;
            if (enumerator.GetDefaultAudioEndpoint(0, 1, out device) != 0 || device == null) { return -1; }
            Guid managerIid = new Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F");
            object managerObject;
            if (device.Activate(ref managerIid, 23, IntPtr.Zero, out managerObject) != 0 || managerObject == null) { return -1; }
            IAudioSessionManager2 manager = (IAudioSessionManager2)managerObject;
            IAudioSessionEnumerator sessions;
            if (manager.GetSessionEnumerator(out sessions) != 0 || sessions == null) { return -1; }
            int count;
            if (sessions.GetCount(out count) != 0) { return -1; }
            int changed = 0;
            Guid none = Guid.Empty;
            for (int i = 0; i < count; i++)
            {
                try
                {
                    IAudioSessionControl2 control;
                    if (sessions.GetSession(i, out control) != 0 || control == null) { continue; }
                    uint pid;
                    if (control.GetProcessId(out pid) != 0 || pid != (uint)processId) { continue; }
                    ISimpleAudioVolume volume = control as ISimpleAudioVolume;
                    if (volume != null && volume.SetMute(mute, ref none) == 0) { changed++; }
                }
                catch (Exception) { }
            }
            return changed;
        }
        catch (Exception) { return -1; }
    }

    // Sets the volume (0.0 to 1.0) of every audio session of one process; returns the number of sessions changed or -1.
    public static int SetVolume(int processId, float level)
    {
        try
        {
            IMMDeviceEnumerator enumerator = (IMMDeviceEnumerator)new MMDeviceEnumeratorComObject();
            IMMDevice device;
            if (enumerator.GetDefaultAudioEndpoint(0, 1, out device) != 0 || device == null) { return -1; }
            Guid managerIid = new Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F");
            object managerObject;
            if (device.Activate(ref managerIid, 23, IntPtr.Zero, out managerObject) != 0 || managerObject == null) { return -1; }
            IAudioSessionManager2 manager = (IAudioSessionManager2)managerObject;
            IAudioSessionEnumerator sessions;
            if (manager.GetSessionEnumerator(out sessions) != 0 || sessions == null) { return -1; }
            int count;
            if (sessions.GetCount(out count) != 0) { return -1; }
            int changed = 0;
            Guid none = Guid.Empty;
            for (int i = 0; i < count; i++)
            {
                try
                {
                    IAudioSessionControl2 control;
                    if (sessions.GetSession(i, out control) != 0 || control == null) { continue; }
                    uint pid;
                    if (control.GetProcessId(out pid) != 0 || pid != (uint)processId) { continue; }
                    ISimpleAudioVolume volume = control as ISimpleAudioVolume;
                    if (volume != null && volume.SetMasterVolume(level, ref none) == 0) { changed++; }
                }
                catch (Exception) { }
            }
            return changed;
        }
        catch (Exception) { return -1; }
    }
}
