import Foundation

/// X（Twitter）：不登录，用网页版的游客接口（和内置 yt-dlp 相同的 TweetResultByRestId）取帖子里的图片和视频。
/// 实测（2026-12-28）：视频的 mp4 直链最高 4K、H.264，没有水印；图片加 name=orig 是原图。
/// 敏感内容和受保护账号的帖子需要登录，不支持。
enum XService {
    private static let bearer = "AAAAAAAAAAAAAAAAAAAAANRILgAAAAAAnNwIzUejRCOuH5E6I8xnZz4puTs%3D1Zv7ttfk8LF81IUq16cHjhLTvJu4FA33AGWWjCpTnA"
    private static let endpoint = "https://x.com/i/api/graphql/2ICDjqPd81tulZcYrtpTuQ/TweetResultByRestId"
    static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    static func fetchInfo(url: URL) async throws -> VideoInfo {
        guard let id = tweetID(url) else {
            throw AppError("没能从链接中找到 X 帖子编号，请复制帖子本身的链接（x.com/…/status/数字）。")
        }
        let session = makeSession()
        defer { session.finishTasksAndInvalidate() }
        let token = try await guestToken(session)
        let json = try await graphQL(session, id: id, token: token)
        return try parse(json, id: id, pageURL: url)
    }

    static func tweetID(_ url: URL) -> String? {
        let s = url.absoluteString
        guard let re = try? NSRegularExpression(pattern: #"/(?:status|statuses)/(\d+)"#),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    /// 单独的会话：不带也不留下任何其他网站的 cookie；X 在这次解析里发的匿名会话 cookie 只在这个会话里用
    private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }

    private static func request(_ url: URL, token: String?) -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        if let token { req.setValue(token, forHTTPHeaderField: "x-guest-token") }
        return req
    }

    private static func send(_ session: URLSession, _ req: URLRequest) async throws -> (Data, Int) {
        do {
            let (data, resp) = try await session.data(for: req)
            return (data, (resp as? HTTPURLResponse)?.statusCode ?? 0)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw AppError("连接 X 失败：\(error.localizedDescription)\n（X 在部分地区需要代理，请检查网络）")
        }
    }

    private static func guestToken(_ session: URLSession) async throws -> String {
        var req = request(URL(string: "https://api.x.com/1.1/guest/activate.json")!, token: nil)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data()
        let (data, status) = try await send(session, req)
        if status == 429 { throw rateLimited }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = obj["guest_token"] as? String, !token.isEmpty else {
            throw AppError("X 没有返回游客凭证（HTTP \(status)），请稍后重试。")
        }
        return token
    }

    private static let rateLimited = AppError("X 暂时限制了访问（请求太频繁），请过一会儿再试。")

