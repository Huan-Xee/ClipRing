using System;
using System.Linq;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using PasteBack.Wpf;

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
        if (args.Contains("--runner-clipboard"))
        {
            if (Environment.GetEnvironmentVariable("RUNNER_ENVIRONMENT") != "github-hosted" ||
                Environment.GetEnvironmentVariable("GITHUB_ACTIONS") != "true")
                throw new InvalidOperationException("This test uses the disposable GitHub-hosted runner clipboard.");
            TestClipboard();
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
        SearchPreviewTests.Run(panel);
        TestImages(panel);
        TestWebP();
        TestTheme(panel);
        TestAppearance(panel);
        panel.Close();
        app.Shutdown();
    }

    // Set the XAML ThemeMode from code only in this test, without changing the user's settings.
#pragma warning disable WPF0001
    private static void TestTheme(HistoryWindow panel)
    {
        panel.Open([new Clip("系统选中项"), new Clip("普通记录")]);
        Check(panel.ThemeMode == ThemeMode.System, "panel follows Windows theme");
        Color Apply(ThemeMode mode)
        {
            panel.ThemeMode = mode;
            panel.UpdateLayout();
            var surface = (SolidColorBrush)panel.Surface.Background;
            var hint = (SolidColorBrush)panel.Hint.Foreground;
            Check(surface.Color.A == 255 && surface.Color != hint.Color, $"{mode} panel and hint brushes resolve");
            var row = (System.Windows.Controls.ListBoxItem)panel.Rows.ItemContainerGenerator.ContainerFromIndex(0);
            Check(row.IsSelected && row.Template != null, $"{mode} system list selection template");
            return surface.Color;
        }
        var light = Apply(ThemeMode.Light);
        var dark = Apply(ThemeMode.Dark);
        if (!SystemParameters.HighContrast) Check(light.R > dark.R, "panel surface switches from light to dark");
        Apply(ThemeMode.System);
        var first = (System.Windows.Controls.ListBoxItem)panel.Rows.ItemContainerGenerator.ContainerFromIndex(0);
        var second = (System.Windows.Controls.ListBoxItem)panel.Rows.ItemContainerGenerator.ContainerFromIndex(1);
        FrameworkElement Marker(System.Windows.Controls.ListBoxItem item) =>
            (FrameworkElement)item.Template.FindName("SelectionMarker", item);
        Check(Marker(first).IsVisible && !Marker(second).IsVisible, "accent marker identifies only selected row");
        panel.Advance();
        Check(!Marker(first).IsVisible && Marker(second).IsVisible, "accent marker follows Ctrl selection");
        var contrast = new ResourceDictionary { Source = new Uri(
            "pack://application:,,,/PresentationFramework.Fluent;component/Themes/Fluent.HC.xaml") };
        panel.Resources.MergedDictionaries.Add(contrast);
        panel.Resources[SystemParameters.HighContrastKey] = true;
        panel.UpdateLayout();
        Check(((SolidColorBrush)panel.Surface.Background).Color == SystemColors.WindowColor &&
            ((SolidColorBrush)panel.Hint.Foreground).Color == SystemColors.WindowTextColor,
            "high contrast uses Windows window and text colors");
        var selected = (System.Windows.Controls.ListBoxItem)panel.Rows.ItemContainerGenerator.ContainerFromIndex(panel.Rows.SelectedIndex);
        var expected = (SolidColorBrush)selected.FindResource(SystemColors.HighlightTextBrushKey);
        Check(selected.Tag is true && ((SolidColorBrush)selected.Foreground).Color == expected.Color,
            $"selection uses system high contrast text (mode={selected.Tag}, actual={selected.Foreground}, expected={expected})");
        panel.Resources.Remove(SystemParameters.HighContrastKey);
        panel.Resources.MergedDictionaries.Remove(contrast);
        panel.Hide();
    }
