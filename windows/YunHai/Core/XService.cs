using System.Net;
using System.Net.Http;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace YunHai;

/// <summary>
/// X（Twitter）：不登录，用网页版的游客接口（和内置 yt-dlp 相同的 TweetResultByRestId）取帖子里的图片和视频。
/// 与 Mac 版 XService.swift 一致。实测（2026-12-28）：视频 mp4 直链最高 4K、H.264，没有水印；图片加 name=orig 是原图。
/// 敏感内容和受保护账号的帖子需要登录，不支持。
/// </summary>
public static class XService
{
    const string Bearer = "AAAAAAAAAAAAAAAAAAAAANRILgAAAAAAnNwIzUejRCOuH5E6I8xnZz4puTs%3D1Zv7ttfk8LF81IUq16cHjhLTvJu4FA33AGWWjCpTnA";
    const string Endpoint = "https://x.com/i/api/graphql/2ICDjqPd81tulZcYrtpTuQ/TweetResultByRestId";
    public const string UserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";

    static readonly Regex StatusId = new(@"/(?:status|statuses)/(\d+)", RegexOptions.Compiled);
    static readonly Regex TrailingTco = new(@"\s*https://t\.co/\w+\s*$", RegexOptions.Compiled);
    static readonly Regex Dimensions = new(@"/(\d+)x(\d+)/", RegexOptions.Compiled);

    public static string? TweetId(Uri url)
    {
        var m = StatusId.Match(url.ToString());
        return m.Success ? m.Groups[1].Value : null;
    }

