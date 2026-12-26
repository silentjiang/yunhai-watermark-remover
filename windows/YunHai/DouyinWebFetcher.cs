using System.IO;
using System.Text.Json;
using System.Windows;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.Wpf;

namespace YunHai;

/// <summary>用 WebView2（Edge 内核）打开抖音网页版，截获 aweme/detail 接口的响应</summary>
public sealed class DouyinWebFetcher
{
    const string Key = "/aweme/v1/web/aweme/detail/";

    static Task<CoreWebView2Environment>? _env;
    static DouyinWebFetcher? _active;

    /// 上一次打开抖音网页时的 User-Agent 和 douyin.com 的 cookies，下载视频时带上
    public static string UserAgent { get; private set; } =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36 Edg/142.0.0.0";
    public static string CookieHeader { get; private set; } = "";

    readonly Action _onNeedVerification;
    readonly TaskCompletionSource<string> _tcs = new(TaskCreationOptions.RunContinuationsAsynchronously);
    Window? _window;
    WebView2? _web;
    CancellationTokenSource _timers = new();
    bool _finished;

    DouyinWebFetcher(Action onNeedVerification) { _onNeedVerification = onNeedVerification; }

    static Task<CoreWebView2Environment> Env()
    {
        return _env ??= Create();
        static async Task<CoreWebView2Environment> Create()
        {
            try
            {
                var options = new CoreWebView2EnvironmentOptions
                {
                    // 窗口放在屏幕外时不要被降速
                    AdditionalBrowserArguments =
                        "--disable-features=CalculateNativeWinOcclusion --disable-background-timer-throttling --disable-renderer-backgrounding --disable-backgrounding-occluded-windows",
                };
                return await CoreWebView2Environment.CreateAsync(null, Path.Combine(Prefs.LocalDataDir, "WebView2"), options);
            }
            catch (WebView2RuntimeNotFoundException)
            {
                _env = null;
                throw new AppError("这台电脑缺少 Microsoft Edge WebView2 运行库（抖音解析需要它）。\n请到 https://go.microsoft.com/fwlink/p/?LinkId=2124703 下载安装，然后重试。");
            }
            catch (Exception ex)
            {
                _env = null;
                throw new AppError("无法启动内置浏览器（WebView2）：" + ex.Message);
            }
        }
    }

    /// 必须在界面线程调用
    public static async Task<string> FetchDetail(string videoId, Action onNeedVerification, CancellationToken ct)
    {
        _active?.Finish(null, new OperationCanceledException());
        var f = new DouyinWebFetcher(onNeedVerification);
        _active = f;
        using var reg = ct.Register(() => Application.Current.Dispatcher.InvokeAsync(() => f.Finish(null, new OperationCanceledException())));
        await f.Start(videoId);
        return await f._tcs.Task;
    }

    static readonly string HookScript = """
    (function () {
      if (window.__yunhaiHooked) return;
      window.__yunhaiHooked = true;
      var KEY = '/aweme/v1/web/aweme/detail/';
      function post(url, body) {
        try { window.chrome.webview.postMessage({ type: 'detail', url: String(url), body: body }); } catch (e) {}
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
    """;

    async Task Start(string videoId)
    {
        _web = new WebView2();
        _window = new Window
        {
            Title = "抖音验证 — 请完成滑块验证，完成后会自动继续",
            Width = 1100,
            Height = 800,
            Content = _web,
            ShowInTaskbar = false,
            ShowActivated = false,
            WindowStartupLocation = WindowStartupLocation.Manual,
            // 先不显示（放在屏幕外），需要验证时再移回来
            Left = -20000,
            Top = -20000,
        };
        _window.Closing += (_, _) =>
        {
            if (!_finished) Finish(null, new AppError("验证窗口已关闭，解析已取消。"));
        };
        _window.Show();

        try
        {
            var env = await Env();
            if (_finished) return;
            await _web.EnsureCoreWebView2Async(env);
        }
        catch (AppError ex) { Finish(null, ex); return; }
        catch (Exception ex) { Finish(null, new AppError("无法启动内置浏览器（WebView2）：" + ex.Message)); return; }
        if (_finished || _web?.CoreWebView2 == null) return;

        var core = _web.CoreWebView2;
        core.IsMuted = true;
        core.Settings.AreDefaultContextMenusEnabled = true;
        core.Settings.IsStatusBarEnabled = false;
        UserAgent = core.Settings.UserAgent;
        await core.AddScriptToExecuteOnDocumentCreatedAsync(HookScript);
        core.WebMessageReceived += OnWebMessage;
        // 备用：直接读取网络响应
        core.WebResourceResponseReceived += OnResponse;
        core.NavigationCompleted += OnNavigationCompleted;
        core.NewWindowRequested += (_, e) => e.Handled = true;
        core.Navigate($"https://www.douyin.com/video/{videoId}");

        var token = _timers.Token;
        _ = WatchForVerification(token);
        _ = Task.Delay(TimeSpan.FromMinutes(5), token).ContinueWith(t =>
        {
            if (!t.IsCanceled) Application.Current.Dispatcher.InvokeAsync(() =>
                Finish(null, new AppError("等待抖音数据超时（5 分钟）。请检查网络后重试。")));
        }, TaskScheduler.Default);
    }

