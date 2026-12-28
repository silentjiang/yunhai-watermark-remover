using System.Diagnostics;
using System.Net.Http;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media.Imaging;

namespace YunHai;

public partial class MainWindow : Window
{
    public static readonly RoutedCommand ParseCommand = new();
    public static readonly RoutedCommand SettingsCommand = new();

    const string DisclaimerText = "本软件为免费的开源工具，供个人学习与研究使用。\n使用者应遵守其所在国家或地区的法律法规，以及所下载内容来源平台的用户协议。下载内容的版权归原作者所有，未经权利人许可，请勿二次传播或用于其他用途。\n本软件按「现状」提供，不作任何明示或默示的保证。在适用法律允许的最大范围内，开发者不对使用本软件产生的任何直接或间接后果承担责任。使用本软件即表示你已阅读并同意本声明。";

    // 和 Mac 版一样：内容区 560×620，宽度可在 560–680 之间调整，最低 520 高
    const double ContentWidth = 560, ContentHeight = 620, ContentMinWidth = 560, ContentMaxWidth = 680, ContentMinHeight = 520;

    VideoInfo? _info;
    bool _isParsing, _isDownloading;
    string? _savedFile;
    CancellationTokenSource? _cts;
    bool _syncingQuality;

    /// 上一次解析的链接（规范化后），只在本次运行期间记住，用来提醒「链接和上一次相同」
    Uri? _lastParsedUrl;

    bool IsBusy => _isParsing || _isDownloading;
    VideoCandidate? Selected => _info?.Best(Prefs.QualityMode);

    enum Mode { Video, Audio, Both }

    public MainWindow()
    {
        InitializeComponent();
        Title = "云海去水印 " + VersionText;
        Disclaimer.Text = DisclaimerText;
        SyncQuality();
        Prefs.Changed += () => Dispatcher.InvokeAsync(() => { SyncQuality(); UpdateInfo(); });
        TitleRow.SizeChanged += (_, _) => LayoutTitleRow();
        Loaded += OnLoaded;
        // Ctrl+Enter = 解析（对应 Mac 版 ⌘↩），在输入框里也有效
        PreviewKeyDown += (_, e) =>
        {
            if (e.Key == Key.Enter && Keyboard.Modifiers == ModifierKeys.Control)
            {
                e.Handled = true;
                if (ParseButton.IsEnabled) Parse();
            }
        };
        SourceInitialized += (_, _) => AddSettingsToSystemMenu();
        UpdateUI();
    }

