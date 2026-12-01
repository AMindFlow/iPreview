using System.Buffers.Binary;
using System.Text;

namespace IPreview;

internal sealed class Mp3Tags
{
    private const int MaximumTagSize = 32 * 1024 * 1024;
    private const int HeaderSize = 10;
    private const string TitleId = "TIT2";
    private const string ArtistId = "TPE1";
    private const string Unsupported = "无法编辑此 MP3 的标签布局或音频格式。";
    private static readonly Encoding Utf8 = new UTF8Encoding(false, true);
    private static readonly Encoding Utf16Le = new UnicodeEncoding(false, false, true);
    private static readonly Encoding Utf16Be = new UnicodeEncoding(true, false, true);
    private static readonly int[] Mpeg1Bitrates = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320];
    private static readonly int[] Mpeg2Bitrates = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160];
    private static readonly int[] SampleRates = [44100, 48000, 32000];

    private sealed record Frame(string Id, ReadOnlyMemory<byte> Bytes);

    private readonly byte version;
    private readonly List<Frame> frames;
    public long PayloadOffset { get; }
    public string Title { get; }
    public string Artist { get; }

    public Mp3Tags(Stream input)
    {
        input.Position = 0;
        Span<byte> header = stackalloc byte[HeaderSize];
        if (input.ReadAtLeast(header, HeaderSize, false) != HeaderSize)
            throw new IOException(Unsupported);
        if (header[..3].SequenceEqual("ID3"u8))
        {
            version = header[3];
            var size = ReadSize(header[6..10], synchsafe: true);
            if (version is not (3 or 4) || header[4] != 0 || header[5] != 0 ||
                size < 0 || size > MaximumTagSize || size > input.Length - input.Position)
                throw new IOException(Unsupported);
            var body = new byte[size];
            input.ReadExactly(body);
            frames = ReadFrames(body);
            PayloadOffset = HeaderSize + size;
        }
        else
        {
            version = 3;
            frames = [];
        }
        Title = ReadField(TitleId);
        Artist = ReadField(ArtistId);
        RequireAudio(input, PayloadOffset);
    }

    public byte[]? Replacement(string title, string artist)
    {
        var edits = new[] { (Id: TitleId, Old: Title, New: title), (Id: ArtistId, Old: Artist, New: artist) }
            .Where(field => !string.Equals(field.Old, field.New, StringComparison.Ordinal)).ToArray();
        if (edits.Length == 0)
            return null;
        using var body = new MemoryStream();
        foreach (var frame in frames.Where(frame => edits.All(edit => edit.Id != frame.Id)))
            body.Write(frame.Bytes.Span);
        foreach (var edit in edits.Where(edit => edit.New.Length > 0))
        {
            if (edit.New.Contains('\0'))
                throw new IOException("请输入有效的标题和艺人。");
            var encoding = version == 3 ? Utf16Le : Utf8;
            var marker = version == 3 ? new byte[] { 1, 0xff, 0xfe } : [3];
            var bytes = encoding.GetBytes(edit.New);
            if (bytes.Length > MaximumTagSize)
                throw new IOException("标题或艺人过长。");
            body.Write(Encoding.ASCII.GetBytes(edit.Id));
            body.Write(WriteSize(marker.Length + bytes.Length, synchsafe: version == 4));
            body.Write([0, 0]);
            body.Write(marker);
            body.Write(bytes);
        }
        if (body.Length > MaximumTagSize)
            throw new IOException("写入后的 MP3 标签过大。");
        if (body.Length == 0)
            return [];
        using var tag = new MemoryStream();
        tag.Write([0x49, 0x44, 0x33, version, 0, 0]);
        tag.Write(WriteSize((int)body.Length, synchsafe: true));
        body.Position = 0;
        body.CopyTo(tag);
        return tag.ToArray();
    }

    private List<Frame> ReadFrames(byte[] body)
    {
        var parsed = new List<Frame>();
        for (var offset = 0; offset < body.Length;)
        {
            var remaining = body.AsSpan(offset);
            if (remaining[0] == 0)
            {
                if (remaining.ContainsAnyExcept((byte)0))
                    throw new IOException(Unsupported);
                break;
            }
            if (remaining.Length < HeaderSize || remaining[8] != 0 || remaining[9] != 0)
                throw new IOException(Unsupported);
            foreach (var value in remaining[..4])
                if (value is not (>= (byte)'A' and <= (byte)'Z' or >= (byte)'0' and <= (byte)'9'))
                    throw new IOException(Unsupported);
            var length = ReadSize(remaining[4..8], synchsafe: version == 4);
            if (length <= 0 || length > remaining.Length - HeaderSize)
                throw new IOException(Unsupported);
            var id = Encoding.ASCII.GetString(remaining[..4]);
            // These frames can refer to byte offsets that shift when a tag is rewritten.
            if (id is "CHAP" or "ASPI" or "SEEK")
                throw new IOException(Unsupported);
            parsed.Add(new(id, body.AsMemory(offset, HeaderSize + length)));
            offset += HeaderSize + length;
        }
        return parsed;
    }

    private string ReadField(string id)
    {
        var matching = frames.FindAll(frame => frame.Id == id);
        if (matching.Count == 0)
            return "";
        if (matching.Count != 1)
            throw new IOException(Unsupported);
        var data = matching[0].Bytes.Span[HeaderSize..];
        var encoding = data[0] switch
        {
            0 => Encoding.Latin1,
            1 when data[1..].StartsWith(new byte[] { 0xff, 0xfe }) => Utf16Le,
            1 when data[1..].StartsWith(new byte[] { 0xfe, 0xff }) => Utf16Be,
            2 when version == 4 => Utf16Be,
            3 when version == 4 => Utf8,
            _ => throw new IOException(Unsupported),
        };
        try
        {
            var value = encoding.GetString(data[(data[0] == 1 ? 3 : 1)..]).Trim('\0');
            return value.Contains('\0') ? throw new IOException(Unsupported) : value;
        }
        catch (DecoderFallbackException error)
        {
            throw new IOException(Unsupported, error);
        }
    }

    private static int ReadSize(ReadOnlySpan<byte> bytes, bool synchsafe)
    {
        if (!synchsafe)
            return BinaryPrimitives.ReadInt32BigEndian(bytes);
        var value = 0;
        foreach (var part in bytes)
        {
            if (part > 0x7f)
                return -1;
            value = (value << 7) | part;
        }
        return value;
    }

    private static byte[] WriteSize(int size, bool synchsafe)
    {
        var bits = synchsafe ? 7 : 8;
        var mask = (1 << bits) - 1;
        return [ (byte)((size >> (3 * bits)) & mask), (byte)((size >> (2 * bits)) & mask),
            (byte)((size >> bits) & mask), (byte)(size & mask) ];
    }

    private static void RequireAudio(Stream input, long offset)
    {
        input.Position = offset;
        Span<byte> first = stackalloc byte[4];
        if (input.ReadAtLeast(first, 4, false) != 4 || FrameLength(first) is not { } length)
            throw new IOException(Unsupported);
        input.Position = offset + length;
        Span<byte> second = stackalloc byte[4];
        if (input.ReadAtLeast(second, 4, false) != 4 || FrameLength(second) is null ||
            (first[1] & 0x1e) != (second[1] & 0x1e) || (first[2] & 0x0c) != (second[2] & 0x0c))
            throw new IOException(Unsupported);
    }

    private static int? FrameLength(ReadOnlySpan<byte> header)
    {
        if (header[0] != 0xff || (header[1] & 0xe6) != 0xe2)
            return null;
        var version = (header[1] >> 3) & 3;
        var bitrate = header[2] >> 4;
        var sampleRate = (header[2] >> 2) & 3;
        if (version == 1 || bitrate is < 1 or > 14 || sampleRate == 3)
            return null;
        var rate = SampleRates[sampleRate] >> (version == 3 ? 0 : version == 2 ? 1 : 2);
        var samples = version == 3 ? 144_000 * Mpeg1Bitrates[bitrate] : 72_000 * Mpeg2Bitrates[bitrate];
        return samples / rate + ((header[2] >> 1) & 1);
    }
}
