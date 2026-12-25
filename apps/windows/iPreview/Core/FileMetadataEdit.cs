using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace IPreview;

internal sealed partial class FileMetadataEdit
{
    private const string Changed = "源文件在编辑期间已变化。请重新打开元信息。";
    private const string Unavailable = "只能编辑可安全写入的 NTFS 本地文件。";
    private const string Verification = "无法校验待保存的文件或备份，原文件未替换。";

    internal Media Media { get; }
    internal string PayloadSHA256 { get; }
    private readonly FileFingerprint expected;
    private readonly string extension;
    public string Title { get; }
    public string Artist { get; }

    public FileMetadataEdit(Media media)
    {
        Media = media;
        extension = EditableExtension(media) ?? throw new IOException("此文件格式不支持写回元信息。");
        var path = ResolvePath();
        using var source = OpenOriginal(path);
        expected = ReadFingerprint(source);
        (Title, Artist, PayloadSHA256) = ReadContent(source, extension);
    }

    internal static string? EditableExtension(Media media)
    {
        var extension = Path.GetExtension(media.FileName).ToLowerInvariant();
        return media.Kind switch
        {
            MediaKind.Audio when extension is ".mp3" or ".m4a" or ".flac" or ".wav" => extension,
            MediaKind.Video when extension is ".mp4" or ".mov" => extension,
            _ => null,
        };
    }

    private static (string Title, string Artist, string Payload) ReadContent(FileStream file, string extension)
    {
        if (extension == ".mp3")
        {
            var tags = new Mp3Tags(file);
            file.Position = tags.PayloadOffset;
            return (tags.Title, tags.Artist, Digest(file));
        }
        using var document = NativeFileMetadata.Open(file, extension);
        return (document.Title, document.Artist, document.UnchangedSHA256(file));
    }

    internal static string HistoryPayload(Media media)
    {
        using var file = OpenIndexedForRead(media);
        var extension = EditableExtension(media) ?? throw new IOException("此文件格式不支持写回元信息。");
        return ReadContent(file, extension).Payload;
    }

    internal static (string Title, string Artist) ReadContainerFields(Media media, string extension)
    {
        using var file = OpenIndexedForRead(media);
        using var document = NativeFileMetadata.Open(file, extension);
        return (document.Title, document.Artist);
    }

    private static FileStream OpenIndexedForRead(Media media)
    {
        var file = File.Open(MediaFiles.OpenPath(media), FileMode.Open, FileAccess.Read, FileShare.Read);
        try
        {
            SourceRename.AssertPath(file.SafeFileHandle, media.Source, media.RelativePath, isDirectory: false);
            return file;
        }
        catch
        {
            file.Dispose();
            throw;
        }
    }

    internal void ValidateOriginal(FileMetadataVersion version, string dataDirectory)
        => ValidateHistoryBackup(Media, version, PayloadSHA256, dataDirectory);

    internal static string ValidateHistoryBackup(Media media, FileMetadataVersion version, string payload,
        string dataDirectory)
    {
        if (payload != version.AudioPayloadSHA256)
            throw new IOException("当前媒体内容与这条历史记录不一致。");
        var extension = EditableExtension(media) ?? throw new IOException("此文件格式不支持写回元信息。");
        var root = FileMetadataHistory.Root(dataDirectory, media);
        var track = FileMetadataHistory.Track(dataDirectory, media);
        var directory = FileMetadataHistory.Bundle(dataDirectory, media, version.Id);
        foreach (var folder in new[] { root, track, directory })
            FileMetadataHistory.RequireOrdinaryDirectory(folder);
        var path = Path.Combine(directory, FileMetadataHistory.OriginalName(media));
        if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
            throw new IOException(Verification);
        using var file = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        if (GetInformation(file.SafeFileHandle).Links != 1 || Digest(file) != version.BeforeSHA256)
            throw new IOException(Verification);
        var tags = ReadContent(file, extension);
        if (tags.Title != version.BeforeTitle || tags.Artist != version.BeforeArtist || tags.Payload != payload)
            throw new IOException(Verification);
        return directory;
    }

    private static string Digest(Stream file) => Convert.ToHexStringLower(SHA256.HashData(file));

