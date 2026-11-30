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

    private readonly Media media;
    private readonly FileFingerprint expected;
    public string Title { get; }
    public string Artist { get; }

    public Mp3MetadataEdit(Media media)
    {
        this.media = media;
        var path = ResolvePath();
        using var source = OpenOriginal(path);
        expected = ReadFingerprint(source);
        var tags = new Mp3Tags(source);
        Title = tags.Title;
        Artist = tags.Artist;
    }

    public string? Save(string title, string artist, string dataDirectory)
    {
        title = string.IsNullOrWhiteSpace(title) ? "" : title;
        artist = string.IsNullOrWhiteSpace(artist) ? "" : artist;
        var path = ResolvePath();
        using var pinnedParent = SourceRename.OpenParent(media.Source, media.RelativePath);
        var parent = Path.GetDirectoryName(path)!;
        var nonce = Guid.NewGuid().ToString("N");
        var staged = Path.Combine(parent, $".ipreview-{nonce}.tmp");
        var displaced = Path.Combine(parent, $".ipreview-{nonce}.original");
        string? backup = null;
        string stageIdentity;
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

                backup = MakeBackup(dataDirectory, path, source);
                using var verified = File.OpenRead(Path.Combine(backup, "original.mp3"));
                verified.Position = tags.PayloadOffset;
                using (var output = new FileStream(staged, FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None))
                {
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
                    if (!SHA256.HashData(output).AsSpan().SequenceEqual(SHA256.HashData(verified)))
                        throw new IOException(Verification);
                    stageIdentity = SourceRename.Identity(output.SafeFileHandle);
                }
                SourceRename.AssertPath(pinnedParent, media.Source, SourceRename.SplitPath(media.RelativePath).Parent, isDirectory: true);
                using var current = OpenOriginal(path);
                RequireExpected(current);
            }

            try
            {
                using (var final = SourceRename.Open(media.Source, media.RelativePath, isDirectory: false, forRename: false))
                {
                    if (SourceRename.Identity(final) != expected.Identity || PathIdentity(staged) != stageIdentity)
                        throw new IOException(Changed);
                    File.Replace(staged, path, displaced);
                }
                using (var original = File.OpenRead(displaced))
                {
                    RequireExpected(original);
                }
                if (PathIdentity(path) != stageIdentity)
                    throw new IOException(Changed);
                completed = true;
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            {
                try
                {
                    if (File.Exists(displaced))
                    {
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
                    throw new IOException($"无法确认写入结果。请先核对原位置，再查阅恢复说明「{backup}」和暂存原件「{displaced}」。", error);
                }
                throw;
            }

            return backup;
        }
        finally
        {
            if (!needsRecovery)
            {
                TryDelete(staged);
                TryDelete(displaced);
                if (!completed && backup is not null)
                    TryDeleteDirectory(backup);
            }
        }
    }

    private string ResolvePath()
    {
        if (!media.IsAudio || !Path.GetExtension(media.FileName).Equals(".mp3", StringComparison.OrdinalIgnoreCase))
            throw new IOException(Unavailable);
        var path = MediaFiles.OpenPath(media);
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
            SourceRename.AssertPath(original.SafeFileHandle, media.Source, media.RelativePath, isDirectory: false);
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

    private string MakeBackup(string dataDirectory, string original, FileStream source)
    {
        var root = Path.Combine(dataDirectory, "MP3 Originals");
        Directory.CreateDirectory(root);
        if ((File.GetAttributes(root) & FileAttributes.ReparsePoint) != 0)
            throw new IOException(Unavailable);
        var backup = Path.Combine(root, Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(backup);
        try
        {
            using (var copy = new FileStream(Path.Combine(backup, "original.mp3"), FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None))
            {
                source.Position = 0;
                source.CopyTo(copy);
                copy.Flush(flushToDisk: true);
                copy.Position = 0;
                if (Convert.ToHexString(SHA256.HashData(copy)) != expected.Hash)
                    throw new IOException(Verification);
            }

            using var note = new FileStream(Path.Combine(backup, "恢复说明.txt"), FileMode.CreateNew, FileAccess.Write, FileShare.None);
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
            TryDeleteDirectory(backup);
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

    private static void TryDelete(string path)
    {
        try { File.Delete(path); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

    private static void TryDeleteDirectory(string path)
    {
        try { Directory.Delete(path, recursive: true); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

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
