using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;

namespace PasteBack.Wpf;

public partial class HistoryWindow : Window
{
    internal readonly IntPtr Handle;
    private Appearance appearance = new();
    internal bool FrostedActive { get; private set; }
    private IReadOnlyList<Clip> entries = Array.Empty<Clip>();
    private sealed record Shortcut(string Key, string Label, string Prefix = "");
    private static readonly Shortcut[] HistoryHints = [new("Ctrl", "切换"), new("F", "搜索"), new("V", "粘贴", "松开")];
    private static readonly Shortcut[] SearchHints = [new("↑ ↓", "选择"), new("Enter", "粘贴"), new("Esc", "取消")];
    internal bool Searching { get; private set; }
    internal event Action<Clip?>? SearchFinished;

    public HistoryWindow()
    {
        InitializeComponent();
        Handle = new WindowInteropHelper(this).EnsureHandle();
        var source = HwndSource.FromHwnd(Handle);
        source.AddHook(PreventActivation);
        Native.SetPassive(Handle, true);
        ApplyAppearance(appearance);
        Hint.ItemsSource = HistoryHints;
        Deactivated += (_, _) => { if (Searching) Dismiss(); };
    }

    internal void ApplyAppearance(Appearance value)
    {
        appearance = value.Normalize();
        Resources["CandidateRadius"] = new CornerRadius(appearance.Radius);
        bool transparent = !SystemParameters.HighContrast && Backdrop.TransparencyEnabled();
        bool frost = transparent && appearance.Frosted;
        if (frost || FrostedActive) FrostedActive = Backdrop.Apply(Handle, frost) && frost;
        Surface.Opacity = transparent ? appearance.OpacityPercent / 100.0 : 1;
    }

    private IntPtr PreventActivation(IntPtr hwnd, int message, IntPtr w, IntPtr l, ref bool handled)
    {
        if (message is 0x001A or 0x031A or 0x031E && IsVisible) // settings, theme or DWM changes
            Dispatcher.InvokeAsync(() => { if (IsVisible) ApplyAppearance(appearance); });
        if (Searching && message == 0x112 && (w.ToInt64() & 0xFFF0) == 0xF060) // SC_CLOSE
        {
            handled = true;
            SearchFinished?.Invoke(null);
            return IntPtr.Zero;
        }
        if (message != 0x21 || Searching) return IntPtr.Zero; // WM_MOUSEACTIVATE
        handled = true;
        return 3; // MA_NOACTIVATE
    }

    internal void Open(IReadOnlyList<Clip> items, System.Drawing.Point? anchor = null)
    {
        entries = items;
        SearchPreview.SetTerms(Rows, Array.Empty<string>());
        Rows.ItemsSource = items;
        Rows.SelectedIndex = 0;
        Rows.ScrollIntoView(items[0]);
        var cursor = anchor ?? System.Windows.Forms.Cursor.Position;
        var area = System.Windows.Forms.Screen.FromPoint(cursor).WorkingArea;
        Native.Place(Handle, cursor.X, cursor.Y);
        Opacity = 0;
        Show();
        ApplyAppearance(appearance);
        UpdateLayout();
        FitToWorkArea(cursor.X + 10, cursor.Y + 12, area);
        Opacity = 1;
    }

    private void FitToWorkArea(int left, int top, System.Drawing.Rectangle area)
    {
        Native.GetWindowRect(Handle, out var rect);
        int x = Math.Clamp(left, area.Left, Math.Max(area.Left, area.Right - (rect.Right - rect.Left)));
        int y = Math.Clamp(top, area.Top, Math.Max(area.Top, area.Bottom - (rect.Bottom - rect.Top)));
        Native.Place(Handle, x, y);
    }

    internal bool BeginSearch(IntPtr target)
    {
        Searching = true;
        Native.SetPassive(Handle, false);
        Query.Visibility = Visibility.Visible;
        Hint.ItemsSource = SearchHints;
        Query.Clear();
        Rows.SelectedIndex = 0;
        Rows.ScrollIntoView(Rows.SelectedItem);
        UpdateLayout();
        Native.GetWindowRect(Handle, out var rect);
        FitToWorkArea(rect.Left, rect.Top, System.Windows.Forms.Screen.FromHandle(Handle).WorkingArea);
        if (Native.TransferFocus(target, Handle) && Query.Focus()) return true;
        Dismiss();
        return false;
    }

    internal void Dismiss()
    {
        Searching = false;
        Hide();
        Native.SetPassive(Handle, true);
        Query.Visibility = EmptyResults.Visibility = Visibility.Collapsed;
        Hint.ItemsSource = HistoryHints;
    }

    private void QueryChanged(object sender, TextChangedEventArgs e)
    {
        if (!Searching) return;
        var terms = Query.Text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries)
            .Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
        var matches = entries.Where(item => terms.All(term =>
            item.Text.Contains(term, StringComparison.OrdinalIgnoreCase))).ToArray();
        Rows.ItemsSource = matches;
        SearchPreview.SetTerms(Rows, terms);
        Rows.SelectedIndex = matches.Length == 0 ? -1 : 0;
        if (matches.Length > 0) Rows.ScrollIntoView(matches[0]);
        EmptyResults.Visibility = matches.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void SearchKey(object sender, KeyEventArgs e)
    {
        switch (e.Key)
        {
            case Key.Up:
            case Key.Down:
                if (Rows.Items.Count > 0)
                {
                    int delta = e.Key == Key.Up ? -1 : 1;
                    Rows.SelectedIndex = Math.Clamp(Rows.SelectedIndex + delta, 0, Rows.Items.Count - 1);
                    Rows.ScrollIntoView(Rows.SelectedItem);
                }
                break;
            case Key.Enter:
                if (Selection != null) SearchFinished?.Invoke(Selection);
                break;
            case Key.Escape:
                SearchFinished?.Invoke(null);
                break;
            default: return;
        }
        e.Handled = true;
    }

    internal Clip? Selection => Rows.SelectedItem as Clip;

    internal void Advance()
    {
        Rows.SelectedIndex = (Rows.SelectedIndex + 1) % Rows.Items.Count;
        Rows.ScrollIntoView(Rows.SelectedItem);
    }
}
