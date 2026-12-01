namespace IPreview;

internal sealed partial class Catalog
{
    internal Mp3MetadataVersion? LatestUsableMp3HistoryVersion(Media media)
    {
        foreach (var version in ReadMp3MetadataHistory(media))
        {
            try
            {
                ValidateMp3HistoryBackup(media, version);
                return version;
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            {
                // Check the next archive if the newest one has become unusable.
            }
        }
        return null;
    }

    internal string Mp3HistoryBackup(Media media, Mp3MetadataVersion version)
    {
        if (!ReadMp3MetadataHistory(media).Contains(version))
            throw new IOException("编辑历史已变化。请重新选择要恢复的版本。");
        return ValidateMp3HistoryBackup(media, version);
    }

    private string ValidateMp3HistoryBackup(Media media, Mp3MetadataVersion version) =>
        Mp3MetadataEdit.ValidateHistoryBackup(media, version, version.AudioPayloadSHA256, dataDirectory);
}
