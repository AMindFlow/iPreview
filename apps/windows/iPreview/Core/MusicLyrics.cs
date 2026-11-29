using System.Globalization;

namespace IPreview;

internal readonly record struct MusicLyricLine(string Text, double? Seconds);

internal static class MusicLyrics
{
    public static MusicLyricLine[] ParseTimed(string text)
    {
        var lines = new List<MusicLyricLine>();
        var offset = 0d;
        using var reader = new StringReader(text);
        while (reader.ReadLine() is { } raw)
        {
            var line = raw.AsSpan().Trim();
            var times = new List<double>();
            while (line.StartsWith("[", StringComparison.Ordinal) && line.IndexOf(']') is > 0 and var close)
            {
                var tag = line[1..close];
                line = line[(close + 1)..];
                if (tag.StartsWith("offset:", StringComparison.OrdinalIgnoreCase) &&
                    int.TryParse(tag[7..], NumberStyles.Integer, CultureInfo.InvariantCulture, out var milliseconds))
                {
                    offset = milliseconds / 1000d;
                }
                else if (Timestamp(tag) is double time)
                {
                    times.Add(time);
                }
            }

            var words = line.Trim().ToString();
            foreach (var time in times)
                lines.Add(new(words, time));
        }
        return lines.Select(line => line with { Seconds = Math.Max(0, line.Seconds!.Value + offset) })
            .OrderBy(line => line.Seconds).ToArray();
    }

    public static MusicLyricLine[] ParsePlain(string text) => text.ReplaceLineEndings("\n").Split('\n')
        .Select(line => line.Trim()).Where(line => line.Length != 0).Select(line => new MusicLyricLine(line, null)).ToArray();

    public static int ActiveLine(IReadOnlyList<MusicLyricLine> lines, double position)
    {
        var first = 0;
        var end = lines.Count;
        while (first < end)
        {
            var middle = first + (end - first) / 2;
            if (lines[middle].Seconds <= position)
                first = middle + 1;
            else
                end = middle;
        }
        return first - 1;
    }

    private static double? Timestamp(ReadOnlySpan<char> text)
    {
        var colon = text.IndexOf(':');
        if (colon <= 0 || !int.TryParse(text[..colon], NumberStyles.None, CultureInfo.InvariantCulture, out var minutes) ||
            !double.TryParse(text[(colon + 1)..], NumberStyles.AllowDecimalPoint, CultureInfo.InvariantCulture, out var seconds) ||
            !double.IsFinite(seconds) || seconds < 0 || seconds >= 60)
            return null;
        return minutes * 60d + seconds;
    }
}