    private static func graphQL(_ session: URLSession, id: String, token: String) async throws -> [String: Any] {
        let variables: [String: Any] = ["tweetId": id, "withCommunity": false,
                                        "includePromotedContent": false, "withVoice": false]
        let featureOn = ["creator_subscriptions_tweet_preview_api_enabled", "tweetypie_unmention_optimization_enabled",
                         "responsive_web_edit_tweet_api_enabled", "graphql_is_translatable_rweb_tweet_is_translatable_enabled",
                         "view_counts_everywhere_api_enabled", "longform_notetweets_consumption_enabled",
                         "freedom_of_speech_not_reach_fetch_enabled", "standardized_nudges_misinfo",
                         "tweet_with_visibility_results_prefer_gql_limited_actions_policy_enabled",
                         "longform_notetweets_rich_text_read_enabled", "longform_notetweets_inline_media_enabled",
                         "responsive_web_graphql_exclude_directive_enabled",
                         "responsive_web_graphql_timeline_navigation_enabled"]
        let featureOff = ["responsive_web_twitter_article_tweet_consumption_enabled", "tweet_awards_web_tipping_enabled",
                          "verified_phone_label_enabled", "responsive_web_media_download_video_enabled",
                          "responsive_web_graphql_skip_user_profile_image_extensions_enabled",
                          "responsive_web_enhance_cards_enabled"]
        var features: [String: Any] = [:]
        featureOn.forEach { features[$0] = true }
        featureOff.forEach { features[$0] = false }
        func compact(_ o: Any) -> String {
            let d = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data()
            return String(decoding: d, as: UTF8.self)
        }
        var c = URLComponents(string: endpoint)!
        c.queryItems = [URLQueryItem(name: "variables", value: compact(variables)),
                        URLQueryItem(name: "features", value: compact(features)),
                        URLQueryItem(name: "fieldToggles", value: compact(["withArticleRichContentState": false]))]
        // URLComponents 不转义 JSON 里的 : , 等字符，X 可以接受；但 + 要转义，否则会被当成空格
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        let (data, status) = try await send(session, request(c.url!, token: token))
        if status == 429 { throw rateLimited }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AppError("X 返回的数据无法识别（HTTP \(status)），请稍后重试。")
        }
        if let errors = obj["errors"] as? [[String: Any]], obj["data"] == nil {
            let msg = errors.compactMap { $0["message"] as? String }.joined(separator: "；")
            throw AppError("X 返回错误：\(msg.isEmpty ? "HTTP \(status)" : msg)")
        }
        return obj
    }

    // MARK: - 解析

    static func parse(_ json: [String: Any], id: String, pageURL: URL) throws -> VideoInfo {
        let data = json["data"] as? [String: Any]
        guard var result = (data?["tweetResult"] as? [String: Any])?["result"] as? [String: Any] else {
            throw AppError("没有找到这条帖子（可能已删除、链接不完整，或需要登录才能查看）。")
        }
        switch result["__typename"] as? String {
        case "TweetUnavailable":
            let reason = result["reason"] as? String ?? ""
            if reason.hasPrefix("Nsfw") { throw AppError("这条帖子被 X 标为敏感内容，需要登录才能查看，云海去水印不支持登录下载。") }
            if reason == "Protected" { throw AppError("这是受保护账号的帖子，需要登录并关注才能查看，无法下载。") }
            throw AppError("这条帖子无法查看（\(reason.isEmpty ? "X 未说明原因" : reason)）。")
        case "TweetTombstone":
            throw AppError("这条帖子已被删除或无法查看。")
        case "TweetWithVisibilityResults":
            result = result["tweet"] as? [String: Any] ?? result
        default: break
        }
        if result["tombstone"] != nil { throw AppError("这条帖子已被删除或无法查看。") }
        var legacy = result["legacy"] as? [String: Any] ?? [:]
        var noteSource = result
        // 转发：取原帖
        if let rt = (legacy["retweeted_status_result"] as? [String: Any])?["result"] as? [String: Any] {
            let inner = (rt["__typename"] as? String) == "TweetWithVisibilityResults" ? (rt["tweet"] as? [String: Any] ?? rt) : rt
            if let l = inner["legacy"] as? [String: Any] { legacy = l; noteSource = inner }
        }

        // 正文：长帖在 note_tweet 里；去掉结尾指向媒体本身的 t.co 链接
        var text = (((noteSource["note_tweet"] as? [String: Any])?["note_tweet_results"] as? [String: Any])?["result"]
                    as? [String: Any])?["text"] as? String ?? (legacy["full_text"] as? String ?? "")
        if let re = try? NSRegularExpression(pattern: #"\s*https://t\.co/\w+\s*$"#) {
            text = re.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        }
        text = text.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")

        let media = ((legacy["extended_entities"] as? [String: Any])?["media"] as? [[String: Any]]) ?? []
        var items: [AlbumItem] = []
        var videos: [[VideoCandidate]] = []
        for m in media {
            let type = m["type"] as? String ?? ""
            let base = m["media_url_https"] as? String ?? ""
            if type == "photo" {
                let urls = photoURLs(base)
                guard !urls.isEmpty else { continue }
                items.append(AlbumItem(imageURLs: urls, videoURLs: [], thumbnailURLs: photoURLs(base, size: "small")))
            } else if type == "video" || type == "animated_gif" {
                let cands = videoCandidates(m)
                guard let best = cands.max(by: { ($0.pixels, $0.bitrate) < ($1.pixels, $1.bitrate) }),
                      case .urls(let u) = best.source else { continue }
                videos.append(cands)
                let duration = ((m["video_info"] as? [String: Any])?["duration_millis"] as? Double).map { $0 / 1000 }
                items.append(AlbumItem(imageURLs: [], videoURLs: u, thumbnailURLs: photoURLs(base, size: "small"),
                                       duration: duration))
            }
        }
        guard !items.isEmpty else {
            throw AppError("这条帖子里没有图片或视频。")
        }
        let cover = media.first.flatMap { ($0["media_url_https"] as? String).flatMap(URL.init(string:)) }
        // 只有一个视频：当作普通视频，可以选清晰度、导出音频
        if items.count == 1, let cands = videos.first {
            return VideoInfo(platform: .x, id: id, title: text, coverURL: cover, pageURL: pageURL, candidates: cands)
        }
        var info = VideoInfo(platform: .x, id: id, title: text, coverURL: cover, pageURL: pageURL, candidates: [])
        info.album = ImageAlbum(items: items, musicURLs: [], referer: nil)
        return info
    }

    /// https://pbs.twimg.com/media/XXXX.jpg → 原图 ?format=jpg&name=orig，再退回 large 和原地址
    static func photoURLs(_ base: String, size: String? = nil) -> [URL] {
        guard let u = URL(string: base) else { return [] }
        let ext = u.pathExtension.isEmpty ? "jpg" : u.pathExtension.lowercased()
        let stem = u.pathExtension.isEmpty ? base : String(base.dropLast(ext.count + 1))
        let names = size.map { [$0] } ?? ["orig", "large"]
        return names.compactMap { URL(string: "\(stem)?format=\(ext)&name=\($0)") } + (size == nil ? [u] : [])
    }

    static func videoCandidates(_ m: [String: Any]) -> [VideoCandidate] {
        let variants = ((m["video_info"] as? [String: Any])?["variants"] as? [[String: Any]]) ?? []
        var out: [VideoCandidate] = []
        for v in variants {
            guard (v["content_type"] as? String) == "video/mp4",
                  let s = v["url"] as? String, let url = URL(string: s) else { continue }
            let bitrate = (v["bitrate"] as? Int) ?? 0
            var w = 0, h = 0
            if let re = try? NSRegularExpression(pattern: #"/(\d+)x(\d+)/"#),
               let mm = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
               let rw = Range(mm.range(at: 1), in: s), let rh = Range(mm.range(at: 2), in: s) {
                w = Int(s[rw]) ?? 0; h = Int(s[rh]) ?? 0
            } else if let info = m["original_info"] as? [String: Any] {
                w = info["width"] as? Int ?? 0; h = info["height"] as? Int ?? 0
            }
            // X 的 mp4 直链都是 H.264
            out.append(VideoCandidate(width: w, height: h, bitrate: bitrate, isH264: true,
                                      label: w > 0 ? "\(min(w, h))p" : "mp4", source: .urls([url])))
        }
        return out
    }

    /// 下载 mp4 / 图片直链：不带 cookie、不带 Referer
    static func download(urls: [URL], to dest: URL,
                         progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        try await DirectDownload.fetch(urls, to: dest, referer: nil, userAgent: userAgent, progress: progress)
    }
}

/// 直链下载：依次尝试各地址（不带 cookie）
enum DirectDownload {
    static func fetch(_ urls: [URL], to dest: URL, referer: String?, userAgent: String,
                      progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        var lastError: Error = DownloadError(reason: DownloadErrorText.other)
        for u in urls {
            try Task.checkCancellation()
            var req = URLRequest(url: u)
            if let referer { req.setValue(referer, forHTTPHeaderField: "Referer") }
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            do {
                return try await HTTPDownloader.download(req, to: dest, progress: progress)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                progress(0)
            }
        }
        throw DownloadError.fromSystemError(lastError)
    }
}
