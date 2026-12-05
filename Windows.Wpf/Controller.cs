using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Threading;

namespace PasteBack.Wpf;

internal sealed class Controller : IDisposable
{
    private readonly HistoryWindow panel;
    private readonly HwndSource source;
    private readonly Native.HookProc callback;
    private readonly Gesture gesture = new(Native.Down('V'));
    private readonly ClipboardHistory history = new();
    private readonly DispatcherTimer hold = new();
    private readonly DispatcherTimer retry = new() { Interval = TimeSpan.FromMilliseconds(50) };
    private readonly IntPtr hook;
    private IntPtr target;
    private int retries;
    private bool capturing, pendingCapture, disposed;
    internal event Action? PasteFailed;

    internal Controller(HistoryWindow panel)
    {
        this.panel = panel;
        source = HwndSource.FromHwnd(panel.Handle);
        source.AddHook(Message);
        if (!Native.AddClipboardFormatListener(panel.Handle)) throw new Win32Exception();
        callback = OnKey;
        hook = Native.SetWindowsHookExW(13, callback, Native.GetModuleHandleW(null), 0);
        if (hook == IntPtr.Zero)
        {
            var error = new Win32Exception();
            Native.RemoveClipboardFormatListener(panel.Handle);
            throw error;
        }
        hold.Tick += HoldTick;
        retry.Tick += (_, _) => Capture();
        panel.SearchFinished += FinishSearch;
        panel.Dispatcher.InvokeAsync(Capture);
    }

    private IntPtr Message(IntPtr hwnd, int message, IntPtr w, IntPtr l, ref bool handled)
    {
        if (message == 0x031D) // WM_CLIPBOARDUPDATE
        {
            retries = 0;
            Capture();
        }
        return IntPtr.Zero;
    }

    private async void Capture()
    {
        retry.Stop();
        if (capturing) { pendingCapture = true; return; }
        capturing = true;
        do
        {
            pendingCapture = false;
            bool captured = await Task.Run(() => history.TryCapture(IntPtr.Zero));
            if (disposed) return;
            if (!captured && !pendingCapture && retries++ < 8) retry.Start();
        } while (pendingCapture);
        capturing = false;
    }

    private IntPtr OnKey(int code, IntPtr message, IntPtr data)
    {
        if (code < 0) return Native.CallNextHookEx(hook, code, message, data);
        int flags = Marshal.ReadInt32(data, 8);
        if ((flags & 0x10) != 0) return Native.CallNextHookEx(hook, code, message, data);
        int key = Marshal.ReadInt32(data);
        if (gesture.State == Phase.Idle && key is not ('V' or 'F' or 0x11 or 0xA2 or 0xA3 or 0x1B))
            return Native.CallNextHookEx(hook, code, message, data);
        bool down = message.ToInt32() is 0x100 or 0x104;
        var front = Native.GetForegroundWindow();
        if (gesture.State is Phase.Choosing or Phase.Waiting && front != target)
        {
            gesture.Cancel();
            hold.Stop();
            panel.Dispatcher.InvokeAsync(panel.Hide);
        }
        bool ctrl = key switch {
            0xA2 => down || Native.Down(0xA3),
            0xA3 => down || Native.Down(0xA2),
            0x11 => down || Native.Down((flags & 1) != 0 ? 0xA2 : 0xA3),
            _ => Native.Down(0x11)
        };
        var (action, consume) = gesture.Key(key, down, ctrl, Native.Modified || (flags & 0x20) != 0,
            front != IntPtr.Zero && front != panel.Handle);
        if (action == GestureAction.Arm)
        {
            target = front;
            hold.Interval = TimeSpan.FromMilliseconds(400);
            hold.Start();
        }
        else if (action != GestureAction.None)
        {
            if (action != GestureAction.Advance) hold.Stop();
            var destination = target;
            panel.Dispatcher.InvokeAsync(() => Dispatch(action, destination));
        }
        return consume ? 1 : Native.CallNextHookEx(hook, code, message, data);
    }

    private void HoldTick(object? sender, EventArgs e)
    {
        if (Native.GetForegroundWindow() != target)
        {
            gesture.Cancel();
            hold.Stop();
            panel.Hide();
        }
        else if (gesture.State == Phase.Waiting)
        {
            var entries = history.Snapshot();
            if (entries.Length == 0) { hold.Stop(); return; }
            gesture.Open();
            panel.Open(entries);
            hold.Interval = TimeSpan.FromMilliseconds(100);
        }
    }

    private void Dispatch(GestureAction action, IntPtr destination)
    {
        if (action == GestureAction.Cancel || Native.GetForegroundWindow() != destination)
        {
            panel.Hide();
            return;
        }
        if (action == GestureAction.Advance)
        {
            if (panel.IsVisible) panel.Advance();
            return;
        }
        if (action == GestureAction.Search)
        {
            if (panel.IsVisible && !panel.BeginSearch(destination)) PasteFailed?.Invoke();
            return;
        }
        if (action == GestureAction.Commit)
        {
            var selection = panel.Selection;
            panel.Hide();
            if (selection != null) PasteSelection(destination, selection);
            return;
        }
        if (!Native.Paste(destination)) PasteFailed?.Invoke();
    }

    private void FinishSearch(Clip? selection)
    {
        var destination = target;
        bool restored = Native.TransferFocus(panel.Handle, destination);
        panel.Dismiss();
        if (selection == null) return;
        if (restored) PasteSelection(destination, selection);
        else PasteFailed?.Invoke();
    }

    private void PasteSelection(IntPtr destination, Clip selection)
    {
        if (Native.GetForegroundWindow() != destination || Native.Modified) return;
        try { Clipboard.SetDataObject(selection.ForPaste(selection.Image?.Path != null && Native.IsFileTarget(destination)), true); }
        catch (ExternalException) { PasteFailed?.Invoke(); return; }
        history.Remember(selection);
        if (!Native.Paste(destination)) PasteFailed?.Invoke();
    }

    public void Dispose()
    {
        disposed = true;
        panel.SearchFinished -= FinishSearch;
        hold.Stop();
        retry.Stop();
        Native.UnhookWindowsHookEx(hook);
        Native.RemoveClipboardFormatListener(panel.Handle);
        if (!source.IsDisposed) source.RemoveHook(Message);
    }
}
