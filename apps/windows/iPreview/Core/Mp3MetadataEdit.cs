using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace IPreview;

internal sealed class Mp3MetadataEdit
{
    private const string Changed = "源文件在编辑期间已变化。请重新打开元信息。";
    private const string Unavailable = "只能编辑可安全写入的 NTFS 本地文件。";
    private const string Verification = "无法校验待保存的文件或备份，原文件未替换。";

    internal Media Media { get; }
    internal string AudioPayloadSHA256 { get; }
    private readonly FileFingerprint expected;
    public string Title { get; }
    public string Artist { get; }

    public Mp3MetadataEdit(Media media)
    {
        Media = media;
        var path = ResolvePath();
        using var source = OpenOriginal(path);
        expected = ReadFingerprint(source);
        var tags = new Mp3Tags(source);
        Title = tags.Title;
        Artist = tags.Artist;
        source.Position = tags.PayloadOffset;
        AudioPayloadSHA256 = Digest(source);
    }

    internal static string HistoryPayload(Media media)
    {
        var path = MediaFiles.OpenPath(media);
        using var file = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        SourceRename.AssertPath(file.SafeFileHandle, media.Source, media.RelativePath, isDirectory: false);
        var tags = new Mp3Tags(file);
        file.Position = tags.PayloadOffset;
        return Digest(file);
    }

    internal void ValidateOriginal(Mp3MetadataVersion version, string dataDirectory)
        => ValidateHistoryBackup(Media, version, AudioPayloadSHA256, dataDirectory);

    internal static string ValidateHistoryBackup(Media media, Mp3MetadataVersion version, string payload,
        string dataDirectory)
    {
        if (payload != version.AudioPayloadSHA256)
            throw new IOException("当前文件的音频内容与这条历史记录不一致。");
        var root = Mp3MetadataHistory.Root(dataDirectory);
        var track = Mp3MetadataHistory.Track(dataDirectory, media);
        var directory = Mp3MetadataHistory.Bundle(dataDirectory, media, version.Id);
        foreach (var folder in new[] { root, track, directory })
            Mp3MetadataHistory.RequireOrdinaryDirectory(folder);
        var path = Path.Combine(directory, "original.mp3");
        if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
            throw new IOException(Verification);
        using var file = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        if (GetInformation(file.SafeFileHandle).Links != 1 || Digest(file) != version.BeforeSHA256)
            throw new IOException(Verification);
        var tags = new Mp3Tags(file);
        file.Position = tags.PayloadOffset;
        if (tags.Title != version.BeforeTitle || tags.Artist != version.BeforeArtist || Digest(file) != payload)
            throw new IOException(Verification);
        return directory;
    }

    private static string Digest(Stream file) => Convert.ToHexStringLower(SHA256.HashData(file));

    public string? Save(string title, string artist, string dataDirectory, Action<Action> commit, Guid? restores = null)
    {
        title = restores is null && string.IsNullOrWhiteSpace(title) ? "" : title;
        artist = restores is null && string.IsNullOrWhiteSpace(artist) ? "" : artist;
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
                var tags = new Mp3Tags(source);
                var prefix = tags.Replacement(title, artist);
                if (prefix is null)
                    return null;

                backup = MakeBackup(dataDirectory, id, path, source);
                using var verified = File.OpenRead(backup.FilePath);
                if (SourceRename.Identity(verified.SafeFileHandle) != backup.FileIdentity ||
                    Convert.ToHexString(SHA256.HashData(verified)) != expected.Hash)
                    throw new IOException(Verification);
                verified.Position = tags.PayloadOffset;
                using (var output = new FileStream(staged, FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None))
                {
                    stageIdentity = SourceRename.Identity(output.SafeFileHandle);
                    output.Write(prefix);
                    verified.CopyTo(output);
                    output.Flush(flushToDisk: true);
                    var updated = new Mp3Tags(output);
                    if (updated.Title != title || updated.Artist != artist)
                        throw new IOException(Verification);
                    output.Position = 0;
                    var stagedPrefix = new byte[prefix.Length];
                    output.ReadExactly(stagedPrefix);
                    if (!stagedPrefix.AsSpan().SequenceEqual(prefix))
                        throw new IOException(Verification);
                    verified.Position = tags.PayloadOffset;
                    output.Position = updated.PayloadOffset;
                    if (Digest(output) != AudioPayloadSHA256 || Digest(verified) != AudioPayloadSHA256)
                        throw new IOException(Verification);
                    output.Position = 0;
                    afterHash = Digest(output);
                    backup.Prepare(new Mp3MetadataVersion(
                        id, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(), Title, Artist, title, artist, restores,
                        AudioPayloadSHA256, expected.Hash.ToLowerInvariant(), afterHash, Media.Source.Id, Media.Id));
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
                        attempted = true;
                        File.Replace(staged, path, displaced);
                    }
                    using var original = File.OpenRead(displaced);
                    displacedIdentity = SourceRename.Identity(original.SafeFileHandle);
                    RequireExpected(original);
                    using var published = OpenOriginal(path);
                    if (SourceRename.Identity(published.SafeFileHandle) != stageIdentity || Digest(published) != afterHash)
                        throw new IOException(Changed);
                    backup.Publish();
                });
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

    private string ResolvePath()
    {
        if (!Media.IsAudio || !Path.GetExtension(Media.FileName).Equals(".mp3", StringComparison.OrdinalIgnoreCase))
            throw new IOException(Unavailable);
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
        var root = Mp3MetadataHistory.Root(dataDirectory);
        Directory.CreateDirectory(root);
        Mp3MetadataHistory.RequireOrdinaryDirectory(root);
        var track = Mp3MetadataHistory.Track(dataDirectory, Media);
        Directory.CreateDirectory(track);
        Mp3MetadataHistory.RequireOrdinaryDirectory(track);
        var backup = new OriginalBackup(Mp3MetadataHistory.Bundle(dataDirectory, Media, id));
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
                备份文件：original.mp3
                SHA-256：{expected.Hash.ToLowerInvariant()}

                恢复时先关闭正在使用该文件的应用。保留当前位置的文件副本，再把 original.mp3 的副本放回原路径并改回原文件名。备份文件可继续保留。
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

    private sealed class OriginalBackup(string path)
    {
        public string Path { get; } = path;
        public string FilePath => System.IO.Path.Combine(Path, "original.mp3");
        public string NotePath => System.IO.Path.Combine(Path, "恢复说明.txt");
        public string? FileIdentity { get; set; }
        public string? NoteIdentity { get; set; }
        private string ManifestPath => System.IO.Path.Combine(Path, Mp3MetadataHistory.Committed);
        private string PendingPath => System.IO.Path.Combine(Path, Mp3MetadataHistory.Pending);
        private string? manifestIdentity;
        private bool published;

        public void Prepare(Mp3MetadataVersion version)
        {
            using var file = new FileStream(PendingPath, FileMode.CreateNew, FileAccess.Write, FileShare.None);
            manifestIdentity = SourceRename.Identity(file.SafeFileHandle);
            file.Write(Mp3MetadataHistory.Serialize(version));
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
