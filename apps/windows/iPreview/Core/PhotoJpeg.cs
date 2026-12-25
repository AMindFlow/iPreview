using System.Buffers.Binary;
using System.Globalization;
using System.Net;
using System.Text;
using System.Text.RegularExpressions;

namespace IPreview;

// Preserve the original TIFF payload and offsets, including opaque MakerNotes and thumbnails.
// Only redirect the root to new directories. JPEG image data never passes through an encoder.
internal sealed class PhotoJpeg
{
    internal const int Limit = 64 * 1024 * 1024;
    private readonly byte[] file;
    private int start, end;
    private readonly List<byte> tiff;
    private readonly int originalSize;
    private readonly bool little;
    private readonly SortedDictionary<int, byte[]> root;
    private readonly int next;
    private string source = "";
    private bool unsafeLayout;
    private static IOException Unsupported() => new("无法安全验证此 JPEG 的布局，原件保持不变。");

    public PhotoJpeg(byte[] file) : this(file, false) { }

    private PhotoJpeg(byte[] file, bool standalone)
    {
        this.file = file;
        tiff = standalone ? [.. file] : ReadJpeg();
        originalSize = tiff.Count;
        if (originalSize < 8 || tiff[0] != tiff[1] || tiff[0] is not (73 or 77)) throw Unsupported();
        little = tiff[0] == 73;
        if (Read(2, 2) != 42) throw Unsupported();
        (root, next) = DirectoryAt(Read(4));
    }

    internal static PhotoFields? PngMetadata(Stream stream)
    {
        Span<byte> header = stackalloc byte[8];
        stream.ReadExactly(header);
        if (!header.SequenceEqual(new byte[] { 137, 80, 78, 71, 13, 10, 26, 10 })) return null;
        while (stream.Position + 12 <= stream.Length)
        {
            stream.ReadExactly(header);
            var length = BinaryPrimitives.ReadUInt32BigEndian(header);
            if (stream.Position + length + 4 > stream.Length) break;
            if (header[4..].SequenceEqual("eXIf"u8) && length <= 65535)
            {
                byte[] data = new byte[length];
                stream.ReadExactly(data);
                return new PhotoJpeg(data, true).Fields();
            }
            stream.Position += length + 4;
        }
        return null;
    }

    private List<byte> ReadJpeg()
    {
        if (file.Length < 6 || file[0] != 255 || file[1] != 216) throw Unsupported();
        int p = 2;
        start = end = p;
        while (p + 4 <= file.Length && file[p] == 255 && file[p + 1] != 218)
        {
            byte marker = file[p + 1];
            int stop = p + 2 + BinaryPrimitives.ReadUInt16BigEndian(file.AsSpan(p + 2));
            if (stop < p + 4 || stop > file.Length) throw Unsupported();
            var segment = file.AsSpan(p + 4, stop - p - 4);
            if (marker == 224 && start == end) start = end = stop;
            if (marker == 225 && segment.StartsWith("Exif\0\0"u8))
            {
                if (start != end) throw Unsupported();
                start = p;
                end = stop;
            }
            if (marker == 226 && segment.StartsWith("MPF\0"u8)) unsafeLayout = true;
            if (marker == 225 && (segment.IndexOf("MotionPhoto"u8) >= 0 || segment.IndexOf("MicroVideo"u8) >= 0))
                unsafeLayout = true;
            if (marker == 225 && segment.StartsWith("http://ns.adobe.com/xap/"u8))
            {
                var match = Regex.Match(Encoding.UTF8.GetString(segment),
                    """(?:dc|photoshop):[Ss]ource(?:=['"]|>)(?:<[^>]*>)*([^'"<]+)""", RegexOptions.NonBacktracking);
                string link = WebUtility.HtmlDecode(match.Groups[1].Value);
                if (PhotoFields.ValidSource(link)) source = link;
            }
            if (marker == 237 && segment.StartsWith("Photoshop 3.0\0"u8))
            {
                int index = segment.IndexOf(new byte[] { 28, 2, 115 });
                if (index >= 0 && index + 5 <= segment.Length)
                {
                    int length = BinaryPrimitives.ReadUInt16BigEndian(segment[(index + 3)..]);
                    if (index + 5 + length <= segment.Length)
                    {
                        var link = Encoding.UTF8.GetString(segment.Slice(index + 5, length));
                        if (PhotoFields.ValidSource(link)) source = link;
                    }
                }
            }
            p = stop;
        }
        if (p + 4 > file.Length || file[p] != 255 || file[p + 1] != 218) throw Unsupported();
        return start == end ? [77, 77, 0, 42, 0, 0, 0, 8, 0, 0, 0, 0, 0, 0] : [.. file[(start + 10)..end]];
    }