    public string? Save(string title, string artist, string dataDirectory, Action<Action> commit, Guid? restores = null)
    {
        title = restores is null && string.IsNullOrWhiteSpace(title) ? "" : title;
        artist = restores is null && string.IsNullOrWhiteSpace(artist) ? "" : artist;
        return Replace(title, artist, dataDirectory, (replace, _, _) => commit(replace), restores);
    }

    private string? Replace(string title, string artist, string dataDirectory,
        Action<Action,Guid,string> commit, Guid? restores)
    {
        var path = ResolvePath();
        using var pinnedParent = SourceRename.OpenParent(Media.Source, Media.RelativePath);
        var parent = Path.GetDirectoryName(path)!;
        var id = Guid.NewGuid();
        var nonce = id.ToString("N");
        var staged = Path.Combine(parent, $".ipreview-{nonce}.tmp");
        var displaced = Path.Combine(parent, $".ipreview-{nonce}.original");
        OriginalBackup? backup = null;
        string? stageIdentity = null;
        string? displacedIdentity = null;
        string? afterHash = null;
        var attempted = false;
        var completed = false;
        var needsRecovery = false;

        try
        {
            using (var source = OpenOriginal(path))
            {
                RequireExpected(source);
                if (!Media.IsImage && title == Title && artist == Artist)
                    return null;

                backup = MakeBackup(dataDirectory, id, path, source);
                using var verified = File.OpenRead(backup.FilePath);
                if (SourceRename.Identity(verified.SafeFileHandle) != backup.FileIdentity ||
                    Convert.ToHexString(SHA256.HashData(verified)) != expected.Hash)
                    throw new IOException(Verification);
                using (var output = new FileStream(staged, FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None))
                {
                    stageIdentity = SourceRename.Identity(output.SafeFileHandle);
                    if (Media.IsImage)
                    {
                        output.Write(PhotoBytes(verified));
                        output.Flush(true);
                    }
                    else RenderAndVerify(verified, output, title, artist);
                    output.Position = 0;
                    afterHash = Digest(output);
                    if (!Media.IsImage)
                        backup.Prepare(new FileMetadataVersion(
                        id, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(), Title, Artist, title, artist, restores,
                        PayloadSHA256, expected.Hash.ToLowerInvariant(), afterHash, Media.Source.Id, Media.Id));
                }
                SourceRename.AssertPath(pinnedParent, Media.Source, SourceRename.SplitPath(Media.RelativePath).Parent, isDirectory: true);
                using var current = OpenOriginal(path);
                RequireExpected(current);
            }

            try
            {
                commit(() =>
                {
                    using (var final = SourceRename.Open(Media.Source, Media.RelativePath, isDirectory: false, forRename: false))
                    {
                        if (SourceRename.Identity(final) != expected.Identity || PathIdentity(staged) != stageIdentity)
                            throw new IOException(Changed);
                        using var saved = Media.IsImage ? File.OpenRead(backup.FilePath) : null;
                        if (saved != null)
                        {
                            using var stage = File.OpenRead(staged);
                            if (SourceRename.Identity(stage.SafeFileHandle) != stageIdentity ||
                                SourceRename.Identity(saved.SafeFileHandle) != backup.FileIdentity ||
                                Digest(stage) != afterHash || Digest(saved) != expected.Hash.ToLowerInvariant())
                                throw new IOException(Verification);
                        }
                        attempted = true;
                        File.Replace(staged, path, displaced);
                    }
                    using var original = File.OpenRead(displaced);
                    displacedIdentity = SourceRename.Identity(original.SafeFileHandle);
                    RequireExpected(original);
                    using var published = OpenOriginal(path);
                    if (SourceRename.Identity(published.SafeFileHandle) != stageIdentity || Digest(published) != afterHash)
                        throw new IOException(Changed);
                    if (!Media.IsImage) backup.Publish();
                }, id, afterHash);
                completed = true;
            }
            catch (Exception error) when (attempted && (error is IOException or UnauthorizedAccessException or Sqlite.Failure))
            {
                try
                {
                    var displacedNow = PathIdentity(displaced);
                    if (displacedNow is not null)
                    {
                        if (displacedNow != (displacedIdentity ?? expected.Identity))
                            throw new IOException(Changed);
                        if (!File.Exists(path))
                            File.Move(displaced, path);
                        else if (PathIdentity(path) == stageIdentity)
                            File.Replace(displaced, path, staged);
                        else
                            throw new IOException(Changed);
                    }
                    else if (PathIdentity(path) == stageIdentity || !File.Exists(path))
                    {
                        throw new IOException(Changed);
                    }
                }
                catch (Exception recoveryError) when (recoveryError is IOException or UnauthorizedAccessException)
                {
                    needsRecovery = true;
                    throw new IOException($"无法确认写入结果。请先核对原位置，再查阅恢复说明「{backup?.Path}」和暂存原件「{displaced}」。", error);
                }
                throw;
            }

            return backup.Path;
        }
        finally
        {
            if (!needsRecovery)
            {
                TryDeleteOwned(staged, stageIdentity);
                TryDeleteOwned(displaced, displacedIdentity);
                if (!completed)
                    backup?.Discard();
            }
        }
    }

