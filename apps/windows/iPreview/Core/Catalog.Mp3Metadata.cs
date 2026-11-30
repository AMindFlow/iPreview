namespace IPreview;

internal sealed partial class Catalog
{
    internal Media RequireIndexedMp3(Media media)
    {
        return Read().Media.Find(item => item.Id == media.Id && item.Available && item.IsAudio &&
            item.RelativePath == media.RelativePath && item.Source.Path == media.Source.Path)
            ?? throw new IOException("源文件已离线、移动或无法安全读取。");
    }

    internal string Mp3BackupDataDirectory => dataDirectory;
}
