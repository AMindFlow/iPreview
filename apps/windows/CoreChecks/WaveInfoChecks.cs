using System.Buffers.Binary;
using System.Text;
using IPreview;

internal static class WaveInfoChecks
{
    public static async Task Run()
    {
        var info = Chunk("LIST", [.. "INFO"u8,
            .. Chunk("INAM", Encoding.UTF8.GetBytes("  测试标题  \0")),
            .. Chunk("IART", [.. "Caf"u8, 0xE9, 0]),
        ]);
        var tags = await Read(Riff([.. Chunk("JUNK", [1]), .. Chunk("data", new byte[256]), .. info]));
        Require(tags == ("测试标题", "Café"), "odd chunks are padded, and INFO after audio supports UTF-8 and ISO-8859-1");

        Require(await Read(Riff(Chunk("data", info))) == default, "audio payload is skipped even if it looks like a tag");
        var untagged = Riff(Chunk("LIST", [.. "INFO"u8, .. Chunk("ISFT", "fixture\0"u8.ToArray())]));
        Require(await Read(untagged) == default, "unrelated INFO fields do not supply title or artist");
        Require(await Read(Riff(info)[..^1]) == default, "RIFF size cannot exceed actual file size");

        var invalidField = Chunk("LIST", [.. "INFO"u8, .. "INAM"u8, .. Size(50), .. "bad\0"u8]);
        Require(await Read(Riff([.. invalidField, .. Chunk("IART", "outside list\0"u8.ToArray())])) == default,
            "INFO fields cannot run past their own list or read top-level tags");
        Require(await Read(Riff(Chunk("LIST", [.. "INFO"u8, .. Chunk("INAM", "no terminator"u8.ToArray())]))) == default,
            "unfinished INFO text is ignored");
    }

    public static async Task RunWriteBack(string work)
    {
        var samples = Chunk("data", [0, 0, 1, 0, 2, 0, 3, 0]);
        var comment = Chunk("ICMT", "Keep\0"u8.ToArray());
        var initial = Riff([
            .. Chunk("fmt ", [1, 0, 1, 0, 64, 31, 0, 0, 128, 62, 0, 0, 2, 0, 16, 0]),
            .. Chunk("LIST", [.. "INFO"u8, .. comment]),
            .. samples,
        ]);
        var source = Path.Combine(work, "metadata-source");
        Directory.CreateDirectory(source);
        var path = Path.Combine(source, "Track.wav");
        File.WriteAllBytes(path, initial);
        using var catalog = new Catalog(Path.Combine(work, "metadata-catalog"));
        catalog.Import(source, Layout.Flat, MediaFiles.Scan(source, Layout.Flat));
        var media = catalog.Read().Media.Single();
        var edit = catalog.EditFileMetadata(media);
        Require(catalog.SaveFileMetadata(edit, "", "") is null, "unchanged fields skip write-back");
        var folder = catalog.SaveFileMetadata(edit, "标题 Ω", "艺人 🎵");
        Require(folder is not null && File.ReadAllBytes(Path.Combine(folder, "original.wav")).SequenceEqual(initial),
            "an exact original is archived");

        var saved = File.ReadAllBytes(path);
        Require(await Read(saved) == ("标题 Ω", "艺人 🎵"), "the independent INFO reader sees both saved fields");
        Require(saved.AsSpan().EndsWith(samples) && saved.AsSpan().IndexOf(comment) >= 0, "samples and other metadata are retained");
        try
        {
            catalog.SaveFileMetadata(edit, "stale", "");
            throw new InvalidOperationException("Stale metadata edit was accepted.");
        }
        catch (IOException) { Require(File.ReadAllBytes(path).SequenceEqual(saved), "a stale edit leaves the file intact"); }

        var version = catalog.ReadFileMetadataHistory(media).Single();
        var restore = catalog.PreviewFileMetadataRollback(media, version);
        catalog.RollbackFileMetadata(restore);
        Require(File.ReadAllBytes(path).SequenceEqual(initial), "clear through restore retains the complete fixture");
        Require(catalog.ReadFileMetadataHistory(media).Any(item => item.Restores == version.Id), "restore records a new history version");
    }

    private static async Task<(string? Title, string? Artist)> Read(byte[] bytes)
    {
        using var stream = new MemoryStream(bytes, writable: false);
        return await WaveInfo.ReadAsync(stream, CancellationToken.None);
    }

    private static byte[] Riff(byte[] chunks) => [.. "RIFF"u8, .. Size(chunks.Length + 4), .. "WAVE"u8, .. chunks];

    private static byte[] Chunk(string id, byte[] payload) =>
        [.. Encoding.ASCII.GetBytes(id), .. Size(payload.Length), .. payload, .. new byte[payload.Length & 1]];

    private static byte[] Size(int length)
    {
        var bytes = new byte[4];
        BinaryPrimitives.WriteInt32LittleEndian(bytes, length);
        return bytes;
    }

    private static void Require(bool condition, string description)
    {
        if (!condition)
            throw new InvalidOperationException("WAV INFO check failed: " + description);
    }
}
