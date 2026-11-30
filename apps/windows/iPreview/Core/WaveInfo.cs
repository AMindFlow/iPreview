using System.Buffers.Binary;
using System.Text;

namespace IPreview;

internal static class WaveInfo
{
    private const int MaxTextSize = 64 * 1024;
    private static readonly Encoding Utf8 = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false, throwOnInvalidBytes: true);

    public static async Task<(string? Title, string? Artist)> ReadAsync(Stream input, CancellationToken token)
    {
        var header = new byte[12];
        if (await input.ReadAtLeastAsync(header, header.Length, false, token) != header.Length ||
            !header.AsSpan(0, 4).SequenceEqual("RIFF"u8) || !header.AsSpan(8, 4).SequenceEqual("WAVE"u8))
            return default;

        var riffEnd = 8L + BinaryPrimitives.ReadUInt32LittleEndian(header.AsSpan(4));
        if (riffEnd < input.Position || riffEnd > input.Length)
            return default;

        string? title = null;
        string? artist = null;
        while (riffEnd - input.Position >= 8)
        {
            if (await ReadChunkAsync(input, header, riffEnd, token) is not { } chunk)
                break;
            if (header.AsSpan(0, 4).SequenceEqual("LIST"u8) && chunk.Size >= 4 &&
                await input.ReadAtLeastAsync(header.AsMemory(0, 4), 4, false, token) == 4 &&
                header.AsSpan(0, 4).SequenceEqual("INFO"u8))
            {
                var fields = await ReadInfoAsync(input, chunk.End, token);
                title ??= fields.Title;
                artist ??= fields.Artist;
                if (title is not null && artist is not null)
                    break;
            }
            input.Position = chunk.Next;
        }
        return (title, artist);
    }

    private static async Task<(string? Title, string? Artist)> ReadInfoAsync(Stream input, long listEnd, CancellationToken token)
    {
        var header = new byte[8];
        string? title = null;
        string? artist = null;
        while (listEnd - input.Position >= header.Length)
        {
            if (await ReadChunkAsync(input, header, listEnd, token) is not { } chunk)
                return default;
            if (chunk.Size is > 0 and <= MaxTextSize)
            {
                if (title is null && header.AsSpan(0, 4).SequenceEqual("INAM"u8))
                    title = await ReadTextAsync(input, (int)chunk.Size, token);
                if (artist is null && header.AsSpan(0, 4).SequenceEqual("IART"u8))
                    artist = await ReadTextAsync(input, (int)chunk.Size, token);
            }
            input.Position = chunk.Next;
        }
        return input.Position == listEnd ? (title, artist) : default;
    }

    private static async ValueTask<(uint Size, long End, long Next)?> ReadChunkAsync(
        Stream input, byte[] header, long enclosingEnd, CancellationToken token)
    {
        if (await input.ReadAtLeastAsync(header.AsMemory(0, 8), 8, false, token) != 8)
            return null;
        var size = BinaryPrimitives.ReadUInt32LittleEndian(header.AsSpan(4));
        var end = input.Position + size;
        var next = end + (size & 1);
        return next <= enclosingEnd ? (size, end, next) : null;
    }

    private static async Task<string?> ReadTextAsync(Stream input, int size, CancellationToken token)
    {
        var bytes = new byte[size];
        if (await input.ReadAtLeastAsync(bytes, size, false, token) != size)
            return null;
        var length = Array.IndexOf(bytes, (byte)0);
        if (length <= 0)
            return null;
        string text;
        try
        {
            text = Utf8.GetString(bytes, 0, length);
        }
        catch (DecoderFallbackException)
        {
            text = Encoding.Latin1.GetString(bytes, 0, length);
        }
        text = text.TrimStart('\uFEFF').Trim();
        return text.Length == 0 ? null : text;
    }
}
