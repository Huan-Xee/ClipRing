using System;
using System.Runtime.InteropServices;

namespace ClipRing.Wpf;

internal static class Native
{
    internal delegate IntPtr HookProc(int code, IntPtr message, IntPtr data);
    [DllImport("user32", SetLastError = true)] internal static extern IntPtr SetWindowsHookExW(int id, HookProc proc, IntPtr module, uint thread);
    [DllImport("kernel32", CharSet = CharSet.Unicode)] internal static extern IntPtr GetModuleHandleW(string? name);
    [DllImport("user32")] internal static extern bool UnhookWindowsHookEx(IntPtr hook);
    [DllImport("user32")] internal static extern IntPtr CallNextHookEx(IntPtr hook, int code, IntPtr message, IntPtr data);
    [DllImport("user32")] internal static extern IntPtr GetForegroundWindow();
    [DllImport("user32")] private static extern short GetAsyncKeyState(int key);
    internal static bool Down(int key) => GetAsyncKeyState(key) < 0;
    internal static bool Modified => Down(0x10) || Down(0x12) || Down(0x5B) || Down(0x5C);
    [DllImport("user32", SetLastError = true)] internal static extern bool AddClipboardFormatListener(IntPtr hwnd);
    [DllImport("user32")] internal static extern bool RemoveClipboardFormatListener(IntPtr hwnd);
    [DllImport("user32")] private static extern int GetWindowLongW(IntPtr hwnd, int index);
    [DllImport("user32")] private static extern int SetWindowLongW(IntPtr hwnd, int index, int value);
    [DllImport("user32")] private static extern bool SetWindowPos(IntPtr hwnd, IntPtr after, int x, int y, int width, int height, uint flags);
    [StructLayout(LayoutKind.Sequential)] internal struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("user32")] internal static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);

    internal static void MakePassive(IntPtr hwnd) =>
        SetWindowLongW(hwnd, -20, GetWindowLongW(hwnd, -20) | 0x08000080); // NOACTIVATE | TOOLWINDOW
    internal static void Place(IntPtr hwnd, int x, int y) =>
        SetWindowPos(hwnd, -1, x, y, 0, 0, 0x11); // TOPMOST, NOSIZE | NOACTIVATE

    [StructLayout(LayoutKind.Sequential)] private struct MouseInput
    {
        public int X, Y;
        public uint Data, Flags, Time;
        public UIntPtr Extra;
    }
    [StructLayout(LayoutKind.Sequential)] private struct KeyInput
    {
        public ushort Key, Scan;
        public uint Flags, Time;
        public UIntPtr Extra;
    }
    [StructLayout(LayoutKind.Explicit)] private struct InputData
    {
        [FieldOffset(0)] public KeyInput Keyboard;
        [FieldOffset(0)] public MouseInput Mouse;
    }
    [StructLayout(LayoutKind.Sequential)] private struct Input { public uint Type; public InputData Data; }
    [DllImport("user32", SetLastError = true)] private static extern uint SendInput(uint count, Input[] inputs, int size);

    internal static bool Paste(IntPtr target)
    {
        if (target == IntPtr.Zero || GetForegroundWindow() != target || Modified) return false;
        static Input Key(ushort code, bool up) => new() {
            Type = 1, Data = new() { Keyboard = new() { Key = code, Flags = up ? 2u : 0u } }
        };
        Input[] events = Down(0x11) ? [Key('V', false), Key('V', true)] :
            [Key(0xA2, false), Key('V', false), Key('V', true), Key(0xA2, true)];
        return SendInput((uint)events.Length, events, Marshal.SizeOf<Input>()) == events.Length;
    }
}
