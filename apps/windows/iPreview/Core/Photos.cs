using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace IPreview;

internal sealed record PhotoPlace(string Name = "", double? Latitude = null, double? Longitude = null)
{
    [JsonIgnore] public bool Empty => Name == "" && Latitude == null;
    [JsonIgnore]
    public bool Valid => Name != null && ((Latitude == null && Longitude == null) ||
        (Latitude is >= -90 and <= 90 && Longitude is >= -180 and <= 180));
    public override string ToString() => Empty ? "未知地点" : Latitude == null ? Name :
        FormattableString.Invariant($"{Name} {Latitude:F5}, {Longitude:F5}").Trim();

    public bool Nearby(PhotoPlace other)
    {
        if (Latitude is not double a || other.Latitude is not double b) return false;
        const double rad = Math.PI / 180;
        double d = Math.Pow(Math.Sin((a - b) * rad / 2), 2) + Math.Cos(a * rad) * Math.Cos(b * rad) *
            Math.Pow(Math.Sin((Longitude!.Value - other.Longitude!.Value) * rad / 2), 2);
        return d <= Math.Pow(Math.Sin(0.5 / 6371), 2);
    }
}

internal sealed record PhotoFields(string Taken, PhotoPlace Location, string[] Tags, string Source, PhotoPage? Page = null)
{
    public static readonly PhotoFields Blank = new("", new(), [], "");
    public override string ToString() => $"{(Taken.Length == 0 ? "未知日期" : Taken)}  ·  {Location}  ·  {string.Join("、", Tags)}\n{Source} {Page}".Trim();
    public static bool ValidTime(string text) => text == "" ||
        (text.Length is 10 or 19 or 26 && DateTimeOffset.TryParseExact(text,
        ["yyyy-MM-dd", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm:ss zzz"], CultureInfo.InvariantCulture,
        DateTimeStyles.AssumeUniversal, out _));

    internal static string ExifTime(string? original, string? offset)
    {
        if (!DateTime.TryParseExact(original, "yyyy:MM:dd HH:mm:ss", CultureInfo.InvariantCulture, DateTimeStyles.None, out var date))
            return "";
        var time = date.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture);
        return ValidTime(time + " " + offset) ? time + " " + offset : time;
    }
    public static bool ValidSource(string text) => Uri.TryCreate(text, UriKind.Absolute, out var url)
        && url.Scheme is "http" or "https" && url.UserInfo == "" && url.Host != "" && !text.Any(char.IsControl)
        && !text.Contains('\\') && url.IsWellFormedOriginalString();

    public bool Matches(string date, string place, string[] tags, PhotoPlace? near) =>
        (date == "未知日期" ? Taken == "" : Taken.StartsWith(date, StringComparison.Ordinal)) &&
        (place == "未知地点" ? Location.Empty : Location.Name.Contains(place, StringComparison.OrdinalIgnoreCase)) &&
        tags.All(Tags.Contains) && (near == null || near.Nearby(Location));
}

internal sealed class RecommendationFilter
{
    public int Total { get; private set; }
    public List<Photo> Results { get; } = [];
    public SortedSet<string> Dates { get; } = [];
    public SortedSet<string> Places { get; } = [];
    public SortedSet<string> Tags { get; } = [];

    public RecommendationFilter(IEnumerable<Photo> photos, HashSet<long> members, bool adding,
        string date, string place, HashSet<string> tags, PhotoPlace? nearby)
    {
        foreach (var photo in photos)
        {
            if (members.Contains(photo.Media.Id) == adding) continue;
            Total++;
            var fields = photo.Fields;
            if (!tags.IsSubsetOf(fields.Tags)) continue;
            var location = fields.Location;
            bool matchesDate = fields.Matches(date, "", [], null);
            bool matchesPlace = nearby != null ? nearby.Nearby(location) :
                place == "未知地点" ? location.Empty : place == "" || place == location.Name;
            if (matchesPlace)
            {
                if (fields.Taken.Length == 0) Dates.Add("未知日期");
                else
                {
                    Dates.Add(fields.Taken[..4]);
                    Dates.Add(fields.Taken[..7]);
                    Dates.Add(fields.Taken[..10]);
                }
            }
            if (matchesDate)
            {
                if (location.Empty) Places.Add("未知地点");
                else if (location.Name != "") Places.Add(location.Name);
            }
            if (!matchesPlace || !matchesDate) continue;
            Results.Add(photo);
            Tags.UnionWith(fields.Tags);
        }
    }
}

