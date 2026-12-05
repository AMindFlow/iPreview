using System.Text.Json;

namespace IPreview;

internal sealed record FileMetadataVersion(Guid Id, long Timestamp, string BeforeTitle, string BeforeArtist,
    string AfterTitle, string AfterArtist, Guid? Restores, string AudioPayloadSHA256, string BeforeSHA256,
    string AfterSHA256, long SourceID, long MediaID);

internal sealed record FileMetadataRollback(FileMetadataEdit Edit, FileMetadataVersion Version,
    IReadOnlyList<FileMetadataVersion> History, string OriginalBackup);

internal static class FileMetadataHistory
{
    internal const string Pending = "pending.json";
    internal const string Committed = "version.json";
    internal const string Mp3OriginalsDirectory = "MP3 Originals";
    internal const string MediaOriginalsDirectory = "Media Originals";
    private static readonly JsonSerializerOptions Format = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase };

    internal static string Root(string directory, Media media) =>
        Path.Combine(directory, Extension(media) == ".mp3" ? Mp3OriginalsDirectory : MediaOriginalsDirectory);

    internal static string OriginalName(Media media) => "original" + Extension(media);

    private static string Extension(Media media) =>
        FileMetadataEdit.EditableExtension(media) ?? throw new IOException("此文件格式不支持写回元信息。");

    internal static string Track(string directory, Media media) => Path.Combine(Root(directory, media), $"{media.Source.Id}-{media.Id}");

    internal static string Bundle(string directory, Media media, Guid id) => Path.Combine(Track(directory, media), id.ToString("D"));

    internal static byte[] Serialize(FileMetadataVersion version) => JsonSerializer.SerializeToUtf8Bytes(version, Format);

    internal static List<FileMetadataVersion> Versions(string directory, Media media)
    {
        var root = Root(directory, media);
        var track = Track(directory, media);
        if (!Directory.Exists(track))
            return [];
        RequireOrdinaryDirectory(root);
        RequireOrdinaryDirectory(track);
        var versions = new List<FileMetadataVersion>();
        var originalName = OriginalName(media);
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
                var version = JsonSerializer.Deserialize<FileMetadataVersion>(stream, Format);
                if (version is not null && version.Id == id && version.MediaID == media.Id && version.SourceID == media.Source.Id &&
                    HasValidChange(version) && HasOrdinaryOriginal(bundle, originalName))
                    versions.Add(version);
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException)
            {
                // An unfinished or unreadable archive cannot provide a restorable record.
            }
        }
        return versions.OrderByDescending(version => version.Timestamp).ThenByDescending(version => version.Id).ToList();
    }

    private static bool HasValidChange(FileMetadataVersion version)
    {
        static bool IsDigest(string value) => value is { Length: 64 } && value.All(char.IsAsciiHexDigitLower);
        return IsDigest(version.AudioPayloadSHA256) && IsDigest(version.BeforeSHA256) && IsDigest(version.AfterSHA256) &&
            version.BeforeSHA256 != version.AfterSHA256 && version.Timestamp is >= 0 and <= 253402300799999 &&
            version.BeforeTitle is not null && version.BeforeArtist is not null &&
            version.AfterTitle is not null && version.AfterArtist is not null &&
            (version.BeforeTitle != version.AfterTitle || version.BeforeArtist != version.AfterArtist);
    }

    private static bool HasOrdinaryOriginal(string bundle, string originalName)
    {
        var original = new FileInfo(Path.Combine(bundle, originalName));
        return (original.Attributes & (FileAttributes.Directory | FileAttributes.ReparsePoint)) == 0 && original.Length > 0;
    }

    internal static void RequireOrdinaryDirectory(string path)
    {
        if ((File.GetAttributes(path) & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != FileAttributes.Directory)
            throw new IOException("无法安全访问媒体编辑历史。");
    }
}
