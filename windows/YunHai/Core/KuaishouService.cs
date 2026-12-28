using System.Net.Http;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace YunHai;

/// <summary>
/// 快手：不登录，打开手机版作品页 m.kuaishou.com/fw/photo/&lt;id&gt;，从页面里的 window.INIT_STATE 取视频地址。
/// 与 Mac 版 KuaishouService.swift 一致。实测（2026-12-28）：manifest 里各清晰度（最高 1080P HEVC、720P H.264）都没有水印。
/// </summary>
public static class KuaishouService
{
    public const string MobileUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1";
    const string DesktopUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36 Edg/142.0.0.0";
    const string Referer = "https://m.kuaishou.com/";
    const int MaxAttempts = 3;

    static readonly Regex PathId = new(@"/(?:short-video|fw/photo|photo)/([A-Za-z0-9_-]+)", RegexOptions.Compiled);
    static readonly Regex SafeId = new(@"^[A-Za-z0-9_-]+$", RegexOptions.Compiled);

    public static async Task<VideoInfo> FetchInfo(Uri url, CancellationToken ct)
    {
        var id = await ResolvePhotoId(url, ct);
        var html = await FetchPage(id, ct);
        return Parse(html, id);
    }

    /// 从链接里直接取作品 ID；取不到返回 null
    public static string? IdFromUrl(Uri url)
    {
        var m = PathId.Match(url.ToString());
        if (m.Success) return m.Groups[1].Value;
        var query = url.Query.TrimStart('?');
        foreach (var key in new[] { "shareObjectId", "photoId" })
        {
            foreach (var part in query.Split('&'))
            {
                var kv = part.Split('=', 2);
                if (kv.Length == 2 && kv[0] == key)
                {
                    var v = Uri.UnescapeDataString(kv[1]);
                    if (v.Length > 0 && SafeId.IsMatch(v)) return v;
                }
            }
        }
        return null;
    }