internal sealed record PhotoCorrection
{
    internal static readonly JsonSerializerOptions Json = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull
    };
    public string? Taken { get; init; }
    public PhotoPlace? Location { get; init; }
    public string[] Added { get; init; } = [];
    public string[] Removed { get; init; } = [];
    public bool ReplaceTags { get; init; }
    public string? Source { get; init; }
    public PhotoPage? Page { get; init; }

    internal static PhotoCorrection Parse(string json)
    {
        var c = JsonSerializer.Deserialize<PhotoCorrection>(json, Json);
        if (c == null || !PhotoFields.ValidTime(c.Taken ?? "") || c.Location?.Valid == false ||
            c.Added == null || c.Removed == null || c.Added.Concat(c.Removed).Any(string.IsNullOrWhiteSpace) ||
            (c.Source is { Length: > 0 } && !PhotoFields.ValidSource(c.Source)) ||
            (c.Page != null && (c.Page.Url != c.Source || string.IsNullOrEmpty(c.Source) ||
                c.Page.Title == null || c.Page.Author == null || c.Page.Caption == null || c.Page.Published == null)))
            throw new InvalidDataException("照片修正记录无效。");
        return c;
    }
    public PhotoFields Apply(PhotoFields original) => new(Taken ?? original.Taken, Location ?? original.Location,
        (ReplaceTags ? Added : original.Tags.Except(Removed).Union(Added)).Order(StringComparer.Ordinal).ToArray(),
        Source ?? original.Source, Page);
}

internal sealed record PhotoCache(string Stamp, PhotoFields Original, bool Analyzed);
internal sealed record Photo(Media Media, string? Stamp, PhotoCache? Cache, string? Saved)
{
    public PhotoFields Original => Cache?.Original ?? PhotoFields.Blank;
    public PhotoCorrection Correction => Saved == null ? new() : PhotoCorrection.Parse(Saved);
    public PhotoFields Fields => Correction.Apply(Original);
}

internal enum PhotoTime { Keep, FillDate, Set, Offset }
internal enum PhotoTags { Keep, Add, Remove, Replace }
internal sealed record PhotoEdit(PhotoTime Time = PhotoTime.Keep, string Value = "", PhotoPlace? Place = null,
    bool Fill = true, PhotoTags Tags = PhotoTags.Keep, string[]? Labels = null, string? Source = null,
    PhotoPage? Page = null, bool Reset = false)
{
    public PhotoChange Preview(Photo photo)
    {
        if (Reset) return new(photo, null);
        var fields = photo.Fields;
        var c = photo.Correction;
        if (Time == PhotoTime.FillDate)
        {
            if (Value.Length != 10 || !PhotoFields.ValidTime(Value)) throw new IOException("请填写有效日期 yyyy-MM-dd。");
            if (fields.Taken == "") c = c with { Taken = Value };
        }
        if (Time == PhotoTime.Set) c = c with { Taken = Value };
        if (Time == PhotoTime.Offset)
        {
            if (!int.TryParse(Value, out int minutes) || minutes is < -52596000 or > 52596000)
                throw new IOException("请输入 100 年以内的整数分钟数。");
            if (fields.Taken.Length >= 19)
            {
                const string format = "yyyy-MM-dd HH:mm:ss";
                var date = DateTime.ParseExact(fields.Taken[..19], format, CultureInfo.InvariantCulture);
                c = c with { Taken = date.AddMinutes(minutes).ToString(format, CultureInfo.InvariantCulture) + fields.Taken[19..] };
            }
        }
        if (Place != null && (!Fill || fields.Location.Empty)) c = c with { Location = Place };
        if (Source != null) c = c with { Source = Source, Page = Page ?? (Source == fields.Source ? fields.Page : null) };
        string[] labels = Labels ?? [];
        c = Tags switch
        {
            PhotoTags.Add => c with { Removed = c.Removed.Except(labels).ToArray(), Added = c.Added.Union(labels.Except(fields.Tags)).ToArray() },
            PhotoTags.Remove => c with
            {
                Added = c.Added.Except(labels).ToArray(),
                Removed = c.ReplaceTags ? [] : c.Removed.Union(labels.Intersect(photo.Original.Tags)).ToArray()
            },
            PhotoTags.Replace => c with { ReplaceTags = true, Added = labels.Distinct().ToArray(), Removed = [] },
            _ => c
        };
        string? saved = JsonSerializer.Serialize(c, PhotoCorrection.Json);
        var after = PhotoCorrection.Parse(saved).Apply(photo.Original);
        if (!c.ReplaceTags && (after with { Tags = fields.Tags }) == fields && after.Tags.SequenceEqual(fields.Tags))
            saved = photo.Saved;
        return new(photo, saved);
    }
}

internal sealed record PhotoChange(Photo Before, string? Next)
{
    public Photo After => Before with { Saved = Next };
    public long Id => Before.Media.Id;
}
