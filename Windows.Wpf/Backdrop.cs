using System;
using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace PasteBack.Wpf;

internal static class Backdrop
{
    [StructLayout(LayoutKind.Sequential)]
    private struct AccentPolicy { public int State, Flags; public uint Tint; public int Animation; }
    [StructLayout(LayoutKind.Sequential)]
    private struct AttributeData { public int Attribute; public IntPtr Data; public UIntPtr Size; }
    [DllImport("user32")]
    private static extern bool SetWindowCompositionAttribute(IntPtr window, ref AttributeData data);

    internal static bool TransparencyEnabled()
        => Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
            "EnableTransparency", 1) is not 0;

    internal static bool Apply(IntPtr window, bool enabled)
    {
        int size = Marshal.SizeOf<AccentPolicy>();
        IntPtr buffer = Marshal.AllocHGlobal(size);
        try
        {
            // ACCENT_ENABLE_ACRYLICBLURBEHIND. The WPF surface supplies the theme tint.
            Marshal.StructureToPtr(new AccentPolicy { State = enabled ? 4 : 0, Tint = 0x01000000 }, buffer, false);
            var data = new AttributeData { Attribute = 19, Data = buffer, Size = (UIntPtr)size };
            return SetWindowCompositionAttribute(window, ref data);
        }
        catch (EntryPointNotFoundException) { return false; }
        finally { Marshal.FreeHGlobal(buffer); }
    }
}
