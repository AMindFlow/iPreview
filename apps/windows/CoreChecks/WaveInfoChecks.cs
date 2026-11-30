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
