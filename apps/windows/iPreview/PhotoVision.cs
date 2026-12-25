using System.Runtime.InteropServices;
using Windows.Graphics.Imaging;
using Windows.Media.FaceAnalysis;
using Windows.Storage.Streams;
using System.Runtime.InteropServices.WindowsRuntime;

namespace IPreview;

internal sealed class PhotoVision
{
    private FaceDetector? detector;
    internal static PhotoFields Read(Media media)
    {
        var path = MediaFiles.OpenPath(media);
        using var stream = File.OpenRead(path);
        if (Path.GetExtension(path).Equals(".png", StringComparison.OrdinalIgnoreCase) && stream.Length >= 8 &&
            PhotoJpeg.PngMetadata(stream) is { } png) return png;
        stream.Position = 0;
        if (stream.Length <= PhotoJpeg.Limit && stream.ReadByte() == 255 && stream.ReadByte() == 216)
        {
            stream.Position = 0;
            byte[] bytes = new byte[stream.Length];
            stream.ReadExactly(bytes);
            try { return new PhotoJpeg(bytes).Fields(); }
            catch (IOException) { stream.Position = 0; }
        }
        stream.Position = 0;
        try { return ReadProperties(stream).GetAwaiter().GetResult(); }
        catch (Exception e) when (e is COMException or ArgumentException or NotSupportedException)
        { throw new IOException("无法读取图片信息。", e); }
    }

    internal static async Task<PhotoFields> ReadProperties(Stream stream)
    {
        using var input = stream.AsRandomAccessStream();
        var decoder = await BitmapDecoder.CreateAsync(input);
        string ifd = decoder.DecoderInformation.CodecId == BitmapDecoder.JpegDecoderId ? "/app1/ifd/" : "/ifd/";
        string exif = ifd + "exif/";
        string gps = ifd + "gps/";
        var original = exif + "{ushort=36867}";
        var offset = exif + "{ushort=36881}";
        var props = await decoder.BitmapProperties.GetPropertiesAsync(
            ["System.Photo.DateTaken", "System.ItemUrl", original, offset,
             gps + "{ushort=1}", gps + "{ushort=2}", gps + "{ushort=3}", gps + "{ushort=4}"]);
        object? Field(string key) => props.TryGetValue(key, out var v) ? v.Value : null;
        double? Coordinate(int tag, string plus, string minus)
        {
            if (Field(gps + $"{{ushort={tag}}}") is not string sign || (sign != plus && sign != minus) ||
                Field(gps + $"{{ushort={tag + 1}}}") is not ulong[] { Length: 3 } d) return null;
            // WIC stores each EXIF rational in a UInt64 with the numerator in the low 32 bits.
            static double Ratio(ulong v) => (uint)v / (double)(v >> 32);
            return (sign == minus ? -1 : 1) * (Ratio(d[0]) + Ratio(d[1]) / 60 + Ratio(d[2]) / 3600);
        }
        var place = new PhotoPlace("", Coordinate(1, "N", "S"), Coordinate(3, "E", "W"));
        string time = PhotoFields.ExifTime(Field(original) as string, Field(offset) as string);
        if (time == "" && Field("System.Photo.DateTaken") is DateTimeOffset date)
            time = date.DateTime.ToString("yyyy-MM-dd HH:mm:ss", System.Globalization.CultureInfo.InvariantCulture);
        return new(time, place.Valid ? place : new(), [], Field("System.ItemUrl") is string url && PhotoFields.ValidSource(url) ? url : "");
    }