    private void RenderAndVerify(FileStream original, FileStream output, string title, string artist)
    {
        if (extension == ".mp3")
        {
            var tags = new Mp3Tags(original);
            var prefix = tags.Replacement(title, artist) ?? throw new IOException(Verification);
            original.Position = tags.PayloadOffset;
            output.Write(prefix);
            original.CopyTo(output);
            output.Position = 0;
            var stagedPrefix = new byte[prefix.Length];
            output.ReadExactly(stagedPrefix);
            if (!stagedPrefix.AsSpan().SequenceEqual(prefix))
                throw new IOException(Verification);
            original.Position = tags.PayloadOffset;
            if (Digest(original) != PayloadSHA256)
                throw new IOException(Verification);
        }
        else
        {
            using var document = NativeFileMetadata.Open(original, extension);
            if (document.UnchangedSHA256(original) != PayloadSHA256)
                throw new IOException(Verification);
            document.Write(original, output, title, artist);
        }

        output.Flush(flushToDisk: true);
        var updated = ReadContent(output, extension);
        if (updated.Title != title || updated.Artist != artist || updated.Payload != PayloadSHA256)
            throw new IOException(Verification);
    }

    private string ResolvePath()
    {
        var path = MediaFiles.OpenPath(Media);
        var drive = new DriveInfo(Path.GetPathRoot(path)!);
        if (drive.DriveType is not (DriveType.Fixed or DriveType.Removable) || drive.DriveFormat != "NTFS")
            throw new IOException(Unavailable);
        return path;
    }

