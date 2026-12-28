import Foundation

/// Instagram：不登录，用内置 yt-dlp 取帖子数据（yt-dlp 会自己处理匿名会话）。
/// 视频：只在能直接播放的 H.264 / HEVC 里选（VP9 在「照片」、QuickTime 里可能打不开），都没有时才用 VP9。
/// 图片：yt-dlp 不下载图片，从它给的 thumbnails 里挑原图地址，自己下载。
/// 实测（2026-12-28）：图片原图 3072 宽、视频 H.264 版 720P，没有看到水印。快拍（stories）需要登录，不支持。
enum InstagramService {
    static func fetchInfo(url: URL) async throws -> VideoInfo {
        let postURL = try await resolve(url)
        let tool = try TikTokService.ytdlpURL()
        let result = try await ProcessRunner.run(tool, ["-J", "--ignore-no-formats-error", "--no-warnings"]
                                                 + TikTokService.ffmpegArgs() + [postURL.absoluteString])
        guard result.status == 0 else {
            throw AppError("解析 Instagram 失败：" + errorText(result.stderr))
        }
        guard let obj = try? JSONSerialization.jsonObject(with: result.stdout) as? [String: Any] else {
            throw AppError("解析 Instagram 失败：yt-dlp 返回的数据无法识别")
        }
        return try parse(obj, pageURL: postURL)
    }

