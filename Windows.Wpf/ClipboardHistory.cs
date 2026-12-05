using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Security;
using System.Text;

namespace PasteBack.Wpf;

internal sealed class ClipboardHistory
{
    internal const int MaxBytes = 8 * 1024 * 1024;
    private readonly List<Clip> items = [];
    internal Clip[] Snapshot() { lock (items) return items.ToArray(); }

    internal void Remember(string text) => Remember(new Clip(text));

    internal void Remember(Clip clip)
    {
        if (clip.Size == 0 || clip.Size > MaxBytes) return;
        lock (items)
        {
            items.RemoveAll(item => item.Text == clip.Text && item.Image?.Path == clip.Image?.Path &&
                (item.Image == null ? clip.Image == null : clip.Image != null && item.Image.Png.AsSpan().SequenceEqual(clip.Image.Png)));
            items.Insert(0, clip);
            long bytes = 0;
            for (int i = 0; i < items.Count; i++)
            {
                bytes += items[i].Size;
                if (i < 40 && bytes <= 32L * 1024 * 1024) continue;
                items.RemoveRange(i, items.Count - i);
                break;
            }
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
    internal const string RestoredFormat = "ClipRing.Restored.1";
    private readonly uint restored = RegisterClipboardFormatW(RestoredFormat);
    private readonly uint png = RegisterClipboardFormatW("PNG");
    private readonly uint mimePng = RegisterClipboardFormatW("image/png");
    private readonly uint mimeWebP = RegisterClipboardFormatW("image/webp");
    private readonly uint webP = RegisterClipboardFormatW("WebP");
    [DllImport("shell32", CharSet = CharSet.Unicode)]
    private static extern uint DragQueryFileW(IntPtr drop, uint index, StringBuilder? path, uint length);

    private static byte[]? ReadBytes(uint format, int limit)
    {
        if (format == 0 || !IsClipboardFormatAvailable(format)) return null;
        var handle = GetClipboardData(format);
        ulong size = GlobalSize(handle).ToUInt64();
        if (size == 0 || size > (ulong)limit) return null;
        var ptr = GlobalLock(handle);
        if (ptr == IntPtr.Zero) return null;
        try
        {
            var bytes = new byte[(int)size];
            Marshal.Copy(ptr, bytes, 0, bytes.Length);
            return bytes;
        }
        finally { GlobalUnlock(handle); }
    }

    private static string? SingleFile()
    {
        var drop = GetClipboardData(15); // CF_HDROP
        if (DragQueryFileW(drop, uint.MaxValue, null, 0) != 1) return null;
        uint length = DragQueryFileW(drop, 0, null, 0);
        if (length is 0 or > 32767) return null;
        var path = new StringBuilder((int)length + 1);
        return DragQueryFileW(drop, 0, path, length + 1) == length ? path.ToString() : null;
    }

    internal static Clip? ReadImageFile(string path)
    {
        if (!Path.IsPathFullyQualified(path) || path.StartsWith(@"\\", StringComparison.Ordinal)) return null;
        string ext = Path.GetExtension(path).ToLowerInvariant();
        if (ext is not (".png" or ".bmp" or ".jpg" or ".jpeg" or ".gif" or ".tif" or ".tiff" or ".webp")) return null;
        try
        {
            if (new DriveInfo(Path.GetPathRoot(path)!).DriveType == DriveType.Network) return null;
            const FileAttributes skip = FileAttributes.Offline | FileAttributes.ReparsePoint | FileAttributes.Directory |
                (FileAttributes)0x40000 | (FileAttributes)0x400000;
            if ((File.GetAttributes(path) & skip) != 0) return null;
            using var input = File.OpenRead(path);
            long length = input.Length;
            if (length <= 0 || length > MaxBytes) return null;
            var bytes = new byte[(int)length];
            input.ReadExactly(bytes);
            return ClipImage.Read(bytes, path: path);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or SecurityException or ArgumentException)
        {
            return null;
        }
    }

    // Snapshot handles under one lock. Decode images and read local files after CloseClipboard.
    internal bool TryCapture(IntPtr owner)
    {
        if (!OpenClipboard(owner)) return false;
        byte[]? encoded, webpBytes, dib;
        string? path;
        try
        {
            if (exclude == 0 || include == 0 || IsClipboardFormatAvailable(exclude) ||
                IsClipboardFormatAvailable(restored)) return true;
            if (IsClipboardFormatAvailable(include))
            {
                var flag = GetClipboardData(include);
                if (GlobalSize(flag).ToUInt64() < 4) return true;
                var ptr = GlobalLock(flag);
                if (ptr == IntPtr.Zero) return true;
                try { if (Marshal.ReadInt32(ptr) == 0) return true; }
                finally { GlobalUnlock(flag); }
            }
            path = IsClipboardFormatAvailable(15) ? SingleFile() : null;
            encoded = ReadBytes(png, MaxBytes) ?? ReadBytes(mimePng, MaxBytes);
            webpBytes = encoded == null ? ReadBytes(mimeWebP, MaxBytes) ?? ReadBytes(webP, MaxBytes) : null;
            dib = encoded == null ? ReadBytes(17, ClipImage.MaxDibBytes) ?? ReadBytes(8, ClipImage.MaxDibBytes) : null;
            if (path == null && encoded == null && webpBytes == null && dib == null)
            {
                if (ReadBytes(13, MaxBytes + 2) is byte[] utf16)
                {
                    string text = Encoding.Unicode.GetString(utf16, 0, utf16.Length & ~1);
                    int end = text.IndexOf('\0');
                    Remember(end >= 0 ? text[..end] : text);
                }
                return true;
            }
        }
        finally { CloseClipboard(); }
        Clip? image = path == null ? null : ReadImageFile(path);
        if (image == null && encoded != null) image = ClipImage.Read(encoded);
        if (image == null && webpBytes != null) image = ClipImage.Read(webpBytes);
        if (image == null && dib != null) image = ClipImage.Read(dib, dib: true);
        if (image != null) Remember(image);
        return true;
    }
}