    private FileStream OpenOriginal(string path)
    {
        var original = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);
        try
        {
            SourceRename.AssertPath(original.SafeFileHandle, Media.Source, Media.RelativePath, isDirectory: false);
            var info = GetInformation(original.SafeFileHandle);
            if (((FileAttributes)info.Attributes & (FileAttributes.ReadOnly | FileAttributes.ReparsePoint)) != 0 || info.Links != 1)
                throw new IOException(Unavailable);
            return original;
        }
        catch
        {
            original.Dispose();
            throw;
        }
    }

    private void RequireExpected(FileStream source)
    {
        if (ReadFingerprint(source) != expected)
            throw new IOException(Changed);
    }

    private OriginalBackup MakeBackup(string dataDirectory, Guid id, string original, FileStream source)
    {
        var root = Media.IsImage ? Path.Combine(dataDirectory, "Photo Originals") : FileMetadataHistory.Root(dataDirectory, Media);
        Directory.CreateDirectory(root);
        FileMetadataHistory.RequireOrdinaryDirectory(root);
        var track = Media.IsImage ? root : FileMetadataHistory.Track(dataDirectory, Media);
        Directory.CreateDirectory(track);
        FileMetadataHistory.RequireOrdinaryDirectory(track);
        var originalName = Media.IsImage ? "original.jpg" : FileMetadataHistory.OriginalName(Media);
        var backup = new OriginalBackup(Path.Combine(track, id.ToString("D")), originalName);
        if (!CreateDirectoryW(backup.Path, IntPtr.Zero))
            throw new IOException(Verification, Marshal.GetExceptionForHR(Marshal.GetHRForLastWin32Error()));
        try
        {
            using (var copy = new FileStream(backup.FilePath, FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None))
            {
                backup.FileIdentity = SourceRename.Identity(copy.SafeFileHandle);
                source.Position = 0;
                source.CopyTo(copy);
                copy.Flush(flushToDisk: true);
                copy.Position = 0;
                if (Convert.ToHexString(SHA256.HashData(copy)) != expected.Hash)
                    throw new IOException(Verification);
            }

            using var note = new FileStream(backup.NotePath, FileMode.CreateNew, FileAccess.Write, FileShare.None);
            backup.NoteIdentity = SourceRename.Identity(note.SafeFileHandle);
            note.Write(Encoding.UTF8.GetBytes($"""
                原文件路径：{original}
                备份文件：{originalName}
                SHA-256：{expected.Hash.ToLowerInvariant()}

                恢复时先关闭正在使用该文件的应用。保留当前位置的文件副本，再把 {originalName} 的副本放回原路径并改回原文件名。备份文件可继续保留。
                """));
            note.Flush(flushToDisk: true);
            return backup;
        }
        catch
        {
            backup.Discard();
            throw;
        }
    }

    private readonly record struct FileFingerprint(string Identity, long Length, DateTime Modified, string Hash);

    private static FileFingerprint ReadFingerprint(FileStream file)
    {
        var id = SourceRename.Identity(file.SafeFileHandle);
        var length = file.Length;
        var modified = File.GetLastWriteTimeUtc(file.SafeFileHandle);
        file.Position = 0;
        var hash = Convert.ToHexString(SHA256.HashData(file));
        if (length != file.Length || modified != File.GetLastWriteTimeUtc(file.SafeFileHandle))
            throw new IOException(Changed);
        return new(id, length, modified, hash);
    }

    private static string? PathIdentity(string path)
    {
        try
        {
            if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
                throw new IOException(Unavailable);
            using var file = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);
            return SourceRename.Identity(file.SafeFileHandle);
        }
        catch (FileNotFoundException)
        {
            return null;
        }
    }

    private static void TryDeleteOwned(string path, string? owner)
    {
        if (owner is null)
            return;
        try
        {
            if (PathIdentity(path) == owner)
                File.Delete(path);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

    private sealed class OriginalBackup(string path, string originalName)
    {
        public string Path { get; } = path;
        public string FilePath => System.IO.Path.Combine(Path, originalName);
        public string NotePath => System.IO.Path.Combine(Path, "恢复说明.txt");
        public string? FileIdentity { get; set; }
        public string? NoteIdentity { get; set; }
        private string ManifestPath => System.IO.Path.Combine(Path, FileMetadataHistory.Committed);
        private string PendingPath => System.IO.Path.Combine(Path, FileMetadataHistory.Pending);
        private string? manifestIdentity;
        private bool published;

        public void Prepare(FileMetadataVersion version)
        {
            using var file = new FileStream(PendingPath, FileMode.CreateNew, FileAccess.Write, FileShare.None);
            manifestIdentity = SourceRename.Identity(file.SafeFileHandle);
            file.Write(FileMetadataHistory.Serialize(version));
            file.Flush(flushToDisk: true);
        }

        public void Publish()
        {
            if (PathIdentity(PendingPath) != manifestIdentity || manifestIdentity is null)
                throw new IOException(Verification);
            File.Move(PendingPath, ManifestPath);
            published = true;
        }

        public void Discard()
        {
            TryDeleteOwned(FilePath, FileIdentity);
            TryDeleteOwned(NotePath, NoteIdentity);
            TryDeleteOwned(published ? ManifestPath : PendingPath, manifestIdentity);
            try { Directory.Delete(Path); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        }
    }

    [DllImport("kernel32.dll", ExactSpelling = true, CharSet = CharSet.Unicode, SetLastError = true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CreateDirectoryW(string path, IntPtr securityAttributes);

    private static FileInformation GetInformation(SafeFileHandle file)
    {
        if (!GetFileInformationByHandle(file, out var info))
            throw new IOException(Unavailable, Marshal.GetExceptionForHR(Marshal.GetHRForLastWin32Error()));
        return info;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct FileInformation
    {
        public uint Attributes;
        public System.Runtime.InteropServices.ComTypes.FILETIME CreationTime;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastAccessTime;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastWriteTime;
        public uint VolumeSerialNumber;
        public uint FileSizeHigh;
        public uint FileSizeLow;
        public uint Links;
        public uint FileIndexHigh;
        public uint FileIndexLow;
    }

    [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetFileInformationByHandle(SafeFileHandle file, out FileInformation information);
}