    static func isPostURL(_ url: URL) -> Bool {
        !url.path.hasPrefix("/share/") && url.path.range(of: #"^(/[^/]+)?/(p|reels?|tv)/[^/]+"#, options: .regularExpression) != nil
    }

    /// 分享短链 instagram.com/share/… 会 302 到 /p/… 或 /reel/…；一跳一跳自己跟，跳到登录页就报错
    static func resolve(_ url: URL) async throws -> URL {
        if isPostURL(url) { return url }
        let blocker = RedirectBlocker()
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: config, delegate: blocker, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var current = url
        for _ in 0..<6 {
            try Task.checkCancellation()
            var req = URLRequest(url: current)
            // 不能用浏览器标识：Instagram 对它返回 200 的网页，不给 302 跳转（实测 2026-12-28）
            req.setValue("YunHai", forHTTPHeaderField: "User-Agent")
            let resp: URLResponse
            do {
                (_, resp) = try await session.data(for: req)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                throw AppError("打开 Instagram 链接失败：\(error.localizedDescription)（请检查网络，部分地区需要代理）")
            }
            guard let http = resp as? HTTPURLResponse, (300...399).contains(http.statusCode),
                  let loc = http.value(forHTTPHeaderField: "Location"),
                  let next = URL(string: loc, relativeTo: current)?.absoluteURL else { break }
            if next.path.hasPrefix("/accounts/login") || next.path.hasPrefix("/challenge") {
                throw AppError("Instagram 要求登录才能打开这个链接（可能是访问太频繁被限制，过一会儿再试）。云海去水印不支持登录下载。")
            }
            if isPostURL(next) { return next }
            current = next
        }
        throw AppError("没能从链接中找到 Instagram 帖子，请复制帖子或 Reels 的分享链接（快拍需要登录，不支持）。")
    }

    // MARK: - 解析

    static func parse(_ obj: [String: Any], pageURL: URL) throws -> VideoInfo {
        let id = (obj["id"] as? String) ?? (obj["id"].map { "\($0)" } ?? "unknown")
        let desc = (obj["description"] as? String) ?? ""
        let title = desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : desc

        if (obj["_type"] as? String) == "playlist" {
            let entries = (obj["entries"] as? [[String: Any]]) ?? []
            var items: [AlbumItem] = []
            for e in entries {
                if let item = albumItem(e) { items.append(item) }
            }
            guard !items.isEmpty else { throw AppError("这条 Instagram 帖子里没有找到可下载的图片或视频。") }
            var info = VideoInfo(platform: .instagram, id: id, title: title,
                                 coverURL: items.first?.thumbnailURLs.first, pageURL: pageURL, candidates: [])
            info.album = ImageAlbum(items: items, musicURLs: [], referer: nil)
            return info
        }

        let cands = candidates(obj)
        let images = imageURLs(obj)
        let cover = images.first ?? (obj["thumbnail"] as? String).flatMap(URL.init(string:))
        if cands.isEmpty {
            guard !images.isEmpty else { throw AppError("这条 Instagram 帖子里没有找到可下载的图片或视频。") }
            var info = VideoInfo(platform: .instagram, id: id, title: title, coverURL: cover, pageURL: pageURL, candidates: [])
            info.album = ImageAlbum(items: [AlbumItem(imageURLs: images, videoURLs: [], thumbnailURLs: thumbURLs(obj))],
                                    musicURLs: [], referer: nil)
            return info
        }
        return VideoInfo(platform: .instagram, id: id, title: title, coverURL: cover, pageURL: pageURL,
                         candidates: cands, hasM4AAudio: false)
    }

    private static func num(_ f: [String: Any], _ k: String) -> Double? {
        (f[k] as? Double) ?? (f[k] as? Int).map(Double.init)
    }

    private enum Codec { case h264, hevc, unknown, other }
    private static func codec(_ v: String) -> Codec {
        let c = v.lowercased()
        if c.isEmpty || c == "null" { return .unknown }
        if c.hasPrefix("avc") || c.hasPrefix("h264") { return .h264 }
        if c.hasPrefix("hev") || c.hasPrefix("hvc") || c.hasPrefix("h265") { return .hevc }
        return .other   // vp9、av1 等
    }

    /// 单个视频的候选：yt-dlp format（视频流单独时和最佳音频合并）
    static func candidates(_ obj: [String: Any]) -> [VideoCandidate] {
        let formats = (obj["formats"] as? [[String: Any]]) ?? []
        var playable: [VideoCandidate] = [], others: [VideoCandidate] = []
        var seenURLs = Set<String>()
        for f in formats {
            guard let fid = f["format_id"] as? String else { continue }
            // 实测几个完整 mp4 格式（1/2/3）是同一个文件，只留一个
            if let u = f["url"] as? String, !seenURLs.insert(u).inserted { continue }
            let vcodec = (f["vcodec"] as? String) ?? ""
            let acodec = (f["acodec"] as? String) ?? ""
            if vcodec == "none" { continue }   // 纯音频
            // 单独的视频流：和最佳音频合并；没有音轨的帖子（多图里的短片）就只下视频
            let spec = acodec == "none" ? "\(fid)+ba[ext=m4a]/\(fid)+ba/\(fid)" : fid
            let c = codec(vcodec)
            let w = (f["width"] as? Int) ?? 0, h = (f["height"] as? Int) ?? 0
            let cand = VideoCandidate(width: w, height: h, bitrate: Int(((num(f, "tbr") ?? num(f, "vbr")) ?? 0) * 1000),
                                      isH264: c == .h264 ? true : c == .unknown ? nil : false,
                                      label: fid, source: .ytdlpFormat(spec))
            if c == .other { others.append(cand) } else { playable.append(cand) }
        }
        return playable.isEmpty ? others : playable
    }

    /// 多图帖子里的一项：视频取完整的 mp4 直链（不是 dash- 分段流，能直接下载；实测是 H.264），图片取原图。
    /// 实测（2026-12-28）：这些 mp4 的 format_id 不固定（0/1/2 或 1/2/3），vcodec、宽高都是 null；多图里的短片没有音轨。
    private static func albumItem(_ e: [String: Any]) -> AlbumItem? {
        let thumbs = thumbURLs(e)
        let formats = (e["formats"] as? [[String: Any]]) ?? []
        let direct = formats.filter { f in
            let proto = (f["protocol"] as? String) ?? "https"
            let fid = (f["format_id"] as? String) ?? ""
            return (proto == "https" || proto == "http") && !fid.hasPrefix("dash-")
                && (f["vcodec"] as? String) != "none" && codec((f["vcodec"] as? String) ?? "") != .other
                && (f["url"] as? String).flatMap(URL.init(string:)) != nil
        }.sorted { ((($0["width"] as? Int) ?? 0), num($0, "tbr") ?? 0) > ((($1["width"] as? Int) ?? 0), num($1, "tbr") ?? 0) }
        if !formats.isEmpty {
            let urls = direct.compactMap { ($0["url"] as? String).flatMap(URL.init(string:)) }
            guard !urls.isEmpty else { return nil }
            return AlbumItem(imageURLs: [], videoURLs: urls, thumbnailURLs: thumbs,
                             duration: num(e, "duration"))
        }
        let images = imageURLs(e)
        guard !images.isEmpty else { return nil }
        return AlbumItem(imageURLs: images, videoURLs: [], thumbnailURLs: thumbs)
    }

    /// 地址里 stp 参数的值，例如 dst-jpg_e35_tt6（原图）、dst-jpg_e35_p640x640_sh2.08_tt6、c0.376.3072.3072a_dst-jpg_e35_s150x150_tt6
    private static func stp(_ u: URL) -> String {
        URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "stp" }?.value ?? ""
    }