    /// 分享短链：用桌面 UA 请求、不自动跳转，从跳转地址里取 ID（手机 UA 会跳到 m.gifshow.com，实测常连不上）
    public static async Task<string> ResolvePhotoId(Uri url, CancellationToken ct)
    {
        if (IdFromUrl(url) is { } direct) return direct;
        using var handler = new SocketsHttpHandler { AllowAutoRedirect = false, UseCookies = false };
        using var client = new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(20) };
        var current = url;
        try
        {
            for (int i = 0; i < 6; i++)
            {
                using var req = new HttpRequestMessage(HttpMethod.Get, current);
                req.Headers.TryAddWithoutValidation("User-Agent", DesktopUserAgent);
                using var resp = await client.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, ct);
                var loc = resp.Headers.Location;
                if ((int)resp.StatusCode is >= 300 and < 400 && loc != null)
                {
                    current = loc.IsAbsoluteUri ? loc : new Uri(current, loc);
                    if (IdFromUrl(current) is { } found) return found;
                    continue;
                }
                break;
            }
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
        catch (Exception ex)
        {
            throw new AppError("打开快手链接失败：" + ex.Message + "（请检查网络）");
        }
        throw new AppError("没能从链接中找到快手作品 ID，请确认复制的是快手作品的分享链接。");
    }

    static async Task<string> FetchPage(string id, CancellationToken ct)
    {
        var pageUrl = new Uri($"https://m.kuaishou.com/fw/photo/{id}");
        Exception last = new AppError("打开快手作品页失败，请稍后重试。");
        for (int attempt = 1; attempt <= MaxAttempts; attempt++)
        {
            ct.ThrowIfCancellationRequested();
            try
            {
                using var req = new HttpRequestMessage(HttpMethod.Get, pageUrl);
                req.Headers.TryAddWithoutValidation("User-Agent", MobileUserAgent);
                using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
                cts.CancelAfter(TimeSpan.FromSeconds(20));
                using var resp = await HttpDownloader.Client.SendAsync(req, cts.Token);
                var html = await resp.Content.ReadAsStringAsync(cts.Token);
                if ((int)resp.StatusCode == 200 && html.Contains("INIT_STATE")) return html;
                last = new AppError($"快手作品页没有返回数据（HTTP {(int)resp.StatusCode}），请稍后重试。");
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
            catch (Exception ex)
            {
                last = new AppError("打开快手作品页失败：" + (ex is OperationCanceledException ? "连接超时" : ex.Message) + "（请检查网络）");
            }
            if (attempt < MaxAttempts) await Task.Delay(TimeSpan.FromSeconds(attempt), ct);
        }
        throw last;
    }

    /// 取出 window.INIT_STATE 的 JSON 文本
    public static string? InitState(string html)
    {
        var m = Regex.Match(html, @"window\.INIT_STATE\s*=\s*");
        if (!m.Success) return null;
        int start = m.Index + m.Length;
        int end = html.IndexOf("</script>", start, StringComparison.Ordinal);
        if (end < 0) return null;
        return html[start..end].Trim().TrimEnd(';').Trim();
    }

    /// 找含 mainMvUrls 或 manifest 的作品对象（外层键名是混淆过的，不能写死）
    static JsonElement? FindPhoto(JsonElement e, int depth = 0)
    {
        if (depth > 12) return null;
        if (e.ValueKind == JsonValueKind.Object)
        {
            bool media = e.TryGetProperty("manifest", out _) || e.TryGetProperty("mainMvUrls", out _);
            if (media && (e.TryGetProperty("photoType", out _) || e.TryGetProperty("caption", out _))) return e;
            if (e.TryGetProperty("photo", out var p) && p.ValueKind == JsonValueKind.Object
                && (p.TryGetProperty("manifest", out _) || p.TryGetProperty("mainMvUrls", out _))) return p;
            foreach (var prop in e.EnumerateObject())
                if (FindPhoto(prop.Value, depth + 1) is { } found) return found;
        }
        else if (e.ValueKind == JsonValueKind.Array)
        {
            foreach (var v in e.EnumerateArray())
                if (FindPhoto(v, depth + 1) is { } found) return found;
        }
        return null;
    }

    public static VideoInfo Parse(string html, string id)
    {
        var text = InitState(html) ?? throw new AppError("快手页面结构可能变了，没有找到作品数据。");
        JsonDocument doc;
        try { doc = JsonDocument.Parse(text); }
        catch { throw new AppError("快手页面结构可能变了，没有找到作品数据。"); }
        using (doc)
        {
            var photo = FindPhoto(doc.RootElement)
                ?? throw new AppError("没有找到这个快手作品的数据，可能作品已删除、不公开，或需要登录才能看。");

            var candidates = new List<VideoCandidate>();
            if (photo.TryGetProperty("manifest", out var manifest) && manifest.ValueKind == JsonValueKind.Object
                && manifest.TryGetProperty("adaptationSet", out var sets) && sets.ValueKind == JsonValueKind.Array)
            {
                foreach (var set in sets.EnumerateArray())
                {
                    if (!set.TryGetProperty("representation", out var reps) || reps.ValueKind != JsonValueKind.Array) continue;
                    foreach (var rep in reps.EnumerateArray())
                    {
                        if (rep.TryGetProperty("hidden", out var h) && h.ValueKind == JsonValueKind.True) continue;
                        var urls = new List<Uri>();
                        if (Str(rep, "url") is { } s && Uri.TryCreate(s, UriKind.Absolute, out var u)) urls.Add(u);
                        if (rep.TryGetProperty("backupUrl", out var bk) && bk.ValueKind == JsonValueKind.Array)
                            foreach (var b in bk.EnumerateArray())
                                if (b.ValueKind == JsonValueKind.String && Uri.TryCreate(b.GetString(), UriKind.Absolute, out var bu)) urls.Add(bu);
                        if (urls.Count == 0) continue;
                        var codec = Str(rep, "videoCodec")?.ToLowerInvariant();
                        candidates.Add(new VideoCandidate
                        {
                            Width = (int)(Num(rep, "width") ?? 0),
                            Height = (int)(Num(rep, "height") ?? 0),
                            Bitrate = Num(rep, "avgBitrate") ?? 0,
                            IsH264 = codec == null ? null : codec is "avc" or "h264",
                            Label = Str(rep, "qualityType") ?? "",
                            Urls = urls,
                        });
                    }
                }
            }
            var main = CdnUrls(photo, "mainMvUrls");
            if (candidates.Count == 0 && main.Count > 0)
            {
                // 没有 manifest 时退回 mainMvUrls（实测是 720P H.264）
                candidates.Add(new VideoCandidate
                {
                    Width = (int)(Num(photo, "width") ?? 0),
                    Height = (int)(Num(photo, "height") ?? 0),
                    Label = "main",
                    Urls = main,
                });
            }
            if (candidates.Count == 0)
            {
                var type = Str(photo, "photoType") ?? "";
                bool single = photo.TryGetProperty("singlePicture", out var sp) && sp.ValueKind == JsonValueKind.True;
                if (type != "VIDEO" || single) throw new AppError("这是快手图集/图片作品，暂不支持。");
                throw new AppError("没有找到可下载的视频地址。");
            }
            return new VideoInfo
            {
                Platform = Platform.Kuaishou,
                Id = id,
                Title = Str(photo, "caption") ?? "",
                CoverUrl = CdnUrls(photo, "coverUrls").FirstOrDefault(),
                PageUrl = new Uri($"https://www.kuaishou.com/short-video/{id}"),
                Candidates = candidates,
            };
        }
    }

    static List<Uri> CdnUrls(JsonElement o, string key)
    {
        var r = new List<Uri>();
        if (!o.TryGetProperty(key, out var a) || a.ValueKind != JsonValueKind.Array) return r;
        foreach (var x in a.EnumerateArray())
            if (Str(x, "url") is { } s && Uri.TryCreate(s, UriKind.Absolute, out var u)) r.Add(u);
        return r;
    }

    static string? Str(JsonElement o, string k) =>
        o.ValueKind == JsonValueKind.Object && o.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;

    static long? Num(JsonElement o, string k)
    {
        if (o.ValueKind != JsonValueKind.Object || !o.TryGetProperty(k, out var v)) return null;
        if (v.ValueKind == JsonValueKind.Number && v.TryGetInt64(out var n)) return n;
        if (v.ValueKind == JsonValueKind.Number) return (long)v.GetDouble();
        if (v.ValueKind == JsonValueKind.String && long.TryParse(v.GetString(), out var s)) return s;
        return null;
    }

    /// 依次尝试主地址、备用地址。地址带签名，不带 Cookie
    public static async Task Download(IEnumerable<Uri> urls, string dest, Action<double> progress, CancellationToken ct)
    {
        Exception last = new DownloadError(DownloadErrorText.Other);
        foreach (var u in urls)
        {
            ct.ThrowIfCancellationRequested();
            using var req = new HttpRequestMessage(HttpMethod.Get, u);
            req.Headers.TryAddWithoutValidation("Referer", Referer);
            req.Headers.TryAddWithoutValidation("User-Agent", MobileUserAgent);
            try
            {
                await HttpDownloader.Download(req, dest, progress, ct);
                return;
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
            catch (Exception ex)
            {
                last = ex;
                progress(0);
            }
        }
        throw DownloadError.FromException(last);
    }
}
