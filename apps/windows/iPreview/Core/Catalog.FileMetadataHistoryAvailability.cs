namespace IPreview;

internal sealed partial class Catalog
{
    internal FileMetadataVersion? LatestUsableFileMetadataVersion(Media media)
    {
        foreach (var version in ReadFileMetadataHistory(media))
        {
            try
            {
                ValidateFileMetadataBackup(media, version);
                return version;
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            {
                // Check the next archive if the newest one has become unusable.
            }
        }
        return null;
    }

    internal string FileMetadataBackup(Media media, FileMetadataVersion version)
    {
        if (!ReadFileMetadataHistory(media).Contains(version))
            throw new IOException("编辑历史已变化。请重新选择要恢复的版本。");
        return ValidateFileMetadataBackup(media, version);
    }

    private string ValidateFileMetadataBackup(Media media, FileMetadataVersion version) =>
        FileMetadataEdit.ValidateHistoryBackup(media, version, version.AudioPayloadSHA256, dataDirectory);
}
