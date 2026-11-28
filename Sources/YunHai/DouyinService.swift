import Foundation
import WebKit
import AppKit

enum DouyinService {
    /// 从链接中提取视频 ID（必要时跟随短链跳转）
    static func resolveVideoID(from url: URL) async throws -> String {
        if let id = try idFromURL(url) { return id }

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
            if let id = try idFromURL(u) { return id }
        }
        throw AppError("没能从链接中找到抖音视频 ID，请确认复制的是视频分享链接。")
    }

    /// 返回 nil 表示 URL 里没有 ID；图文时抛错
    static func idFromURL(_ url: URL) throws -> String? {
        let s = url.absoluteString
        if s.range(of: #"/note/\d+"#, options: .regularExpression) != nil
            || s.range(of: #"/slides/\d+"#, options: .regularExpression) != nil {
            throw AppError("这是抖音图文作品，暂不支持图文。")
        }
        for pattern in [#"/video/(\d+)"#, #"[?&]modal_id=(\d+)"#, #"[?&]aweme_id=(\d+)"#] {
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
        if let images = detail["images"] as? [Any], !images.isEmpty {
            throw AppError("这是抖音图文作品，暂不支持图文。")
        }
        guard let video = detail["video"] as? [String: Any] else {
            throw AppError("抖音数据中没有视频信息。")
        }
        let awemeID = (detail["aweme_id"] as? String) ?? id
        let title = (detail["desc"] as? String) ?? ""
        let cover = ((video["cover"] as? [String: Any])?["url_list"] as? [String])?.first.flatMap(URL.init(string:))

        func urls(_ addr: [String: Any]?) -> [URL] {
            let list = (addr?["url_list"] as? [String]) ?? []
            var result: [URL] = []
            for s in list {
                // 先试 https 版本，再试原始地址
                if s.hasPrefix("http://"), let u = URL(string: "https://" + s.dropFirst(7)) { result.append(u) }
                if let u = URL(string: s) { result.append(u) }
            }
            return result
        }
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
        config.websiteDataStore = .default()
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
        window.orderBack(nil)

        webView.load(URLRequest(url: URL(string: "https://www.douyin.com/video/\(videoID)")!))

        verifyTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard let self, !Task.isCancelled, self.continuation != nil else { return }
            self.showForVerification()
        }
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.finish(.failure(AppError("等待抖音数据超时（5 分钟）。请检查网络后重试。")))
        }
    }

    private func showForVerification() {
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
