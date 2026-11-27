using System.Diagnostics;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace YunHai;

/// <summary>通过内置的 yt-dlp 解析和下载 TikTok</summary>
public static class TikTokService
{
    static readonly SemaphoreSlim ExtractLock = new(1, 1);

    /// yt-dlp.exe 打包在本程序里，第一次使用时释放到 %LOCALAPPDATA%\云海去水印\yt-dlp\
    public static async Task<string> YtdlpPath()
    {
        await ExtractLock.WaitAsync();
        try
        {
            using var res = Assembly.GetExecutingAssembly().GetManifestResourceStream("yt-dlp.exe")
                ?? throw new AppError("找不到内置的 yt-dlp。请重新编译（build.sh 会自动准备 yt-dlp）。");
            using var ms = new MemoryStream();
            await res.CopyToAsync(ms);
            var bytes = ms.ToArray();
            var hash = Convert.ToHexString(SHA256.HashData(bytes))[..16].ToLowerInvariant();
            var dir = Path.Combine(Prefs.LocalDataDir, "yt-dlp", hash);
            var exe = Path.Combine(dir, "yt-dlp.exe");
            if (File.Exists(exe) && new FileInfo(exe).Length == bytes.Length) return exe;
            Directory.CreateDirectory(dir);
            var tmp = exe + ".tmp";
            await File.WriteAllBytesAsync(tmp, bytes);
            File.Move(tmp, exe, true);
            return exe;
        }
        catch (AppError) { throw; }
        catch (Exception ex)
        {
            throw new AppError("无法准备内置的 yt-dlp：" + ex.Message);
        }
        finally { ExtractLock.Release(); }
    }

    public static async Task<VideoInfo> FetchInfo(Uri url, CancellationToken ct)
    {
        var tool = await YtdlpPath();
        var r = await ProcessRunner.Run(tool, new[] { "-J", "--no-playlist", "--no-warnings", "--encoding", "utf-8", url.ToString() }, null, ct);
        if (r.Status != 0)
            throw new AppError("解析 TikTok 失败：" + ErrorText(r.Stderr));
        JsonDocument doc;
        try { doc = JsonDocument.Parse(r.Stdout); }
        catch { throw new AppError("解析 TikTok 失败：yt-dlp 返回的数据无法识别"); }
        using (doc)
        {
            var o = doc.RootElement;
            string? S(JsonElement e, string k) => e.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;
            double? N(JsonElement e, string k) => e.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.Number ? v.GetDouble() : null;

            var id = S(o, "id") ?? (o.TryGetProperty("id", out var idv) ? idv.ToString() : "unknown");
            // 优先完整描述（含 #hashtag）；yt-dlp 的 title 可能被截断
            var desc = S(o, "description") ?? "";
            var title = string.IsNullOrWhiteSpace(desc) ? (S(o, "title") ?? "") : desc;
            Uri? cover = Uri.TryCreate(S(o, "thumbnail") ?? "", UriKind.Absolute, out var cu) ? cu : null;

            var candidates = new List<VideoCandidate>();
            if (o.TryGetProperty("formats", out var formats) && formats.ValueKind == JsonValueKind.Array)
            {
                foreach (var f in formats.EnumerateArray())
                {
                    var fid = S(f, "format_id");
                    if (fid == null) continue;
                    var note = (S(f, "format_note") ?? "").ToLowerInvariant();
                    if (fid == "download" || note.Contains("watermark")) continue;
                    var vcodec = (S(f, "vcodec") ?? "").ToLowerInvariant();
                    var acodec = (S(f, "acodec") ?? "").ToLowerInvariant();
                    if (vcodec == "none") continue;   // 纯音频
                    // 本程序不内置 ffmpeg，无法合并无声视频和单独音频，所以只选同时有音视频的格式
                    if (acodec == "none") continue;
                    var w = (int)(N(f, "width") ?? 0);
                    var h = (int)(N(f, "height") ?? 0);
                    var tbr = (long)((N(f, "tbr") ?? N(f, "vbr") ?? 0) * 1000);
                    bool? isH264 = vcodec.Length == 0 ? null : (vcodec.StartsWith("avc") || vcodec.StartsWith("h264"));
                    candidates.Add(new VideoCandidate { Width = w, Height = h, Bitrate = tbr, IsH264 = isH264, Label = fid, YtdlpFormat = fid });
                }
            }
            if (candidates.Count == 0)
                throw new AppError("没有找到无水印的视频格式（可能是图文帖或该视频不可下载）");
            return new VideoInfo { Platform = Platform.TikTok, Id = id, Title = title, CoverUrl = cover, PageUrl = url, Candidates = candidates };
        }
    }

