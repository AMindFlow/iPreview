using System.Text.Json;

namespace IPreview;

internal sealed record FaceBox(double X, double Y, double Width, double Height);
internal sealed record FaceSample(FaceBox Box, float[] Feature);
internal sealed record PersonFace(long Id, long MediaId, FaceBox Box);
internal sealed record PhotoPerson(long Id, string Name, List<PersonFace> Faces)
{
    public override string ToString() => $"{(Name.Length > 0 ? Name : "未命名")}  #{Id}  ·  {Faces.Count} 张";
}

internal sealed partial class Catalog
{
    internal List<PhotoPerson> People() => database.Query("""
        SELECT p.id,p.name,f.id,f.media_id,f.bounds FROM photo_people p JOIN photo_faces f ON f.person_id=p.id
        ORDER BY p.id,f.id
        """, r => (Id: r.Number(0), Name: r.Text(1), Face: new PersonFace(r.Number(2), r.Number(3),
            JsonSerializer.Deserialize<FaceBox>(r.Text(4))!)))
        .GroupBy(r => r.Id).Select(g => new PhotoPerson(g.Key, g.First().Name, g.Select(r => r.Face).ToList())).ToList();

    internal void NamePerson(long id, string name) =>
        database.Execute("UPDATE photo_people SET name=?,curated=1 WHERE id=?", name.Trim(), id);

    private long NewPerson(bool curated)
    {
        database.Execute("INSERT INTO photo_people(curated) VALUES(?)", curated ? 1 : 0);
        return database.Query("SELECT last_insert_rowid()", r => r.Number(0)).Single();
    }

    internal void SplitPerson(PhotoPerson person, long[] faces) => database.InTransaction(() =>
    {
        var current = database.Query("SELECT id FROM photo_faces WHERE person_id=?", r => r.Number(0), person.Id);
        if (faces.Length == 0 || faces.Length >= current.Count || !faces.All(current.Contains))
            throw new IOException("请选择该人物的部分面孔。");
        long target = NewPerson(true);
        database.Execute("UPDATE photo_people SET curated=1 WHERE id=?", person.Id);
        foreach (long face in faces)
            database.Execute("UPDATE photo_faces SET person_id=? WHERE id=?", target, face);
    });

    internal void MergePeople(long target, long other) => database.InTransaction(() =>
    {
        if (target == other || database.Query("""
            SELECT 1 FROM photo_faces a JOIN photo_faces b ON a.media_id=b.media_id
            WHERE a.person_id=? AND b.person_id=? LIMIT 1
            """, _ => true, target, other).Count > 0) throw new IOException("同一张照片中的两张脸不能合并。");
        database.Execute("UPDATE photo_people SET curated=1 WHERE id=?", target);
        database.Execute("UPDATE photo_faces SET person_id=? WHERE person_id=?", target, other);
    });

    internal Dictionary<long, string> ScannedFaces() =>
        database.Query("SELECT media_id,stamp FROM photo_face_scans", r => (r.Number(0), r.Text(1)))
            .ToDictionary(x => x.Item1, x => x.Item2);

    internal List<(long Person, float[] Feature)> FaceFeatures() =>
        database.Query("SELECT person_id,feature FROM photo_faces", r =>
            (r.Number(0), JsonSerializer.Deserialize<float[]>(r.Text(1))!));

    internal void CacheAnalysis(Photo photo, string[] tags, List<FaceSample> faces,
        List<(long Person, float[] Feature)> known, bool scanFaces, double threshold)
    {
        List<(long, float[])> additions = [];
        database.InTransaction(() =>
        {
            var id = photo.Media.Id;
            if (photo.Cache == null || photo.Stamp == null || PhotoStamp(photo.Media) != photo.Stamp)
                throw new IOException("照片已变化，稍后重试。");
            var cache = photo.Cache with { Analyzed = true, Original = photo.Original with { Tags = tags } };
            database.Execute("UPDATE photo_index SET metadata=? WHERE media_id=?", JsonSerializer.Serialize(cache), id);
            if (!scanFaces) return;
            database.Execute("INSERT INTO photo_face_scans(media_id,stamp) VALUES(?,?)", id, photo.Stamp);
            HashSet<long> used = [];
            foreach (var sample in faces)
            {
                long best = 0;
                double score = threshold;
                foreach (var (person, feature) in known)
                {
                    if (used.Contains(person) || feature.Length != sample.Feature.Length) continue;
                    double similarity = 0;
                    for (int i = 0; i < feature.Length; i++) similarity += feature[i] * sample.Feature[i];
                    if (similarity > score) (score, best) = (similarity, person);
                }
                if (best == 0) best = NewPerson(false);
                used.Add(best);
                database.Execute("""
                    INSERT INTO photo_faces(media_id,person_id,bounds,feature) VALUES(?,?,?,CAST(? AS BLOB))
                    """, id, best, JsonSerializer.Serialize(sample.Box), JsonSerializer.Serialize(sample.Feature));
                additions.Add((best, sample.Feature));
            }
        });
        known.AddRange(additions);
    }
}