    private int Read(int offset, int size = 4)
    {
        if (offset < 0 || offset > originalSize - size) throw Unsupported();
        return Number(tiff.GetRange(offset, size).ToArray());
    }

    private int Number(ReadOnlySpan<byte> data)
    {
        uint value = 0;
        for (int i = 0; i < data.Length; i++) value = value * 256 + data[little ? data.Length - i - 1 : i];
        return value > int.MaxValue ? throw Unsupported() : (int)value;
    }

    private byte[] Encode(int value, int size = 4)
    {
        byte[] bytes = new byte[size];
        for (int i = 0; i < size; i++) bytes[little ? i : size - i - 1] = (byte)(value >> (8 * i));
        return bytes;
    }

    private (SortedDictionary<int, byte[]>, int) DirectoryAt(int offset)
    {
        if (offset < 8) throw Unsupported();
        int count = Read(offset, 2);
        int tail = offset + 2 + count * 12;
        if (tail + 4 > originalSize) throw Unsupported();
        SortedDictionary<int, byte[]> tags = [];
        for (int i = offset + 2; i < tail; i += 12)
            if (!tags.TryAdd(Read(i, 2), tiff.GetRange(i + 2, 10).ToArray())) throw Unsupported();
        return (tags, Read(tail));
    }

    private SortedDictionary<int, byte[]> Child(int tag)
    {
        if (!root.TryGetValue(tag, out var pointer)) return [];
        if (Number(pointer.AsSpan(0, 2)) != 4 || Number(pointer.AsSpan(2, 4)) != 1) throw Unsupported();
        var (result, tail) = DirectoryAt(Number(pointer.AsSpan(6)));
        return tail == 0 ? result : throw Unsupported();
    }

    private string Text(SortedDictionary<int, byte[]> tags, int tag)
    {
        if (!tags.TryGetValue(tag, out var data) || Number(data.AsSpan(0, 2)) != 2) return "";
        int count = Number(data.AsSpan(2, 4));
        if (count <= 4) return Encoding.ASCII.GetString(data, 6, count).TrimEnd('\0');
        int pos = Number(data.AsSpan(6));
        if (pos > originalSize - count) throw Unsupported();
        return Encoding.ASCII.GetString(tiff.GetRange(pos, count).ToArray()).TrimEnd('\0');
    }

