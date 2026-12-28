using System.Diagnostics;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace YunHai;

/// <summary>通过内置的 yt-dlp 解析和下载 TikTok（也用于尝试解析其他来源的链接）</summary>
public static class TikTokService
{
    static readonly SemaphoreSlim ExtractLock = new(1, 1);

    /// 把打包在本程序里的资源释放到 %LOCALAPPDATA%\云海去水印\<子目录>\<内容哈希>\，已存在就直接用
    static async Task<string> ExtractResource(string resourceName, string subDir, string hashOf, string fileName)
    {
        var asm = Assembly.GetExecutingAssembly();
        // 目录名用 hashOf 资源的内容哈希，这样 ffmpeg.exe 和 ffprobe.exe 释放到同一个文件夹
        byte[] ReadRes(string name)
        {
            using var res = asm.GetManifestResourceStream(name) ?? throw new FileNotFoundException(name);
            using var ms = new MemoryStream();
            res.CopyTo(ms);
            return ms.ToArray();
        }
        var bytes = ReadRes(resourceName);
        var keyBytes = hashOf == resourceName ? bytes : ReadRes(hashOf);
        var hash = Convert.ToHexString(SHA256.HashData(keyBytes))[..16].ToLowerInvariant();
        var dir = Path.Combine(Prefs.LocalDataDir, subDir, hash);
        var path = Path.Combine(dir, fileName);
        if (File.Exists(path) && new FileInfo(path).Length == bytes.Length) return path;
        Directory.CreateDirectory(dir);
        var tmp = path + ".tmp";
        await File.WriteAllBytesAsync(tmp, bytes);
        File.Move(tmp, path, true);
        return path;
    }

    /// yt-dlp.exe 打包在本程序里，第一次使用时释放到 %LOCALAPPDATA%\云海去水印\yt-dlp\
    public static async Task<string> YtdlpPath()
    {
        await ExtractLock.WaitAsync();
        try
        {
            if (Assembly.GetExecutingAssembly().GetManifestResourceInfo("yt-dlp.exe") == null)
                throw new AppError("找不到内置的 yt-dlp。请重新编译（build.sh 会自动准备 yt-dlp）。");
            return await ExtractResource("yt-dlp.exe", "yt-dlp", "yt-dlp.exe", "yt-dlp.exe");
        }
        catch (AppError) { throw; }
        catch (Exception ex)
        {
            throw new AppError("无法准备内置的 yt-dlp：" + ex.Message);
        }
        finally { ExtractLock.Release(); }
    }

    /// 内置的精简 LGPL ffmpeg（以及 ffprobe、许可证），只给「其他来源」用：合并无声视频和单独音频。
    /// 第一次使用时释放到 %LOCALAPPDATA%\云海去水印\ffmpeg\；没有打包或释放失败时返回 null。
    public static async Task<string?> FfmpegPath()
    {
        await ExtractLock.WaitAsync();
        try
        {
            var asm = Assembly.GetExecutingAssembly();
            if (asm.GetManifestResourceInfo("ffmpeg.exe") == null) return null;
            var ffmpeg = await ExtractResource("ffmpeg.exe", "ffmpeg", "ffmpeg.exe", "ffmpeg.exe");
            if (asm.GetManifestResourceInfo("ffprobe.exe") != null)
                await ExtractResource("ffprobe.exe", "ffmpeg", "ffmpeg.exe", "ffprobe.exe");
            if (asm.GetManifestResourceInfo("COPYING.LGPLv2.1.txt") != null)
                await ExtractResource("COPYING.LGPLv2.1.txt", "ffmpeg", "ffmpeg.exe", "COPYING.LGPLv2.1.txt");
            return ffmpeg;
        }
        catch (Exception ex)
        {
            DownloadErrorText.Log("释放内置 ffmpeg 失败：" + ex.Message);
            return null;
        }
        finally { ExtractLock.Release(); }
    }

    /// 其他来源的 yt-dlp 参数：内置 ffmpeg 位置
    public static async Task<string[]> FfmpegArgs()
    {
        var p = await FfmpegPath();
        return p == null ? Array.Empty<string>() : new[] { "--ffmpeg-location", p };
    }

    /// 其他来源下载视频的格式：最高分辨率的视频 + 最佳音频合并成 mp4；
    /// 优先 H.264 时优先 avc1 视频 + m4a 音频，找不到再退回最高画质。
    public static string[] OtherVideoArgs(bool preferH264)
    {
        var selector = preferH264
            ? "bv*[vcodec^=avc1]+ba[ext=m4a]/bv*[vcodec^=avc1]+ba/b[vcodec^=avc1]/bv*+ba/b"
            : "bv*+ba/b";
        return new[] { "-f", selector, "-S", "res", "--merge-output-format", "mp4" };
    }

    /// 其他来源「仅下载音频」：直接取最佳 m4a（AAC）音频，不转码
    public static readonly string[] OtherAudioArgs = { "-f", "ba[ext=m4a]/ba[acodec^=mp4a]" };

