using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace YunHai;

public enum Platform { Douyin, TikTok, Kuaishou, X, Instagram, Other }

public static class PlatformExt
{
    public static string Name(this Platform p) => p switch
    {
        Platform.Douyin => "抖音",
        Platform.TikTok => "TikTok",
        Platform.Kuaishou => "快手",
        Platform.X => "X",
        Platform.Instagram => "Instagram",
        _ => "其他来源",
    };

    public static Platform? Detect(Uri url)
    {
        var host = url.Host.ToLowerInvariant();
        bool Matches(string d) => host == d || host.EndsWith("." + d);
        if (Matches("douyin.com") || Matches("iesdouyin.com")) return Platform.Douyin;
        if (Matches("tiktok.com")) return Platform.TikTok;
        if (Matches("kuaishou.com") || Matches("gifshow.com") || Matches("chenzhongtech.com")) return Platform.Kuaishou;
        if (Matches("x.com") || Matches("twitter.com")) return Platform.X;
        if (Matches("instagram.com") || Matches("instagr.am")) return Platform.Instagram;
        return null;
    }

    /// 下载时要用内置 ffmpeg（合并单独的视频和音频）
    public static bool UsesFfmpeg(this Platform p) => p is Platform.Other or Platform.Instagram;
}

/// <summary>一个可下载的清晰度选项</summary>
public sealed class VideoCandidate
{
    public int Width { get; init; }
    public int Height { get; init; }
    public long Bitrate { get; init; }
    public bool? IsH264 { get; init; }          // null = 未知
    public string Label { get; init; } = "";
    public string? YtdlpFormat { get; init; }   // TikTok / Instagram / 其他来源：yt-dlp format_id（Instagram 可能是「视频+音频」）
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
    /// 抖音图集；普通视频为 null（图集没有 Candidates）
    public ImageAlbum? Album { get; init; }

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
                Platform.Douyin => Album == null ? "抖音视频" : "抖音图集",
                Platform.TikTok => "TikTok视频",
                Platform.Kuaishou => "快手视频",
                Platform.X => Album == null ? "X视频" : "X图片",
                Platform.Instagram => Album == null ? "Instagram视频" : "Instagram图片",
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

    /// 作品文件夹上的标记（NTFS 备用数据流，看不见），记着作品 ID；写不进去（例如 U 盘的 exFAT）也不影响下载
    const string WorkIdStream = ":yunhai.work-id";

    /// 图集的「描述」文件夹（只找位置，不创建）。同一作品（按标记里的作品 ID 判断）下载过就用回原来的文件夹；
    /// 同名但不是这个作品、或没有标记的文件夹不动它，改用 " (2)"、" (3)"，避免两个作品的 01.jpg 混在一起。与 Mac 版一致。
    public static (string Path, bool Truncated, bool Exists) LocateWorkFolder(string baseName, string workId)
    {
        var dir = OutputDirectory();
        // 文件夹里的文件名是 "01.jpg" 这样的短名字，给它们留出余地
        int byPath = MaxPathChars - dir.TrimEnd('\\', '/').Length - 1 - " (99)".Length - "\\100.jpg".Length;
        int limit = Math.Max(MinBaseChars, Math.Min(MaxBaseChars, byPath));
        var (b, truncated) = Truncate(baseName, limit);
        var safeBase = b.Length == 0 ? "图集" : b;
        var path = System.IO.Path.Combine(dir, safeBase);
        int n = 2;
        while (Directory.Exists(path) || File.Exists(path))
        {
            if (Directory.Exists(path) && ReadWorkId(path) == workId) return (path, truncated, true);
            path = System.IO.Path.Combine(dir, $"{safeBase} ({n})");
            n++;
        }
        return (path, truncated, false);
    }

    /// 新建作品文件夹，并写上作品 ID 标记
    public static void CreateWorkFolder(string path, string workId)
    {
        try { Directory.CreateDirectory(path); }
        catch (Exception ex) { throw DownloadError.FromException(ex); }
        try { File.WriteAllText(path + WorkIdStream, workId); }
        catch (Exception ex) { DownloadErrorText.Log("写入作品标记失败（下次会另建文件夹）：" + ex.Message); }
    }

    static string? ReadWorkId(string folder)
    {
        try { return File.ReadAllText(folder + WorkIdStream).Trim(); }
        catch { return null; }
    }
}

/// 抖音图集里的一项：一张图，实况图（或短视频片段）另带一段视频
public sealed class AlbumItem
{
    public List<Uri> ImageUrls { get; init; } = new();
    public List<Uri> VideoUrls { get; init; } = new();
    /// 抖音标记的真正实况图（live_photo_type=1）；普通短视频片段为 false
    public bool IsLivePhoto { get; init; }
    /// 挑选窗口里显示缩略图用的地址
    public List<Uri> ThumbnailUrls { get; init; } = new();
    /// 视频时长（秒）；没有视频或抖音没给时为 null
    public double? Duration { get; init; }
    public bool HasVideo => VideoUrls.Count > 0;
    /// X、Instagram 多图帖子里的视频只有视频、没有单独的图片
    public bool HasImage => ImageUrls.Count > 0;
    /// 这一项会存成几个文件
    public int FileCount => (HasImage ? 1 : 0) + (HasVideo ? 1 : 0);
    /// 「图片」「实况 0:03」「短视频 0:05」
    public string KindText
    {
        get
        {
            if (!HasVideo) return "图片";
            var kind = IsLivePhoto ? "实况" : HasImage ? "短视频" : "视频";
            if (Duration is not double d || d <= 0) return kind;
            int s = Math.Max(1, (int)d);
            return $"{kind} {s / 60}:{s % 60:00}";
        }
    }
}

public sealed class ImageAlbum
{
    public List<AlbumItem> Items { get; init; } = new();
    /// 作品背景音乐；没有时为空
    public List<Uri> MusicUrls { get; init; } = new();
    /// 下载图片和视频时带的 Referer（抖音还带登录网页的 cookie）；X、Instagram 为 null：不带 Referer、不带 cookie
    public string? Referer { get; init; } = "https://www.douyin.com/";

    public int LiveCount => Items.Count(i => i.HasVideo && i.IsLivePhoto);
    public int ClipCount => Items.Count(i => i.HasVideo && !i.IsLivePhoto);
    /// 要下载的文件总数；only 为 null 表示全部
    public int FileCount(ISet<int>? only = null) =>
        Items.Select((it, i) => (it, i)).Where(x => only?.Contains(x.i) ?? true).Sum(x => x.it.FileCount);
    public string Summary
    {
        get
        {
            int videoOnly = Items.Count(i => !i.HasImage);
            if (videoOnly > 0)
            {
                int images = Items.Count - videoOnly;
                return images > 0 ? $"共 {Items.Count} 项（图片 {images} 张、视频 {videoOnly} 段）" : $"共 {videoOnly} 段视频";
            }
            var parts = new List<string>();
            if (LiveCount > 0) parts.Add($"实况 {LiveCount} 段");
            if (ClipCount > 0) parts.Add($"短视频 {ClipCount} 段");
            return $"图集 {Items.Count} 张" + (parts.Count == 0 ? "" : $"（含{string.Join("、", parts)}）");
        }
    }
}
