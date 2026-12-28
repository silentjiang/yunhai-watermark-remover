using System.Net.Http;
using System.Text;

namespace YunHai;

/// <summary>
/// 下载抖音图集：全部（或挑选的）图片和实况/短视频，或只下载背景音乐。与 Mac 版逻辑一致；
/// Windows 没有苹果「照片」的实况格式，实况照片存成同编号的 NN.jpg（静态图）+ NN.mp4（动态部分）。
/// </summary>
public static class AlbumDownloader
{
    public sealed class Result
    {
        /// 这次新下载的文件（按编号排序）
        public List<string> Files { get; } = new();
        /// 之前已经下载过、这次跳过的文件
        public List<string> Existing { get; } = new();
        /// 多个文件时所在的「描述」文件夹；单张图、或文件夹里没有这次的文件时为 null
        public string? Folder { get; set; }
        public int FailedCount { get; set; }
        public DownloadError? LastError { get; set; }
        public bool Cancelled { get; set; }
        public bool Truncated { get; set; }
        public string? Txt { get; set; }
        /// 这次下载的实况照片组数（NN.jpg + NN.mp4）
        public int LiveCount { get; set; }
    }

    const int MaxAttempts = 3;
    const int MaxConcurrent = 3;

    enum Kind { Image, Video }

    sealed record Job(Kind Kind, string Name, AlbumItem Item);

    /// only：只下载这些项（从 0 开始的序号），null 表示全部；文件名始终用原来的编号。
    /// 同一作品再次下载时放进同一个文件夹，已有的同编号文件跳过、不覆盖。
    /// progress：(已完成文件数, 需要下载的总数)
    public static async Task<Result> DownloadAll(VideoInfo info, ImageAlbum album, ISet<int>? only,
        string userAgent, string cookies, Action<int, int> progress, CancellationToken ct)
    {
        var temp = MakeTempDir();
        try
        {
            // 只有一张图、没有视频：直接存成「描述.jpg」
            if (album.FileCount() == 1 && album.Items.Count == 1 && album.Items[0].HasImage)
            {
                var file = await Fetch(album.Items[0].ImageUrls, Path.Combine(temp, "image"), album, userAgent, cookies, ct);
                var d = FileNaming.UniqueDestination(info.FileBaseName, new[] { ImageExt(file) });
                Move(file, d.Primary);
                progress(1, 1);
                var single = new Result { Truncated = d.Truncated };
                single.Files.Add(d.Primary);
                if (d.Truncated) single.Txt = WriteTxt(info.Title, d.TextPath);
                return single;
            }

            int digits = Math.Max(2, album.Items.Count.ToString().Length);
            var (folder, truncated, existed) = FileNaming.LocateWorkFolder(info.FileBaseName, info.Id);
            var result = new Result { Folder = folder, Truncated = truncated };
            var jobs = new List<Job>();
            for (int i = 0; i < album.Items.Count; i++)
            {
                if (only != null && !only.Contains(i)) continue;
                var item = album.Items[i];
                var name = (i + 1).ToString().PadLeft(digits, '0');
                var own = new List<Job>();
                if (item.HasImage) own.Add(new(Kind.Image, name, item));
                if (item.HasVideo) own.Add(new(Kind.Video, name, item));
                foreach (var job in own)
                {
                    var old = ExistingFile(job, folder);
                    if (old != null) result.Existing.Add(old); else jobs.Add(job);
                }
            }
            int total = jobs.Count;
            if (total > 0 && !existed) FileNaming.CreateWorkFolder(folder, info.Id);

            int done = 0;
            var lockObj = new object();
            var liveNames = new HashSet<string>();
            using var gate = new SemaphoreSlim(MaxConcurrent);
            var tasks = jobs.Select(async (job, n) =>
            {
                await gate.WaitAsync(ct).ConfigureAwait(false);
                try
                {
                    var tmp = Path.Combine(temp, n.ToString());
                    var file = job.Kind == Kind.Image
                        ? await Fetch(job.Item.ImageUrls, tmp + ".image", album, userAgent, cookies, ct)
                        : await Fetch(job.Item.VideoUrls, tmp + ".mp4", album, userAgent, cookies, ct);
                    var ext = job.Kind == Kind.Image ? ImageExt(file) : "mp4";
                    var dest = Path.Combine(folder, $"{job.Name}.{ext}");
                    lock (lockObj)
                    {
                        // 同名的旧文件（例如以前只下了一半）换成新的
                        HttpDownloader.TryDelete(dest);
                        Move(file, dest);
                        result.Files.Add(dest);
                        if (job.Kind == Kind.Video && job.Item.IsLivePhoto) liveNames.Add(job.Name);
                        done++;
                    }
                    progress(done, total);
                }
                catch (OperationCanceledException) when (ct.IsCancellationRequested) { }
                catch (Exception ex)
                {
                    lock (lockObj)
                    {
                        result.FailedCount++;
                        result.LastError = ex as DownloadError ?? DownloadError.FromException(ex);
                    }
                }
                finally { gate.Release(); }
            }).ToList();
            try { await Task.WhenAll(tasks); }
            catch (OperationCanceledException) { }

            result.Cancelled = ct.IsCancellationRequested && done + result.FailedCount < total;
            result.Files.Sort(StringComparer.OrdinalIgnoreCase);
            result.LiveCount = liveNames.Count;

            if (result.Files.Count == 0 && !existed)
            {
                // 一个都没下成：删掉刚建的空文件夹（里面有东西时会失败，不会误删）
                try { if (Directory.Exists(folder) && !Directory.EnumerateFileSystemEntries(folder).Any()) Directory.Delete(folder); }
                catch { }
            }
            if (result.Files.Count == 0 && result.Existing.Count == 0)
                result.Folder = null;   // 这次没有文件在文件夹里
            else if (truncated)
            {
                var txt = Path.Combine(folder, "完整描述.txt");
                if (!File.Exists(txt)) result.Txt = WriteTxt(info.Title, txt);
            }
            return result;
        }
        finally
        {
            try { Directory.Delete(temp, true); } catch { }
        }
    }

