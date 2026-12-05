using System;
using System.IO;
using System.Text.Json;

namespace PasteBack.Wpf;

internal sealed record Appearance
{
    public int OpacityPercent { get; init; } = 100;
    public int Radius { get; init; } = 8;
    public bool Frosted { get; init; }

    internal static string FilePath => Path.Combine(Environment.GetFolderPath(
        Environment.SpecialFolder.LocalApplicationData), "ClipRing", "appearance.json");

    internal Appearance Normalize() => this with {
        OpacityPercent = Math.Clamp(OpacityPercent, 40, 100), Radius = Math.Clamp(Radius, 4, 16)
    };

    internal static Appearance Read(string path)
    {
        try { return (JsonSerializer.Deserialize<Appearance>(File.ReadAllText(path)) ?? new()).Normalize(); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException) { return new(); }
    }

    internal void Save(string path)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var temp = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            File.WriteAllText(temp, JsonSerializer.Serialize(Normalize()));
            File.Move(temp, path, overwrite: true);
        }
        finally { File.Delete(temp); }
    }
}
