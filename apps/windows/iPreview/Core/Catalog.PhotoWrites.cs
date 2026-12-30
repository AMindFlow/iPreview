using System.Security.Cryptography;
using System.Text.Json;

namespace IPreview;

internal sealed record PhotoRestore(string Directory, string Version, string Before, string After);
internal sealed record PhotoWrite(Photo Target, FileMetadataEdit? Edit, string Summary, PhotoRestore? Restore = null);

internal sealed partial class FileMetadataEdit
{
    private readonly string? taken;
    private readonly PhotoPlace? coordinates;
    private readonly PhotoRestore? restore;
    private readonly Func<byte[], byte[], bool>? verifyPixels;
    internal PhotoFields UpdatedFields { get; private set; } = PhotoFields.Blank;
    internal string PhotoHash => expected.Hash.ToLowerInvariant();

    internal FileMetadataEdit(Media media, string? taken, PhotoPlace? coordinates, PhotoRestore? restore,
        Func<byte[], byte[], bool> verifyPixels)
    {
        Media = media;
        extension = Path.GetExtension(media.FileName).ToLowerInvariant();
        if (!media.IsImage || extension is not (".jpg" or ".jpeg")) throw new IOException("仅支持 JPEG。");
        Title = Artist = PayloadSHA256 = "";
        this.taken = taken;
        this.coordinates = coordinates;
        this.restore = restore;
        this.verifyPixels = verifyPixels;
        using var stream = OpenOriginal(ResolvePath());
        if (stream.Length > PhotoJpeg.Limit) throw new IOException("仅支持 64 MB 以内的 JPEG。");
        expected = ReadFingerprint(stream);
        _ = PhotoBytes(stream);
    }

    private byte[] PhotoBytes(FileStream stream)
    {
        stream.Position = 0;
        var original = new byte[stream.Length];
        stream.ReadExactly(original);
        byte[] bytes;
        if (restore != null)
        {
            if (PhotoHash != restore.After || !Guid.TryParseExact(restore.Version, "D", out _)) throw new IOException(Changed);
            var directory = Path.Combine(restore.Directory, restore.Version);
            FileMetadataHistory.RequireOrdinaryDirectory(restore.Directory);
            FileMetadataHistory.RequireOrdinaryDirectory(directory);
            string path = Path.Combine(directory, "original.jpg");
            if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0) throw new IOException(Verification);
            using var backup = File.OpenRead(path);
            if (backup.Length > PhotoJpeg.Limit || GetInformation(backup.SafeFileHandle).Links != 1)
                throw new IOException(Verification);
            bytes = new byte[backup.Length];
            backup.ReadExactly(bytes);
            if (Convert.ToHexStringLower(SHA256.HashData(bytes)) != restore.Before) throw new IOException(Verification);
        }
        else bytes = new PhotoJpeg(original).Update(taken, coordinates);
        UpdatedFields = new PhotoJpeg(bytes).Fields();
        if (!verifyPixels!(original, bytes)) throw new IOException("无法确认像素一致。");
        return bytes;
    }

    internal string ReplacePhoto(string directory, Action<Action, Guid, string> commit)
        => Replace("", "", directory, commit, null)!;
}

internal sealed partial class Catalog
{
    private PhotoRestore LatestPhotoBackup(long id) => database.Query("""
        SELECT version,before_hash,after_hash FROM photo_originals WHERE media_id=? ORDER BY id DESC LIMIT 1
        """, r => new PhotoRestore(Path.Combine(dataDirectory, "Photo Originals"), r.Text(0), r.Text(1), r.Text(2)), id)
        .SingleOrDefault() ?? throw new IOException("没有可恢复的备份。");

    internal PhotoWrite PlanPhoto(PhotoChange change, Func<byte[], byte[], bool> verifyPixels, bool restore = false)
    {
        var before = change.Before;
        var after = change.After;
        try
        {
            CheckPhoto(before);
            RequireIndexedMetadata(database, before.Media);
            var backup = restore ? LatestPhotoBackup(change.Id) : null;
            var fields = after.Fields;
            string? time = fields.Taken != before.Original.Taken && fields.Taken != before.Fields.Taken && fields.Taken.Length >= 19 &&
                after.Correction.Taken != null ? fields.Taken : null;
            var old = before.Fields.Location;
            var gps = fields.Location.Latitude != null && after.Correction.Location != null &&
                (before.Original.Location.Latitude, before.Original.Location.Longitude) != (fields.Location.Latitude, fields.Location.Longitude) &&
                (old.Latitude, old.Longitude) != (fields.Location.Latitude, fields.Location.Longitude) ? fields.Location : null;
            if (!restore && time == null && gps == null) throw new IOException("没有可写入的完整拍摄时刻或 GPS 变化。");
            var edit = new FileMetadataEdit(before.Media, time, gps, backup, verifyPixels);
            if (PhotoStamp(before.Media) != before.Stamp) throw new IOException("照片已变化。");
            var summary = backup == null ?
                (time == null ? "" : $"拍摄时间和时区　{before.Original.Taken} → {time} ") +
                (gps == null ? "" : $"GPS　{before.Original.Location} → {gps with { Name = "" }}") :
                $"恢复完整 JPEG，保留库内修正，另存当前版本。\n备份　{backup.Version}";
            return new(after, edit, summary, backup);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            return new(after, null, "跳过 · " + e.Message);
        }
    }

    internal string WritePhoto(PhotoWrite plan)
    {
        var photo = plan.Target;
        var edit = plan.Edit ?? throw new IOException(plan.Summary);
        return edit.ReplacePhoto(dataDirectory, (replace, id, after) => database.InTransaction(() =>
        {
            CheckPhoto(photo);
            RequireIndexedMetadata(database, photo.Media);
            if (plan.Restore != null && LatestPhotoBackup(photo.Media.Id) != plan.Restore) throw new IOException("备份已变化。");
            replace();
            var stamp = PhotoStamp(photo.Media) ?? throw new IOException("写入后无法读取文件。");
            database.Execute("INSERT INTO photo_originals(media_id,version,before_hash,after_hash) VALUES(?,?,?,?)",
                photo.Media.Id, id.ToString("D"), edit.PhotoHash, after);
            database.Execute("UPDATE photo_face_scans SET stamp=? WHERE media_id=? AND stamp=?", stamp, photo.Media.Id, photo.Stamp);
            var cache = new PhotoCache(stamp, edit.UpdatedFields with { Tags = photo.Original.Tags }, photo.Cache?.Analyzed == true);
            database.Execute("UPDATE photo_index SET metadata=? WHERE media_id=?", JsonSerializer.Serialize(cache), photo.Media.Id);
        }));
    }
}
