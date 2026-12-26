using System.Windows;

namespace YunHai;

/// <summary>抖音图集：下载全部、选择下载、仅下载背景音乐。与 Mac 版 AppModel 的图集部分对应</summary>
public partial class MainWindow
{
    AlbumPickerWindow? _picker;

    void AlbumAll_Click(object sender, RoutedEventArgs e) => DownloadAlbum();
    void AlbumAudio_Click(object sender, RoutedEventArgs e) => DownloadAlbum(audioOnly: true);

    /// 打开「选择要下载的内容」窗口
    void AlbumPick_Click(object sender, RoutedEventArgs e)
    {
        var album = _info?.Album;
        if (album == null) return;
        if (_picker != null) { _picker.Activate(); return; }
        _picker = new AlbumPickerWindow(this, album) { Owner = this };
        _picker.Closed += (_, _) => _picker = null;
        _picker.Show();
    }

    /// 图集：下载图片和视频（only 为 null 时全部，否则只下载这些序号），或只下载背景音乐。
    /// 返回 false 表示没有开始下载
    internal bool DownloadAlbum(bool audioOnly = false, ISet<int>? only = null)
    {
        var info = _info;
        var album = info?.Album;
        if (info == null || album == null || IsBusy) return false;
        _ = RunAlbumDownload(info, album, audioOnly, only);
        return true;
    }

    async Task RunAlbumDownload(VideoInfo info, ImageAlbum album, bool audioOnly, ISet<int>? only)
    {
        _cts?.Cancel();
        var cts = new CancellationTokenSource();
        _cts = cts;
        SetError("");
        _savedFile = null;
        SetProgress(0);
        _isDownloading = true;
        SetStatus(audioOnly ? "正在下载背景音乐…" : $"正在下载 0/{album.FileCount(only)}…");
        UpdateUI();
        try
        {
            AlbumDownloader.Result r;
            if (audioOnly)
            {
                r = await AlbumDownloader.DownloadMusic(info, album, DouyinWebFetcher.UserAgent, DouyinWebFetcher.CookieHeader, cts.Token);
            }
            else
            {
                r = await AlbumDownloader.DownloadAll(info, album, only, DouyinWebFetcher.UserAgent, DouyinWebFetcher.CookieHeader,
                    (done, total) => Dispatcher.InvokeAsync(() =>
                    {
                        if (_cts != cts || !_isDownloading) return;
                        SetProgress(Math.Max(Progress.Value, (double)done / total));
                        SetStatus($"正在下载 {Math.Round(Progress.Value * total)}/{total}…");
                    }), cts.Token);
            }
            if (_cts != cts) return;
            _isDownloading = false;
            FinishAlbum(r);
        }
        catch (OperationCanceledException)
        {
            if (_cts == cts) SetStatus("已取消");
        }
        catch (Exception error)
        {
            if (_cts != cts) return;
            SetStatus("");
            var prefix = audioOnly ? "音频下载失败：" : "下载失败：";
            if (error is DownloadError de) SetError(prefix + de.Reason);
            else if (error is AppError) SetError(error.Message);
            else SetError(prefix + DownloadError.FromException(error).Reason);
        }
        finally
        {
            if (_cts == cts) { _isDownloading = false; UpdateUI(); }
        }
    }

    void FinishAlbum(AlbumDownloader.Result r)
    {
        _savedFile = r.Folder ?? r.Files.FirstOrDefault();
        var place = r.Folder != null ? $"文件夹「{Path.GetFileName(r.Folder)}」" : "";
        var kept = r.Files.Count > 0 ? $"{r.Files.Count} 个文件保存在{place}" : "";
        var notes = new List<string>();
        if (r.LiveCount > 0)
            notes.Add($"其中 {r.LiveCount} 组是实况照片：同编号的 .jpg 是照片，.mp4 是它的动态部分");
        if (r.Cancelled)
        {
            SetStatus((kept.Length == 0 ? "已取消" : $"已取消（已下载的：{kept}）") + string.Concat(notes.Select(n => "\n" + n)));
            UpdateUI();
            return;
        }
        if (r.FailedCount > 0)
        {
            SetStatus("");
            var reason = r.LastError?.Reason ?? DownloadErrorText.Other;
            SetError((kept.Length == 0 ? $"下载失败：{reason}"
                : $"有 {r.FailedCount} 个文件下载失败（{reason}）。\n已成功的：{kept}。")
                + string.Concat(notes.Select(n => "\n" + n)));
            UpdateUI();
            return;
        }
        if (_savedFile == null) { UpdateUI(); return; }
        SetProgress(1);
        int skipped = r.Existing.Count;
        var count = r.Files.Count == 0 && skipped > 0 ? $"{skipped} 个文件之前都已下载过，没有重复下载"
            : $"{r.Files.Count} 个文件" + (skipped > 0 ? $"，另有 {skipped} 个之前已下载过，已跳过" : "");
        var lines = new List<string>
        {
            "下载完成：" + Path.GetFileName(_savedFile) + (r.Folder == null ? "" : $"（{count}）"),
        };
        lines.AddRange(notes);
        if (r.Truncated)
            lines.Add(r.Txt != null ? "（描述过长，名字已截断，完整描述另存为 .txt）" : "（描述过长，名字已截断）");
        SetStatus(string.Join("\n", lines));
        UpdateUI();

        // 提示音 + 提示框（可「在资源管理器中显示」）
        bool already = r.Files.Count == 0;
        if (Prefs.PlaySuccessSound && !already)
        {
            try { System.Media.SystemSounds.Asterisk.Play(); } catch { }
        }
        var parent = Path.GetDirectoryName(_savedFile) ?? "";
        var msg = r.Folder != null
            ? $"已保存到文件夹：\n{Path.GetFileName(r.Folder)}\n（{count}）\n\n所在位置：\n{parent}"
            : $"已保存：\n{Path.GetFileName(_savedFile)}\n\n所在文件夹：\n{parent}";
        if (notes.Count > 0) msg += "\n\n" + string.Join("\n", notes);
        if (r.Truncated)
            msg += r.Txt != null ? "\n\n描述过长，名字已截断，完整描述另存为：\n" + Path.GetFileName(r.Txt)
                : "\n\n描述过长，名字已截断。";
        // 从挑选窗口单独下载时，提示框放在挑选窗口上
        Window owner = _picker != null && _picker.IsActive ? _picker : this;
        bool reveal = ChoiceDialog.Show(owner, already ? "之前已经下载过" : "下载成功", msg,
            primary: "在资源管理器中显示", secondary: "好", primaryIsDefault: false);
        if (reveal) Reveal_Click(this, new RoutedEventArgs());
    }
}
