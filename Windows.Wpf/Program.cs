using System;
using System.ComponentModel;
using System.Drawing;
using System.Threading;
using System.Windows;
using Forms = System.Windows.Forms;

namespace PasteBack.Wpf;

internal static class Program
{
    [STAThread]
    private static int Main()
    {
        using var singleton = new Mutex(false, @"Local\ClipRing.Desktop", out bool first);
        if (!first)
        {
            MessageBox.Show("PasteBack 已在运行。", "PasteBack");
            return 0;
        }
        Forms.Application.SetColorMode(Forms.SystemColorMode.System);
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        try
        {
            var panel = new HistoryWindow();
            var appearance = Appearance.Read(Appearance.FilePath);
            panel.ApplyAppearance(appearance);
            using var controller = new Controller(panel);
            using var menu = new Forms.ContextMenuStrip();
            AppearanceWindow? settings = null;
            menu.Items.Add("外观设置…", null, (_, _) =>
            {
                if (settings == null)
                {
                    settings = new AppearanceWindow(appearance, value => {
                        appearance = value;
                        panel.ApplyAppearance(value);
                    });
                    settings.Closed += (_, _) => settings = null;
                    settings.Show();
                }
                settings?.Activate();
            });
            menu.Items.Add("退出 PasteBack", null, (_, _) => app.Shutdown());
            using var icon = Icon.ExtractAssociatedIcon(Environment.ProcessPath!);
            using var tray = new Forms.NotifyIcon { Icon = icon ?? SystemIcons.Application,
                ContextMenuStrip = menu, Text = "PasteBack · 长按 Ctrl+V", Visible = true };
            controller.PasteFailed += () => tray.ShowBalloonTip(2000, "PasteBack", "粘贴未完成，请检查剪贴板是否正被占用，以及目标窗口的权限。", Forms.ToolTipIcon.Warning);
            return app.Run();
        }
        catch (Win32Exception error)
        {
            MessageBox.Show(error.Message, "PasteBack 启动失败");
            return 1;
        }
    }
}
