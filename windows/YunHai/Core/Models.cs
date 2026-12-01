using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace YunHai;

public enum Platform { Douyin, TikTok, Other }

public static class PlatformExt
{
    public static string Name(this Platform p) => p switch
    {
        Platform.Douyin => "抖音",
        Platform.TikTok => "TikTok",
        _ => "其他来源",
    };

    public static Platform? Detect(Uri url)
    {
        var host = url.Host.ToLowerInvariant();
        bool Matches(string d) => host == d || host.EndsWith("." + d);
        if (Matches("douyin.com") || Matches("iesdouyin.com")) return Platform.Douyin;
        if (Matches("tiktok.com")) return Platform.TikTok;
        return null;
    }
}

/// <summary>一个可下载的清晰度选项</summary>
public sealed class VideoCandidate
{
    public int Width { get; init; }
    public int Height { get; init; }
    public long Bitrate { get; init; }
    public bool? IsH264 { get; init; }          // null = 未知
    public string Label { get; init; } = "";
    public string? YtdlpFormat { get; init; }   // TikTok / 其他来源：yt-dlp format_id
    public List<Uri> Urls { get; init; } = new(); // 抖音：直链（按顺序尝试）

    public long Pixels => (long)Width * Height;
    public string ResolutionText => Width > 0 && Height > 0 ? $"{Width}×{Height}" : "未知分辨率";
}

public enum QualityMode { Highest, PreferH264 }

public static class QualityModeExt
{
    public static string Title(this QualityMode m) =>
        m == QualityMode.Highest ? "最高画质" : "优先 H.264（兼容性更好）";
}

public sealed class VideoInfo
{
    public Platform Platform { get; init; }
    public string Id { get; init; } = "";
    public string Title { get; init; } = "";
    public Uri? CoverUrl { get; init; }
    public Uri PageUrl { get; init; } = null!;
    public List<VideoCandidate> Candidates { get; init; } = new();
    /// 有单独的 m4a（AAC）音频格式（其他来源「仅下载音频」时直接下载它）
    public bool HasM4AAudio { get; init; }

    /// 最高画质：宽×高 最大，其次码率最大。
    /// 优先 H.264：只在 H.264 里按同样规则选；找不到 H.264 就退回最高画质。
    public VideoCandidate? Best(QualityMode mode)
    {
        IEnumerable<VideoCandidate> pool = Candidates;
        if (mode == QualityMode.PreferH264)
        {
            var h264 = Candidates.Where(c => c.IsH264 == true).ToList();
            if (h264.Count > 0) pool = h264;
        }
        VideoCandidate? best = null;
        foreach (var c in pool)
        {
            if (best == null || c.Pixels > best.Pixels || (c.Pixels == best.Pixels && c.Bitrate > best.Bitrate))
                best = c;
        }
        return best;
    }

    /// 用于文件名的描述；为空时用「抖音视频」/「TikTok视频」/「视频」。
    public string FileBaseName
    {
        get
        {
            var t = FileNaming.Normalize(Title);
            if (t.Length > 0) return t;
            return Platform switch
            {
                Platform.Douyin => "抖音视频",
                Platform.TikTok => "TikTok视频",
                _ => "视频",
            };
        }
    }
}

public sealed class AppError : Exception
{
    public AppError(string message) : base(message) { }
}

public static class LinkParser
{
    static readonly Regex UrlRe = new(@"https?://[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+", RegexOptions.Compiled);

    /// 从分享文字中提取第一个 http(s) 链接
    public static Uri? FirstUrl(string text)
    {
        var m = UrlRe.Match(text ?? "");
        if (!m.Success) return null;
        var s = m.Value;
        while (s.Length > 0 && ".,;!)]'".Contains(s[^1])) s = s[..^1];
        return Uri.TryCreate(s, UriKind.Absolute, out var u) ? Normalize(u) : null;
    }

    /// 和「上一次解析的链接」完全一样（两边都是 FirstUrl 规范化之后的结果），与 Mac 版一致
    public static bool IsSameAsLast(Uri current, Uri? last) =>
        last != null && current.AbsoluteUri == last.AbsoluteUri;

    static readonly HashSet<string> BilibiliTracking = new(StringComparer.OrdinalIgnoreCase)
    {
        "share_source", "share_medium", "share_plat", "share_session_id", "share_tag", "share_from",
        "spm_id_from", "vd_source", "unique_k", "bbid", "ts", "timestamp",
    };

    /// 规范化少数网站的链接，让 yt-dlp 能识别：
    /// B 站国际版 bilibili.com/en/video/BV… → bilibili.com/video/BV…，并去掉 share_source 等分享跟踪参数。
    public static Uri Normalize(Uri url)
    {
        var host = url.Host.ToLowerInvariant();
        if (host != "bilibili.com" && !host.EndsWith(".bilibili.com")) return url;
        var b = new UriBuilder(url);
        var path = b.Path;
        if (path.StartsWith("/en/video/", StringComparison.OrdinalIgnoreCase))
            path = "/video/" + path["/en/video/".Length..];
        b.Path = path;
        var query = b.Query.TrimStart('?');
        if (query.Length > 0)
        {
            var kept = query.Split('&', StringSplitOptions.RemoveEmptyEntries)
                .Where(kv => !BilibiliTracking.Contains(Uri.UnescapeDataString(kv.Split('=')[0])))
                .ToList();
            b.Query = kept.Count == 0 ? "" : string.Join("&", kept);
        }
        if (b.Uri.IsDefaultPort) b.Port = -1;
        return b.Uri;
    }
}

