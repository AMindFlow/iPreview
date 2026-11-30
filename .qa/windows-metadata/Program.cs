using System.Runtime.InteropServices;
using System.Security.Cryptography;
using IPreview;
using Windows.Storage;

var directory = Path.Combine(AppContext.BaseDirectory, "fixtures");
foreach (var path in Directory.EnumerateFiles(directory).Order())
{
    var name = Path.GetFileName(path);
    var valid = name.StartsWith("tagged") || name.StartsWith("untagged");
    var before = SHA256.HashData(await File.ReadAllBytesAsync(path));
    try
    {
        var file = await StorageFile.GetFileFromPathAsync(path);
        var result = await MediaMetadata.ReadAsync(file, MediaKind.Audio, CancellationToken.None);
        if (!valid || result.Duration <= TimeSpan.Zero || result.Width != 0 || result.Height != 0)
            throw new ArgumentException($"Unexpected success or invalid dimensions for {name}.");
        Console.WriteLine($"{name} {result.Duration.TotalSeconds:F3}s | title={result.Title ?? "(missing)"} | author={result.Author ?? "(missing)"}");
        if (name.StartsWith("tagged") && (result.Title != "Test Title" || result.Author != "Test Artist"))
            throw new ArgumentException($"Known tags not read for {name}.");
        if (name.StartsWith("untagged") && (result.Title is not null || result.Author is not null))
            throw new ArgumentException($"Unexpected metadata for {name}.");
    }
    catch (Exception error) when (!valid && (error is COMException or IOException))
    {
        Console.WriteLine($"{name} rejected: {error.GetType().Name}");
    }
    var after = SHA256.HashData(await File.ReadAllBytesAsync(path));
    if (!before.SequenceEqual(after))
        throw new ArgumentException($"Source digest changed for {name}.");
}

namespace IPreview { internal enum MediaKind { Image, Video, Audio } }