    public PhotoFields Fields()
    {
        var exif = Child(0x8769);
        string time = Text(exif, 0x9003), zone = Text(exif, 0x9011);
        if (DateTime.TryParseExact(time, "yyyy:MM:dd HH:mm:ss", CultureInfo.InvariantCulture, DateTimeStyles.None, out var date))
        {
            time = date.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture);
            if (PhotoFields.ValidTime(time + " " + zone)) time += " " + zone;
        }
        else time = "";
        var gps = Child(0x8825);
        double? Coordinate(int tag, string positive, string negative)
        {
            var direction = Text(gps, tag);
            if ((direction != positive && direction != negative) || !gps.TryGetValue(tag + 1, out var data) ||
                Number(data.AsSpan(0, 2)) != 5 || Number(data.AsSpan(2, 4)) != 3) return null;
            int pos = Number(data.AsSpan(6));
            if (pos > originalSize - 24) throw Unsupported();
            double value = 0;
            for (int i = 0; i < 3; i++)
                value += (double)Read(pos + 8 * i) / Read(pos + 8 * i + 4) / Math.Pow(60, i);
            return direction == negative ? -value : value;
        }
        var point = new PhotoPlace("", Coordinate(1, "N", "S"), Coordinate(3, "E", "W"));
        return new(time, point.Valid ? point : new(), [], source);
    }

    private int Append(byte[] bytes)
    {
        if (tiff.Count % 2 != 0) tiff.Add(0);
        int pos = tiff.Count;
        tiff.AddRange(bytes);
        return pos;
    }

    private byte[] Entry(int type, int count, byte[] bytes) =>
        [.. Encode(type, 2), .. Encode(count), .. (bytes.Length > 4 ? Encode(Append(bytes)) : bytes.Concat(new byte[4 - bytes.Length]))];

    private int Store(SortedDictionary<int, byte[]> tags, int tail = 0)
    {
        List<byte> list = [.. Encode(tags.Count, 2)];
        foreach (var (tag, bytes) in tags)
        {
            list.AddRange(Encode(tag, 2));
            list.AddRange(bytes);
        }
        return Append([.. list, .. Encode(tail)]);
    }

    internal byte[] Update(string? taken, PhotoPlace? location)
    {
        if (unsafeLayout || file.Length > Limit || file[^2] != 255 || file[^1] != 217 ||
            (taken == null && location == null)) throw Unsupported();
        if (taken != null)
        {
            if (taken.Length < 19 || !PhotoFields.ValidTime(taken)) throw Unsupported();
            var exif = Child(0x8769);
            exif[0x9003] = Entry(2, 20, Encoding.ASCII.GetBytes(taken[..10].Replace('-', ':') + taken[10..19] + "\0"));
            if (taken.Length == 26) exif[0x9011] = Entry(2, 7, Encoding.ASCII.GetBytes(taken[20..] + "\0"));
            else exif.Remove(0x9011);
            root[0x8769] = Entry(4, 1, Encode(Store(exif)));
        }
        if (location != null)
        {
            if (!location.Valid || location.Latitude == null) throw Unsupported();
            var gps = Child(0x8825);
            void Set(int tag, double value, char positive, char negative)
            {
                long n = (long)Math.Round(Math.Abs(value) * 3600000000);
                gps[tag] = Entry(2, 2, [(byte)(value < 0 ? negative : positive), 0]);
                gps[tag + 1] = Entry(5, 3, [..Encode((int)(n/3600000000)), ..Encode(1),
                    ..Encode((int)(n/60000000%60)), ..Encode(1), ..Encode((int)(n%60000000)), ..Encode(1000000)]);
            }
            Set(1, location.Latitude.Value, 'N', 'S');
            Set(3, location.Longitude!.Value, 'E', 'W');
            root[0x8825] = Entry(4, 1, Encode(Store(gps)));
        }
        var pointer = Encode(Store(root, next));
        for (int i = 0; i < 4; i++) tiff[4 + i] = pointer[i];
        int length = tiff.Count + 8;
        if (length > 65535 || file.Length - (end - start) + length + 2 > Limit) throw Unsupported();
        byte[] result = [.. file[..start], 255, 225, (byte)(length >> 8), (byte)length, .. "Exif\0\0"u8, .. tiff, .. file[end..]];
        var check = new PhotoJpeg(result).Fields();
        if ((taken != null && taken != check.Taken) || (location != null &&
            (check.Location.Latitude == null || Math.Abs(check.Location.Latitude.Value - location.Latitude!.Value) > 1e-6 ||
            Math.Abs(check.Location.Longitude!.Value - location.Longitude!.Value) > 1e-6))) throw Unsupported();
        return result;
    }
}
