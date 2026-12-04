using System;
using System.Linq;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Input;
using ClipRing.Wpf;

internal static class Program
{
    private static void Check(bool ok, string test)
    {
        if (!ok) throw new InvalidOperationException(test);
        Console.WriteLine("PASS " + test);
    }

    [STAThread]
    private static void Main(string[] args)
    {
        if (args.Contains("--clipboard"))
        {
            TestPrivateClipboard();
            return;
        }
        var keys = new Gesture();
        Check(keys.Key('V', true, true, true, true) == (GestureAction.None, false), "Ctrl+Shift+V passes through");
        keys.Key('V', false, true, true, true);
        Check(keys.Key('V', true, true, false, true) == (GestureAction.Arm, true), "Ctrl+V arms once");
        Check(keys.Key('V', true, true, false, true) == (GestureAction.None, true), "auto-repeat suppressed");
        Check(keys.Key('V', false, true, false, true) == (GestureAction.Paste, true), "short press pastes once");

        keys.Key('V', true, true, false, true);
        keys.Open();
        keys.Key(0xA2, false, false, false, true);
        Check(keys.Key(0xA2, true, true, false, true) == (GestureAction.Advance, false), "Ctrl advances");
        Check(keys.Key('V', false, true, false, true) == (GestureAction.Commit, true), "release confirms");
        keys.Key('V', true, true, false, true);
        keys.Open();
        Check(keys.Key(27, true, true, false, true) == (GestureAction.Cancel, true), "Escape cancels");
        Check(keys.Key('V', false, true, false, true) == (GestureAction.None, true), "cancelled release suppressed");
        Check(keys.Key(27, false, true, false, true) == (GestureAction.None, true), "Escape release suppressed");

        keys.Key('V', true, true, false, true);
        keys.Open();
        Check(keys.Key('F', true, false, false, true) == (GestureAction.Search, true), "F enters search");
        Check(keys.Key('V', false, false, false, true) == (GestureAction.None, true), "V release does not paste after F");
        Check(keys.Key('F', true, false, false, false) == (GestureAction.None, true), "held F does not type into search");
        Check(keys.Key('F', false, false, false, false) == (GestureAction.None, true), "intercepted F release swallowed");
        Check(keys.Key('F', true, false, false, false) == (GestureAction.None, false), "ordinary F can be typed");

        var history = new ClipboardHistory();
        for (int i = 0; i < 42; i++) history.Remember("记录 " + i);
        history.Remember("记录 5");
        Check(history.Snapshot().Length == 40 && history.Snapshot()[0].Text == "记录 5", "history limit and duplicate promotion");
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        var panel = new HistoryWindow();
        var front = Native.GetForegroundWindow();
        panel.Open(history.Snapshot());
        Check(panel.IsVisible && panel.Selection?.Text == "记录 5", "XAML panel opens with newest entry");
        Check(Native.GetForegroundWindow() == front && front != panel.Handle, "panel preserves foreground");
        panel.Advance();
        Check(panel.Selection?.Text == "记录 41", "actual panel selection changes");
        for (int i = 1; i < 40; i++) panel.Advance();
        Check(panel.Selection?.Text == "记录 5", "selection wraps");
        panel.Hide();
        Check(!panel.IsVisible && !Native.Paste(IntPtr.Zero), "dismissal and invalid target guard");
        TestSearch(panel);
        panel.Close();
        app.Shutdown();
    }

    private static void TestSearch(HistoryWindow panel)
    {
        var target = new Window { Title = "ClipRing search test", Width = 160, Height = 80 };
        target.Show();
        target.Activate();
        var targetHandle = new WindowInteropHelper(target).Handle;
        Clip[] entries = [new("First 中文"), new(new string('x', 190) + " 中文 FIRST"), new("Second")];
        panel.Open(entries);
        Check(panel.BeginSearch(targetHandle) && panel.Query.IsKeyboardFocused, "search takes keyboard focus");
        panel.Query.Text = "中文 first";
        Check(panel.Rows.Items.Count == 2 && panel.Selection == entries[0], "full text matches all terms regardless of case");
        void Press(Key key)
        {
            var e = new KeyEventArgs(Keyboard.PrimaryDevice, HwndSource.FromHwnd(panel.Handle), 0, key)
                { RoutedEvent = Keyboard.PreviewKeyDownEvent };
            panel.Query.RaiseEvent(e);
            Check(e.Handled, $"{key} handled in search box");
        }
        Press(Key.Down);
        Check(panel.Selection == entries[1], "arrow selects filtered record beyond preview");
        Clip? committed = null;
        int completions = 0;
        panel.SearchFinished += Finish;
        void Finish(Clip? clip)
        {
            committed = clip;
            completions++;
            Check(Native.TransferFocus(panel.Handle, targetHandle), "original target regains focus");
            panel.Dismiss();
        }
        Press(Key.Enter);
        Check(committed == entries[1] && !panel.IsVisible, "Enter submits selected full text");
        panel.Open(entries);
        Check(panel.BeginSearch(targetHandle) && panel.Query.Text == "" && panel.Rows.Items.Count == 3, "new search starts unfiltered");
        panel.Query.Text = "unmatched";
        Press(Key.Enter);
        Check(panel.IsVisible && completions == 1 && panel.Selection == null, "empty results cannot submit");
        Press(Key.Escape);
        Check(!panel.IsVisible && committed == null && completions == 2, "Escape dismisses without submission");
        panel.SearchFinished -= Finish;
        target.Close();
    }

    [DllImport("user32", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr CreateWindowStationW(string name, uint flags, uint access, IntPtr security);
    [DllImport("user32", SetLastError = true)] private static extern bool SetProcessWindowStation(IntPtr station);
    [DllImport("user32", CharSet = CharSet.Unicode)] private static extern IntPtr CreateDesktopW(string name, IntPtr device, IntPtr mode, uint flags, uint access, IntPtr security);
    [DllImport("user32")] private static extern bool SetThreadDesktop(IntPtr desktop);
    [DllImport("user32")] private static extern IntPtr GetProcessWindowStation();

    // This mode runs in its own process. A new desktop alone would share the live clipboard.
    private static void TestPrivateClipboard()
    {
        var station = CreateWindowStationW("ClipRingWpfTest" + Guid.NewGuid().ToString("N"), 0, 0x37F, IntPtr.Zero);
        if (station == IntPtr.Zero) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error(), "CreateWindowStationW");
        if (!SetProcessWindowStation(station)) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error(), "SetProcessWindowStation");
        var desktop = CreateDesktopW("TestDesk", IntPtr.Zero, IntPtr.Zero, 0, 0x1FF, IntPtr.Zero);
        Check(desktop != IntPtr.Zero && SetThreadDesktop(desktop) && GetProcessWindowStation() == station, "clipboard isolated");
        var history = new ClipboardHistory();
        using var source = new HwndSource(new HwndSourceParameters("Clipboard test"));
        Clipboard.SetText("示例\r\nSample");
        Check(history.TryCapture(source.Handle) && history.Snapshot().Single().Text == "示例\r\nSample", "Unicode clipboard capture");
        var data = new DataObject();
        data.SetText("Excluded");
        data.SetData("ExcludeClipboardContentFromMonitorProcessing", new System.IO.MemoryStream(new byte[4]));
        Clipboard.SetDataObject(data, true);
        Check(history.TryCapture(source.Handle) && history.Snapshot().Length == 1, "excluded clipboard ignored");
    }
}