    public static async Task<VideoInfo> FetchInfo(Uri url, CancellationToken ct)
    {
        var id = TweetId(url) ?? throw new AppError("没能从链接中找到 X 帖子编号，请复制帖子本身的链接（x.com/…/status/数字）。");
        // 单独的会话：不带也不留下任何其他网站的 cookie；X 在这次解析里发的匿名会话 cookie 只在这里用
        using var handler = new SocketsHttpHandler { UseCookies = true, CookieContainer = new CookieContainer(),
            AutomaticDecompression = DecompressionMethods.All };
        using var client = new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(20) };
        var token = await GuestToken(client, ct);
        var json = await GraphQL(client, id, token, ct);
        return Parse(json, id, url);
    }

    static HttpRequestMessage Request(HttpMethod method, string url, string? token)
    {
        var req = new HttpRequestMessage(method, url);
        req.Headers.TryAddWithoutValidation("Authorization", "Bearer " + Bearer);
        req.Headers.TryAddWithoutValidation("User-Agent", UserAgent);
        req.Headers.TryAddWithoutValidation("Accept-Language", "en-US,en;q=0.9");
        if (token != null) req.Headers.TryAddWithoutValidation("x-guest-token", token);
        return req;
    }

    static async Task<(string Body, int Status)> Send(HttpClient client, HttpRequestMessage req, CancellationToken ct)
    {
        try
        {
            using var resp = await client.SendAsync(req, ct);
            return (await resp.Content.ReadAsStringAsync(ct), (int)resp.StatusCode);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
        catch (Exception ex)
        {
            throw new AppError("连接 X 失败：" + (ex is OperationCanceledException ? "连接超时" : ex.Message) + "\n（X 在部分地区需要代理，请检查网络）");
        }
    }

    static AppError RateLimited => new("X 暂时限制了访问（请求太频繁），请过一会儿再试。");

    static async Task<string> GuestToken(HttpClient client, CancellationToken ct)
    {
        using var req = Request(HttpMethod.Post, "https://api.x.com/1.1/guest/activate.json", null);
        req.Content = new StringContent("", System.Text.Encoding.UTF8, "application/x-www-form-urlencoded");
        var (body, status) = await Send(client, req, ct);
        if (status == 429) throw RateLimited;
        try
        {
            var token = JsonNode.Parse(body)?["guest_token"]?.GetValue<string>();
            if (!string.IsNullOrEmpty(token)) return token;
        }
        catch { }
        throw new AppError($"X 没有返回游客凭证（HTTP {status}），请稍后重试。");
    }

    static async Task<JsonNode> GraphQL(HttpClient client, string id, string token, CancellationToken ct)
    {
        var variables = new JsonObject { ["tweetId"] = id, ["withCommunity"] = false, ["includePromotedContent"] = false, ["withVoice"] = false };
        var on = new[] { "creator_subscriptions_tweet_preview_api_enabled", "tweetypie_unmention_optimization_enabled",
            "responsive_web_edit_tweet_api_enabled", "graphql_is_translatable_rweb_tweet_is_translatable_enabled",
            "view_counts_everywhere_api_enabled", "longform_notetweets_consumption_enabled",
            "freedom_of_speech_not_reach_fetch_enabled", "standardized_nudges_misinfo",
            "tweet_with_visibility_results_prefer_gql_limited_actions_policy_enabled",
            "longform_notetweets_rich_text_read_enabled", "longform_notetweets_inline_media_enabled",
            "responsive_web_graphql_exclude_directive_enabled", "responsive_web_graphql_timeline_navigation_enabled" };
        var off = new[] { "responsive_web_twitter_article_tweet_consumption_enabled", "tweet_awards_web_tipping_enabled",
            "verified_phone_label_enabled", "responsive_web_media_download_video_enabled",
            "responsive_web_graphql_skip_user_profile_image_extensions_enabled", "responsive_web_enhance_cards_enabled" };
        var features = new JsonObject();
        foreach (var k in on) features[k] = true;
        foreach (var k in off) features[k] = false;
        var toggles = new JsonObject { ["withArticleRichContentState"] = false };
        string Q(JsonNode n) => Uri.EscapeDataString(n.ToJsonString());
        var url = $"{Endpoint}?variables={Q(variables)}&features={Q(features)}&fieldToggles={Q(toggles)}";
        using var req = Request(HttpMethod.Get, url, token);
        var (body, status) = await Send(client, req, ct);
        if (status == 429) throw RateLimited;
        JsonNode? obj;
        try { obj = JsonNode.Parse(body); }
        catch { obj = null; }
        if (obj is not JsonObject o) throw new AppError($"X 返回的数据无法识别（HTTP {status}），请稍后重试。");
        if (o["data"] == null && o["errors"] is JsonArray errors)
        {
            var msg = string.Join("；", errors.Select(e => Str(e?["message"])).Where(s => !string.IsNullOrEmpty(s)));
            throw new AppError("X 返回错误：" + (msg.Length == 0 ? $"HTTP {status}" : msg));
        }
        return o;
    }

    static string? Str(JsonNode? n) => n is JsonValue v && v.TryGetValue<string>(out var s) ? s : null;
    static long? Num(JsonNode? n) => n is JsonValue v && v.TryGetValue<double>(out var d) ? (long)d : null;

    public static VideoInfo Parse(JsonNode json, string id, Uri pageUrl)
    {
        var result = json["data"]?["tweetResult"]?["result"]
            ?? throw new AppError("没有找到这条帖子（可能已删除、链接不完整，或需要登录才能查看）。");
        switch (Str(result["__typename"]))
        {
            case "TweetUnavailable":
                var reason = Str(result["reason"]) ?? "";
                if (reason.StartsWith("Nsfw")) throw new AppError("这条帖子被 X 标为敏感内容，需要登录才能查看，云海去水印不支持登录下载。");
                if (reason == "Protected") throw new AppError("这是受保护账号的帖子，需要登录并关注才能查看，无法下载。");
                throw new AppError($"这条帖子无法查看（{(reason.Length == 0 ? "X 未说明原因" : reason)}）。");
            case "TweetTombstone":
                throw new AppError("这条帖子已被删除或无法查看。");
            case "TweetWithVisibilityResults":
                result = result["tweet"] ?? result;
                break;
        }
        if (result["tombstone"] != null) throw new AppError("这条帖子已被删除或无法查看。");
        var legacy = result["legacy"];
        var noteSource = result;
        // 转发：取原帖
        if (legacy?["retweeted_status_result"]?["result"] is JsonNode rt)
        {
            var inner = Str(rt["__typename"]) == "TweetWithVisibilityResults" ? (rt["tweet"] ?? rt) : rt;
            if (inner["legacy"] is JsonNode l) { legacy = l; noteSource = inner; }
        }

        // 正文：长帖在 note_tweet 里；去掉结尾指向媒体本身的 t.co 链接
        var text = Str(noteSource["note_tweet"]?["note_tweet_results"]?["result"]?["text"]) ?? Str(legacy?["full_text"]) ?? "";
        text = TrailingTco.Replace(text, "").Replace("&amp;", "&").Replace("&lt;", "<").Replace("&gt;", ">");

        var items = new List<AlbumItem>();
        var videos = new List<List<VideoCandidate>>();
        Uri? cover = null;
        if (legacy?["extended_entities"]?["media"] is JsonArray media)
        {
            foreach (var m in media)
            {
                if (m == null) continue;
                var type = Str(m["type"]) ?? "";
                var b = Str(m["media_url_https"]) ?? "";
                if (cover == null && Uri.TryCreate(b, UriKind.Absolute, out var cu)) cover = cu;
                if (type == "photo")
                {
                    var urls = PhotoUrls(b, null);
                    if (urls.Count == 0) continue;
                    items.Add(new AlbumItem { ImageUrls = urls, ThumbnailUrls = PhotoUrls(b, "small") });
                }
                else if (type is "video" or "animated_gif")
                {
                    var cands = VideoCandidates(m);
                    var best = cands.OrderByDescending(c => c.Pixels).ThenByDescending(c => c.Bitrate).FirstOrDefault();
                    if (best == null) continue;
                    videos.Add(cands);
                    var ms = Num(m["video_info"]?["duration_millis"]);
                    items.Add(new AlbumItem { VideoUrls = best.Urls, ThumbnailUrls = PhotoUrls(b, "small"),
                        Duration = ms.HasValue ? ms.Value / 1000.0 : null });
                }
            }
        }
        if (items.Count == 0) throw new AppError("这条帖子里没有图片或视频。");
        // 只有一个视频：当作普通视频，可以选清晰度、导出音频
        if (items.Count == 1 && videos.Count == 1)
            return new VideoInfo { Platform = Platform.X, Id = id, Title = text, CoverUrl = cover, PageUrl = pageUrl, Candidates = videos[0] };
        return new VideoInfo { Platform = Platform.X, Id = id, Title = text, CoverUrl = cover, PageUrl = pageUrl,
            Album = new ImageAlbum { Items = items, Referer = null } };
    }

    /// https://pbs.twimg.com/media/XXXX.jpg → 原图 ?format=jpg&amp;name=orig，再退回 large 和原地址
    public static List<Uri> PhotoUrls(string b, string? size)
    {
        var list = new List<Uri>();
        if (!Uri.TryCreate(b, UriKind.Absolute, out var u)) return list;
        var ext = Path.GetExtension(u.AbsolutePath).TrimStart('.').ToLowerInvariant();
        var stem = ext.Length == 0 ? b : b[..^(ext.Length + 1)];
        if (ext.Length == 0) ext = "jpg";
        foreach (var name in size != null ? new[] { size } : new[] { "orig", "large" })
            if (Uri.TryCreate($"{stem}?format={ext}&name={name}", UriKind.Absolute, out var x)) list.Add(x);
        if (size == null) list.Add(u);
        return list;
    }

    static List<VideoCandidate> VideoCandidates(JsonNode m)
    {
        var list = new List<VideoCandidate>();
        if (m["video_info"]?["variants"] is not JsonArray variants) return list;
        foreach (var v in variants)
        {
            if (Str(v?["content_type"]) != "video/mp4" || Str(v?["url"]) is not string s
                || !Uri.TryCreate(s, UriKind.Absolute, out var url)) continue;
            int w = 0, h = 0;
            var d = Dimensions.Match(s);
            if (d.Success) { w = int.Parse(d.Groups[1].Value); h = int.Parse(d.Groups[2].Value); }
            else { w = (int)(Num(m["original_info"]?["width"]) ?? 0); h = (int)(Num(m["original_info"]?["height"]) ?? 0); }
            // X 的 mp4 直链都是 H.264
            list.Add(new VideoCandidate { Width = w, Height = h, Bitrate = Num(v?["bitrate"]) ?? 0, IsH264 = true,
                Label = w > 0 ? $"{Math.Min(w, h)}p" : "mp4", Urls = new List<Uri> { url } });
        }
        return list;
    }

    /// 下载 mp4 / 图片直链：不带 cookie、不带 Referer
    public static Task Download(IEnumerable<Uri> urls, string dest, Action<double> progress, CancellationToken ct) =>
        DirectDownload(urls, dest, null, UserAgent, progress, ct);

    /// 直链下载：依次尝试各地址（不带 cookie）
    public static async Task DirectDownload(IEnumerable<Uri> urls, string dest, string? referer, string userAgent,
                                            Action<double> progress, CancellationToken ct)
    {
        Exception last = new DownloadError(DownloadErrorText.Other);
        foreach (var u in urls)
        {
            ct.ThrowIfCancellationRequested();
            using var req = new HttpRequestMessage(HttpMethod.Get, u);
            if (referer != null) req.Headers.TryAddWithoutValidation("Referer", referer);
            req.Headers.TryAddWithoutValidation("User-Agent", userAgent);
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
