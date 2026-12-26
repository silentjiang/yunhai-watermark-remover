import Foundation
import WebKit
import AppKit

enum DouyinService {
    /// 从链接中提取视频 ID（必要时跟随短链跳转）
    static func resolveVideoID(from url: URL) async throws -> String {
        if let id = idFromURL(url) { return id }

        var req = URLRequest(url: url)
        req.setValue(safariUserAgent, forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        let tracker = RedirectTracker()
        let session = URLSession(configuration: .ephemeral, delegate: tracker, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var finalURL: URL?
        do {
            let (_, resp) = try await session.data(for: req)
            finalURL = resp.url
        } catch {
            if tracker.visited.isEmpty {
                throw AppError("无法打开抖音短链接：\(error.localizedDescription)")
            }
        }
        for u in tracker.visited + [finalURL].compactMap({ $0 }) {
            if let id = idFromURL(u) { return id }
        }
        throw AppError("没能从链接中找到抖音作品 ID，请确认复制的是抖音作品的分享链接。")
    }

    /// 视频（/video/）和图文（/note/、/slides/）都取出作品 ID；返回 nil 表示 URL 里没有 ID
    static func idFromURL(_ url: URL) -> String? {
        let s = url.absoluteString
        for pattern in [#"/(?:video|note|slides)/(\d+)"#, #"[?&]modal_id=(\d+)"#, #"[?&]aweme_id=(\d+)"#] {
            if let re = try? NSRegularExpression(pattern: pattern),
               let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
               let r = Range(m.range(at: 1), in: s) {
                return String(s[r])
            }
        }
        return nil
    }

    static func fetchInfo(url: URL, onNeedVerification: @escaping @MainActor () -> Void) async throws -> VideoInfo {
        let id = try await resolveVideoID(from: url)
        let json = try await DouyinWebFetcher.fetchDetail(videoID: id, onNeedVerification: onNeedVerification)
        return try parseDetail(json, id: id)
    }

    static func parseDetail(_ data: Data, id: String) throws -> VideoInfo {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let detail = root["aweme_detail"] as? [String: Any] else {
            throw AppError("抖音返回的数据无法识别（可能视频已删除或需要登录）。")
        }
        if let images = detail["images"] as? [[String: Any]], !images.isEmpty {
            return try parseAlbum(detail, images: images, id: id)
        }
        guard let video = detail["video"] as? [String: Any] else {
            throw AppError("抖音数据中没有视频信息。")
        }
        let awemeID = (detail["aweme_id"] as? String) ?? id
        let title = (detail["desc"] as? String) ?? ""
        let cover = ((video["cover"] as? [String: Any])?["url_list"] as? [String])?.first.flatMap(URL.init(string:))

        func int(_ v: Any?) -> Int? {
            if let i = v as? Int { return i }
            if let d = v as? Double { return Int(d) }
            if let s = v as? String { return Int(s) }
            return nil
        }

        var candidates: [VideoCandidate] = []
        for item in (video["bit_rate"] as? [[String: Any]]) ?? [] {
            let addr = item["play_addr"] as? [String: Any]
            let list = urls(addr)
            if list.isEmpty { continue }
            let h265 = int(item["is_h265"])
            candidates.append(VideoCandidate(
                width: int(addr?["width"]) ?? 0, height: int(addr?["height"]) ?? 0,
                bitrate: int(item["bit_rate"]) ?? 0,
                isH264: h265.map { $0 == 0 },
                label: (item["gear_name"] as? String) ?? "",
                source: .urls(list)))
        }
        // 注意：故意不使用 download_addr（带水印）
        if candidates.isEmpty, let addr = video["play_addr"] as? [String: Any] {
            let list = urls(addr)
            if !list.isEmpty {
                let h265 = int(video["is_h265"])
                candidates.append(VideoCandidate(
                    width: int(addr["width"]) ?? int(video["width"]) ?? 0,
                    height: int(addr["height"]) ?? int(video["height"]) ?? 0,
                    bitrate: 0, isH264: h265.map { $0 == 0 }, label: "play_addr", source: .urls(list)))
            }
        }
        if candidates.isEmpty {
            throw AppError("没有找到可用的无水印视频地址。")
        }
        return VideoInfo(platform: .douyin, id: awemeID, title: title, coverURL: cover,
                         pageURL: URL(string: "https://www.douyin.com/video/\(awemeID)")!,
                         candidates: candidates)
    }

    /// 取 url_list 里的地址
    private static func urls(_ addr: [String: Any]?) -> [URL] {
        let list = (addr?["url_list"] as? [String]) ?? []
        var result: [URL] = []
        for s in list {
            // 先试 https 版本，再试原始地址
            if s.hasPrefix("http://"), let u = URL(string: "https://" + s.dropFirst(7)) { result.append(u) }
            if let u = URL(string: s) { result.append(u) }
        }
        return result
    }

    /// 图集（照片、实况图）
    private static func parseAlbum(_ detail: [String: Any], images: [[String: Any]], id: String) throws -> VideoInfo {
        let items = images.map { image -> AlbumItem in
            // 注意：只用 url_list，故意不使用 download_url_list（底部带抖音号水印）
            let all = urls(image).filter { !isWatermarked($0) }
            let jpeg = all.filter { ["jpeg", "jpg"].contains($0.pathExtension.lowercased()) }
            let video = image["video"] as? [String: Any]
            let webp = all.filter { $0.pathExtension.lowercased() == "webp" }
            return AlbumItem(imageURLs: jpeg.isEmpty ? Array(all.prefix(1)) : jpeg,
                             videoURLs: urls(video?["play_addr"] as? [String: Any]).filter { !isWatermarked($0) },
                             isLivePhoto: (image["live_photo_type"] as? Int) == 1,
                             thumbnailURLs: webp + all.filter { !webp.contains($0) },
                             duration: (video?["duration"] as? NSNumber).map { $0.doubleValue / 1000 })
        }
        guard items.contains(where: { !$0.imageURLs.isEmpty }) else {
            throw AppError("没有找到可用的无水印图片地址。")
        }
        // 图集作品的 video.play_addr 是背景音乐
        let music = urls((detail["video"] as? [String: Any])?["play_addr"] as? [String: Any])
        let awemeID = (detail["aweme_id"] as? String) ?? id
        return VideoInfo(platform: .douyin, id: awemeID, title: (detail["desc"] as? String) ?? "",
                         coverURL: items.lazy.compactMap(\.imageURLs.first).first,
                         pageURL: URL(string: "https://www.douyin.com/note/\(awemeID)")!,
                         candidates: [], album: ImageAlbum(items: items, musicURLs: music))
    }

    /// 带水印的图片模板（tplv-dy-water）或视频地址（playwm）
    static func isWatermarked(_ url: URL) -> Bool {
        let s = url.absoluteString
        return s.contains("dy-water") || s.contains("/playwm")
    }

    static func download(urls: [URL], to dest: URL,
                         progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let cookies = await DouyinWebFetcher.douyinCookieHeader()
        var lastError: Error = DownloadError(reason: DownloadErrorText.other)
        for u in urls {
            try Task.checkCancellation()
            var req = URLRequest(url: u)
            req.setValue("https://www.douyin.com/", forHTTPHeaderField: "Referer")
            req.setValue(safariUserAgent, forHTTPHeaderField: "User-Agent")
            if !cookies.isEmpty { req.setValue(cookies, forHTTPHeaderField: "Cookie") }
            do {
                return try await HTTPDownloader.download(req, to: dest, progress: progress)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                progress(0)
            }
        }
        // 所有地址都试过了：用最后一个地址的错误原因
        throw DownloadError.fromSystemError(lastError)
    }
}

final class RedirectTracker: NSObject, URLSessionTaskDelegate {
    private let lock = NSLock()
    private var _visited: [URL] = []
    var visited: [URL] { lock.withLock { _visited } }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        if let u = request.url { lock.withLock { _visited.append(u) } }
        completionHandler(request)
    }
}

/// 用 WKWebView 打开抖音网页版，截获 aweme/detail 接口的响应
@MainActor
final class DouyinWebFetcher: NSObject, WKScriptMessageHandler, WKNavigationDelegate, NSWindowDelegate {
    private static var active: DouyinWebFetcher?   // 保持强引用
    /// 命令行测试用：不创建可见窗口、用临时会话，需要验证时直接报错
    static var headless = false

