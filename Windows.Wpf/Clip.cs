using System;
using System.Collections.Specialized;
using System.IO;
using System.Windows;
using System.Windows.Media.Imaging;

namespace ClipRing.Wpf;

internal sealed record Clip(string Text, ClipImage? Image = null)
{
    public string Preview => Text[..Math.Min(Text.Length, 160)].Replace('\r', ' ').Replace('\n', ' ').Replace('\t', ' ');
    public BitmapSource? Thumbnail => Image?.Thumbnail;
    internal long Size => Text.Length * 2L + (Image?.Png.Length ?? 0);

    internal DataObject ForPaste(bool fileTarget)
    {
        var data = new DataObject();
        if (Image == null) data.SetText(Text);
        else if (fileTarget && Image.Path is string path && File.Exists(path))
            data.SetFileDropList(new StringCollection { path });
        else
        {
            data.SetData("PNG", new MemoryStream(Image.Png, writable: false), false);
            data.SetImage(Image.Decode());
        }
        data.SetData(ClipboardHistory.RestoredFormat, new MemoryStream(new byte[] { 1 }), false);
        return data;
    }
}
