# ROG 外设电量 · 音频控制 v1.3.0
# 只做三件事：列出可用播放设备、切 Windows 默认播放设备、切当前默认设备的静音
# 不调用任何设置面板，不改音量大小

if (-not ('RogAudio.Api' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace RogAudio
{
    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    internal class MMDeviceEnumeratorComObject { }

    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDeviceEnumerator
    {
        int EnumAudioEndpoints(int dataFlow, int dwStateMask, out IMMDeviceCollection ppDevices);
        int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice ppEndpoint);
        int GetDevice([MarshalAs(UnmanagedType.LPWStr)] string pwstrId, out IMMDevice ppDevice);
        int RegisterEndpointNotificationCallback(IntPtr pClient);
        int UnregisterEndpointNotificationCallback(IntPtr pClient);
    }

    [ComImport, Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDeviceCollection
    {
        int GetCount(out int pcDevices);
        int Item(int nDevice, out IMMDevice ppDevice);
    }

    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDevice
    {
        int Activate(ref Guid iid, int dwClsCtx, IntPtr pActivationParams, [MarshalAs(UnmanagedType.IUnknown)] out object ppInterface);
        int OpenPropertyStore(int stgmAccess, out IntPtr ppProperties);
        int GetId([MarshalAs(UnmanagedType.LPWStr)] out string ppstrId);
        int GetState(out int pdwState);
    }

    [ComImport, Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IAudioEndpointVolume
    {
        int RegisterControlChangeNotify(IntPtr pNotify);
        int UnregisterControlChangeNotify(IntPtr pNotify);
        int GetChannelCount(out int pnChannelCount);
        int SetMasterVolumeLevel(float fLevelDB, Guid pguidEventContext);
        int SetMasterVolumeLevelScalar(float fLevel, Guid pguidEventContext);
        int GetMasterVolumeLevel(out float pfLevelDB);
        int GetMasterVolumeLevelScalar(out float pfLevel);
        int SetChannelVolumeLevel(int nChannel, float fLevelDB, Guid pguidEventContext);
        int SetChannelVolumeLevelScalar(int nChannel, float fLevel, Guid pguidEventContext);
        int GetChannelVolumeLevel(int nChannel, out float pfLevelDB);
        int GetChannelVolumeLevelScalar(int nChannel, out float pfLevel);
        int SetMute([MarshalAs(UnmanagedType.Bool)] bool bMute, Guid pguidEventContext);
        int GetMute([MarshalAs(UnmanagedType.Bool)] out bool pbMute);
        int GetVolumeStepInfo(out int pnStep, out int pnStepCount);
        int VolumeStepUp(Guid pguidEventContext);
        int VolumeStepDown(Guid pguidEventContext);
        int QueryHardwareSupport(out int pdwHardwareSupportMask);
        int GetVolumeRange(out float pflVolumeMindB, out float pflVolumeMaxdB, out float pflVolumeIncrementdB);
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct PROPERTYKEY { public Guid fmtid; public int pid; }

    [ComImport, Guid("568B9108-44BF-40B4-9006-86AFE5B5A620"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IPolicyConfigVista
    {
        int GetMixFormat([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, out IntPtr ppFormat);
        int GetDeviceFormat([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, [MarshalAs(UnmanagedType.Bool)] bool bDefault, out IntPtr ppFormat);
        int SetDeviceFormat([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, IntPtr pEndpointFormat, IntPtr pMixFormat);
        int GetProcessingPeriod([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, [MarshalAs(UnmanagedType.Bool)] bool bDefault, IntPtr pmftDefaultPeriod, IntPtr pmftMinimumPeriod);
        int SetProcessingPeriod([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, IntPtr pmftPeriod);
        int GetShareMode([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, IntPtr pMode);
        int SetShareMode([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, IntPtr pMode);
        int GetPropertyValue([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, int bFxStore, ref PROPERTYKEY key, IntPtr pv);
        int SetPropertyValue([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, int bFxStore, ref PROPERTYKEY key, IntPtr pv);
        int SetDefaultEndpoint([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, int role);
        int SetEndpointVisibility([MarshalAs(UnmanagedType.LPWStr)] string pszDeviceName, int bVisible);
    }

    public static class Api
    {
        public static string LastError = "";

        static IMMDeviceEnumerator En()
        {
            return (IMMDeviceEnumerator)(object)new MMDeviceEnumeratorComObject();
        }

        public static string[] ListActiveIds()
        {
            IMMDeviceCollection col;
            int hr = En().EnumAudioEndpoints(0, 1, out col);
            if (hr != 0 || col == null) return new string[0];
            int n;
            col.GetCount(out n);
            string[] ids = new string[n];
            for (int i = 0; i < n; i++)
            {
                IMMDevice d;
                col.Item(i, out d);
                string id;
                d.GetId(out id);
                ids[i] = id;
            }
            return ids;
        }

        public static string GetDefaultId()
        {
            IMMDevice d;
            int hr = En().GetDefaultAudioEndpoint(0, 1, out d);
            if (hr != 0 || d == null) return "";
            string id;
            d.GetId(out id);
            return id;
        }

        public static int GetDeviceState(string id)
        {
            try
            {
                IMMDevice d;
                int hr = En().GetDevice(id, out d);
                if (hr != 0 || d == null) return -1;
                int st;
                d.GetState(out st);
                return st;
            }
            catch (Exception) { return -1; }
        }

        public static int SetDefault(string id)
        {
            try
            {
                Guid clsid = new Guid("294935CE-F637-4E7C-A41B-AB255460B862");
                object o = Activator.CreateInstance(Type.GetTypeFromCLSID(clsid));
                IPolicyConfigVista cfg = (IPolicyConfigVista)o;
                int hr = cfg.SetDefaultEndpoint(id, 0);
                cfg.SetDefaultEndpoint(id, 1);
                cfg.SetDefaultEndpoint(id, 2);
                LastError = "hr=" + hr;
                return hr;
            }
            catch (Exception ex) { LastError = ex.GetType().Name + ": " + ex.Message; return -9999; }
        }

        static object ActivateVolume(string id)
        {
            IMMDevice d;
            int hr;
            if (string.IsNullOrEmpty(id))
                hr = En().GetDefaultAudioEndpoint(0, 1, out d);
            else
                hr = En().GetDevice(id, out d);
            if (hr != 0 || d == null) return null;
            Guid iid = new Guid("5CDF2C82-841E-4546-9722-0CF74078229A");
            object o;
            hr = d.Activate(ref iid, 23, IntPtr.Zero, out o);
            if (hr != 0) return null;
            return o;
        }

        public static int GetMuteState(string id)
        {
            object o = ActivateVolume(id);
            if (o == null) return -1;
            bool m;
            int hr = ((IAudioEndpointVolume)o).GetMute(out m);
            if (hr != 0) return -1;
            return m ? 1 : 0;
        }

        public static int SetMuteState(string id, bool mute)
        {
            object o = ActivateVolume(id);
            if (o == null) return -1;
            return ((IAudioEndpointVolume)o).SetMute(mute, Guid.Empty);
        }

        public static int GetVolumePercent(string id)
        {
            object o = ActivateVolume(id);
            if (o == null) return -1;
            float v;
            int hr = ((IAudioEndpointVolume)o).GetMasterVolumeLevelScalar(out v);
            if (hr != 0) return -1;
            return (int)Math.Round(v * 100);
        }
    }
}
'@ -Language CSharp
}

# ---------- 播放设备列表 ----------
function Get-AudioDeviceList {
    $ids = @([RogAudio.Api]::ListActiveIds())
    if ($ids.Count -eq 0) { return @() }

    # 设备友好名从注册表取（比解析 PROPVARIANT 稳）
    $base = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Render'
    $nameMap = @{}
    try {
        foreach ($k in (Get-ChildItem -LiteralPath $base -ErrorAction SilentlyContinue)) {
            $g = $k.PSChildName.Trim('{', '}').ToLower()
            try {
                $props = Get-ItemProperty -LiteralPath (Join-Path $k.PSPath 'Properties') -ErrorAction Stop
                # 系统「声音设置」里的重命名放前面，驱动给的英文设备名保留在后面
                $cn = $props.'{a45c254e-df1c-4efd-8020-67d146a850e0},2'
                $en = $props.'{b3f8fa53-0004-438e-9003-51a46e139bfc},6'
                $disp = ''
                if ($cn -and $en -and ([string]$cn -ne [string]$en)) { $disp = [string]$cn + '（' + [string]$en + '）' }
                elseif ($cn) { $disp = [string]$cn }
                elseif ($en) { $disp = [string]$en }
                if ($disp) { $nameMap[$g] = $disp }
            }
            catch { }
        }
    }
    catch { }

    $out = @()
    $seen = @{}
    foreach ($id in $ids) {
        if (-not $id) { continue }
        $name = $null
        if ($id -match '\{([0-9a-fA-F\-]{36})\}') { $name = $nameMap[$matches[1].ToLower()] }
        if (-not $name) { $name = '未知播放设备' }

        # 重名时加序号，避免下拉里分不清
        if ($seen.ContainsKey($name)) {
            $seen[$name] = $seen[$name] + 1
            $name = $name + ' ·' + $seen[$name]
        }
        else { $seen[$name] = 1 }

        $out += [pscustomobject]@{ Id = [string]$id; Name = $name }
    }
    return $out
}

function Get-AudioDeviceName {
    param([string]$Id)
    if (-not $Id) { return '' }
    foreach ($d in (Get-AudioDeviceList)) {
        if ($d.Id -eq $Id) { return $d.Name }
    }
    return ''
}

function Get-AudioDefaultId {
    try { return [RogAudio.Api]::GetDefaultId() } catch { return '' }
}

function Set-AudioDefault {
    param([string]$Id)
    if (-not $Id) { return $false }
    try {
        $st = [RogAudio.Api]::GetDeviceState($Id)
        if ($st -le 0) { return $false }
        $hr = [RogAudio.Api]::SetDefault($Id)
        return ($hr -eq 0)
    }
    catch { return $false }
}

function Get-AudioMuteState {
    param([string]$Id)
    try { return [RogAudio.Api]::GetMuteState($Id) } catch { return -1 }
}

function Set-AudioMuteState {
    param([string]$Id, [bool]$Mute)
    try {
        $hr = [RogAudio.Api]::SetMuteState($Id, $Mute)
        return ($hr -eq 0)
    }
    catch { return $false }
}
