using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using Microsoft.Win32;

namespace YunHai;

public partial class LocationRow : UserControl
{
    public LocationRow()
    {
        InitializeComponent();
        Refresh();
        Prefs.Changed += OnPrefsChanged;
        Unloaded += (_, _) => Prefs.Changed -= OnPrefsChanged;
        Loaded += (_, _) => { Prefs.Changed -= OnPrefsChanged; Prefs.Changed += OnPrefsChanged; Refresh(); };
    }

    public bool ShowLabel
    {
        get => Label.Visibility == Visibility.Visible;
        set => Label.Visibility = value ? Visibility.Visible : Visibility.Collapsed;
    }

    void OnPrefsChanged() => Dispatcher.InvokeAsync(Refresh);

    void Refresh()
    {
        var dir = Prefs.DownloadDirectory;
        PathText.ToolTip = dir;
        ResetButton.IsEnabled = !string.IsNullOrEmpty(Prefs.DownloadPath);
        Fit();
    }

    protected override void OnRenderSizeChanged(SizeChangedInfo sizeInfo)
    {
        base.OnRenderSizeChanged(sizeInfo);
        Dispatcher.InvokeAsync(Fit, System.Windows.Threading.DispatcherPriority.Render);
    }

    // 路径太长时省略中间部分（和 Mac 版一样）
    void Fit()
    {
        var s = Prefs.DownloadDirectory;
        var avail = PathColumn.ActualWidth;
        if (avail <= 0) { PathText.Text = s; return; }
        if (Measure(s) <= avail) { PathText.Text = s; return; }
        int lo = 0, hi = s.Length;
        while (lo < hi)
        {
            int mid = (lo + hi + 1) / 2;
            if (Measure(Mid(s, mid)) <= avail) lo = mid; else hi = mid - 1;
        }
        PathText.Text = Mid(s, lo);
    }

    static string Mid(string s, int keep)
    {
        int head = keep / 2, tail = keep - head;
        return s[..head] + "…" + s[^tail..];
    }

    double Measure(string t)
    {
        var ft = new System.Windows.Media.FormattedText(t, System.Globalization.CultureInfo.CurrentUICulture,
            FlowDirection.LeftToRight,
            new System.Windows.Media.Typeface(PathText.FontFamily, PathText.FontStyle, PathText.FontWeight, PathText.FontStretch),
            PathText.FontSize, System.Windows.Media.Brushes.Black,
            System.Windows.Media.VisualTreeHelper.GetDpi(this).PixelsPerDip);
        return ft.WidthIncludingTrailingWhitespace;
    }

    void Change_Click(object sender, RoutedEventArgs e)
    {
        var dir = Prefs.DownloadDirectory;
        try { Directory.CreateDirectory(dir); } catch { }
        var dlg = new OpenFolderDialog
        {
            Title = "选择下载文件的保存位置",
            InitialDirectory = Directory.Exists(dir) ? dir : "",
            Multiselect = false,
        };
        if (dlg.ShowDialog(Window.GetWindow(this)) == true && !string.IsNullOrEmpty(dlg.FolderName))
            Prefs.DownloadPath = dlg.FolderName;
    }

    void Open_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            var d = FileNaming.OutputDirectory();
            Process.Start(new ProcessStartInfo(d) { UseShellExecute = true });
        }
        catch (Exception ex)
        {
            MessageBox.Show(Window.GetWindow(this), ex.Message, "无法打开下载文件夹", MessageBoxButton.OK, MessageBoxImage.Warning);
        }
    }

    void Reset_Click(object sender, RoutedEventArgs e) => Prefs.DownloadPath = "";
}
