using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace YunHai;

/// <summary>
/// 简单的两按钮提示框（系统 MessageBox 不能自定义按钮文字）。
/// 对应 Mac 版的 .alert：标题、正文、一个默认按钮和一个次要按钮。
/// </summary>
public sealed class ChoiceDialog : Window
{
    bool _primary;

    ChoiceDialog(string title, string message, string primary, string secondary, bool primaryIsDefault)
    {
        Title = title;
        SizeToContent = SizeToContent.WidthAndHeight;
        ResizeMode = ResizeMode.NoResize;
        ShowInTaskbar = false;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        Background = Brushes.White;
        UseLayoutRounding = true;
        if (Application.Current?.TryFindResource("UIFont") is FontFamily font) FontFamily = font;
        FontSize = 13;

        var root = new StackPanel { Margin = new Thickness(22, 18, 22, 16), MaxWidth = 460, MinWidth = 320 };
        root.Children.Add(new TextBlock
        {
            Text = title,
            FontWeight = FontWeights.Bold,
            FontSize = 15,
            Margin = new Thickness(0, 0, 0, 10),
            TextWrapping = TextWrapping.Wrap,
        });
        root.Children.Add(new TextBox
        {
            Text = message,
            TextWrapping = TextWrapping.Wrap,
            IsReadOnly = true,
            BorderThickness = new Thickness(0),
            Background = Brushes.Transparent,
            Margin = new Thickness(0, 0, 0, 18),
        });

        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        var sec = new Button { Content = secondary, MinWidth = 96, Padding = new Thickness(12, 4, 12, 4), Margin = new Thickness(0, 0, 10, 0) };
        var pri = new Button { Content = primary, MinWidth = 96, Padding = new Thickness(12, 4, 12, 4) };
        // 默认按钮：按回车触发；Esc 总是等于次要按钮（关闭）
        if (primaryIsDefault) { pri.IsDefault = true; sec.IsCancel = true; }
        else { sec.IsDefault = true; sec.IsCancel = true; }
        pri.Click += (_, _) => { _primary = true; Close(); };
        sec.Click += (_, _) => { _primary = false; Close(); };
        buttons.Children.Add(sec);
        buttons.Children.Add(pri);
        root.Children.Add(buttons);
        Content = root;

        Loaded += (_, _) => (primaryIsDefault ? pri : sec).Focus();
    }

    /// 显示提示框；点了主按钮返回 true，点次要按钮、按 Esc 或关闭窗口返回 false
    public static bool Show(Window owner, string title, string message, string primary, string secondary, bool primaryIsDefault)
    {
        var d = new ChoiceDialog(title, message, primary, secondary, primaryIsDefault) { Owner = owner };
        d.ShowDialog();
        return d._primary;
    }
}
