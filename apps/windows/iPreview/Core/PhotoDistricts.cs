using System.Text.Json;

namespace IPreview;

internal sealed class PhotoDistricts
{
    private record Polygon(string Name, (double X, double Y)[][] Rings, double West, double East, double South, double North)
    {
        public bool Contains(double x, double y)
        {
            if (x < West || x > East || y < South || y > North) return false;
            for (int index = 0; index < Rings.Length; index++)
            {
                var ring = Rings[index];
                bool inside = false;
                for (int i = 1; i < ring.Length; i++)
                {
                    var a = ring[i - 1];
                    var b = ring[i];
                    if ((a.Y > y) != (b.Y > y) && x < (b.X - a.X) * (y - a.Y) / (b.Y - a.Y) + a.X)
                        inside = !inside;
                }
                // The first ring is the exterior, any further ring is a hole.
                if (inside != (index == 0)) return false;
            }
            return true;
        }
    }

    private readonly Dictionary<int, List<Polygon>> bands = [];
    private static InvalidDataException Invalid() => new("请选择 WGS84 区县 GeoJSON，每个区域需要名称及闭合的多边形。");

    internal PhotoDistricts(byte[] data)
    {
        try
        {
            using var doc = JsonDocument.Parse(data);
            var root = doc.RootElement;
            var features = root.GetProperty("features");
            if (root.GetProperty("type").GetString() != "FeatureCollection" || features.GetArrayLength() == 0) throw Invalid();
            var entries = features.EnumerateArray().Select(f =>
            {
                var props = f.GetProperty("properties");
                var name = (props.TryGetProperty("name", out var n) ? n.GetString() : null)
                    ?? props.GetProperty("shapeName").GetString();
                if (f.GetProperty("type").GetString() != "Feature" || string.IsNullOrWhiteSpace(name)
                    || name.Length > 200 || name.Contains('\0')) throw Invalid();
                return (Name: name.Trim(), Geometry: f.GetProperty("geometry"));
            }).ToList();
            var counts = entries.CountBy(f => f.Name).ToDictionary();
            for (int i = 0; i < entries.Count; i++)
            {
                var (name, geometry) = entries[i];
                if (counts[name] > 1) name += $" · #{i + 1}";
                var coords = geometry.GetProperty("coordinates");
                switch (geometry.GetProperty("type").GetString())
                {
                    case "Polygon": Add(name, coords); break;
                    case "MultiPolygon" when coords.GetArrayLength() > 0:
                        foreach (var polygon in coords.EnumerateArray()) Add(name, polygon);
                        break;
                    default: throw Invalid();
                }
            }
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException or KeyNotFoundException or FormatException)
        {
            throw Invalid();
        }
    }

    private void Add(string name, JsonElement coords)
    {
        var rings = coords.EnumerateArray().Select(r => r.EnumerateArray().Select(point =>
        {
            if (point.GetArrayLength() < 2) throw Invalid();
            var x = point[0].GetDouble();
            var y = point[1].GetDouble();
            if (x is < -180 or > 180 || y is < -90 or > 90) throw Invalid();
            return (X: x, Y: y);
        }).ToArray()).ToArray();
        if (rings.Length == 0 || rings.Any(r => r.Length < 4 || r[0] != r[^1])) throw Invalid();
        var outer = rings[0];
        var polygon = new Polygon(name, rings, outer.Min(p => p.X), outer.Max(p => p.X), outer.Min(p => p.Y), outer.Max(p => p.Y));
        for (int b = (int)Math.Floor(polygon.South); b <= Math.Floor(polygon.North); b++)
        {
            if (!bands.TryGetValue(b, out var list)) bands[b] = list = [];
            list.Add(polygon);
        }
    }

    internal string? NameAt(PhotoPlace place) =>
        place is { Longitude: double x, Latitude: double y } && bands.TryGetValue((int)Math.Floor(y), out var list)
            ? list.FirstOrDefault(p => p.Contains(x, y))?.Name : null;
}

internal enum DistrictStatus { Absent, Disabled, Enabled }

internal sealed partial class Catalog
{
    private PhotoDistricts? districtIndex;
    private readonly object districtLock = new();
    private const string DistrictFileName = "iPreview.Districts.data";
    private const string DisabledDistrictFileName = DistrictFileName + ".disabled";
    private string DistrictFile(bool enabled) => Path.Combine(dataDirectory, enabled ? DistrictFileName : DisabledDistrictFileName);
    internal DistrictStatus DistrictState => File.Exists(DistrictFile(true)) ? DistrictStatus.Enabled :
        File.Exists(DistrictFile(false)) ? DistrictStatus.Disabled : DistrictStatus.Absent;

    private static byte[] DistrictData(string path)
    {
        if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0) throw new InvalidDataException("请选择本地边界文件。");
        using var stream = File.OpenRead(path);
        if (stream.Length is 0 or > 64 * 1024 * 1024) throw new InvalidDataException("请选择不超过 64 MB 的非空边界文件。");
        var data = new byte[stream.Length];
        stream.ReadExactly(data);
        return data;
    }

    internal void InstallDistricts(string path)
    {
        lock (districtLock)
        {
            if (DistrictState != DistrictStatus.Absent) throw new InvalidOperationException("请先卸载已安装的边界。");
            var bytes = DistrictData(path);
            _ = new PhotoDistricts(bytes);
            using var file = File.Open(DistrictFile(false), FileMode.CreateNew, FileAccess.Write);
            file.Write(bytes);
        }
    }

    internal void EnableDistricts(bool enabled)
    {
        lock (districtLock)
        {
            var index = enabled ? new PhotoDistricts(DistrictData(DistrictFile(false))) : null;
            File.Move(DistrictFile(!enabled), DistrictFile(enabled));
            districtIndex = index;
        }
    }

    internal void UninstallDistricts()
    {
        lock (districtLock)
        {
            File.Delete(DistrictFile(DistrictState == DistrictStatus.Enabled));
            districtIndex = null;
        }
    }

    private PhotoDistricts? ActiveDistricts()
    {
        lock (districtLock)
        {
            if (DistrictState != DistrictStatus.Enabled) return null;
            return districtIndex ??= new PhotoDistricts(DistrictData(DistrictFile(true)));
        }
    }
}
