using System.Net.Http;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace YunHai;

/// <summary>
/// 「选择要下载的内容」窗口：缩略图网格，勾选后「下载所选」，或单独下载某一项。与 Mac 版 AlbumPicker 一致。
/// 点「下载所选」开始下载后关闭窗口，进度和结果在主界面显示；单独下载某一项时窗口不关，底部显示进度。
/// </summary>
public sealed class AlbumPickerWindow : Window
{
    const int MaxConcurrent = 4;
    static readonly Brush Accent = new SolidColorBrush(Color.FromRgb(0x00, 0x67, 0xC0));
    static readonly Brush AccentLight = new SolidColorBrush(Color.FromArgb(0x26, 0x00, 0x67, 0xC0));
    static readonly Brush CardBg = new SolidColorBrush(Color.FromArgb(0x14, 0x80, 0x80, 0x80));
    static readonly Brush Secondary = new SolidColorBrush(Color.FromRgb(0x6E, 0x6E, 0x73));

    readonly MainWindow _main;
    readonly ImageAlbum _album;
    readonly HashSet<int> _selected = new();
    readonly List<(Border Card, TextBlock Check, Button Download)> _cards = new();
    readonly CancellationTokenSource _loading = new();

    readonly Button _all, _none, _downloadSelected, _stop;
    readonly TextBlock _count, _status;
    readonly ProgressBar _spinner;

    public AlbumPickerWindow(MainWindow main, ImageAlbum album)
    {
        _main = main;
        _album = album;
        Title = "选择要下载的内容";
        Width = 760; Height = 640;
        MinWidth = 480; MinHeight = 420;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        Background = Brushes.White;
        UseLayoutRounding = true;
        if (Application.Current?.TryFindResource("UIFont") is FontFamily font) FontFamily = font;
        FontSize = 13;

        var root = new DockPanel();

        // 顶部：全选 / 全不选 / 已选 n / 共 N 项
        var top = new DockPanel { Margin = new Thickness(14) };
        _all = new Button { Content = "全选", Padding = new Thickness(12, 3, 12, 3) };
        _none = new Button { Content = "全不选", Padding = new Thickness(12, 3, 12, 3), Margin = new Thickness(12, 0, 0, 0) };
        _all.Click += (_, _) => { for (int i = 0; i < _album.Items.Count; i++) _selected.Add(i); Refresh(); };
        _none.Click += (_, _) => { _selected.Clear(); Refresh(); };
        _count = new TextBlock { Foreground = Secondary, VerticalAlignment = VerticalAlignment.Center };
        DockPanel.SetDock(_all, Dock.Left);
        DockPanel.SetDock(_none, Dock.Left);
        top.Children.Add(_all);
        top.Children.Add(_none);
        _count.HorizontalAlignment = HorizontalAlignment.Right;
        top.Children.Add(_count);
        DockPanel.SetDock(top, Dock.Top);
        root.Children.Add(top);
        var topLine = new Border { Height = 1, Background = new SolidColorBrush(Color.FromRgb(0xE0, 0xE0, 0xE0)) };
        DockPanel.SetDock(topLine, Dock.Top);
        root.Children.Add(topLine);

        // 底部：状态 + 取消 + 下载所选（n）
        var bottom = new DockPanel { Margin = new Thickness(14) };
        var buttons = new StackPanel { Orientation = Orientation.Horizontal };
        var cancel = new Button { Content = "取消", MinWidth = 80, Padding = new Thickness(12, 4, 12, 4), IsCancel = true };
        cancel.Click += (_, _) => Close();
        _downloadSelected = new Button { MinWidth = 120, Padding = new Thickness(12, 4, 12, 4), Margin = new Thickness(12, 0, 0, 0), IsDefault = true };
        _downloadSelected.Click += (_, _) =>
        {
            // 开始下载就关掉窗口，进度和结果在主界面显示
            if (_selected.Count > 0 && _main.DownloadAlbum(only: new HashSet<int>(_selected))) Close();
        };
        buttons.Children.Add(cancel);
        buttons.Children.Add(_downloadSelected);
        DockPanel.SetDock(buttons, Dock.Right);
        bottom.Children.Add(buttons);
        var statusRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        _spinner = new ProgressBar { IsIndeterminate = true, Width = 40, Height = 6, Margin = new Thickness(0, 0, 8, 0), VerticalAlignment = VerticalAlignment.Center };
        _status = new TextBlock { VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis, MaxWidth = 360 };
        _stop = new Button { Content = "停止下载", Padding = new Thickness(10, 2, 10, 2), Margin = new Thickness(8, 0, 0, 0) };
        _stop.Click += (_, _) => _main.CancelDownload();
        statusRow.Children.Add(_spinner);
        statusRow.Children.Add(_status);
        statusRow.Children.Add(_stop);
        bottom.Children.Add(statusRow);
        DockPanel.SetDock(bottom, Dock.Bottom);
        root.Children.Add(bottom);
        var bottomLine = new Border { Height = 1, Background = new SolidColorBrush(Color.FromRgb(0xE0, 0xE0, 0xE0)) };
        DockPanel.SetDock(bottomLine, Dock.Bottom);
        root.Children.Add(bottomLine);

        // 中间：缩略图网格
        var grid = new WrapPanel { Margin = new Thickness(10) };
        var images = new List<Image>();
        for (int i = 0; i < album.Items.Count; i++)
        {
            var (card, image) = MakeCard(i);
            grid.Children.Add(card);
            images.Add(image);
        }
        root.Children.Add(new ScrollViewer { Content = grid, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });

        Content = root;
        Refresh();
        Loaded += (_, _) => _ = LoadThumbnails(images, _loading.Token);
        Closed += (_, _) => _loading.Cancel();   // 停止加载缩略图
    }

