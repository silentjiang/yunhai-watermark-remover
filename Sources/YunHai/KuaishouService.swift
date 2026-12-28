import Foundation

/// 快手：不登录，打开手机版作品页 m.kuaishou.com/fw/photo/<id>，从页面里的 window.INIT_STATE 取视频地址。
/// 实测（2026-12-28）：manifest 里各清晰度（最高 1080P HEVC、720P H.264）都没有水印；mainMvUrls 是 720P H.264。
enum KuaishouService {
    static let mobileUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1"
    private static let referer = "https://m.kuaishou.com/"
    private static let maxAttempts = 3

    static func fetchInfo(url: URL) async throws -> VideoInfo {
        let id = try await resolvePhotoID(url)
        let html = try await fetchPage(id)
        return try parse(html: html, id: id)
    }

    // MARK: - 作品 ID

    /// 从链接里直接取作品 ID；取不到返回 nil
    static func idFromURL(_ url: URL) -> String? {
        let s = url.absoluteString
        if let re = try? NSRegularExpression(pattern: #"/(?:short-video|fw/photo|photo)/([A-Za-z0-9_-]+)"#),
           let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
           let r = Range(m.range(at: 1), in: s) {
            return String(s[r])
        }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        for key in ["shareObjectId", "photoId"] {
            if let v = items.first(where: { $0.name == key })?.value, !v.isEmpty,
               v.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil {
                return v
            }
        }
        return nil
    }

    /// 分享短链（kuaishou.com/f/…、v.kuaishou.com/…）：用桌面 UA 请求，不自动跳转，从跳转地址里取 ID。
    /// 手机 UA 会再跳到 m.gifshow.com，实测经常连不上，所以这里一跳一跳自己跟。
    static func resolvePhotoID(_ url: URL) async throws -> String {
        if let id = idFromURL(url) { return id }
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
            req.setValue(safariUserAgent, forHTTPHeaderField: "User-Agent")
            let resp: URLResponse
            do {
                (_, resp) = try await session.data(for: req)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                throw AppError("打开快手链接失败：\(error.localizedDescription)（请检查网络）")
            }
            guard let http = resp as? HTTPURLResponse else { break }
            if let final = http.url, let id = idFromURL(final) { return id }
            guard (300...399).contains(http.statusCode),
                  let loc = http.value(forHTTPHeaderField: "Location"),
                  let next = URL(string: loc, relativeTo: current)?.absoluteURL else { break }
            if let id = idFromURL(next) { return id }
            current = next
        }
        throw AppError("没能从链接中找到快手作品 ID，请确认复制的是快手作品的分享链接。")
    }

    // MARK: - 页面