    /// 这么久还没拿到数据就重新加载一次网页
    private static let reloadAfter = 30
    /// 这么久还没拿到数据就显示网页窗口，让用户自己看
    private static let showAfter = 60

    private var webView: WKWebView!
    private var window: NSWindow!
    private var continuation: CheckedContinuation<Data, Error>?
    private var verifyTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private let onNeedVerification: @MainActor () -> Void

    private init(onNeedVerification: @escaping @MainActor () -> Void) {
        self.onNeedVerification = onNeedVerification
        super.init()
    }

    static func fetchDetail(videoID: String, onNeedVerification: @escaping @MainActor () -> Void) async throws -> Data {
        active?.finish(.failure(CancellationError()))
        let f = DouyinWebFetcher(onNeedVerification: onNeedVerification)
        active = f
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data, Error>) in
                f.continuation = c
                f.start(videoID: videoID)
            }
        } onCancel: {
            Task { @MainActor in f.finish(.failure(CancellationError())) }
        }
    }

    static func douyinCookieHeader() async -> String {
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        return cookies
            .filter { $0.domain.lowercased().contains("douyin.com") }
            .map { "\($0.name)=\($0.value)" }
            .joined(separator: "; ")
    }

    private static let hookScript = #"""
    (function () {
      if (window.__yunhaiHooked) return;
      window.__yunhaiHooked = true;
      var KEY = '/aweme/v1/web/aweme/detail/';
      function post(url, body) {
        try { window.webkit.messageHandlers.yunhai.postMessage({ type: 'detail', url: String(url), body: body }); } catch (e) {}
      }
      var origFetch = window.fetch;
      if (origFetch) {
        window.fetch = function (input, init) {
          var url = (typeof input === 'string') ? input : (input && input.url) || '';
          var p = origFetch.apply(this, arguments);
          if (String(url).indexOf(KEY) !== -1) {
            p.then(function (res) { try { res.clone().text().then(function (t) { post(url, t); }); } catch (e) {} });
          }
          return p;
        };
      }
      var origOpen = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function (method, url) {
        this.__yunhaiURL = url;
        return origOpen.apply(this, arguments);
      };
      var origSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.send = function () {
        var xhr = this;
        if (String(xhr.__yunhaiURL || '').indexOf(KEY) !== -1) {
          xhr.addEventListener('load', function () {
            try {
              var t;
              if (xhr.responseType === '' || xhr.responseType === 'text') t = xhr.responseText;
              else if (xhr.responseType === 'json') t = JSON.stringify(xhr.response);
              if (t) post(xhr.__yunhaiURL, t);
            } catch (e) {}
          });
        }
        return origSend.apply(this, arguments);
      };
      // 静音所有视频
      function muteAll() {
        var vs = document.querySelectorAll('video, audio');
        for (var i = 0; i < vs.length; i++) { vs[i].muted = true; vs[i].volume = 0; }
      }
      document.addEventListener('play', function (e) { if (e.target && 'muted' in e.target) e.target.muted = true; }, true);
      setInterval(muteAll, 500);
    })();
    """#

    private func start(videoID: String) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = Self.headless ? .nonPersistent() : .default()
        config.mediaTypesRequiringUserActionForPlayback = .all
        let ucc = WKUserContentController()
        ucc.addUserScript(WKUserScript(source: Self.hookScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        ucc.add(WeakScriptHandler(self), name: "yunhai")
        config.userContentController = ucc

        let frame = NSRect(x: 0, y: 0, width: 1100, height: 800)
        webView = WKWebView(frame: frame, configuration: config)
        webView.customUserAgent = safariUserAgent
        webView.navigationDelegate = self

        window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = "抖音验证 — 请完成滑块验证，完成后会自动继续"
        window.isReleasedWhenClosed = false
        window.contentView = webView
        window.delegate = self
        window.center()
        // 先不显示窗口（放在屏幕外、透明），需要验证时再显示
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        if !Self.headless { window.orderBack(nil) }

        webView.load(URLRequest(url: URL(string: "https://www.douyin.com/video/\(videoID)")!))

        verifyTask = Task { [weak self] in
            var captchaSeen = 0
            for second in 1...Self.showAfter {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled, self.continuation != nil else { return }
                // 连续两次都看到滑块才弹窗，避免页面加载时一闪而过的元素误判
                captchaSeen = await self.captchaVisible() ? captchaSeen + 1 : 0
                guard !Task.isCancelled, self.continuation != nil else { return }
                if captchaSeen >= 2 { break }
                if second == Self.reloadAfter, captchaSeen == 0 { self.webView.reload() }
            }
            self?.showForVerification()
        }
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.finish(.failure(AppError("等待抖音数据超时（5 分钟）。请检查网络后重试。")))
        }
    }

    /// 页面上是否真的显示着滑块验证。
    /// 抖音平时也会放隐藏的验证组件，所以要求元素可见并且够大。
    private func captchaVisible() async -> Bool {
        let js = #"""
        (function () {
          if (/验证码/.test(document.title)) return true;
          var els = document.querySelectorAll('[id*="captcha"], [class*="captcha"], iframe[src*="captcha"], iframe[src*="verifycenter"]');
          for (var i = 0; i < els.length; i++) {
            var e = els[i];
            if (String(e.src || '').indexOf('nocaptcha') !== -1) continue;
            var r = e.getBoundingClientRect(), s = getComputedStyle(e);
            if (r.width >= 200 && r.height >= 150 && s.display !== 'none' && s.visibility !== 'hidden' && Number(s.opacity) > 0.1) return true;
          }
          return false;
        })()
        """#
        guard let webView else { return false }
        return await withCheckedContinuation { c in
            webView.evaluateJavaScript(js) { value, _ in c.resume(returning: (value as? Bool) ?? false) }
        }
    }

    private func showForVerification() {
        if Self.headless {
            finish(.failure(AppError("没有拿到抖音数据，可能需要滑块验证。")))
            return
        }
        window.alphaValue = 1
        window.ignoresMouseEvents = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        onNeedVerification()
    }

    fileprivate func finish(_ result: Result<Data, Error>) {
        verifyTask?.cancel()
        timeoutTask?.cancel()
        if let c = continuation {
            continuation = nil
            c.resume(with: result)
        }
        if webView != nil {
            webView.stopLoading()
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "yunhai")
            webView.navigationDelegate = nil
            window.delegate = nil
            window.orderOut(nil)
            window.contentView = nil
            webView = nil
        }
        if Self.active === self { Self.active = nil }
    }

    // MARK: WKScriptMessageHandler
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard continuation != nil,
              let dict = message.body as? [String: Any],
              let body = dict["body"] as? String,
              let data = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["aweme_detail"] is [String: Any] else { return }   // 空响应（被风控）时继续等待
        finish(.success(data))
    }

    // MARK: WKNavigationDelegate
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleNavError(error)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleNavError(error)
    }
    private func handleNavError(_ error: Error) {
        let ns = error as NSError
        if ns.code == NSURLErrorCancelled { return }
        if ns.domain == NSURLErrorDomain {
            finish(.failure(AppError("打开抖音网页失败：\(error.localizedDescription)")))
        }
    }

    // MARK: NSWindowDelegate
    func windowWillClose(_ notification: Notification) {
        finish(.failure(AppError("验证窗口已关闭，解析已取消。")))
    }
}

/// 避免 WKUserContentController 对 handler 的强引用循环
final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(c, didReceive: message)
    }
}