    (Border, Image) MakeCard(int i)
    {
        var item = _album.Items[i];
        var image = new Image { Stretch = Stretch.Uniform };
        RenderOptions.SetBitmapScalingMode(image, BitmapScalingMode.HighQuality);
        var placeholder = new TextBlock
        {
            Text = "加载中…", Foreground = new SolidColorBrush(Color.FromArgb(0x99, 0xFF, 0xFF, 0xFF)),
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, FontSize = 12,
        };
        image.Tag = placeholder;
        var check = new TextBlock
        {
            FontSize = 18, Foreground = Brushes.White,
            HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(6),
            Effect = new System.Windows.Media.Effects.DropShadowEffect { BlurRadius = 3, ShadowDepth = 0, Opacity = 0.7 },
        };
        if (Application.Current?.TryFindResource("IconFont") is FontFamily icons) check.FontFamily = icons;
        var thumb = new Grid { Height = 220, ClipToBounds = true };
        thumb.Children.Add(new Border { Background = new SolidColorBrush(Color.FromArgb(0xD9, 0, 0, 0)), CornerRadius = new CornerRadius(6) });
        thumb.Children.Add(placeholder);
        thumb.Children.Add(image);
        thumb.Children.Add(Badge($"{i + 1}", true, HorizontalAlignment.Left, VerticalAlignment.Top));
        thumb.Children.Add(Badge(item.KindText, false, HorizontalAlignment.Right, VerticalAlignment.Bottom));
        thumb.Children.Add(check);

        var download = new Button
        {
            Margin = new Thickness(0, 8, 0, 0), Padding = new Thickness(10, 2, 10, 2),
            HorizontalAlignment = HorizontalAlignment.Center, ToolTip = $"只下载第 {i + 1} 项",
        };
        var label = new StackPanel { Orientation = Orientation.Horizontal };
        var icon = new TextBlock { Text = "\uE896", Margin = new Thickness(0, 0, 6, 0), VerticalAlignment = VerticalAlignment.Center };
        if (Application.Current?.TryFindResource("IconFont") is FontFamily f2) icon.FontFamily = f2;
        label.Children.Add(icon);
        label.Children.Add(new TextBlock { Text = "下载" });
        download.Content = label;
        download.Click += (_, e) => { e.Handled = true; _main.DownloadAlbum(only: new HashSet<int> { i }); };

        var stack = new StackPanel();
        stack.Children.Add(thumb);
        stack.Children.Add(download);
        var card = new Border
        {
            Width = 170, Margin = new Thickness(7), Padding = new Thickness(8),
            CornerRadius = new CornerRadius(10), BorderThickness = new Thickness(2), Child = stack,
            Cursor = Cursors.Hand,
        };
        AutomationPropertiesHelper(card, $"第 {i + 1} 项，{item.KindText}");
        card.MouseLeftButtonUp += (_, e) =>
        {
            if (e.OriginalSource is DependencyObject d && IsInside(d, download)) return;
            if (!_selected.Add(i)) _selected.Remove(i);
            Refresh();
        };
        _cards.Add((card, check, download));
        return (card, image);
    }

    static void AutomationPropertiesHelper(UIElement e, string name) =>
        System.Windows.Automation.AutomationProperties.SetName(e, name);

    static bool IsInside(DependencyObject d, DependencyObject container)
    {
        for (var x = d; x != null; x = VisualTreeHelper.GetParent(x) ?? LogicalTreeHelper.GetParent(x))
            if (x == container) return true;
        return false;
    }