    /// 先让 yt-dlp 下载到临时文件夹（纯英文短路径），成功后再移动到目标位置，避免中文长路径问题
    public static async Task Download(VideoInfo info, string formatId, string dest, Action<double> progress, CancellationToken ct)
    {
        var tool = await YtdlpPath();
        var tmpDir = Path.Combine(Path.GetTempPath(), "YunHai-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(tmpDir);
        try
        {
            var tmpFile = Path.Combine(tmpDir, "video.mp4");
            var args = new[] { "-f", formatId, "--no-playlist", "--no-warnings", "--no-part", "--encoding", "utf-8",
                "--newline", "--progress-template", "download:%(progress._percent_str)s",
                "-o", tmpFile, info.PageUrl.ToString() };
            var r = await ProcessRunner.Run(tool, args, line =>
            {
                var t = line.Trim().Replace("%", "");
                if (double.TryParse(t, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var v))
                    progress(Math.Clamp(v / 100, 0, 1));
            }, ct);
            if (r.Status != 0)
                throw new AppError("TikTok 下载失败：" + ErrorText(r.Stderr));
            if (!File.Exists(tmpFile))
                throw new AppError("TikTok 下载失败：yt-dlp 没有生成文件");
            try { File.Move(tmpFile, dest, true); }
            catch (Exception ex) { throw new AppError("保存文件失败：" + ex.Message); }
        }
        finally
        {
            try { Directory.Delete(tmpDir, true); } catch { }
        }
    }

    public static string ErrorText(string text)
    {
        var lines = text.Split('\n').Select(l => l.TrimEnd('\r')).Where(l => l.Length > 0).ToList();
        var err = lines.LastOrDefault(l => l.Contains("ERROR")) ?? lines.LastOrDefault() ?? "";
        var lower = err.ToLowerInvariant();
        if (lower.Contains("unable to download webpage") || lower.Contains("timed out") || lower.Contains("connection"))
            return "网络连接失败，请检查网络（TikTok 在部分地区需要代理）。\n" + err;
        if (lower.Contains("private")) return "该视频是私密视频，无法下载。";
        if (lower.Contains("unsupported url")) return "不支持的链接。";
        if (lower.Contains("not available") || lower.Contains("removed")) return "视频不存在或已被删除。\n" + err;
        return err.Length == 0 ? "未知错误" : err;
    }
}

/// <summary>运行子进程（不弹黑窗口），逐行回调 stdout</summary>
public static class ProcessRunner
{
    public sealed record Result(int Status, string Stdout, string Stderr);

    public static async Task<Result> Run(string exe, IEnumerable<string> args, Action<string>? onLine, CancellationToken ct)
    {
        var psi = new ProcessStartInfo(exe)
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            RedirectStandardInput = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8,
        };
        foreach (var a in args) psi.ArgumentList.Add(a);
        psi.Environment["PYTHONIOENCODING"] = "utf-8";
        psi.Environment["PYTHONUTF8"] = "1";

        using var p = new Process { StartInfo = psi };
        var outSb = new StringBuilder();
        var errSb = new StringBuilder();
        var outDone = new TaskCompletionSource();
        var errDone = new TaskCompletionSource();
        p.OutputDataReceived += (_, e) =>
        {
            if (e.Data == null) { outDone.TrySetResult(); return; }
            lock (outSb) outSb.Append(e.Data).Append('\n');
            onLine?.Invoke(e.Data);
        };
        p.ErrorDataReceived += (_, e) =>
        {
            if (e.Data == null) { errDone.TrySetResult(); return; }
            lock (errSb) errSb.Append(e.Data).Append('\n');
        };
        try
        {
            if (!p.Start()) throw new AppError("无法启动 yt-dlp");
        }
        catch (AppError) { throw; }
        catch (Exception ex)
        {
            throw new AppError("无法启动 yt-dlp：" + ex.Message + "（如果杀毒软件拦截了 yt-dlp.exe，请把它加入信任）");
        }
        p.StandardInput.Close();
        p.BeginOutputReadLine();
        p.BeginErrorReadLine();
        using var reg = ct.Register(() => { try { if (!p.HasExited) p.Kill(true); } catch { } });
        await p.WaitForExitAsync(CancellationToken.None);
        await Task.WhenAll(outDone.Task, errDone.Task);
        ct.ThrowIfCancellationRequested();
        return new Result(p.ExitCode, outSb.ToString(), errSb.ToString());
    }
}
