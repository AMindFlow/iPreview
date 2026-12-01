using System.Text.Json;

namespace IPreview;

internal sealed record Mp3MetadataVersion(Guid Id, long Timestamp, string BeforeTitle, string BeforeArtist,
    string AfterTitle, string AfterArtist, Guid? Restores, string AudioPayloadSHA256, string BeforeSHA256,
    string AfterSHA256, long SourceID, long MediaID);

internal sealed record Mp3MetadataRollback(Mp3MetadataEdit Edit, Mp3MetadataVersion Version,
    IReadOnlyList<Mp3MetadataVersion> History, string OriginalBackup);

internal static class Mp3MetadataHistory
{
    internal const string Pending = "pending.json";
    internal const string Committed = "version.json";
    private static readonly JsonSerializerOptions Format = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase };

    internal static string Root(string directory) => Path.Combine(directory, "MP3 Originals");

    internal static string Track(string directory, Media media) => Path.Combine(Root(directory), $"{media.Source.Id}-{media.Id}");

    internal static string Bundle(string directory, Media media, Guid id) => Path.Combine(Track(directory, media), id.ToString("D"));

    internal static byte[] Serialize(Mp3MetadataVersion version) => JsonSerializer.SerializeToUtf8Bytes(version, Format);

    internal static List<Mp3MetadataVersion> Versions(string directory, Media media)
    {
        var root = Root(directory);
        var track = Track(directory, media);
        if (!Directory.Exists(track))
            return [];
        RequireOrdinaryDirectory(root);
        RequireOrdinaryDirectory(track);
        var versions = new List<Mp3MetadataVersion>();
        foreach (var bundle in Directory.EnumerateDirectories(track))
        {
            var name = Path.GetFileName(bundle);
            if (!Guid.TryParseExact(name, "D", out var id) || name != id.ToString("D"))
                continue;
            var manifest = Path.Combine(bundle, Committed);
            try
            {
                RequireOrdinaryDirectory(bundle);
                if ((File.GetAttributes(manifest) & FileAttributes.ReparsePoint) != 0)
                    continue;
                using var stream = File.OpenRead(manifest);
                var version = JsonSerializer.Deserialize<Mp3MetadataVersion>(stream, Format);
                if (version is not null && version.Id == id && version.MediaID == media.Id && version.SourceID == media.Source.Id &&
                    HasValidChange(version) && HasOrdinaryOriginal(bundle))
                    versions.Add(version);
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException)
            {
                // An unfinished or unreadable archive cannot provide a restorable record.
            }
        }
        return versions.OrderByDescending(version => version.Timestamp).ThenByDescending(version => version.Id).ToList();
    }

    private static bool HasValidChange(Mp3MetadataVersion version)
    {
        static bool IsDigest(string value) => value is { Length: 64 } && value.All(char.IsAsciiHexDigitLower);
        return IsDigest(version.AudioPayloadSHA256) && IsDigest(version.BeforeSHA256) && IsDigest(version.AfterSHA256) &&
            version.BeforeSHA256 != version.AfterSHA256 && version.Timestamp is >= 0 and <= 253402300799999 &&
            version.BeforeTitle is not null && version.BeforeArtist is not null &&
            version.AfterTitle is not null && version.AfterArtist is not null &&
            (version.BeforeTitle != version.AfterTitle || version.BeforeArtist != version.AfterArtist);
    }

    private static bool HasOrdinaryOriginal(string bundle)
    {
        var original = new FileInfo(Path.Combine(bundle, "original.mp3"));
        return (original.Attributes & (FileAttributes.Directory | FileAttributes.ReparsePoint)) == 0 && original.Length > 0;
    }

    internal static void RequireOrdinaryDirectory(string path)
    {
        if ((File.GetAttributes(path) & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != FileAttributes.Directory)
            throw new IOException("无法安全访问 MP3 编辑历史。");
    }
}