#pragma warning restore WPF0001

    private static void TestAppearance(HistoryWindow panel)
    {
        string path = Path.Combine(Path.GetTempPath(), $"PasteBack-{Guid.NewGuid():N}.json");
        var custom = new Appearance { Radius = 14, OpacityPercent = 65, Frosted = true };
        try
        {
            custom.Save(path);
            Check(Appearance.Read(path) == custom, "appearance settings survive reload");
            File.WriteAllText(path, "{");
            Check(Appearance.Read(path) == new Appearance(), "damaged preferences recover to defaults");
        }
        finally { File.Delete(path); }

        panel.ApplyAppearance(custom);
        panel.Open([new Clip("选中项"), new Clip("其他候选项")]);
        for (int i = 0; i < 2; i++)
        {
            var row = (System.Windows.Controls.ListBoxItem)panel.Rows.ItemContainerGenerator.ContainerFromIndex(i);
            var border = (System.Windows.Controls.Border)row.Template.FindName("Candidate", row);
            Check(border.CornerRadius == new CornerRadius(14) && border.Background != null, $"rounded candidate {i}");
        }
        bool transparent = !SystemParameters.HighContrast && Backdrop.TransparencyEnabled();
        Check(panel.Surface.Opacity == (transparent ? 0.65 : 1.0) && panel.Rows.Opacity == 1, "opacity affects only backdrop");
        panel.ApplyAppearance(new());
        Check(!panel.FrostedActive && panel.Surface.Opacity == 1, "opaque default restored");
        panel.Hide();

        var settings = new AppearanceWindow(custom, _ => throw new InvalidOperationException("Cancel changed settings"));
        settings.Show();
        Check(settings.Tint.Value == 65 && settings.Radius.Value == 14 && settings.Glass.IsChecked == true, "settings reflect saved choices");
        settings.PreviewButton.RaiseEvent(new RoutedEventArgs(System.Windows.Controls.Button.ClickEvent));
        var preview = Application.Current.Windows.OfType<HistoryWindow>().Single(w => w != panel);
        settings.Radius.Value = 6;
        Check(preview.IsVisible && (CornerRadius)preview.Resources["CandidateRadius"] == new CornerRadius(6),
            "slider updates open preview before saving");
        settings.Close();
        Check(!preview.IsVisible, "closing settings dismisses preview");
    }

    private static void TestSearch(HistoryWindow panel)
    {
        var target = new Window { Title = "PasteBack search test", Width = 160, Height = 80 };
        target.Show();
        var targetHandle = ActivateTestTarget(target);
        Clip[] entries = [new("First 中文"), new(new string('x', 190) + " 中文 FIRST"), new("Second")];
        panel.Open(entries);
        var browsingHints = panel.Hint.ItemsSource;
        Check(panel.BeginSearch(targetHandle) && panel.Query.IsKeyboardFocused, "search takes keyboard focus");
        Check(panel.Hint.Items.Count == 3 && panel.Hint.ItemsSource != browsingHints, "search shows its own keyboard hints");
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
        Check(panel.Hint.Items.Count == 3 && panel.Hint.ItemsSource == browsingHints, "history keyboard hints restored");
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

    internal static IntPtr ActivateTestTarget(Window target)
    {
        var handle = new WindowInteropHelper(target).Handle;
        target.Activate();
        var front = Native.GetForegroundWindow();
        if (front != handle && !Native.TransferFocus(front, handle))
            throw new InvalidOperationException($"Test window could not acquire foreground: target={handle}, foreground={front}");
        return handle;
    }

    private static byte[] SamplePng()
    {
        var source = BitmapSource.Create(2, 1, 96, 96, PixelFormats.Bgra32, null,
            new byte[] { 0, 0, 255, 255, 255, 0, 0, 127 }, 8);
        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(source));
        using var bytes = new MemoryStream();
        encoder.Save(bytes);
        return bytes.ToArray();
    }

    private static void TestImages(HistoryWindow panel)
    {
        byte[] png = SamplePng();
        var image = ClipImage.Read(png)!;
        var history = new ClipboardHistory();
        history.Remember(image);
        history.Remember("新文本");
        panel.Open(history.Snapshot());
        panel.Advance();
        Check(panel.Selection == image && image.Thumbnail?.PixelWidth == 2, "historical image selectable with thumbnail");
        var imageRow = (FrameworkElement)panel.Rows.ItemContainerGenerator.ContainerFromIndex(1);
        var textRow = (FrameworkElement)panel.Rows.ItemContainerGenerator.ContainerFromIndex(0);
        Check(imageRow.ActualHeight >= 48 && imageRow.ActualHeight > textRow.ActualHeight,
            "image rows make room for thumbnails while text rows stay compact");
        var payload = panel.Selection!.ForPaste(false);
        Check(payload.ContainsImage() && payload.GetImage().PixelWidth == 2, "bitmap format for image editors");
        Check(((MemoryStream)payload.GetData("PNG")!).ToArray().SequenceEqual(png), "transparent PNG bytes preserved");
        panel.Hide();
        history.Remember(ClipImage.Read(png)!);
        Check(history.Snapshot().Length == 2 && history.Snapshot()[0].Image != null, "image deduplicated and promoted");
        byte[] dib = new byte[44]; // 1x1 uncompressed 24-bit DIB with one red pixel.
        dib[0] = 40; dib[4] = dib[8] = dib[12] = 1; dib[14] = 24; dib[42] = 255;
        var converted = ClipImage.Read(dib, dib: true)!.Image!.Decode();
        var pixels = new byte[4];
        new FormatConvertedBitmap(converted, PixelFormats.Bgra32, null, 0).CopyPixels(pixels, 4, 0);
        Check(pixels.SequenceEqual(new byte[] { 0, 0, 255, 255 }), "native screenshot DIB preserves pixel values");
        Check(ClipImage.Read(new byte[12], dib: true) == null, "truncated bitmap skipped");
        string path = Path.Combine(Path.GetTempPath(), $"{Guid.NewGuid():N}.png");
        File.WriteAllBytes(path, png);
        try
        {
            var file = ClipboardHistory.ReadImageFile(path)!;
            Check(file.ForPaste(true).GetFileDropList()[0] == path, "Explorer receives image file reference");
            File.Delete(path);
            Check(file.ForPaste(false).ContainsImage(), "captured pixels survive deletion of original file");
        }
        finally { File.Delete(path); }
    }

    // Two independently encoded pixels: opaque red followed by half-transparent blue.
    private static byte[] WebPSample() => Convert.FromBase64String(
        "UklGRiAAAABXRUJQVlA4TBMAAAAvAQAAEA8Q+z//B/yPChWI6H8AAA==");

    private static void TestWebP()
    {
        string path = Path.Combine(Path.GetTempPath(), $"{Guid.NewGuid():N}.WEBP");
        File.WriteAllBytes(path, WebPSample());
        try
        {
            var image = ClipboardHistory.ReadImageFile(path)!;
            Check(image.ForPaste(true).GetFileDropList()[0] == path, "WebP file retained for Explorer");
            var bitmap = new FormatConvertedBitmap(image.ForPaste(false).GetImage(), PixelFormats.Bgra32, null, 0);
            byte[] pixels = new byte[8];
            bitmap.CopyPixels(pixels, 8, 0);
            Check(pixels.SequenceEqual(new byte[] {0, 0, 255, 255, 255, 0, 0, 127}), "WebP lossless pixels and transparency");
        }
        finally { File.Delete(path); }
        byte[] lossy = Convert.FromBase64String("UklGRlgAAABXRUJQVlA4WAoAAAAQAAAAAQAAAAAAQUxQSAMAAAAA/38AVlA4IC4AAACwAQCdASoCAAEAAgA0JaACdAEO9qOAAP77n66X+fKPhf/qDP/9Wh//y0P1uAAA");
        Check(ClipImage.Read(lossy)?.Thumbnail?.PixelWidth == 2, "lossy WebP thumbnail");
        byte[] animation = Convert.FromBase64String("UklGRoYAAABXRUJQVlA4WAoAAAASAAAAAQAAAAAAQU5JTQYAAAAAAAAAAABBTk1GKgAAAAAAAAAAAAEAAAAAAHgAAAJWUDhMEgAAAC8BAAAQDxDzv///AwwVGdH/AEFOTUYoAAAAAAAAAAAAAQAAAAAAeAAAAFZQOEwPAAAALwEAAAAH0P+I/gciov8BAA==");
        var first = ClipImage.Read(animation)!.Image!.Decode();
        var firstPixels = new byte[8];
        new FormatConvertedBitmap(first, PixelFormats.Bgra32, null, 0).CopyPixels(firstPixels, 8, 0);
        Check(firstPixels[2] == 255 && firstPixels[7] == 127, "animated WebP uses first frame");
        Check(ClipImage.Read(WebPSample()[..16]) == null, "truncated WebP ignored");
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
        var station = CreateWindowStationW("PasteBackWpfTest" + Guid.NewGuid().ToString("N"), 0, 0x37F, IntPtr.Zero);
        if (station == IntPtr.Zero) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error(), "CreateWindowStationW");
        if (!SetProcessWindowStation(station)) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error(), "SetProcessWindowStation");
        var desktop = CreateDesktopW("TestDesk", IntPtr.Zero, IntPtr.Zero, 0, 0x1FF, IntPtr.Zero);
        Check(desktop != IntPtr.Zero && SetThreadDesktop(desktop) && GetProcessWindowStation() == station, "clipboard isolated");
        TestClipboard();
    }

    private static void TestClipboard()
    {
        var history = new ClipboardHistory();
        using var source = new HwndSource(new HwndSourceParameters("Clipboard test"));
        Clipboard.SetText("示例\r\nSample");
        Check(history.TryCapture(source.Handle) && history.Snapshot().Single().Text == "示例\r\nSample", "Unicode clipboard capture");
        var data = new DataObject();
        data.SetText("Excluded");
        data.SetData("ExcludeClipboardContentFromMonitorProcessing", new System.IO.MemoryStream(new byte[4]));
        Clipboard.SetDataObject(data, true);
        Check(history.TryCapture(source.Handle) && history.Snapshot().Length == 1, "excluded clipboard ignored");

        var png = SamplePng();
        var sourceImage = ClipImage.Read(png)!.Image!.Decode();
        Clipboard.SetImage(sourceImage); // CF_BITMAP, Windows supplies DIB formats.
        Check(history.TryCapture(source.Handle) && history.Snapshot()[0].Image != null, "system bitmap captured");
        var imageData = new DataObject();
        imageData.SetText("Image caption");
        imageData.SetData("PNG", new MemoryStream(png));
        Clipboard.SetDataObject(imageData, true);
        Check(history.TryCapture(source.Handle) && history.Snapshot()[0].Image!.Png.SequenceEqual(png), "image preferred over caption");
        foreach (string format in new[] { "image/webp", "WebP" })
        {
            var web = new DataObject();
            web.SetData(format, new MemoryStream(WebPSample()), false);
            Clipboard.SetDataObject(web, true);
            var fresh = new ClipboardHistory();
            Check(fresh.TryCapture(source.Handle) && fresh.Snapshot().Single().Image?.Decode().PixelWidth == 2,
                $"Windows clipboard captures raw {format}");
            if (format == "WebP") history = fresh;
        }
        var saved = history.Snapshot()[0];
        Clipboard.SetText("replacement");
        history.TryCapture(source.Handle);
        Clipboard.SetDataObject(saved.ForPaste(false), true);
        Check(Clipboard.GetImage()?.PixelWidth == 2 && ((MemoryStream)Clipboard.GetData("PNG")!).ToArray().SequenceEqual(saved.Image!.Png),
            "historical WebP restored to live clipboard as bitmap and transparent PNG");
        var editor = new System.Windows.Controls.RichTextBox();
        var window = new Window { Content = editor, Width = 300, Height = 150, Title = "PasteBack image paste test" };
        window.Show();
        editor.Focus();
        editor.UpdateLayout();
        editor.Paste();
        // WPF may nest the image inside a span or place it directly in a paragraph.
        for (var pos = editor.Document.ContentStart; pos != null;
            pos = pos.GetNextContextPosition(System.Windows.Documents.LogicalDirection.Forward))
        {
            if (pos.GetAdjacentElement(System.Windows.Documents.LogicalDirection.Forward) is
                System.Windows.Controls.Image { Source: BitmapSource bitmap })
            {
                Check(bitmap.PixelWidth == 2 && bitmap.PixelHeight == 1, "rich text editor pastes restored image");
                window.Close();
                return;
            }
        }
        throw new InvalidOperationException("Image absent from editor. Document: " + System.Windows.Markup.XamlWriter.Save(editor.Document));
    }
}
