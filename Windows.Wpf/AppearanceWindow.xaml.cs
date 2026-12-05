using System;
using System.IO;
using System.Windows;

namespace PasteBack.Wpf;

public partial class AppearanceWindow : Window
{
    private readonly Action<Appearance> apply;
    private HistoryWindow? preview;
    private bool ready;

    internal AppearanceWindow(Appearance current, Action<Appearance> apply)
    {
        this.apply = apply;
        InitializeComponent();
        Tint.Value = current.OpacityPercent;
        Radius.Value = current.Radius;
        Glass.IsChecked = current.Frosted;
        ready = true;
        Refresh();
        Deactivated += (_, _) => preview?.Hide();
        Closed += (_, _) => preview?.Close();
    }

    private Appearance Draft => new() {
        OpacityPercent = (int)Tint.Value, Radius = (int)Radius.Value, Frosted = Glass.IsChecked == true
    };

    private void GlassChanged(object sender, RoutedEventArgs e)
    {
        if (!ready) return;
        if (Glass.IsChecked == true && Tint.Value == 100) Tint.Value = 78;
        Refresh();
    }

    private void Changed(object sender, RoutedEventArgs e)
    {
        if (ready) Refresh();
    }

    private void Refresh()
    {
        preview?.ApplyAppearance(Draft);
        string message = SystemParameters.HighContrast || !Backdrop.TransparencyEnabled()
            ? "Windows 当前使用不透明背景。可在系统个性化设置中调整透明效果或对比度主题。"
            : Draft.Frosted && preview is { IsVisible: true, FrostedActive: false }
                ? "当前桌面未启用磨玻璃，预览使用透明背景。"
                : "";
        Notice.Text = message;
        Notice.Visibility = message.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    private void PreviewClicked(object sender, RoutedEventArgs e)
    {
        preview ??= new HistoryWindow();
        var point = PointToScreen(new Point(ActualWidth + 4, 0));
        var scale = System.Windows.Media.VisualTreeHelper.GetDpi(this);
        var area = System.Windows.Forms.Screen.FromHandle(new System.Windows.Interop.WindowInteropHelper(this).Handle).WorkingArea;
        if (point.X + preview.Width * scale.DpiScaleX + 10 > area.Right)
            point = PointToScreen(new Point(-preview.Width - 18, 0));
        preview.Open([new Clip("选中的记录"), new Clip("普通记录")], new System.Drawing.Point((int)point.X, (int)point.Y));
        Refresh();
    }

    private void SaveClicked(object sender, RoutedEventArgs e)
    {
        try { Draft.Save(Appearance.FilePath); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            MessageBox.Show(this, ex.Message, "无法保存外观设置");
            return;
        }
        apply(Draft);
        Close();
    }

    private void CancelClicked(object sender, RoutedEventArgs e) => Close();
}