    /// 带尺寸缩放（p1080x1080、s640x640）或裁剪（c0.…）标记的不是原图。实测 thumbnails 没有宽高，原图在数组最后
    private static func isResized(_ stp: String) -> Bool {
        stp.range(of: #"(^|_)(?:[ps]\d+x\d+|c\d+\.\d+)"#, options: .regularExpression) != nil
    }

    private static func thumbnails(_ obj: [String: Any]) -> [(url: URL, width: Int, resized: Bool, stp: String, index: Int)] {
        let list = (obj["thumbnails"] as? [[String: Any]]) ?? []
        return list.enumerated().compactMap { i, t in
            guard let s = t["url"] as? String, let u = URL(string: s) else { return nil }
            let p = stp(u)
            return (u, (t["width"] as? Int) ?? 0, isResized(p), p, i)
        }
    }

    /// 原图优先（没有尺寸/裁剪标记、宽度最大；同等时取靠后的，yt-dlp 把最好的放在最后），其余作备用
    static func imageURLs(_ obj: [String: Any]) -> [URL] {
        let t = thumbnails(obj).sorted { a, b in
            if a.resized != b.resized { return !a.resized }
            if a.width != b.width { return a.width > b.width }
            return a.index > b.index
        }
        var seen = Set<String>()
        return t.map(\.url).filter { seen.insert($0.absoluteString).inserted }
    }

    /// 挑选窗口里的缩略图：用 640 左右的小图（p640x640 不裁剪），没有就用原图
    private static func thumbURLs(_ obj: [String: Any]) -> [URL] {
        let t = thumbnails(obj)
        let small = t.first { $0.stp.contains("p640x640") } ?? t.first { $0.stp.contains("p480x480") }
            ?? t.filter { $0.width >= 240 && $0.width <= 1080 }.min { $0.width < $1.width }
        return (small.map { [$0.url] } ?? []) + imageURLs(obj).prefix(1)
    }

    static func errorText(_ data: Data) -> String {
        let text = String(decoding: data, as: UTF8.self)
        let lines = text.split(separator: "\n").map(String.init)
        let err = lines.last { $0.contains("ERROR") } ?? lines.last ?? ""
        let lower = err.lowercased()
        if lower.contains("rate-limit") || lower.contains("login page") || lower.contains("429") {
            return "Instagram 暂时限制了不登录的访问（请求太频繁），请过一会儿再试。"
        }
        if lower.contains("login") || lower.contains("registered users") || lower.contains("restricted") {
            return "这条内容需要登录 Instagram 才能查看（私密账号、限制级内容或快拍），云海去水印不支持登录下载。"
        }
        if lower.contains("unable to download") || lower.contains("timed out") || lower.contains("connection") {
            return "网络连接失败，请检查网络（Instagram 在部分地区需要代理）。\n\(err)"
        }
        if lower.contains("not available") || lower.contains("removed") || lower.contains("404") {
            return "帖子不存在或已被删除。\n\(err)"
        }
        return err.isEmpty ? "未知错误" : err
    }
}