    /// platform 为 Other 时：用 yt-dlp 的 title 作为描述，错误信息不提 TikTok
    public static async Task<VideoInfo> FetchInfo(Uri url, CancellationToken ct, Platform platform = Platform.TikTok)
    {
        var name = platform == Platform.Other ? "" : " TikTok ";
        var tool = await YtdlpPath();
        var args = new List<string> { "-J", "--no-playlist", "--no-warnings", "--encoding", "utf-8" };
        if (platform == Platform.Other) args.AddRange(await FfmpegArgs());
        args.Add(url.ToString());
        var r = await ProcessRunner.Run(tool, args, null, ct);
        if (r.Status != 0)
            throw new AppError($"解析{name}失败：" + ErrorText(r.Stderr, platform));
        JsonDocument doc;
        try { doc = JsonDocument.Parse(r.Stdout); }
        catch { throw new AppError($"解析{name}失败：yt-dlp 返回的数据无法识别"); }
        using (doc)
        {
            var o = doc.RootElement;
            string? S(JsonElement e, string k) => e.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;
            double? N(JsonElement e, string k) => e.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.Number ? v.GetDouble() : null;

            var id = S(o, "id") ?? (o.TryGetProperty("id", out var idv) ? idv.ToString() : "unknown");
            // 优先完整描述（含 #hashtag）；yt-dlp 的 title 可能被截断
            var desc = S(o, "description") ?? "";
            var title = (platform == Platform.Other || string.IsNullOrWhiteSpace(desc)) ? (S(o, "title") ?? "") : desc;
            Uri? cover = Uri.TryCreate(S(o, "thumbnail") ?? "", UriKind.Absolute, out var cu) ? cu : null;

            var candidates = new List<VideoCandidate>();
            bool hasM4AAudio = false;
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
                    if (vcodec == "none")   // 纯音频（含 TikTok 原曲 audio 格式）
                    {
                        var ext = (S(f, "ext") ?? "").ToLowerInvariant();
                        if (ext == "m4a" || acodec.StartsWith("mp4a")) hasM4AAudio = true;
                        continue;
                    }
                    // TikTok：只在「同时有视频和音频」的格式里选（流程不变）。
                    // 其他来源：内置 ffmpeg 可以把无声视频和单独音频合并，所以无声视频也算候选，
                    // 下载时用 "bv*+ba/b" 选最高分辨率并合并。
                    if (acodec == "none" && platform != Platform.Other) continue;
                    var w = (int)(N(f, "width") ?? 0);
                    var h = (int)(N(f, "height") ?? 0);
                    var tbr = (long)((N(f, "tbr") ?? N(f, "vbr") ?? 0) * 1000);
                    bool? isH264 = vcodec.Length == 0 ? null : (vcodec.StartsWith("avc") || vcodec.StartsWith("h264"));
                    candidates.Add(new VideoCandidate { Width = w, Height = h, Bitrate = tbr, IsH264 = isH264, Label = fid, YtdlpFormat = fid });
                }
            }
            if (candidates.Count == 0)
                throw new AppError("没有找到无水印的视频格式（可能是图文帖或该视频不可下载）");
            return new VideoInfo { Platform = platform, Id = id, Title = title, CoverUrl = cover, PageUrl = url, Candidates = candidates, HasM4AAudio = hasM4AAudio };
        }
    }

    /// 先让 yt-dlp 下载到临时文件夹（纯英文短路径），成功后再移动到目标位置，避免中文长路径问题
    /// formatArgs 为 null 时用 "-f formatId"（TikTok）；其他来源传入 OtherVideoArgs / OtherAudioArgs
    public static async Task Download(VideoInfo info, string formatId, string dest, Action<double> progress, CancellationToken ct,
                                      string[]? formatArgs = null)
    {
        var tool = await YtdlpPath();
        var tmpDir = Path.Combine(Path.GetTempPath(), "YunHai-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(tmpDir);
        try
        {
            var tmpFile = Path.Combine(tmpDir, "media" + Path.GetExtension(dest));
            var args = new List<string>(formatArgs ?? new[] { "-f", formatId });
            if (info.Platform.UsesFfmpeg()) args.AddRange(await FfmpegArgs());
            args.AddRange(new[] { "--no-playlist", "--no-warnings", "--no-part", "--encoding", "utf-8",
                "--newline", "--progress-template", "download:%(progress._percent_str)s",
                "-o", tmpFile, info.PageUrl.ToString() });
            var r = await ProcessRunner.Run(tool, args, line =>
            {
                var t = line.Trim().Replace("%", "");
                if (double.TryParse(t, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var v))
                    progress(Math.Clamp(v / 100, 0, 1));
            }, ct);
            if (r.Status != 0)
                throw DownloadError.FromRaw(r.Stderr);
            if (!File.Exists(tmpFile))
            {
                DownloadErrorText.Log("yt-dlp 没有生成文件：" + tmpFile);
                throw new DownloadError(DownloadErrorText.Other);
            }
            try { File.Move(tmpFile, dest, true); }
            catch (Exception ex) { throw DownloadError.FromException(ex); }
        }
        finally
        {
            try { Directory.Delete(tmpDir, true); } catch { }
        }
    }

    public static string ErrorText(string text, Platform platform = Platform.TikTok)
    {
        var lines = text.Split('\n').Select(l => l.TrimEnd('\r')).Where(l => l.Length > 0).ToList();
        var err = lines.LastOrDefault(l => l.Contains("ERROR")) ?? lines.LastOrDefault() ?? "";
        var lower = err.ToLowerInvariant();
        if (lower.Contains("unable to download webpage") || lower.Contains("timed out") || lower.Contains("connection"))
            return platform == Platform.TikTok ? "网络连接失败，请检查网络（TikTok 在部分地区需要代理）。\n" + err
                : "网络连接失败，请检查网络。\n" + err;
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