    /// 只下载背景音乐，按实际格式定扩展名
    public static async Task<Result> DownloadMusic(VideoInfo info, ImageAlbum album, string userAgent, string cookies,
                                                   CancellationToken ct)
    {
        var temp = MakeTempDir();
        try
        {
            var file = await Fetch(album.MusicUrls, Path.Combine(temp, "music"), album, userAgent, cookies, ct);
            var ext = AudioExt(file);
            if (ext == "m4a")
            {
                // 可能是带画面的 mp4：只取音轨；取不出来就原样保存
                var outFile = Path.Combine(temp, "audio.m4a");
                try
                {
                    await AudioExtractor.ExtractAudio(file, outFile, ct);
                    file = outFile;
                }
                catch (OperationCanceledException) { throw; }
                catch (Exception ex) { DownloadErrorText.Log("背景音乐提取音轨失败，原样保存：" + ex.Message); }
            }
            ct.ThrowIfCancellationRequested();
            var d = FileNaming.UniqueDestination(info.FileBaseName, new[] { ext });
            Move(file, d.Primary);
            var r = new Result { Truncated = d.Truncated };
            r.Files.Add(d.Primary);
            if (d.Truncated) r.Txt = WriteTxt(info.Title, d.TextPath);
            return r;
        }
        finally
        {
            try { Directory.Delete(temp, true); } catch { }
        }
    }

    /// 这份内容在文件夹里已经存在时返回那个文件，否则 null
    static string? ExistingFile(Job job, string folder)
    {
        var exts = job.Kind == Kind.Image ? new[] { "jpg", "png", "gif", "webp", "avif", "heic" } : new[] { "mp4", "mov" };
        return exts.Select(e => Path.Combine(folder, $"{job.Name}.{e}")).FirstOrDefault(File.Exists);
    }

    /// 依次尝试所有地址，整轮失败后稍等再来，共 MaxAttempts 轮
    /// album.Referer 为 null（X、Instagram）时不带 Referer、不带抖音 cookie
    static async Task<string> Fetch(List<Uri> urls, string dest, ImageAlbum album, string userAgent, string cookies, CancellationToken ct)
    {
        if (urls.Count == 0) throw new DownloadError(DownloadErrorText.Other);
        Exception last = new DownloadError(DownloadErrorText.Other);
        for (int attempt = 1; attempt <= MaxAttempts; attempt++)
        {
            try
            {
                if (album.Referer == null)
                    await XService.DirectDownload(urls, dest, null, XService.UserAgent, _ => { }, ct);
                else
                    await DouyinService.Download(urls, dest, userAgent, cookies, _ => { }, ct);
                return dest;
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
            catch (Exception ex) { last = ex; }
            if (attempt < MaxAttempts) await Task.Delay(TimeSpan.FromSeconds(attempt), ct);
        }
        throw last as DownloadError ?? DownloadError.FromException(last);
    }

    static string MakeTempDir()
    {
        var t = Path.Combine(Path.GetTempPath(), "YunHai-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(t);
        return t;
    }

    static void Move(string from, string to)
    {
        try { File.Move(from, to); }
        catch (Exception ex) { throw DownloadError.FromException(ex); }
    }

    /// 按设置决定是否另存完整描述；没写成返回 null
    static string? WriteTxt(string title, string path)
    {
        if (!Prefs.SaveFullDescTxt) return null;
        try
        {
            File.WriteAllText(path, title, new UTF8Encoding(false));
            return path;
        }
        catch (Exception ex)
        {
            DownloadErrorText.Log("保存完整描述失败：" + ex.Message);
            return null;
        }
    }

    // ---- 按文件头判断格式 ----

    static byte[] Head(string path)
    {
        try
        {
            using var fs = File.OpenRead(path);
            var b = new byte[16];
            int n = fs.Read(b, 0, b.Length);
            return b.Take(n).ToArray();
        }
        catch { return Array.Empty<byte>(); }
    }

    static string Ascii(byte[] b, int from, int to) =>
        b.Length >= to ? Encoding.ASCII.GetString(b, from, to - from) : "";

    public static string ImageExt(string path)
    {
        var b = Head(path);
        if (b.Length >= 2 && b[0] == 0xFF && b[1] == 0xD8) return "jpg";
        if (b.Length >= 4 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) return "png";
        if (Ascii(b, 0, 3) == "GIF") return "gif";
        if (Ascii(b, 0, 4) == "RIFF" && Ascii(b, 8, 12) == "WEBP") return "webp";
        if (Ascii(b, 4, 8) == "ftyp") return Ascii(b, 8, 12).StartsWith("avi") ? "avif" : "heic";
        return "jpg";
    }

    public static string AudioExt(string path)
    {
        var b = Head(path);
        if (Ascii(b, 4, 8) == "ftyp") return "m4a";
        if (Ascii(b, 0, 3) == "ID3") return "mp3";
        if (Ascii(b, 0, 4) == "OggS") return "ogg";
        if (Ascii(b, 0, 4) == "fLaC") return "flac";
        if (Ascii(b, 0, 4) == "RIFF" && Ascii(b, 8, 12) == "WAVE") return "wav";
        // 帧同步字：layer 位为 0 是 ADTS（AAC），否则是 MP3
        if (b.Length > 1 && b[0] == 0xFF && (b[1] & 0xF0) == 0xF0 && (b[1] & 0x06) == 0) return "aac";
        return "mp3";
    }
}