    static Border Badge(string text, bool bold, HorizontalAlignment h, VerticalAlignment v) => new()
    {
        Background = new SolidColorBrush(Color.FromArgb(0x99, 0, 0, 0)),
        CornerRadius = new CornerRadius(4),
        Padding = new Thickness(6, 2, 6, 2),
        Margin = new Thickness(6),
        HorizontalAlignment = h,
        VerticalAlignment = v,
        Child = new TextBlock { Text = text, Foreground = Brushes.White, FontSize = 11, FontWeight = bold ? FontWeights.Bold : FontWeights.Normal },
    };

    /// 按勾选和主窗口的下载状态刷新按钮与底部状态
    public void Refresh()
    {
        int n = _album.Items.Count;
        bool busy = _main.Busy;
        _count.Text = $"已选 {_selected.Count} / 共 {n} 项";
        _all.IsEnabled = _selected.Count < n;
        _none.IsEnabled = _selected.Count > 0;
        _downloadSelected.Content = $"下载所选（{_selected.Count}）";
        _downloadSelected.IsEnabled = _selected.Count > 0 && !busy;
        for (int i = 0; i < _cards.Count; i++)
        {
            bool on = _selected.Contains(i);
            var (card, check, download) = _cards[i];
            card.Background = on ? AccentLight : CardBg;
            card.BorderBrush = on ? Accent : Brushes.Transparent;
            check.Text = on ? "\uE73A" : "\uE739";   // 勾选框（Segoe MDL2 Assets）
            check.Foreground = on ? Accent : Brushes.White;
            download.IsEnabled = !busy;
        }
        // 单独下载某一项时在底部显示进度和结果
        _spinner.Visibility = _main.IsDownloading ? Visibility.Visible : Visibility.Collapsed;
        _stop.Visibility = _main.IsDownloading ? Visibility.Visible : Visibility.Collapsed;
        if (_main.IsDownloading)
        {
            _status.Text = _main.StatusMessage;
            _status.Foreground = Secondary;
        }
        else if (_main.ErrorMessage.Length > 0)
        {
            _status.Text = _main.ErrorMessage.Replace("\n", " ");
            _status.Foreground = Brushes.Red;
        }
        else if (_main.HasResult)
        {
            _status.Text = _main.StatusMessage.Replace("\n", " ");
            _status.Foreground = Secondary;
        }
        else _status.Text = "";
        _status.ToolTip = _status.Text.Length > 0 ? _status.Text : null;
    }

    /// 同时最多加载 4 张缩略图，缩小后只放在内存里
    async Task LoadThumbnails(List<Image> images, CancellationToken ct)
    {
        using var gate = new SemaphoreSlim(MaxConcurrent);
        var tasks = images.Select(async (image, i) =>
        {
            try { await gate.WaitAsync(ct); } catch { return; }
            try
            {
                var bmp = await Fetch(_album.Items[i].ThumbnailUrls, _album.Referer, ct);
                if (ct.IsCancellationRequested) return;
                if (bmp != null)
                {
                    image.Source = bmp;
                    if (image.Tag is TextBlock p) p.Visibility = Visibility.Collapsed;
                }
                else if (image.Tag is TextBlock p) p.Text = "无法加载预览";
            }
            finally { gate.Release(); }
        });
        await Task.WhenAll(tasks);
    }

    static async Task<BitmapImage?> Fetch(List<Uri> urls, string? referer, CancellationToken ct)
    {
        foreach (var url in urls)
        {
            if (ct.IsCancellationRequested) return null;
            try
            {
                using var req = new HttpRequestMessage(HttpMethod.Get, url);
                if (referer != null) req.Headers.TryAddWithoutValidation("Referer", referer);
                req.Headers.TryAddWithoutValidation("User-Agent", DouyinWebFetcher.UserAgent);
                using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
                cts.CancelAfter(TimeSpan.FromSeconds(20));
                using var resp = await HttpDownloader.Client.SendAsync(req, cts.Token);
                if (!resp.IsSuccessStatusCode) continue;
                var bytes = await resp.Content.ReadAsByteArrayAsync(cts.Token);
                var bmp = new BitmapImage();
                bmp.BeginInit();
                bmp.CacheOption = BitmapCacheOption.OnLoad;
                bmp.DecodePixelHeight = 440;   // 缩小解码，省内存
                bmp.StreamSource = new MemoryStream(bytes);
                bmp.EndInit();
                bmp.Freeze();
                return bmp;
            }
            catch { /* 换下一个地址；webp 在没有解码器的电脑上会失败 */ }
        }
        return null;
    }
}
