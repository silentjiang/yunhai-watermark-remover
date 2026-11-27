using System.Windows;
using System.Windows.Threading;

namespace YunHai;

public partial class App : Application
{
    protected override void OnStartup(StartupEventArgs e)
    {
        DispatcherUnhandledException += OnUnhandled;
        base.OnStartup(e);
    }

    void OnUnhandled(object sender, DispatcherUnhandledExceptionEventArgs e)
    {
        MessageBox.Show(e.Exception.Message, "云海去水印 出错了", MessageBoxButton.OK, MessageBoxImage.Warning);
        e.Handled = true;
    }
}
