using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Shapes;

namespace YunHai;

/// <summary>小转圈（对应 Mac 版的 ProgressView）</summary>
public sealed class Spinner : Grid
{
    public Spinner()
    {
        var arc = new Ellipse
        {
            Stroke = new SolidColorBrush(Color.FromRgb(0x8E, 0x8E, 0x93)),
            StrokeThickness = 2,
            StrokeDashArray = new DoubleCollection { 5, 3 },
            RenderTransformOrigin = new Point(0.5, 0.5),
        };
        var rot = new RotateTransform();
        arc.RenderTransform = rot;
        Children.Add(arc);
        IsVisibleChanged += (_, _) =>
        {
            if (IsVisible)
                rot.BeginAnimation(RotateTransform.AngleProperty,
                    new DoubleAnimation(0, 360, TimeSpan.FromSeconds(1)) { RepeatBehavior = RepeatBehavior.Forever });
            else
                rot.BeginAnimation(RotateTransform.AngleProperty, null);
        };
    }
}
