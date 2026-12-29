using System;
using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using System.Text;

// MaaCore uses null-terminated UTF-8 strings and one-byte booleans.
public static class MaaCore {
    const string Lib = "MaaCore.dll";
    public static byte[] Utf8(string text) { return Encoding.UTF8.GetBytes(text + "\0"); }
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    public static extern bool SetDllDirectory(string path);
    [DllImport(Lib)] public static extern byte AsstSetUserDir(byte[] path);
    [DllImport(Lib)] public static extern byte AsstLoadResource(byte[] path);
    [DllImport(Lib)] public static extern IntPtr AsstCreateEx(Callback callback, IntPtr arg);
    [DllImport(Lib)] public static extern byte AsstSetInstanceOption(IntPtr handle, int key, byte[] value);
    [DllImport(Lib)] public static extern byte AsstConnect(IntPtr handle, byte[] adb, byte[] address, byte[] config);
    [DllImport(Lib)] public static extern int AsstAppendTask(IntPtr handle, byte[] type, byte[] json);
    [DllImport(Lib)] public static extern byte AsstStart(IntPtr handle);
    [DllImport(Lib)] public static extern byte AsstRunning(IntPtr handle);
    [DllImport(Lib)] public static extern ulong AsstGetImage(IntPtr handle, [Out] byte[] buffer, ulong size);
    [DllImport(Lib)] public static extern byte AsstStop(IntPtr handle);
    [DllImport(Lib)] public static extern void AsstDestroy(IntPtr handle);

    // Retain only the latest reports for this queue, never the full log.
    public delegate void Callback(int code, IntPtr details, IntPtr arg);
    public static readonly Callback Handler = Receive;
    public static readonly ConcurrentQueue<string> Events = new ConcurrentQueue<string>();
    public static volatile bool Failed, Completed;
    public static volatile string DepotReport, FightReport, SanityReport;
    // One process can run a depot scan followed by a separately confirmed daily queue.
    public static void ResetRun() {
        Failed = Completed = false;
        DepotReport = FightReport = SanityReport = null;
        string old;
        while (Events.TryDequeue(out old)) {}
    }
    static void Receive(int code, IntPtr details, IntPtr arg) {
        // A confirmed home screen before entering Depot. Read the cached frame
        // on the polling thread, never call the native API from a callback.
        if (code == 20001 && details != IntPtr.Zero) {
            string info = Marshal.PtrToStringAnsi(details);
            if (info != null && info.Contains("SwitchTheme@ToggleSettingsMenu") &&
                System.Text.RegularExpressions.Regex.IsMatch(info,
                    @"""taskchain""\s*:\s*""(StartUp|Depot)""") &&
                System.Text.RegularExpressions.Regex.IsMatch(info,
                    @"""template""\s*:\s*""SwitchTheme@ToggleSettingsMenu(-v2)?\.png"""))
                Events.Enqueue("HomeFrame");
            return;
        }
        if (code == 20003 && details != IntPtr.Zero) {
            string report = Marshal.PtrToStringAnsi(details);
            if (report != null && (report.Contains("\"DepotInfo\"") ||
                report.Contains("\"StageDrops\"") || report.Contains("\"SanityBeforeStage\""))) {
                int n = 0;
                while (Marshal.ReadByte(details,n) != 0) n++;
                byte[] bytes = new byte[n];
                Marshal.Copy(details,bytes,0,n);
                string data = Encoding.UTF8.GetString(bytes);
                if (report.Contains("\"DepotInfo\"")) DepotReport = data;
                else if (report.Contains("\"StageDrops\"")) {
                    FightReport = data;
                    SanityReport = null; // Pre-battle sanity is no longer current.
                }
                else if (FightReport != null) SanityReport = data;
            }
            return;
        }
        if (code == 3) { Completed = true; return; }
        if (code != 0 && code != 1 && code != 2 && code != 10000 && code != 10001 &&
            code != 10002 && code != 10004 && code != 20000) return;
        string json = details == IntPtr.Zero ? "" : Marshal.PtrToStringAnsi(details);
        if (code == 2 && !System.Text.RegularExpressions.Regex.IsMatch(json,
            @"""what""\s*:\s*""(Disconnect|UnsupportedResolution|ResolutionError|ResolutionChanged)""")) return;
        if (code <= 2 || code == 10000 || code == 10004) Failed = true;
        var name = System.Text.RegularExpressions.Regex.Match(json, @"""taskchain""\s*:\s*""([a-zA-Z]+)""").Groups[1].Value;
        // A subtask may retry successfully. Keep a diagnostic without declaring the whole chain failed.
        if (code == 20000) {
            var sub = System.Text.RegularExpressions.Regex.Match(json, @"""subtask""\s*:\s*""([a-zA-Z0-9_]+)""").Groups[1].Value;
            name += " " + sub;
        }
        Events.Enqueue(code + " " + name);
    }
}
