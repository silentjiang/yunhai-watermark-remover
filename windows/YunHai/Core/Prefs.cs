using System.Text.Json;

namespace YunHai;

/// <summary>主窗口和设置窗口共用的设置，存在 %APPDATA%\云海去水印\settings.json</summary>
public static class Prefs
{
    sealed class Data
    {
        public string DownloadPath { get; set; } = "";
        public string QualityMode { get; set; } = "highest";
        public bool SaveFullDescTxt { get; set; } = true;
        public bool PlaySuccessSound { get; set; } = true;
    }

    public static readonly string AppDataDir =
        System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "云海去水印");
    public static readonly string LocalDataDir =
        System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "云海去水印");
    static string FilePath => System.IO.Path.Combine(AppDataDir, "settings.json");

    static Data? _data;
    static readonly object Lock = new();

    /// 设置有变化时通知（主界面和设置窗口互相同步）
    public static event Action? Changed;

    static Data D
    {
        get
        {
            lock (Lock)
            {
                if (_data != null) return _data;
                try
                {
                    if (File.Exists(FilePath))
                        _data = JsonSerializer.Deserialize<Data>(File.ReadAllText(FilePath));
                }
                catch { }
                return _data ??= new Data();
            }
        }
    }

    static void Save()
    {
        lock (Lock)
        {
            try
            {
                Directory.CreateDirectory(AppDataDir);
                File.WriteAllText(FilePath, JsonSerializer.Serialize(D, new JsonSerializerOptions { WriteIndented = true }));
            }
            catch { }
        }
        Changed?.Invoke();
    }

    public static string DefaultDirectory
    {
        get
        {
            var downloads = KnownFolders.Downloads() ??
                System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
            return System.IO.Path.Combine(downloads, "云海去水印");
        }
    }

    public static string DownloadPath
    {
        get => D.DownloadPath;
        set { D.DownloadPath = value ?? ""; Save(); }
    }

    /// 当前下载文件夹（没有自定义时用默认）
    public static string DownloadDirectory => string.IsNullOrEmpty(D.DownloadPath) ? DefaultDirectory : D.DownloadPath;

    public static QualityMode QualityMode
    {
        get => D.QualityMode == "preferH264" ? QualityMode.PreferH264 : QualityMode.Highest;
        set { D.QualityMode = value == QualityMode.PreferH264 ? "preferH264" : "highest"; Save(); }
    }

    public static bool SaveFullDescTxt
    {
        get => D.SaveFullDescTxt;
        set { D.SaveFullDescTxt = value; Save(); }
    }

    /// 下载成功时播放提示音（默认开）
    public static bool PlaySuccessSound
    {
        get => D.PlaySuccessSound;
        set { D.PlaySuccessSound = value; Save(); }
    }
}

/// <summary>取系统真实的「下载」文件夹（用户可能把它移到了别的盘）</summary>
static class KnownFolders
{
    static readonly Guid DownloadsId = new("374DE290-123F-4565-9164-39C4925E467B");

    [System.Runtime.InteropServices.DllImport("shell32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
    static extern int SHGetKnownFolderPath([System.Runtime.InteropServices.MarshalAs(System.Runtime.InteropServices.UnmanagedType.LPStruct)] Guid rfid,
        uint dwFlags, IntPtr hToken, out IntPtr ppszPath);

    public static string? Downloads()
    {
        if (!OperatingSystem.IsWindows()) return null;
        try
        {
            if (SHGetKnownFolderPath(DownloadsId, 0, IntPtr.Zero, out var p) == 0)
            {
                var s = System.Runtime.InteropServices.Marshal.PtrToStringUni(p);
                System.Runtime.InteropServices.Marshal.FreeCoTaskMem(p);
                return s;
            }
        }
        catch { }
        return null;
    }
}
