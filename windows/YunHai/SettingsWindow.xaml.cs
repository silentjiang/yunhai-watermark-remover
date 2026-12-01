using System.Windows;
using System.Windows.Input;

namespace YunHai;

public partial class SettingsWindow : Window
{
    bool _syncing;

    public SettingsWindow()
    {
        InitializeComponent();
        Sync();
        Action onChanged = () => Dispatcher.InvokeAsync(Sync);
        Prefs.Changed += onChanged;
        Closed += (_, _) => Prefs.Changed -= onChanged;
        KeyDown += (_, e) => { if (e.Key == Key.Escape) Close(); };
    }

    void Sync()
    {
        _syncing = true;
        QHighest.IsChecked = Prefs.QualityMode == QualityMode.Highest;
        QH264.IsChecked = Prefs.QualityMode == QualityMode.PreferH264;
        SaveTxt.IsChecked = Prefs.SaveFullDescTxt;
        PlaySound.IsChecked = Prefs.PlaySuccessSound;
        _syncing = false;
    }

    void Quality_Checked(object sender, RoutedEventArgs e)
    {
        if (_syncing) return;
        Prefs.QualityMode = QH264.IsChecked == true ? QualityMode.PreferH264 : QualityMode.Highest;
    }

    void SaveTxt_Changed(object sender, RoutedEventArgs e)
    {
        if (_syncing) return;
        Prefs.SaveFullDescTxt = SaveTxt.IsChecked == true;
    }

    void PlaySound_Changed(object sender, RoutedEventArgs e)
    {
        if (_syncing) return;
        Prefs.PlaySuccessSound = PlaySound.IsChecked == true;
    }
}