    public static bool SamePixels(byte[] before, byte[] after)
    {
        static async Task<byte[]> Decode(byte[] bytes)
        {
            using var stream = new MemoryStream(bytes);
            using var input = stream.AsRandomAccessStream();
            var image = await BitmapDecoder.CreateAsync(BitmapDecoder.JpegDecoderId, input);
            if (image.FrameCount != 1 || (long)image.PixelWidth * image.PixelHeight > 64_000_000)
                throw new IOException("无法校验多帧或超过 6400 万像素的图片。");
            var pixels = await image.GetPixelDataAsync();
            return System.Security.Cryptography.SHA256.HashData(pixels.DetachPixelData());
        }
        try { return Decode(before).GetAwaiter().GetResult().SequenceEqual(Decode(after).GetAwaiter().GetResult()); }
        catch (Exception e) when (e is COMException or ArgumentException or NotSupportedException or IOException)
        { return false; }
    }

    internal async Task<(string[] Tags, List<FaceSample> Faces)> Analyze(Media media, bool people = true)
    {
        using var stream = File.OpenRead(MediaFiles.OpenPath(media));
        using var input = stream.AsRandomAccessStream();
        var decoder = await BitmapDecoder.CreateAsync(input);
        double scale = Math.Min(1, 1024.0 / Math.Max(decoder.PixelWidth, decoder.PixelHeight));
        var transform = new BitmapTransform
        {
            ScaledWidth = Math.Max(1, (uint)(decoder.PixelWidth * scale)),
            ScaledHeight = Math.Max(1, (uint)(decoder.PixelHeight * scale))
        };
        using var bitmap = await decoder.GetSoftwareBitmapAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore,
            transform, ExifOrientationMode.RespectExifOrientation, ColorManagementMode.ColorManageToSRgb);
        int w = bitmap.PixelWidth, h = bitmap.PixelHeight;
        var buffer = new Windows.Storage.Streams.Buffer((uint)(w * h * 4));
        bitmap.CopyToBuffer(buffer);
        byte[] pixels = new byte[buffer.Length];
        using (var reader = DataReader.FromBuffer(buffer)) reader.ReadBytes(pixels);
        List<FaceSample> faces = [];
        if (FaceDetector.IsSupported)
        {
            detector ??= await FaceDetector.CreateAsync();
            // Slight head tilt can hide a second face in a group. Search rotated versions
            // only on the people page and merge overlapping detections in original coordinates.
            // A second, mirrored scale helps with faces close to an edge.
            var passes = new[] { (0.0, 1), (-0.24, 1), (0.24, 1), (-0.28, 2), (0.28, 2) };
            foreach (var (angle, step) in passes.Take(people ? passes.Length : 1))
            {
                double cos = Math.Cos(angle), sin = Math.Sin(angle);
                int pad = angle == 0 ? 0 : Math.Min(w, h) / 4;
                int pitch = (w + 2 * pad) / step, rows = (h + 2 * pad) / step;
                if (pitch < 32 || rows < 32) continue;
                (int X, int Y) Map(double x, double y)
                {
                    double dx = (x - pitch / 2) * step * (step == 1 ? 1 : -1), dy = (y - rows / 2) * step;
                    return ((int)Math.Round(dx * cos - dy * sin + w / 2), (int)Math.Round(dx * sin + dy * cos + h / 2));
                }
                byte[] gray = new byte[pitch * rows];
                for (int y = 0; y < rows; y++)
                    for (int x = 0; x < pitch; x++)
                    {
                        var (px, py) = Map(x, y);
                        int k = (Math.Clamp(py, 0, h - 1) * w + Math.Clamp(px, 0, w - 1)) * 4;
                        gray[y * pitch + x] = (byte)((pixels[k] + 2 * pixels[k + 1] + pixels[k + 2]) / 4);
                    }
                using var image = SoftwareBitmap.CreateCopyFromBuffer(gray.AsBuffer(), BitmapPixelFormat.Gray8, pitch, rows);
                foreach (var found in await detector.DetectFacesAsync(image))
                {
                    var b = found.FaceBox;
                    var (cx, cy) = Map(b.X + b.Width / 2, b.Y + b.Height / 2);
                    b.Width *= (uint)step;
                    b.Height *= (uint)step;
                    if (Math.Min(b.Width, b.Height) < 32 || b.Width > w || b.Height > h ||
                        cx < 0 || cx >= w || cy < 0 || cy >= h) continue;
                    if (faces.Any(f => Math.Abs((f.Box.X + f.Box.Width / 2) * w - cx) < b.Width * 0.55 &&
                                     Math.Abs((f.Box.Y + f.Box.Height / 2) * h - cy) < b.Height * 0.55)) continue;
                    b.X = (uint)Math.Clamp(cx - (int)b.Width / 2, 0, w - (int)b.Width);
                    b.Y = (uint)Math.Clamp(cy - (int)b.Height / 2, 0, h - (int)b.Height);
                    var box = new FaceBox((double)b.X / w, (double)b.Y / h, (double)b.Width / w, (double)b.Height / h);
                    faces.Add(new(box, Descriptor(pixels, w, h, b)));
                }
            }
        }
        var tags = VisualTags(pixels, w, h);
        if (faces.Count > 0) tags.Add(faces.Count > 1 ? "合照" : "人像");
        return ([.. tags], faces);
    }

    // Local appearance similarity only. Never identify a person using an external service.
    private static float[] Descriptor(byte[] pixels, int width, int height, BitmapBounds box)
    {
        const int side = 12;
        float[] samples = new float[side * side];
        for (int y = 0; y < side; y++)
            for (int x = 0; x < side; x++)
            {
                for (int i = 0; i < 4; i++)
                    for (int j = 0; j < 4; j++)
                    {
                        int px = Math.Clamp((int)(box.X + box.Width * (0.08 + 0.84 * (x + (i + 0.5) / 4) / side)), 0, width - 1);
                        int py = Math.Clamp((int)(box.Y + box.Height * (0.05 + 0.90 * (y + (j + 0.5) / 4) / side)), 0, height - 1);
                        int k = (py * width + px) * 4;
                        samples[y * side + x] += (pixels[k] + 2 * pixels[k + 1] + pixels[k + 2]) / 64f;
                    }
            }
        // Average left and right patches to reduce sensitivity to side lighting.
        for (int y = 0; y < side; y++)
            for (int x = 0; x < side / 2; x++)
            {
                int l = y * side + x, r = (y + 1) * side - 1 - x;
                samples[l] = samples[r] = (samples[l] + samples[r]) / 2;
            }
        float mean = samples.Average();
        float norm = MathF.Max(1, MathF.Sqrt(samples.Sum(x => (x - mean) * (x - mean))));
        return samples.Select(x => (x - mean) / norm).ToArray();
    }

    private static List<string> VisualTags(byte[] pixels, int width, int height)
    {
        List<string> tags = [width > height ? "横图" : width < height ? "竖图" : "方图"];
        double dark = 0, mono = 0, green = 0, sky = 0, flat = 0;
        int count = 0;
        for (int y = 0; y < height; y += 3)
            for (int x = 0; x < width; x += 3)
            {
                int k = (y * width + x) * 4;
                int b = pixels[k], g = pixels[k + 1], r = pixels[k + 2];
                count++;
                if (r + g + b < 150) dark++;
                if (Math.Abs(r - g) + Math.Abs(g - b) < 12) mono++;
                if (g > r * 1.2 && g > b * 1.2 && g > 65) green++;
                if (y < height / 2 && b > 155 && b > r * 1.25 && g > r && g > b * 0.65) sky++;
                if (x > 0 && pixels.AsSpan(k, 3).SequenceEqual(pixels.AsSpan(k - 4, 3))) flat++;
            }
        if (dark / count > 0.65) tags.Add("暗调");
        if (mono / count > 0.93) tags.Add("黑白");
        if (green / count > 0.2) tags.Add("绿植");
        if (sky / count > 0.16) tags.Add("蓝天");
        if (flat / count > 0.68) tags.Add("截图或图形");
        return tags;
    }
}