    /// 把打包在 exe 里的许可证与声明释放到 %LOCALAPPDATA%\云海去水印\licenses\，再用资源管理器打开
    void Licenses_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            var asm = System.Reflection.Assembly.GetExecutingAssembly();
            var dir = Path.Combine(Prefs.LocalDataDir, "licenses");
            Directory.CreateDirectory(dir);
            const string prefix = "licenses/";
            foreach (var name in asm.GetManifestResourceNames().Where(n => n.StartsWith(prefix, StringComparison.Ordinal)))
            {
                using var res = asm.GetManifestResourceStream(name);
                if (res == null) continue;
                using var fs = File.Create(Path.Combine(dir, name[prefix.Length..]));
                res.CopyTo(fs);
            }
            Process.Start(new ProcessStartInfo(dir) { UseShellExecute = true });
        }
        catch (Exception ex)
        {
            MessageBox.Show(this, "无法打开许可证文件夹：" + ex.Message, "云海去水印");
        }
    }

    /// 当前版本号，例如 v1.3.0（从程序集的版本信息读取，不写死）
    static string VersionText
    {
        get
        {
            var asm = System.Reflection.Assembly.GetExecutingAssembly();
            var info = (System.Reflection.AssemblyInformationalVersionAttribute?)Attribute.GetCustomAttribute(
                asm, typeof(System.Reflection.AssemblyInformationalVersionAttribute));
            var v = info?.InformationalVersion?.Split('+')[0];
            if (string.IsNullOrEmpty(v)) v = asm.GetName().Version?.ToString(3) ?? "";
            return v.Length == 0 ? "" : "v" + v;
        }
    }

    void OnLoaded(object sender, RoutedEventArgs e)
    {
        // 先按内容 560×620 定好窗口大小，再放开拉伸（限制在 560–680 宽）
        double chromeW = ActualWidth - Root.ActualWidth;
        double chromeH = ActualHeight - Root.ActualHeight;
        SizeToContent = SizeToContent.Manual;
        Root.Width = double.NaN;
        Root.Height = double.NaN;
        MinWidth = ContentMinWidth + chromeW;
        MaxWidth = ContentMaxWidth + chromeW;
        MinHeight = ContentMinHeight + chromeH;
        Width = ContentWidth + chromeW;
        Height = ContentHeight + chromeH;
        var area = SystemParameters.WorkArea;
        if (Height > area.Height) Height = Math.Max(MinHeight, area.Height);
        Left = area.Left + (area.Width - Width) / 2;
        Top = area.Top + Math.Max(0, (area.Height - Height) / 2);
        LayoutTitleRow();
    }

    void LayoutTitleRow()
    {
        InputTitle.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        QualityPicker.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        bool fits = InputTitle.DesiredSize.Width + 8 + QualityPicker.DesiredSize.Width <= TitleRow.ActualWidth;
        if (fits)
        {
            Grid.SetRow(QualityPicker, 0); Grid.SetColumn(QualityPicker, 2);
            QualityPicker.Margin = new Thickness(0);
            QualityPicker.HorizontalAlignment = HorizontalAlignment.Right;
        }
        else
        {
            Grid.SetRow(QualityPicker, 1); Grid.SetColumn(QualityPicker, 0);
            Grid.SetColumnSpan(QualityPicker, 3);
            QualityPicker.Margin = new Thickness(0, 8, 0, 0);
            QualityPicker.HorizontalAlignment = HorizontalAlignment.Left;
        }
    }

    // ===== 设置：Ctrl+, 或者点窗口左上角图标 / 右键标题栏 →「设置…」（对应 Mac 菜单「云海去水印 → 设置…」）=====
    const int WM_SYSCOMMAND = 0x0112;
    const int IDM_SETTINGS = 0x1000;
    [DllImport("user32.dll")] static extern IntPtr GetSystemMenu(IntPtr hWnd, bool bRevert);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool InsertMenu(IntPtr hMenu, uint pos, uint flags, UIntPtr id, string? text);
    const uint MF_BYPOSITION = 0x400, MF_STRING = 0x0, MF_SEPARATOR = 0x800;

    void AddSettingsToSystemMenu()
    {
        var hwnd = new WindowInteropHelper(this).Handle;
        var menu = GetSystemMenu(hwnd, false);
        if (menu != IntPtr.Zero)
        {
            InsertMenu(menu, 0, MF_BYPOSITION | MF_STRING, (UIntPtr)IDM_SETTINGS, "设置…\tCtrl+,");
            InsertMenu(menu, 1, MF_BYPOSITION | MF_SEPARATOR, UIntPtr.Zero, null);
        }
        HwndSource.FromHwnd(hwnd)?.AddHook((IntPtr h, int msg, IntPtr w, IntPtr l, ref bool handled) =>
        {
            if (msg == WM_SYSCOMMAND && ((int)w & 0xFFF0) == IDM_SETTINGS)
            {
                handled = true;
                Dispatcher.InvokeAsync(ShowSettings);
            }
            return IntPtr.Zero;
        });
    }

    SettingsWindow? _settings;
    void ShowSettings()
    {
        if (_settings != null) { _settings.Activate(); return; }
        _settings = new SettingsWindow { Owner = this };
        _settings.Closed += (_, _) => _settings = null;
        _settings.Show();
    }

    void SettingsCommand_Executed(object sender, ExecutedRoutedEventArgs e) => ShowSettings();
    void ParseCommand_Executed(object sender, ExecutedRoutedEventArgs e) { if (ParseButton.IsEnabled) Parse(); }

    // ===== 画质 =====
    void SyncQuality()
    {
        _syncingQuality = true;
        QHighest.IsChecked = Prefs.QualityMode == QualityMode.Highest;
        QH264.IsChecked = Prefs.QualityMode == QualityMode.PreferH264;
        _syncingQuality = false;
    }

    void Quality_Checked(object sender, RoutedEventArgs e)
    {
        if (_syncingQuality) return;
        Prefs.QualityMode = QH264.IsChecked == true ? QualityMode.PreferH264 : QualityMode.Highest;
        UpdateInfo();
    }

    // ===== 界面状态 =====
    void SetError(string s) { ErrorText.Text = s; ErrorText.Visibility = s.Length > 0 ? Visibility.Visible : Visibility.Collapsed; _picker?.Refresh(); }
    void SetStatus(string s) { StatusText.Text = s; StatusText.Visibility = s.Length > 0 ? Visibility.Visible : Visibility.Collapsed; _picker?.Refresh(); }

    // 给「选择要下载的内容」窗口用
    internal bool IsDownloading => _isDownloading;
    internal bool Busy => IsBusy;
    internal string StatusMessage => StatusText.Text;
    internal string ErrorMessage => ErrorText.Text;
    internal bool HasResult => _savedFile != null;
    internal void CancelDownload() => _cts?.Cancel();
    void SetProgress(double p) { Progress.Value = p; PercentText.Text = $"{Math.Round(p * 100):0}%"; }

    void UpdateUI()
    {
        bool busy = IsBusy;
        Location.IsEnabled = !_isDownloading;
        QualityPicker.IsEnabled = !_isDownloading && _info?.Album == null;   // 图集没有画质可选
        PasteButton.IsEnabled = !busy;
        ParseButton.IsEnabled = !busy && Input.Text.Trim().Length > 0;
        BusyPanel.Visibility = busy ? Visibility.Visible : Visibility.Collapsed;
        VideoButton.IsEnabled = BothButton.IsEnabled = AudioButton.IsEnabled = !busy;
        AlbumAllButton.IsEnabled = AlbumPickButton.IsEnabled = !busy;
        AlbumAudioButton.IsEnabled = !busy && _info?.Album?.MusicUrls.Count > 0;
        ProgressPanel.Visibility = _isDownloading || _savedFile != null ? Visibility.Visible : Visibility.Collapsed;
        RevealButton.Visibility = _savedFile != null ? Visibility.Visible : Visibility.Collapsed;
        _picker?.Refresh();
    }

    void UpdateInfo()
    {
        if (_info == null) { InfoPanel.Visibility = Visibility.Collapsed; return; }
        InfoPanel.Visibility = Visibility.Visible;
        PlatformText.Text = _info.Platform.Name();
        TitleText.Text = _info.Title.Length == 0 ? "（无描述）" : _info.Title;
        var album = _info.Album;
        var c = _info.Best(Prefs.QualityMode);
        QualityText.Text = album != null ? album.Summary
            : c == null ? "" : $"画质：{c.ResolutionText}{CodecText(c)}（{Prefs.QualityMode.Title()}）";
        IdText.Text = $"{(album == null ? "视频" : "作品")} ID：{_info.Id}";
        var video = album == null ? Visibility.Visible : Visibility.Collapsed;
        var albumVis = album != null ? Visibility.Visible : Visibility.Collapsed;
        VideoButton.Visibility = BothButton.Visibility = AudioButton.Visibility = video;
        AlbumAllButton.Visibility = AlbumAudioButton.Visibility = albumVis;
        // 多于一项的图集才显示「选择下载…」
        AlbumPickButton.Visibility = album?.Items.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
        UpdateUI();
    }

    static string CodecText(VideoCandidate c) => c.IsH264 switch
    {
        true => " · H.264",
        false => " · H.265",
        null => "",
    };

    async void LoadCover(Uri? url)
    {
        Cover.Source = null;
        CoverPlaceholder.Visibility = Visibility.Visible;
        if (url == null) return;
        try
        {
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(20));
            var bytes = await HttpDownloader.Client.GetByteArrayAsync(url, cts.Token);
            if (_info?.CoverUrl != url) return;
            var bmp = new BitmapImage();
            bmp.BeginInit();
            bmp.CacheOption = BitmapCacheOption.OnLoad;
            bmp.StreamSource = new MemoryStream(bytes);
            bmp.EndInit();
            bmp.Freeze();
            Cover.Source = bmp;
            CoverPlaceholder.Visibility = Visibility.Collapsed;
        }
        catch { /* 封面加载失败时显示占位图 */ }
    }

    // ===== 操作 =====
    void Input_TextChanged(object sender, TextChangedEventArgs e) => UpdateUI();

    void Paste_Click(object sender, RoutedEventArgs e)
    {
        try { if (Clipboard.ContainsText()) Input.Text = Clipboard.GetText(); } catch { }
    }

    void Parse_Click(object sender, RoutedEventArgs e) => Parse();
    void Cancel_Click(object sender, RoutedEventArgs e) => _cts?.Cancel();
    void Video_Click(object sender, RoutedEventArgs e) => Download(Mode.Video);
    void Both_Click(object sender, RoutedEventArgs e) => Download(Mode.Both);
    void Audio_Click(object sender, RoutedEventArgs e) => Download(Mode.Audio);

    void Reveal_Click(object sender, RoutedEventArgs e)
    {
        if (_savedFile == null) return;
        try { Process.Start("explorer.exe", $"/select,\"{_savedFile}\""); } catch { }
    }

    async void Parse()
    {
        // 链接和上一次解析的一样：可能这次没有复制成功，先提醒（默认「取消」）
        var pending = LinkParser.FirstUrl(Input.Text);
        if (pending != null && LinkParser.IsSameAsLast(pending, _lastParsedUrl))
        {
            bool again = ChoiceDialog.Show(this, "链接和上一次相同",
                "这个链接和你上一次解析的一样，可能这次没有复制成功。确定要再解析一次吗？",
                primary: "继续解析", secondary: "取消", primaryIsDefault: false);
            if (!again) return;
        }

        _cts?.Cancel();
        _picker?.Close();
        SetError(""); SetStatus("");
        _info = null; _savedFile = null; SetProgress(0);
        UpdateInfo();

        var url = LinkParser.FirstUrl(Input.Text);
        if (url == null)
        {
            UpdateUI();
            ShowParseFailed();
            return;
        }
        // 每次开始解析都记下这个链接（不管成功还是失败）
        _lastParsedUrl = url;
        // 不是抖音 / TikTok 的链接：用内置 yt-dlp 尝试解析
        var platform = PlatformExt.Detect(url) ?? Platform.Other;

        var cts = new CancellationTokenSource();
        _cts = cts;
        _isParsing = true;
        SetStatus(platform == Platform.Other ? "正在解析链接…" : $"正在解析{platform.Name()}链接…");
        UpdateUI();
        try
        {
            VideoInfo result;
            if (platform == Platform.Kuaishou)
            {
                result = await KuaishouService.FetchInfo(url, cts.Token);
            }
            else if (platform == Platform.X)
            {
                result = await XService.FetchInfo(url, cts.Token);
            }
            else if (platform == Platform.Instagram)
            {
                result = await InstagramService.FetchInfo(url, cts.Token);
            }
            else if (platform == Platform.TikTok)
            {
                result = await TikTokService.FetchInfo(url, cts.Token);
            }
            else if (platform == Platform.Other)
            {
                try
                {
                    result = await TikTokService.FetchInfo(url, cts.Token, Platform.Other);
                }
                catch (Exception ex) when (ex is not OperationCanceledException)
                {
                    // yt-dlp 报错，或没有可用的视频格式
                    DownloadErrorText.Log("其他来源解析失败：" + url + " | " + ex.Message);
                    if (_cts == cts)
                    {
                        SetStatus("");
                        _isParsing = false;
                        UpdateUI();
                        ShowParseFailed();
                    }
                    return;
                }
            }
            else
            {
                var id = await DouyinService.ResolveVideoId(url, DouyinWebFetcher.UserAgent, cts.Token);
                var json = await DouyinWebFetcher.FetchDetail(id,
                    () => SetStatus("抖音可能需要验证，请在弹出的窗口里完成滑块，完成后会自动继续。"), cts.Token);
                result = DouyinService.ParseDetail(json, id);
            }
            cts.Token.ThrowIfCancellationRequested();
            _info = result;
            SetStatus("解析成功");
            UpdateInfo();
            LoadCover(result.CoverUrl);
        }
        catch (OperationCanceledException)
        {
            if (_cts == cts) SetStatus("");
        }
        catch (Exception ex)
        {
            if (_cts == cts) { SetStatus(""); SetError(ex.Message); }
        }
        finally
        {
            if (_cts == cts) { _isParsing = false; UpdateUI(); }
        }
    }

    /// 「解析失败」提示框（没找到链接，或其他来源解析失败时弹出）
    void ShowParseFailed() =>
        MessageBox.Show(this, "来源无法解析，解析失败", "解析失败", MessageBoxButton.OK, MessageBoxImage.Warning);

    async void Download(Mode mode)
    {
        var info = _info;
        var cand = Selected;
        if (info == null || cand == null) return;
        _cts?.Cancel();
        var cts = new CancellationTokenSource();
        _cts = cts;
        var ct = cts.Token;
        SetError("");
        _savedFile = null;
        SetProgress(0);
        _isDownloading = true;
        SetStatus(mode == Mode.Audio ? "正在下载视频（用于提取音频）…" : $"正在下载 {cand.ResolutionText}…");
        UpdateUI();

        string? tempDir = null;
        string? videoKept = null;     // 已下好、需要保留的视频
        var step = "下载视频";
        FileNaming.Destination? dest = null;
        string[] exts = mode switch
        {
            Mode.Video => new[] { "mp4" },
            Mode.Audio => new[] { "m4a" },
            _ => new[] { "mp4", "m4a" },
        };
        try
        {
            var d = FileNaming.UniqueDestination(info.FileBaseName, exts);
            dest = d;

            // 视频保存位置：仅音频时放临时文件夹
            string videoPath;
            if (mode == Mode.Audio)
            {
                tempDir = Path.Combine(Path.GetTempPath(), "YunHai-" + Guid.NewGuid().ToString("N"));
                Directory.CreateDirectory(tempDir);
                videoPath = Path.Combine(tempDir, "video.mp4");
            }
            else videoPath = d.Path("mp4");

            // 其他来源「仅下载音频」且有 m4a 音频：直接下载音频，不经过视频
            bool directAudio = mode == Mode.Audio && info.Platform == Platform.Other && info.HasM4AAudio;
            if (directAudio) { step = "下载音频"; SetStatus("正在下载音频…"); }

            // 进度：只下视频时下载占 100%；需要导出音频时下载占 90%，导出占 10%
            double scale = (mode == Mode.Video || directAudio) ? 1.0 : 0.9;
            // 其他来源合并下载时 yt-dlp 会先后下载视频和音频，进度只增不减
            Action<double> onProgress = p => Dispatcher.InvokeAsync(() =>
            {
                if (_cts == cts) SetProgress(Math.Max(Progress.Value, p * scale));
            });

            if (cand.YtdlpFormat != null && info.Platform == Platform.Other)
            {
                if (directAudio)
                    await TikTokService.Download(info, cand.YtdlpFormat, d.Path("m4a"), onProgress, ct, TikTokService.OtherAudioArgs);
                else
                    await TikTokService.Download(info, cand.YtdlpFormat, videoPath, onProgress, ct,
                        TikTokService.OtherVideoArgs(Prefs.QualityMode == QualityMode.PreferH264));
            }
            else if (cand.YtdlpFormat != null && info.Platform == Platform.Instagram)
                await TikTokService.Download(info, cand.YtdlpFormat, videoPath, onProgress, ct,
                    new[] { "-f", cand.YtdlpFormat, "--merge-output-format", "mp4" });
            else if (cand.YtdlpFormat != null)
                await TikTokService.Download(info, cand.YtdlpFormat, videoPath, onProgress, ct);
            else if (info.Platform == Platform.Kuaishou)
                await KuaishouService.Download(cand.Urls, videoPath, onProgress, ct);
            else if (info.Platform == Platform.X)
                await XService.Download(cand.Urls, videoPath, onProgress, ct);
            else
                await DouyinService.Download(cand.Urls, videoPath, DouyinWebFetcher.UserAgent, DouyinWebFetcher.CookieHeader, onProgress, ct);
            ct.ThrowIfCancellationRequested();
            if (mode != Mode.Audio) videoKept = videoPath;

            if (mode != Mode.Video && !directAudio)
            {
                step = "提取音频";
                SetStatus("正在提取音频…");
                SetProgress(0.9);
                await AudioExtractor.ExtractAudio(videoPath, d.Path("m4a"), ct);
            }

            bool wroteTxt = WriteTxtIfNeeded(d, info.Title);
            if (tempDir != null) TryDeleteDir(tempDir);
            SetProgress(1);
            // 「在资源管理器中显示」选中视频（仅音频时选中音频）
            _savedFile = mode == Mode.Audio ? d.Path("m4a") : d.Path("mp4");
            var names = string.Join("\n", exts.Select(x => Path.GetFileName(d.Path(x))));
            SetStatus("下载完成：" + names
                + (wroteTxt ? "\n（描述过长，文件名已截断，完整描述另存为同名 .txt）"
                   : d.Truncated ? "\n（描述过长，文件名已截断）" : ""));
            _isDownloading = false;
            UpdateUI();
            ShowDownloadSucceeded(d, names, wroteTxt);
        }
        catch (Exception error)
        {
            if (tempDir != null) TryDeleteDir(tempDir);
            // 删掉没完成的文件；视频已下好就保留
            if (dest != null)
            {
                if (mode != Mode.Video) HttpDownloader.TryDelete(dest.Path("m4a"));
                if (videoKept == null && mode != Mode.Audio) HttpDownloader.TryDelete(dest.Path("mp4"));
            }
            if (videoKept != null && dest != null)
            {
                WriteTxtIfNeeded(dest, info.Title);
                _savedFile = videoKept;
            }
            if (_cts == cts || error is not OperationCanceledException)
            {
                if (error is OperationCanceledException)
                {
                    SetStatus(videoKept != null ? $"已取消提取音频（视频已保存：{Path.GetFileName(videoKept)}）" : "已取消");
                }
                else
                {
                    SetStatus("");
                    // 每条提示只加一层前缀
                    string prefix = mode switch { Mode.Audio => "音频下载失败：", Mode.Both => "视频下载失败：", _ => "下载失败：" };
                    if (step == "提取音频")
                    {
                        // AudioExtractor 的错误自带「提取音频失败」等说明
                        var msg = error.Message.StartsWith("提取音频失败") ? error.Message : "提取音频失败：" + error.Message;
                        SetError(videoKept != null ? $"视频已保存（{Path.GetFileName(videoKept)}），但{msg}" : msg);
                    }
                    else if (error is DownloadError de)
                        SetError(prefix + de.Reason);
                    else if (error is AppError)
                        // 下载前的中文提示（下载文件夹不可用、找不到 yt-dlp 等），原样显示
                        SetError(error.Message);
                    else
                        SetError(prefix + DownloadError.FromException(error).Reason);
                }
            }
        }
        finally
        {
            if (_cts == cts) { _isDownloading = false; UpdateUI(); }
        }
    }

    /// 下载成功：提示音 + 提示框（可「在资源管理器中显示」）
    void ShowDownloadSucceeded(FileNaming.Destination d, string names, bool wroteTxt)
    {
        if (Prefs.PlaySuccessSound)
        {
            try { System.Media.SystemSounds.Asterisk.Play(); } catch { }
        }
        var folder = Path.GetDirectoryName(d.Stem) ?? "";
        var msg = "已保存：\n" + names + "\n\n所在文件夹：\n" + folder;
        if (wroteTxt) msg += "\n\n描述过长，文件名已截断，完整描述另存为：\n" + Path.GetFileName(d.TextPath);
        else if (d.Truncated) msg += "\n\n描述过长，文件名已截断。";
        bool reveal = ChoiceDialog.Show(this, "下载成功", msg,
            primary: "在资源管理器中显示", secondary: "好", primaryIsDefault: false);
        if (reveal) Reveal_Click(this, new RoutedEventArgs());
    }

    /// 截断时另存一份完整描述（每次下载只存一份）
    bool WriteTxtIfNeeded(FileNaming.Destination d, string title)
    {
        if (!d.Truncated || !Prefs.SaveFullDescTxt) return false;
        try
        {
            File.WriteAllText(d.TextPath, title, new System.Text.UTF8Encoding(true));
            return true;
        }
        catch (Exception ex)
        {
            SetError("描述太长被截断，但保存完整描述 .txt 失败：" + ex.Message);
            return false;
        }
    }

    static void TryDeleteDir(string dir)
    {
        try { Directory.Delete(dir, true); } catch { }
    }
}