public static class FileNaming
{
    /// 名字主体上限（UTF-16 字符数）。Windows 单个文件名最多 255 个字符，
    /// 给 " (2)"、扩展名留余地，和 Mac 版一样取 230。
    public const int MaxBaseChars = 230;
    /// 为了让资源管理器和其他软件都能正常打开，整个路径尽量不超过 259 个字符
    const int MaxPathChars = 259;
    /// 无论路径多深，名字主体至少保留这么多字符
    const int MinBaseChars = 20;

    static readonly HashSet<string> Reserved = new(StringComparer.OrdinalIgnoreCase)
    {
        "CON","PRN","AUX","NUL",
        "COM1","COM2","COM3","COM4","COM5","COM6","COM7","COM8","COM9",
        "LPT1","LPT2","LPT3","LPT4","LPT5","LPT6","LPT7","LPT8","LPT9",
    };

    /// 换行/制表符→空格，合并连续空格，把 Windows 文件名不允许的字符换成全角
    public static string Normalize(string s)
    {
        var sb = new StringBuilder();
        foreach (var ch in s ?? "")
        {
            switch (ch)
            {
                case '\n': case '\r': case '\t': case '\u2028': case '\u2029': sb.Append(' '); break;
                case '/': sb.Append('／'); break;
                case '\\': sb.Append('＼'); break;
                case ':': sb.Append('：'); break;
                case '*': sb.Append('＊'); break;
                case '?': sb.Append('？'); break;
                case '"': sb.Append('＂'); break;
                case '<': sb.Append('＜'); break;
                case '>': sb.Append('＞'); break;
                case '|': sb.Append('｜'); break;
                default:
                    sb.Append(char.IsControl(ch) ? ' ' : ch);
                    break;
            }
        }
        var o = sb.ToString();
        while (o.Contains("  ")) o = o.Replace("  ", " ");
        o = o.Trim();
        // 以 . 开头容易被当成隐藏文件；Windows 不允许结尾是 . 或空格
        o = o.TrimStart('.').Trim();
        o = o.TrimEnd('.', ' ');
        // CON、NUL 之类是 Windows 保留名
        var stem = o.Split('.')[0].Trim();
        if (Reserved.Contains(stem)) o = "_" + o;
        return o;
    }

    /// 在完整字符（含 emoji、组合字符）边界截断到 maxChars 个 UTF-16 字符
    public static (string, bool) Truncate(string s, int maxChars)
    {
        if (s.Length <= maxChars) return (s, false);
        var sb = new StringBuilder();
        var e = StringInfo.GetTextElementEnumerator(s);
        while (e.MoveNext())
        {
            var el = (string)e.Current;
            if (sb.Length + el.Length > maxChars) break;
            sb.Append(el);
        }
        return (sb.ToString().Trim().TrimEnd('.', ' '), true);
    }

    /// 当前设置的下载文件夹；不存在就创建，并检查写权限
    public static string OutputDirectory()
    {
        var dir = Prefs.DownloadDirectory;
        if (File.Exists(dir))
            throw new AppError($"下载位置「{dir}」是一个文件，不是文件夹。请点「更改…」换一个下载文件夹。");
        if (!Directory.Exists(dir))
        {
            try { Directory.CreateDirectory(dir); }
            catch (Exception ex)
            {
                throw new AppError($"无法创建下载文件夹「{dir}」：{ex.Message}\n请点「更改…」换一个下载文件夹。");
            }
        }
        try
        {
            var probe = Path.Combine(dir, ".yunhai-write-test-" + Guid.NewGuid().ToString("N"));
            File.WriteAllBytes(probe, Array.Empty<byte>());
            File.Delete(probe);
        }
        catch
        {
            throw new AppError($"没有写入「{dir}」的权限。请点「更改…」换一个下载文件夹。");
        }
        return dir;
    }

    public sealed class Destination
    {
        /// 不带扩展名的完整路径（文件夹 + 名字主体，可能含 " (n)"）
        public string Stem { get; init; } = "";
        public string PrimaryExt { get; init; } = "";
        public bool Truncated { get; init; }
        public string Path(string ext) => Stem + "." + ext;
        public string Primary => Path(PrimaryExt);
        public string TextPath => Path("txt");
    }

    /// 返回不会覆盖已有文件的名字主体；同名时加 " (2)"、" (3)"。
    /// 传入多个扩展名时（例如视频+音频），这些文件共用同一个名字主体和同一个 " (n)"，保持配对。
    public static Destination UniqueDestination(string baseName, string[] exts)
    {
        var dir = OutputDirectory();
        return UniqueDestination(dir, baseName, exts);
    }

    public static Destination UniqueDestination(string dir, string baseName, string[] exts)
    {
        // 路径总长尽量不超过 259：文件夹 + "\" + 名字 + " (99)" + ".mp4"
        int byPath = MaxPathChars - dir.TrimEnd('\\', '/').Length - 1 - " (99)".Length - ".mp4".Length;
        int limit = Math.Max(MinBaseChars, Math.Min(MaxBaseChars, byPath));
        var (b, truncated) = Truncate(baseName, limit);
        var safeBase = b.Length == 0 ? "video" : b;
        var checkExts = truncated ? exts.Append("txt").ToArray() : exts;
        bool Taken(string name) => checkExts.Any(e => File.Exists(System.IO.Path.Combine(dir, name + "." + e)));
        var nm = safeBase;
        int n = 2;
        while (Taken(nm)) { nm = $"{safeBase} ({n})"; n++; }
        return new Destination { Stem = System.IO.Path.Combine(dir, nm), PrimaryExt = exts[0], Truncated = truncated };
    }
}
