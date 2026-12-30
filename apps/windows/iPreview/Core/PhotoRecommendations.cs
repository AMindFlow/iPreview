namespace IPreview;

internal sealed record HiddenRecommendation(string Key, string Name, string Dimension, long Count);

internal sealed record PhotoRecommendation(string Dimension, string Name, HashSet<long> Members, long? PersonId = null)
{
    internal string Id => PersonId is long id ? $"person-{id}" : Dimension + Name;
    internal string ResultKey => Id + ":" + string.Join(",", Members.Order());

    private static readonly HashSet<string> PeopleTags = new(StringComparer.OrdinalIgnoreCase)
        { "adult", "people", "person", "human", "portrait", "face", "人物", "人类", "人像", "合照" };

    internal static List<PhotoRecommendation> Groups(List<Photo> photos, HashSet<long> managed,
        List<PhotoPerson> people, Dictionary<long, string> scanned, PhotoDistricts? districts = null)
    {
        Dictionary<(string Dimension, string Name), HashSet<long>> groups = [];
        HashSet<long> recognized = [];
        void Include(string dimension, string name, long id)
        {
            if (name.Length == 0) return;
            if (!groups.TryGetValue((dimension, name), out var ids))
                groups[(dimension, name)] = ids = [];
            ids.Add(id);
        }
        foreach (var photo in photos)
        {
            long id = photo.Media.Id;
            if (managed.Contains(id) || photo.Cache == null || photo.Stamp == null || photo.Stamp != photo.Cache.Stamp) continue;
            if (scanned.GetValueOrDefault(id) == photo.Stamp) recognized.Add(id);
            var fields = photo.Fields;
            if (fields.Taken.Length >= 10) Include("日期", fields.Taken[..10], id);
            var place = fields.Location;
            var name = place.Name == "" ? districts?.NameAt(place) : place.Name;
            if (name != null) Include("地点", name, id);
            foreach (var tag in fields.Tags)
                if (!PeopleTags.Contains(tag) || photo.Correction.Added.Contains(tag)) Include("标签", tag, id);
        }
        List<PhotoRecommendation> result = [];
        foreach (var person in people)
        {
            var ids = person.Faces.Select(f => f.MediaId).Where(recognized.Contains).ToHashSet();
            if (ids.Count > 1)
                result.Add(new("人物", person.Name == "" ? $"人物 {person.Id}" : person.Name, ids, person.Id));
        }
        foreach (var dimension in new[] { "地点", "日期", "标签" })
            result.AddRange(groups.Where(g => g.Key.Dimension == dimension && g.Value.Count > 1)
                .OrderByDescending(g => g.Value.Count).ThenBy(g => g.Key.Name, StringComparer.Ordinal)
                .Select(g => new PhotoRecommendation(dimension, g.Key.Name, g.Value)));
        return result;
    }
}

internal sealed partial class Catalog
{
    internal List<HiddenRecommendation> HiddenRecommendations() => database.Query(
        "SELECT result_key,name,dimension,member_count FROM photo_hidden_recommendations ORDER BY rowid DESC",
        r => new HiddenRecommendation(r.Text(0), r.Text(1), r.Text(2), r.Number(3)));

    internal void HideRecommendation(PhotoRecommendation group) =>
        database.Execute("INSERT OR IGNORE INTO photo_hidden_recommendations VALUES(?,?,?,?)",
            group.ResultKey, group.Dimension, group.Name, group.Members.Count);

    internal void RestoreRecommendation(string key) =>
        database.Execute("DELETE FROM photo_hidden_recommendations WHERE result_key=?", key);
}
