using System.Net.Http;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace YunHai;

/// <summary>
/// Instagram：不登录，用内置 yt-dlp 取帖子数据（yt-dlp 会自己处理匿名会话）。与 Mac 版 InstagramService.swift 一致。
/// 视频：只在能直接播放的 H.264 / HEVC 里选（VP9 兼容性差），都没有时才用 VP9。
/// 图片：yt-dlp 不下载图片，从它给的 thumbnails 里挑原图地址，自己下载。快拍（stories）需要登录，不支持。
/// </summary>
public static class InstagramService
{
    static readonly Regex PostPath = new(@"^(/[^/]+)?/(p|reels?|tv)/[^/]+", RegexOptions.Compiled);
    static readonly Regex ResizedStp = new(@"(^|_)(?:[ps]\d+x\d+|c\d+\.\d+)", RegexOptions.Compiled);

    public static bool IsPostUrl(Uri url) => !url.AbsolutePath.StartsWith("/share/") && PostPath.IsMatch(url.AbsolutePath);

    public static async Task<VideoInfo> FetchInfo(Uri url, CancellationToken ct)
    {
        var postUrl = await Resolve(url, ct);
        var tool = await TikTokService.YtdlpPath();
        var args = new List<string> { "-J", "--ignore-no-formats-error", "--no-warnings", "--encoding", "utf-8" };
        args.AddRange(await TikTokService.FfmpegArgs());
        args.Add(postUrl.ToString());
        var r = await ProcessRunner.Run(tool, args, null, ct);
        if (r.Status != 0) throw new AppError("解析 Instagram 失败：" + ErrorText(r.Stderr));
        JsonDocument doc;
        try { doc = JsonDocument.Parse(r.Stdout); }
        catch { throw new AppError("解析 Instagram 失败：yt-dlp 返回的数据无法识别"); }
        using (doc) return Parse(doc.RootElement, postUrl);
    }

