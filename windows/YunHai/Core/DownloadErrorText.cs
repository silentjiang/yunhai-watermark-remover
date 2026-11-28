using System.Net;
using System.Net.Http;
using System.Net.Sockets;
using System.Text.RegularExpressions;

namespace YunHai;

/// <summary>
/// 下载阶段的错误：界面只显示中文原因，原始英文错误写进日志
/// （%LOCALAPPDATA%\云海去水印\logs\download.log）。
/// 前缀（「下载失败：」「音频下载失败：」「视频下载失败：」）由 MainWindow 统一加，只加一层。
/// 与 Mac 版 DownloadErrorText.swift 的规则一致。
/// </summary>
public sealed class DownloadError : Exception
{
    public string Reason { get; }
    public DownloadError(string reason) : base("下载失败：" + reason) { Reason = reason; }

    /// 从原始英文错误（yt-dlp 的 stderr 等）生成，会写日志
    public static DownloadError FromRaw(string raw)
    {
        DownloadErrorText.Log(raw);
        return new DownloadError(DownloadErrorText.ReasonForRaw(raw));
    }

    /// 从 HTTP 状态码生成
    public static DownloadError FromHttpStatus(int code, Uri? url)
    {
        DownloadErrorText.Log($"HTTP {code} {url}");
        return new DownloadError(DownloadErrorText.ReasonForHttpStatus(code));
    }

    /// 从系统异常（网络 / 文件操作）生成
    public static DownloadError FromException(Exception ex)
    {
        if (ex is DownloadError d) return d;
        DownloadErrorText.Log(ex.GetType().FullName + ": " + ex.Message + (ex.InnerException != null ? " | " + ex.InnerException.Message : ""));
        return new DownloadError(DownloadErrorText.ReasonForException(ex));
    }
}

public static class DownloadErrorText
{
    public const string Forbidden = "服务器拒绝了下载请求（403），可能是网站限制了你所在的地区或网络，请稍后重试或换个网络";
    public const string NotFound = "视频不存在或已被删除";
    public const string TooMany = "请求太频繁（429），请稍后再试";
    public static string Server(int code) => $"服务器暂时无法提供下载（{code}），请稍后重试";
    public const string Network = "网络连接失败，请检查网络";
    public const string Login = "该视频需要登录或会员才能下载";
    public const string Write = "无法写入下载文件夹，请检查空间和权限";
    public const string Other = "下载出错，请稍后重试";

    static readonly object LogLock = new();

    public static void Log(string raw)
    {
        try
        {
            System.Diagnostics.Debug.WriteLine("下载失败原始错误：" + raw);
            var dir = Path.Combine(Prefs.LocalDataDir, "logs");
            Directory.CreateDirectory(dir);
            var file = Path.Combine(dir, "download.log");
            lock (LogLock)
            {
                // 日志超过 1 MB 就从头开始
                if (File.Exists(file) && new FileInfo(file).Length > 1_000_000) File.Delete(file);
                File.AppendAllText(file, $"[{DateTime.Now:yyyy-MM-dd HH:mm:ss}] {raw.Trim()}\r\n");
            }
        }
        catch { /* 写日志失败不影响界面提示 */ }
    }

    /// 标准的 4xx 状态码（不在这里、也不是 5xx 的都算非标准）
    static readonly HashSet<int> Standard4xx = new(Enumerable.Range(400, 19).Concat(new[] { 421, 422, 423, 424, 425, 426, 428, 429, 431, 451 }));

    public static string ReasonForHttpStatus(int code) => code switch
    {
        403 => Forbidden,
        404 or 410 => NotFound,
        429 => TooMany,
        401 or 402 or 407 => Login,
        >= 500 and <= 599 => Server(code),
        _ => Standard4xx.Contains(code) || (code >= 200 && code <= 399) ? Other : Server(code), // 非标准状态码，如 567、999
    };

    static readonly Regex[] StatusPatterns =
    {
        new(@"HTTP Error (\d{3})", RegexOptions.IgnoreCase),
        new(@"HTTP (\d{3})\b", RegexOptions.IgnoreCase),
        new(@"status code:? ?(\d{3})", RegexOptions.IgnoreCase),
        new(@"\bstatus (\d{3})\b", RegexOptions.IgnoreCase),
    };

    /// 从 yt-dlp 等输出的英文错误文字里提取 HTTP 状态码
    public static int? HttpStatusIn(string text)
    {
        foreach (var re in StatusPatterns)
        {
            var m = re.Match(text);
            if (m.Success && int.TryParse(m.Groups[1].Value, out var code)) return code;
        }
        return null;
    }

    /// yt-dlp 的 stderr（可能多行）→ 中文原因
    public static string ReasonForRaw(string raw)
    {
        var lines = (raw ?? "").Split('\n').Select(l => l.TrimEnd('\r')).Where(l => l.Length > 0).ToList();
        var err = lines.LastOrDefault(l => l.Contains("ERROR")) ?? lines.LastOrDefault() ?? raw ?? "";
        var lower = err.ToLowerInvariant();
        bool Has(params string[] keys) => keys.Any(k => lower.Contains(k));

        // 磁盘 / 权限（最明确，放最前）
        if (Has("no space left", "errno 28", "permission denied", "errno 13", "read-only file system",
                "unable to open for writing", "unable to write", "disk full", "winerror 112", "winerror 5]"))
            return Write;
        if (HttpStatusIn(err) is int code) return ReasonForHttpStatus(code);
        if (Has("private", "login", "log in", "sign in", "cookies", "premium", "members only",
                "members-only", "subscriber", "会员", "登录"))
            return Login;
        if (Has("timed out", "timeout", "connection", "unable to download webpage", "urlopen error",
                "network is unreachable", "name resolution", "getaddrinfo", "ssl", "remote end closed",
                "winerror 10060", "winerror 10054", "winerror 11001"))
            return Network;
        // 「Requested format is not available」是格式问题，不是视频被删
        if (!Has("format is not available") &&
            Has("not available", "removed", "does not exist", "no longer available", "deleted"))
            return NotFound;
        return Other;
    }

    /// 系统异常 → 中文原因
    public static string ReasonForException(Exception ex)
    {
        switch (ex)
        {
            case DownloadError d: return d.Reason;
            case HttpRequestException h:
                if (h.StatusCode is HttpStatusCode sc) return ReasonForHttpStatus((int)sc);
                return Network;
            case SocketException:
            case TimeoutException:
                return Network;
            case UnauthorizedAccessException:
            case DirectoryNotFoundException:
            case PathTooLongException:
                return Write;
            case IOException io:
                // 0x70 = ERROR_DISK_FULL，0x27 = ERROR_HANDLE_DISK_FULL
                var hr = io.HResult & 0xFFFF;
                if (hr == 0x70 || hr == 0x27 || hr == 0x05 || hr == 0x20 || hr == 0x13) return Write;
                if (io.InnerException is SocketException) return Network;
                return Other;
        }
        if (ex.InnerException != null) return ReasonForException(ex.InnerException);
        return ReasonForRaw(ex.Message);
    }
}
