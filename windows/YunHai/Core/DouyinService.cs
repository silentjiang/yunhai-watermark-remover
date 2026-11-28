using System.Net;
using System.Net.Http;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace YunHai;

public static class DouyinService
{
    /// 从链接中提取视频 ID（必要时跟随短链跳转）
    public static async Task<string> ResolveVideoId(Uri url, string userAgent, CancellationToken ct)
    {
        var id = IdFromUrl(url);
        if (id != null) return id;

        var visited = new List<Uri>();
        using var handler = new SocketsHttpHandler { AllowAutoRedirect = false, UseCookies = false };
        using var client = new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(15) };
        var current = url;
        try
        {
            for (int i = 0; i < 10; i++)
            {
                using var req = new HttpRequestMessage(HttpMethod.Get, current);
                req.Headers.TryAddWithoutValidation("User-Agent", userAgent);
                using var resp = await client.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, ct);
                var loc = resp.Headers.Location;
                if ((int)resp.StatusCode is >= 300 and < 400 && loc != null)
                {
                    current = loc.IsAbsoluteUri ? loc : new Uri(current, loc);
                    visited.Add(current);
                    if (IdFromUrl(current) is { } found) return found;
                    continue;
                }
                break;
            }
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
        catch (AppError) { throw; }
        catch (Exception ex)
        {
            if (visited.Count == 0)
                throw new AppError("无法打开抖音短链接：" + ex.Message);
        }
        foreach (var u in visited)
            if (IdFromUrl(u) is { } found) return found;
        throw new AppError("没能从链接中找到抖音视频 ID，请确认复制的是视频分享链接。");
    }

    /// 返回 null 表示 URL 里没有 ID；图文时抛错
    public static string? IdFromUrl(Uri url)
    {
        var s = url.ToString();
        if (Regex.IsMatch(s, @"/note/\d+") || Regex.IsMatch(s, @"/slides/\d+"))
            throw new AppError("这是抖音图文作品，暂不支持图文。");
        foreach (var p in new[] { @"/video/(\d+)", @"[?&]modal_id=(\d+)", @"[?&]aweme_id=(\d+)" })
        {
            var m = Regex.Match(s, p);
            if (m.Success) return m.Groups[1].Value;
        }
        return null;
    }

    /// 判断截获的响应是不是有效的视频详情（空响应 = 被风控，继续等）
    public static bool IsValidDetail(string body)
    {
        try
        {
            using var doc = JsonDocument.Parse(body);
            return doc.RootElement.ValueKind == JsonValueKind.Object
                && doc.RootElement.TryGetProperty("aweme_detail", out var d)
                && d.ValueKind == JsonValueKind.Object;
        }
        catch { return false; }
    }

    public static VideoInfo ParseDetail(string json, string id)
    {
        JsonElement detail;
        JsonDocument doc;
        try
        {
            doc = JsonDocument.Parse(json);
            if (!doc.RootElement.TryGetProperty("aweme_detail", out detail) || detail.ValueKind != JsonValueKind.Object)
                throw new Exception();
        }
        catch
        {
            throw new AppError("抖音返回的数据无法识别（可能视频已删除或需要登录）。");
        }
        using (doc)
        {
            if (detail.TryGetProperty("images", out var images) && images.ValueKind == JsonValueKind.Array && images.GetArrayLength() > 0)
                throw new AppError("这是抖音图文作品，暂不支持图文。");
            if (!detail.TryGetProperty("video", out var video) || video.ValueKind != JsonValueKind.Object)
                throw new AppError("抖音数据中没有视频信息。");

            var awemeId = Str(detail, "aweme_id") ?? id;
            var title = Str(detail, "desc") ?? "";
            Uri? cover = null;
            if (video.TryGetProperty("cover", out var c) && c.ValueKind == JsonValueKind.Object)
                cover = Urls(c).FirstOrDefault();

            var candidates = new List<VideoCandidate>();
            if (video.TryGetProperty("bit_rate", out var br) && br.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in br.EnumerateArray())
                {
                    if (item.ValueKind != JsonValueKind.Object) continue;
                    JsonElement addr = default;
                    bool hasAddr = item.TryGetProperty("play_addr", out addr) && addr.ValueKind == JsonValueKind.Object;
                    var list = hasAddr ? Urls(addr) : new List<Uri>();
                    if (list.Count == 0) continue;
                    var h265 = Int(item, "is_h265");
                    candidates.Add(new VideoCandidate
                    {
                        Width = (int)(Int(addr, "width") ?? 0),
                        Height = (int)(Int(addr, "height") ?? 0),
                        Bitrate = Int(item, "bit_rate") ?? 0,
                        IsH264 = h265.HasValue ? h265.Value == 0 : null,
                        Label = Str(item, "gear_name") ?? "",
                        Urls = list,
                    });
                }
            }
            // 注意：故意不使用 download_addr（带水印）
            if (candidates.Count == 0 && video.TryGetProperty("play_addr", out var pa) && pa.ValueKind == JsonValueKind.Object)
            {
                var list = Urls(pa);
                if (list.Count > 0)
                {
                    var h265 = Int(video, "is_h265");
                    candidates.Add(new VideoCandidate
                    {
                        Width = (int)(Int(pa, "width") ?? Int(video, "width") ?? 0),
                        Height = (int)(Int(pa, "height") ?? Int(video, "height") ?? 0),
                        Bitrate = 0,
                        IsH264 = h265.HasValue ? h265.Value == 0 : null,
                        Label = "play_addr",
                        Urls = list,
                    });
                }
            }
            if (candidates.Count == 0)
                throw new AppError("没有找到可用的无水印视频地址。");
            return new VideoInfo
            {
                Platform = Platform.Douyin,
                Id = awemeId,
                Title = title,
                CoverUrl = cover,
                PageUrl = new Uri($"https://www.douyin.com/video/{awemeId}"),
                Candidates = candidates,
            };
        }
    }

    static List<Uri> Urls(JsonElement addr)
    {
        var result = new List<Uri>();
        if (!addr.TryGetProperty("url_list", out var l) || l.ValueKind != JsonValueKind.Array) return result;
        foreach (var e in l.EnumerateArray())
        {
            if (e.ValueKind != JsonValueKind.String) continue;
            var s = e.GetString()!;
            // 先试 https 版本，再试原始地址
            if (s.StartsWith("http://") && Uri.TryCreate("https://" + s[7..], UriKind.Absolute, out var hu)) result.Add(hu);
            if (Uri.TryCreate(s, UriKind.Absolute, out var u)) result.Add(u);
        }
        return result;
    }

    static string? Str(JsonElement o, string k) =>
        o.ValueKind == JsonValueKind.Object && o.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;

    static long? Int(JsonElement o, string k)
    {
        if (o.ValueKind != JsonValueKind.Object || !o.TryGetProperty(k, out var v)) return null;
        switch (v.ValueKind)
        {
            case JsonValueKind.Number:
                if (v.TryGetInt64(out var i)) return i;
                return (long)v.GetDouble();
            case JsonValueKind.String:
                return long.TryParse(v.GetString(), out var j) ? j : null;
            default: return null;
        }
    }


    public static async Task Download(IEnumerable<Uri> urls, string dest, string userAgent, string cookies,
                                      Action<double> progress, CancellationToken ct)
    {
        Exception last = new DownloadError(DownloadErrorText.Other);
        foreach (var u in urls)
        {
            ct.ThrowIfCancellationRequested();
            using var req = new HttpRequestMessage(HttpMethod.Get, u);
            req.Headers.TryAddWithoutValidation("Referer", "https://www.douyin.com/");
            req.Headers.TryAddWithoutValidation("User-Agent", userAgent);
            if (!string.IsNullOrEmpty(cookies)) req.Headers.TryAddWithoutValidation("Cookie", cookies);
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
        // 所有地址都试过了：用最后一个地址的错误原因
        throw DownloadError.FromException(last);
    }
}