    /// 分享短链 instagram.com/share/… 会 302 到 /p/… 或 /reel/…；一跳一跳自己跟，跳到登录页就报错
    public static async Task<Uri> Resolve(Uri url, CancellationToken ct)
    {
        if (IsPostUrl(url)) return url;
        using var handler = new SocketsHttpHandler { AllowAutoRedirect = false, UseCookies = false };
        using var client = new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(20) };
        var current = url;
        try
        {
            for (int i = 0; i < 6; i++)
            {
                using var req = new HttpRequestMessage(HttpMethod.Get, current);
                // 不能用浏览器标识：Instagram 对它返回 200 的网页，不给 302 跳转（Mac 版实测 2026-12-28）
                req.Headers.TryAddWithoutValidation("User-Agent", "YunHai");
                using var resp = await client.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, ct);
                var loc = resp.Headers.Location;
                if ((int)resp.StatusCode is < 300 or >= 400 || loc == null) break;
                var next = loc.IsAbsoluteUri ? loc : new Uri(current, loc);
                if (next.AbsolutePath.StartsWith("/accounts/login") || next.AbsolutePath.StartsWith("/challenge"))
                    throw new AppError("Instagram 要求登录才能打开这个链接（可能是访问太频繁被限制，过一会儿再试）。云海去水印不支持登录下载。");
                if (IsPostUrl(next)) return next;
                current = next;
            }
        }
        catch (AppError) { throw; }
        catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
        catch (Exception ex)
        {
            throw new AppError("打开 Instagram 链接失败：" + ex.Message + "（请检查网络，部分地区需要代理）");
        }
        throw new AppError("没能从链接中找到 Instagram 帖子，请复制帖子或 Reels 的分享链接（快拍需要登录，不支持）。");
    }

    static string? S(JsonElement e, string k) => e.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;
    static double? N(JsonElement e, string k) => e.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.Number ? v.GetDouble() : null;

    enum Codec { H264, Hevc, Unknown, Other }
    static Codec CodecOf(string? v)
    {
        var c = (v ?? "").ToLowerInvariant();
        if (c.Length == 0) return Codec.Unknown;
        if (c.StartsWith("avc") || c.StartsWith("h264")) return Codec.H264;
        if (c.StartsWith("hev") || c.StartsWith("hvc") || c.StartsWith("h265")) return Codec.Hevc;
        return Codec.Other;   // vp9、av1 等
    }

    public static VideoInfo Parse(JsonElement o, Uri pageUrl)
    {
        var id = S(o, "id") ?? (o.TryGetProperty("id", out var idv) ? idv.ToString() : "unknown");
        var desc = S(o, "description") ?? "";
        var title = string.IsNullOrWhiteSpace(desc) ? "" : desc;

        if (S(o, "_type") == "playlist")
        {
            var items = new List<AlbumItem>();
            if (o.TryGetProperty("entries", out var entries) && entries.ValueKind == JsonValueKind.Array)
                foreach (var e in entries.EnumerateArray())
                    if (AlbumItemOf(e) is { } it) items.Add(it);
            if (items.Count == 0) throw new AppError("这条 Instagram 帖子里没有找到可下载的图片或视频。");
            return new VideoInfo { Platform = Platform.Instagram, Id = id, Title = title, PageUrl = pageUrl,
                CoverUrl = items[0].ThumbnailUrls.FirstOrDefault(), Album = new ImageAlbum { Items = items, Referer = null } };
        }

        var cands = Candidates(o);
        var images = ImageUrls(o);
        var cover = images.FirstOrDefault() ?? (Uri.TryCreate(S(o, "thumbnail") ?? "", UriKind.Absolute, out var cu) ? cu : null);
        if (cands.Count == 0)
        {
            if (images.Count == 0) throw new AppError("这条 Instagram 帖子里没有找到可下载的图片或视频。");
            return new VideoInfo { Platform = Platform.Instagram, Id = id, Title = title, CoverUrl = cover, PageUrl = pageUrl,
                Album = new ImageAlbum { Items = new() { new AlbumItem { ImageUrls = images, ThumbnailUrls = ThumbUrls(o) } }, Referer = null } };
        }
        return new VideoInfo { Platform = Platform.Instagram, Id = id, Title = title, CoverUrl = cover, PageUrl = pageUrl, Candidates = cands };
    }

    /// 单个视频的候选：yt-dlp format（视频流单独时和最佳音频合并；没有音轨时只下视频）
    static List<VideoCandidate> Candidates(JsonElement o)
    {
        var playable = new List<VideoCandidate>();
        var others = new List<VideoCandidate>();
        if (!o.TryGetProperty("formats", out var formats) || formats.ValueKind != JsonValueKind.Array) return playable;
        var seenUrls = new HashSet<string>();
        foreach (var f in formats.EnumerateArray())
        {
            var fid = S(f, "format_id");
            if (fid == null) continue;
            // 实测几个完整 mp4 格式（1/2/3）是同一个文件，只留一个
            if (S(f, "url") is string fu && !seenUrls.Add(fu)) continue;
            var vcodec = S(f, "vcodec");
            var acodec = S(f, "acodec");
            if (vcodec == "none") continue;   // 纯音频
            var spec = acodec == "none" ? $"{fid}+ba[ext=m4a]/{fid}+ba/{fid}" : fid;
            var c = CodecOf(vcodec);
            var cand = new VideoCandidate
            {
                Width = (int)(N(f, "width") ?? 0), Height = (int)(N(f, "height") ?? 0),
                Bitrate = (long)((N(f, "tbr") ?? N(f, "vbr") ?? 0) * 1000),
                IsH264 = c == Codec.H264 ? true : c == Codec.Unknown ? null : false,
                Label = fid, YtdlpFormat = spec,
            };
            (c == Codec.Other ? others : playable).Add(cand);
        }
        return playable.Count > 0 ? playable : others;
    }

    /// 多图帖子里的一项：视频取完整的 mp4 直链（不是 dash- 分段流；实测是 H.264，vcodec 和宽高都是 null），图片取原图
    static AlbumItem? AlbumItemOf(JsonElement e)
    {
        var thumbs = ThumbUrls(e);
        if (e.TryGetProperty("formats", out var formats) && formats.ValueKind == JsonValueKind.Array && formats.GetArrayLength() > 0)
        {
            var urls = formats.EnumerateArray()
                .Where(f =>
                {
                    var proto = S(f, "protocol") ?? "https";
                    var fid = S(f, "format_id") ?? "";
                    return (proto == "https" || proto == "http") && !fid.StartsWith("dash-")
                        && S(f, "vcodec") != "none" && CodecOf(S(f, "vcodec")) != Codec.Other
                        && Uri.TryCreate(S(f, "url") ?? "", UriKind.Absolute, out _);
                })
                .OrderByDescending(f => N(f, "width") ?? 0).ThenByDescending(f => N(f, "tbr") ?? 0)
                .Select(f => new Uri(S(f, "url")!)).ToList();
            if (urls.Count == 0) return null;
            return new AlbumItem { VideoUrls = urls, ThumbnailUrls = thumbs, Duration = N(e, "duration") };
        }
        var images = ImageUrls(e);
        return images.Count == 0 ? null : new AlbumItem { ImageUrls = images, ThumbnailUrls = thumbs };
    }

    /// 地址里 stp 参数的值，例如 dst-jpg_e35_tt6（原图）、dst-jpg_e35_p640x640_sh2.08_tt6
    static string Stp(Uri u)
    {
        foreach (var part in u.Query.TrimStart('?').Split('&'))
        {
            var kv = part.Split('=', 2);
            if (kv.Length == 2 && kv[0] == "stp") return Uri.UnescapeDataString(kv[1]);
        }
        return "";
    }

    sealed record Thumb(Uri Url, int Width, bool Resized, string Stp, int Index);

    static List<Thumb> Thumbnails(JsonElement o)
    {
        var list = new List<Thumb>();
        if (!o.TryGetProperty("thumbnails", out var arr) || arr.ValueKind != JsonValueKind.Array) return list;
        int i = 0;
        foreach (var t in arr.EnumerateArray())
        {
            if (Uri.TryCreate(S(t, "url") ?? "", UriKind.Absolute, out var u))
            {
                var stp = Stp(u);
                list.Add(new Thumb(u, (int)(N(t, "width") ?? 0), ResizedStp.IsMatch(stp), stp, i));
            }
            i++;
        }
        return list;
    }

    /// 原图优先（stp 里没有尺寸/裁剪标记、宽度最大；同等时取靠后的，实测原图在数组最后），其余作备用
    static List<Uri> ImageUrls(JsonElement o) =>
        Thumbnails(o).OrderBy(t => t.Resized).ThenByDescending(t => t.Width).ThenByDescending(t => t.Index)
            .Select(t => t.Url).DistinctBy(u => u.AbsoluteUri).ToList();

    /// 挑选窗口里的缩略图：用 640 左右的小图（p640x640 不裁剪），没有就用原图
    static List<Uri> ThumbUrls(JsonElement o)
    {
        var t = Thumbnails(o);
        var small = t.FirstOrDefault(x => x.Stp.Contains("p640x640")) ?? t.FirstOrDefault(x => x.Stp.Contains("p480x480"))
            ?? t.Where(x => x.Width is >= 240 and <= 1080).OrderBy(x => x.Width).FirstOrDefault();
        var list = new List<Uri>();
        if (small != null) list.Add(small.Url);
        list.AddRange(ImageUrls(o).Take(1));
        return list;
    }

    public static string ErrorText(string text)
    {
        var lines = text.Split('\n').Select(l => l.TrimEnd('\r')).Where(l => l.Length > 0).ToList();
        var err = lines.LastOrDefault(l => l.Contains("ERROR")) ?? lines.LastOrDefault() ?? "";
        var lower = err.ToLowerInvariant();
        if (lower.Contains("rate-limit") || lower.Contains("login page") || lower.Contains("429"))
            return "Instagram 暂时限制了不登录的访问（请求太频繁），请过一会儿再试。";
        if (lower.Contains("login") || lower.Contains("registered users") || lower.Contains("restricted"))
            return "这条内容需要登录 Instagram 才能查看（私密账号、限制级内容或快拍），云海去水印不支持登录下载。";
        if (lower.Contains("unable to download") || lower.Contains("timed out") || lower.Contains("connection"))
            return "网络连接失败，请检查网络（Instagram 在部分地区需要代理）。\n" + err;
        if (lower.Contains("not available") || lower.Contains("removed") || lower.Contains("404"))
            return "帖子不存在或已被删除。\n" + err;
        return err.Length == 0 ? "未知错误" : err;
    }
}
