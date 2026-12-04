using System;
using System.Buffers.Binary;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Media.Imaging;

namespace ClipRing.Wpf;

internal sealed record ClipImage(byte[] Png, BitmapSource Thumbnail, string? Path)
{
    internal const int MaxPixels = 16 * 1024 * 1024;
    internal const int MaxDibBytes = 4 * MaxPixels + 4096;

    internal BitmapSource Decode() => Load(Png);

    private static BitmapImage Load(byte[] bytes, int width = 0, int height = 0)
    {
        using var stream = new MemoryStream(bytes, writable: false);
        var image = new BitmapImage();
        image.BeginInit();
        image.CacheOption = BitmapCacheOption.OnLoad;
        image.StreamSource = stream;
        image.DecodePixelWidth = width;
        image.DecodePixelHeight = height;
        image.EndInit();
        image.Freeze();
        return image;
    }

    internal static Clip? Read(byte[] bytes, bool dib = false, string? path = null)
    {
        try
        {
            if (dib) bytes = WrapDib(bytes);
            using var input = new MemoryStream(bytes, writable: false);
            var decoder = BitmapDecoder.Create(input, BitmapCreateOptions.DelayCreation, BitmapCacheOption.None);
            var frame = decoder.Frames[0];
            int w = frame.PixelWidth, h = frame.PixelHeight;
            if (w < 1 || h < 1 || (long)w * h > MaxPixels) return null;

            byte[] png = bytes;
            if (decoder is not PngBitmapDecoder)
            {
                var encoder = new PngBitmapEncoder();
                encoder.Frames.Add(frame);
                using var output = new MemoryStream();
                encoder.Save(output);
                if (output.Length > ClipboardHistory.MaxBytes) return null;
                png = output.ToArray();
            }
            if (png.Length > ClipboardHistory.MaxBytes) return null;
            string label = path == null ? "图片" : System.IO.Path.GetFileName(path);
            var thumbnail = Load(png, w >= h ? Math.Min(80, w) : 0, h > w ? Math.Min(80, h) : 0);
            return new Clip($"{label} · {w} × {h}", new ClipImage(png, thumbnail, path));
        }
        catch (Exception e) when (e is IOException or InvalidDataException or NotSupportedException or FormatException or
            ArgumentException or InvalidOperationException or COMException or OverflowException)
        {
            return null;
        }
    }

    // Clipboard DIBs omit the 14-byte bitmap file header used by the Windows decoder.
    private static byte[] WrapDib(byte[] dib)
    {
        if (dib.Length < 40 || dib.Length > MaxDibBytes) throw new InvalidDataException();
        var span = dib.AsSpan();
        uint header = BinaryPrimitives.ReadUInt32LittleEndian(span);
        if (header is not (40 or 52 or 56 or 108 or 124) || header > span.Length) throw new InvalidDataException();
        ushort depth = BinaryPrimitives.ReadUInt16LittleEndian(span[14..]);
        uint compression = BinaryPrimitives.ReadUInt32LittleEndian(span[16..]);
        uint colors = BinaryPrimitives.ReadUInt32LittleEndian(span[32..]);
        if (colors == 0 && depth is > 0 and <= 8) colors = 1u << depth;
        int masks = header == 40 ? compression switch { 3 => 12, 6 => 16, _ => 0 } : 0;
        long offset = header + 4L * colors + masks;
        if (offset >= dib.Length) throw new InvalidDataException();
        var bmp = new byte[14 + dib.Length];
        bmp[0] = (byte)'B';
        bmp[1] = (byte)'M';
        BinaryPrimitives.WriteInt32LittleEndian(bmp.AsSpan(2), bmp.Length);
        BinaryPrimitives.WriteInt32LittleEndian(bmp.AsSpan(10), (int)offset + 14);
        dib.CopyTo(bmp, 14);
        return bmp;
    }
}