    private static func fetchPage(_ id: String) async throws -> String {
        let pageURL = URL(string: "https://m.kuaishou.com/fw/photo/\(id)")!
        var lastError: Error = AppError("打开快手作品页失败，请稍后重试。")
        for attempt in 1...maxAttempts {
            try Task.checkCancellation()
            var req = URLRequest(url: pageURL)
            req.setValue(mobileUserAgent, forHTTPHeaderField: "User-Agent")
            req.timeoutInterval = 20
            do {
                let config = URLSessionConfiguration.ephemeral
                config.httpShouldSetCookies = false
                let session = URLSession(configuration: config)
                defer { session.finishTasksAndInvalidate() }
                let (data, resp) = try await session.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200, let html = String(data: data, encoding: .utf8), html.contains("INIT_STATE") {
                    return html
                }
                lastError = AppError("快手作品页没有返回数据（HTTP \(code)），请稍后重试。")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                lastError = AppError("打开快手作品页失败：\(error.localizedDescription)（请检查网络）")
            }
            if attempt < maxAttempts { try await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000) }
        }
        throw lastError
    }

    // MARK: - 解析

    /// 取出 window.INIT_STATE 的 JSON 文本
    static func initState(_ html: String) -> String? {
        guard let start = html.range(of: #"window\.INIT_STATE\s*=\s*"#, options: .regularExpression),
              let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex) else { return nil }
        var s = String(html[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix(";") { s.removeLast() }
        return s
    }

    /// 找同时含 mainMvUrls 或 manifest 的作品对象（外层键名是混淆过的，不能写死）
    private static func findPhoto(_ value: Any, depth: Int = 0) -> [String: Any]? {
        guard depth < 12 else { return nil }
        if let d = value as? [String: Any] {
            if d["manifest"] != nil || d["mainMvUrls"] != nil, d["photoType"] != nil || d["caption"] != nil { return d }
            if let p = d["photo"] as? [String: Any], p["manifest"] != nil || p["mainMvUrls"] != nil { return p }
            for v in d.values { if let p = findPhoto(v, depth: depth + 1) { return p } }
        } else if let a = value as? [Any] {
            for v in a { if let p = findPhoto(v, depth: depth + 1) { return p } }
        }
        return nil
    }

    static func parse(html: String, id: String) throws -> VideoInfo {
        guard let text = initState(html), let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) else {
            throw AppError("快手页面结构可能变了，没有找到作品数据。")
        }
        guard let photo = findPhoto(root) else {
            throw AppError("没有找到这个快手作品的数据，可能作品已删除、不公开，或需要登录才能看。")
        }

        var candidates: [VideoCandidate] = []
        let main = cdnURLs(photo["mainMvUrls"])
        if let manifest = photo["manifest"] as? [String: Any] {
            for set in (manifest["adaptationSet"] as? [[String: Any]]) ?? [] {
                for rep in (set["representation"] as? [[String: Any]]) ?? [] {
                    if (rep["hidden"] as? Bool) == true { continue }
                    var urls: [URL] = []
                    if let s = rep["url"] as? String, let u = URL(string: s) { urls.append(u) }
                    for s in (rep["backupUrl"] as? [String]) ?? [] { if let u = URL(string: s) { urls.append(u) } }
                    guard !urls.isEmpty else { continue }
                    let codec = (rep["videoCodec"] as? String)?.lowercased()
                    candidates.append(VideoCandidate(
                        width: int(rep["width"]), height: int(rep["height"]),
                        bitrate: int(rep["avgBitrate"]),
                        isH264: codec.map { $0 == "avc" || $0 == "h264" },
                        label: (rep["qualityType"] as? String) ?? "",
                        source: .urls(urls)))
                }
            }
        }
        if candidates.isEmpty, !main.isEmpty {
            // 没有 manifest 时退回 mainMvUrls（实测是 720P H.264）
            candidates.append(VideoCandidate(width: int(photo["width"]), height: int(photo["height"]), bitrate: 0,
                                             isH264: nil, label: "main", source: .urls(main)))
        }
        guard !candidates.isEmpty else {
            let type = (photo["photoType"] as? String) ?? ""
            if type != "VIDEO" || (photo["singlePicture"] as? Bool) == true {
                throw AppError("这是快手图集/图片作品，暂不支持。")
            }
            throw AppError("没有找到可下载的视频地址。")
        }
        return VideoInfo(platform: .kuaishou, id: id,
                         title: (photo["caption"] as? String) ?? "",
                         coverURL: cdnURLs(photo["coverUrls"]).first,
                         pageURL: URL(string: "https://www.kuaishou.com/short-video/\(id)")!,
                         candidates: candidates)
    }

    private static func cdnURLs(_ v: Any?) -> [URL] {
        ((v as? [[String: Any]]) ?? []).compactMap { ($0["url"] as? String).flatMap(URL.init(string:)) }
    }

    private static func int(_ v: Any?) -> Int {
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(s) ?? 0 }
        return 0
    }

    // MARK: - 下载

    /// 依次尝试各地址（主地址、备用地址）。地址带签名，不带 Cookie
    static func download(urls: [URL], to dest: URL,
                         progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        var lastError: Error = DownloadError(reason: DownloadErrorText.other)
        for u in urls {
            try Task.checkCancellation()
            var req = URLRequest(url: u)
            req.setValue(referer, forHTTPHeaderField: "Referer")
            req.setValue(mobileUserAgent, forHTTPHeaderField: "User-Agent")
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

/// 不自动跟随跳转：拿到 30x 响应本身
final class RedirectBlocker: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
