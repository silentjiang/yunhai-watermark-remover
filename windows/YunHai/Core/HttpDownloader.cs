using System.Net;
using System.Net.Http;

namespace YunHai;

/// <summary>带进度的 HTTP 下载</summary>
public static class HttpDownloader
{
    public static readonly HttpClient Client = new(new SocketsHttpHandler
    {
        UseCookies = false,
        AllowAutoRedirect = true,
        AutomaticDecompression = DecompressionMethods.None,
        ConnectTimeout = TimeSpan.FromSeconds(30),
    })
    { Timeout = Timeout.InfiniteTimeSpan };

    public static async Task Download(HttpRequestMessage req, string dest, Action<double> progress, CancellationToken ct)
    {
        using var resp = await SendWithTimeout(req, ct);
        if (!resp.IsSuccessStatusCode)
            throw DownloadError.FromHttpStatus((int)resp.StatusCode, req.RequestUri);
        var type = resp.Content.Headers.ContentType?.MediaType ?? "";
        if (type.Contains("text/html") || type.Contains("application/json"))
            throw DownloadError.FromRaw($"服务器返回的不是视频文件（Content-Type: {type}）");

        long total = resp.Content.Headers.ContentLength ?? -1;
        long written = 0;
        try
        {
            await using (var src = await resp.Content.ReadAsStreamAsync(ct))
            await using (var fs = new FileStream(dest, FileMode.Create, FileAccess.Write, FileShare.None, 1 << 16, true))
            {
                var buf = new byte[1 << 16];
                var lastReport = DateTime.MinValue;
                while (true)
                {
                    // 30 秒没有收到数据就算超时
                    using var readCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
                    readCts.CancelAfter(TimeSpan.FromSeconds(30));
                    int n;
                    try { n = await src.ReadAsync(buf, readCts.Token); }
                    catch (OperationCanceledException) when (!ct.IsCancellationRequested)
                    {
                        throw DownloadError.FromRaw("read timed out (30s)");
                    }
                    if (n == 0) break;
                    await fs.WriteAsync(buf.AsMemory(0, n), ct);
                    written += n;
                    if (total > 0 && (DateTime.UtcNow - lastReport).TotalMilliseconds > 100)
                    {
                        lastReport = DateTime.UtcNow;
                        progress(Math.Min(1.0, (double)written / total));
                    }
                }
            }
            if (written < 1024)
                throw DownloadError.FromRaw($"下载到的文件过小（{written} 字节），可能链接已失效");
            if (total > 0) progress(1);
        }
        catch (Exception ex) when (ex is not DownloadError && ex is not OperationCanceledException)
        {
            TryDelete(dest);
            throw DownloadError.FromException(ex);
        }
        catch
        {
            TryDelete(dest);
            throw;
        }
    }

    static async Task<HttpResponseMessage> SendWithTimeout(HttpRequestMessage req, CancellationToken ct)
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(TimeSpan.FromSeconds(30));
        try
        {
            return await Client.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, cts.Token);
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            throw DownloadError.FromRaw("connection timed out (30s)");
        }
        catch (HttpRequestException ex)
        {
            throw DownloadError.FromException(ex);
        }
    }

    public static void TryDelete(string path)
    {
        try { if (File.Exists(path)) File.Delete(path); } catch { }
    }
}
