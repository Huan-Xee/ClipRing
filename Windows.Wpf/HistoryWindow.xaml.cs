using System;
using System.Collections.Generic;
using System.Windows;
using System.Windows.Interop;

namespace ClipRing.Wpf;

internal sealed record Clip(string Text)
{
    public string Preview => Text[..Math.Min(Text.Length, 160)].Replace('\r', ' ').Replace('\n', ' ').Replace('\t', ' ');
}

public partial class HistoryWindow : Window
{
    internal readonly IntPtr Handle;

    public HistoryWindow()
    {
        InitializeComponent();
        Handle = new WindowInteropHelper(this).EnsureHandle();
        var source = HwndSource.FromHwnd(Handle);
        source.AddHook(PreventActivation);
        Native.MakePassive(Handle);
    }

    private static IntPtr PreventActivation(IntPtr hwnd, int message, IntPtr w, IntPtr l, ref bool handled)
    {
        if (message != 0x21) return IntPtr.Zero; // WM_MOUSEACTIVATE
        handled = true;
        return 3; // MA_NOACTIVATE
    }

    internal void Open(IReadOnlyList<Clip> items)
    {
        Rows.ItemsSource = items;
        Rows.SelectedIndex = 0;
        Rows.ScrollIntoView(items[0]);
        var cursor = System.Windows.Forms.Cursor.Position;
        var area = System.Windows.Forms.Screen.FromPoint(cursor).WorkingArea;
        Native.Place(Handle, cursor.X, cursor.Y);
        Opacity = 0;
        Show();
        UpdateLayout();
        Native.GetWindowRect(Handle, out var rect);
        int x = Math.Clamp(cursor.X + 10, area.Left, Math.Max(area.Left, area.Right - (rect.Right - rect.Left)));
        int y = Math.Clamp(cursor.Y + 12, area.Top, Math.Max(area.Top, area.Bottom - (rect.Bottom - rect.Top)));
        Native.Place(Handle, x, y);
        Opacity = 1;
    }

    internal Clip? Selection => Rows.SelectedItem as Clip;

    internal void Advance()
    {
        Rows.SelectedIndex = (Rows.SelectedIndex + 1) % Rows.Items.Count;
        Rows.ScrollIntoView(Rows.SelectedItem);
    }
}
