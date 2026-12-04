using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

namespace ClipRing.Wpf;

internal sealed class ClipboardHistory
{
    private const int MaxBytes = 8 * 1024 * 1024;
    private readonly List<Clip> items = [];
    internal Clip[] Snapshot() => items.ToArray();

    internal void Remember(string text)
    {
        if (text.Length == 0 || text.Length > MaxBytes / 2) return;
        items.RemoveAll(item => item.Text == text);
        items.Insert(0, new Clip(text));
        long bytes = 0;
        for (int i = 0; i < items.Count; i++)
        {
            bytes += items[i].Text.Length * 2L;
            if (i < 40 && bytes <= 32L * 1024 * 1024) continue;
            items.RemoveRange(i, items.Count - i);
            break;
        }
    }

    [DllImport("user32")] private static extern bool OpenClipboard(IntPtr hwnd);
    [DllImport("user32")] private static extern bool CloseClipboard();
    [DllImport("user32")] private static extern IntPtr GetClipboardData(uint format);
    [DllImport("user32")] private static extern bool IsClipboardFormatAvailable(uint format);
    [DllImport("user32", CharSet = CharSet.Unicode)] private static extern uint RegisterClipboardFormatW(string name);
    [DllImport("kernel32")] private static extern UIntPtr GlobalSize(IntPtr data);
    [DllImport("kernel32")] private static extern IntPtr GlobalLock(IntPtr data);
    [DllImport("kernel32")] private static extern bool GlobalUnlock(IntPtr data);
    private readonly uint exclude = RegisterClipboardFormatW("ExcludeClipboardContentFromMonitorProcessing");
    private readonly uint include = RegisterClipboardFormatW("CanIncludeInClipboardHistory");

    // Check exclusion flags and read the text while holding the same clipboard snapshot.
    internal bool TryCapture(IntPtr owner)
    {
        if (!OpenClipboard(owner)) return false;
        try
        {
            if (exclude == 0 || include == 0 || IsClipboardFormatAvailable(exclude) ||
                !IsClipboardFormatAvailable(13)) return true;
            if (IsClipboardFormatAvailable(include))
            {
                var flag = GetClipboardData(include);
                if (GlobalSize(flag).ToUInt64() < 4) return true;
                var ptr = GlobalLock(flag);
                if (ptr == IntPtr.Zero) return true;
                try { if (Marshal.ReadInt32(ptr) == 0) return true; }
                finally { GlobalUnlock(flag); }
            }
            var data = GetClipboardData(13); // CF_UNICODETEXT
            ulong size = GlobalSize(data).ToUInt64();
            if (size < 2 || size > MaxBytes + 2) return true;
            var chars = GlobalLock(data);
            if (chars == IntPtr.Zero) return true;
            try
            {
                string text = Marshal.PtrToStringUni(chars, (int)size / 2)!;
                int end = text.IndexOf('\0');
                Remember(end >= 0 ? text[..end] : text);
            }
            finally { GlobalUnlock(data); }
            return true;
        }
        finally { CloseClipboard(); }
    }
}