    /// 这么久还没拿到数据就重新加载一次网页（图集作品有时要 25 秒以上）
    const int ReloadAfter = 30;
    /// 这么久还没拿到数据就显示网页窗口，让用户自己看
    const int ShowAfter = 60;

    /// 每秒看一次：连续两次看到滑块就马上弹出窗口；30 秒时重新加载一次；60 秒仍没有数据就弹出窗口。与 Mac 版一致
    async Task WatchForVerification(CancellationToken token)
    {
        int captchaSeen = 0;
        for (int second = 1; second <= ShowAfter; second++)
        {
            try { await Task.Delay(1000, token); } catch { return; }
            if (_finished || _web?.CoreWebView2 == null) return;
            captchaSeen = await CaptchaVisible() ? captchaSeen + 1 : 0;
            if (_finished || token.IsCancellationRequested) return;
            if (captchaSeen >= 2) break;
            if (second == ReloadAfter && captchaSeen == 0)
            {
                try { _web?.CoreWebView2?.Reload(); } catch { }
            }
        }
        ShowForVerification();
    }

    const string CaptchaScript = """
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
    """;

    /// 页面上是否真的显示着滑块验证（抖音平时也会放隐藏的验证组件，所以要求元素可见并且够大）
    async Task<bool> CaptchaVisible()
    {
        try
        {
            var core = _web?.CoreWebView2;
            if (core == null) return false;
            return await core.ExecuteScriptAsync(CaptchaScript) == "true";
        }
        catch { return false; }
    }

    void ShowForVerification()
    {
        if (_finished || _window == null) return;
        var area = SystemParameters.WorkArea;
        _window.Width = Math.Min(1100, area.Width);
        _window.Height = Math.Min(800, area.Height);
        _window.Left = area.Left + (area.Width - _window.Width) / 2;
        _window.Top = area.Top + (area.Height - _window.Height) / 2;
        _window.ShowInTaskbar = true;
        _window.Activate();
        _onNeedVerification();
    }

    void OnWebMessage(object? sender, CoreWebView2WebMessageReceivedEventArgs e)
    {
        try
        {
            using var doc = JsonDocument.Parse(e.WebMessageAsJson);
            if (doc.RootElement.TryGetProperty("body", out var b) && b.ValueKind == JsonValueKind.String)
                Offer(b.GetString()!);
        }
        catch { }
    }

    async void OnResponse(object? sender, CoreWebView2WebResourceResponseReceivedEventArgs e)
    {
        if (_finished || !e.Request.Uri.Contains(Key)) return;
        try
        {
            using var s = await e.Response.GetContentAsync();
            if (s == null) return;
            using var r = new StreamReader(s);
            Offer(await r.ReadToEndAsync());
        }
        catch { }
    }

    void Offer(string body)
    {
        if (_finished) return;
        // 空响应（被风控）时继续等待
        if (!DouyinService.IsValidDetail(body)) return;
        _ = CaptureCookiesAndFinish(body);
    }

    async Task CaptureCookiesAndFinish(string body)
    {
        try
        {
            if (_web?.CoreWebView2 != null)
            {
                var cookies = await _web.CoreWebView2.CookieManager.GetCookiesAsync("");
                CookieHeader = string.Join("; ", cookies
                    .Where(c => c.Domain.ToLowerInvariant().Contains("douyin.com"))
                    .Select(c => $"{c.Name}={c.Value}"));
            }
        }
        catch { }
        Finish(body, null);
    }

    void OnNavigationCompleted(object? sender, CoreWebView2NavigationCompletedEventArgs e)
    {
        if (e.IsSuccess) return;
        switch (e.WebErrorStatus)
        {
            case CoreWebView2WebErrorStatus.CannotConnect:
            case CoreWebView2WebErrorStatus.HostNameNotResolved:
            case CoreWebView2WebErrorStatus.ConnectionAborted:
            case CoreWebView2WebErrorStatus.ConnectionReset:
            case CoreWebView2WebErrorStatus.Disconnected:
            case CoreWebView2WebErrorStatus.Timeout:
            case CoreWebView2WebErrorStatus.ServerUnreachable:
                Finish(null, new AppError($"打开抖音网页失败：{e.WebErrorStatus}（请检查网络）"));
                break;
        }
    }

    void Finish(string? body, Exception? error)
    {
        if (_finished) return;
        _finished = true;
        _timers.Cancel();
        if (body != null) _tcs.TrySetResult(body);
        else _tcs.TrySetException(error ?? new OperationCanceledException());

        try
        {
            if (_web?.CoreWebView2 != null)
            {
                _web.CoreWebView2.WebMessageReceived -= OnWebMessage;
                _web.CoreWebView2.WebResourceResponseReceived -= OnResponse;
                _web.CoreWebView2.NavigationCompleted -= OnNavigationCompleted;
                _web.CoreWebView2.Stop();
            }
        }
        catch { }
        try { _window?.Close(); } catch { }
        try { _web?.Dispose(); } catch { }
        _web = null;
        _window = null;
        if (_active == this) _active = null;
    }
}
