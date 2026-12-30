using IPreview;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

internal static class PhotoChecks
{
    private static void Require(bool success, string message)
    {
        if (!success) throw new InvalidOperationException(message);
    }

    private static async Task<byte[]> Sample(Guid type)
    {
        using var stream = new InMemoryRandomAccessStream();
        var encoder = await BitmapEncoder.CreateAsync(type, stream);
        byte[] pixels = new byte[160 * 120 * 4];
        for (int i = 0; i < pixels.Length; i++) pixels[i] = (byte)(i % 251);
        encoder.SetPixelData(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore, 160, 120, 96, 96, pixels);
        await encoder.FlushAsync();
        using var input = new DataReader(stream.GetInputStreamAt(0));
        byte[] result = new byte[stream.Size];
        await input.LoadAsync((uint)result.Length);
        input.ReadBytes(result);
        return result;
    }

    public static async Task Run(string work)
    {
        var root = Directory.CreateDirectory(Path.Combine(work, "photo-samples")).FullName;
        var directory = Path.Combine(work, "photo-catalog");
        using var db = new Catalog(directory);
        var jpeg = await Sample(BitmapEncoder.JpegEncoderId);
        var original = new PhotoJpeg(jpeg).Update("2024-02-29 23:45:00 +11:00", new("", -33.86, 151.21));
        Require(!PhotoFields.ValidTime("2024-02-29 23:45:00 +8:00") && PhotoFields.ValidTime("2024-02-29 23:45:00 +08:00"),
            "portable timestamps require canonical timezone offsets");
        using (var stream = new MemoryStream(original))
        {
            var fields = await PhotoVision.ReadProperties(stream);
            Require(fields.Taken == "2024-02-29 23:45:00 +11:00" && fields.Location.Nearby(new("", -33.86, 151.21)),
                "WIC original time, offset and GPS");
        }
        var paths = new[] { "a.jpg", "b.jpg", "c.png" }.Select(n => Path.Combine(root, n)).ToArray();
        File.WriteAllBytes(paths[0], original);
        File.WriteAllBytes(paths[1], new PhotoJpeg(jpeg).Update("2024-02-29 23:55:00 +11:00", null));
        File.WriteAllBytes(paths[2], await Sample(BitmapEncoder.PngEncoderId));
        var source = db.Import(root, Layout.Flat, paths.Select(p => new ScannedMedia(Path.GetFileName(p), MediaKind.Image)).ToList());
        List<Photo> Read() => db.IndexPhotos(db.Read().Media.OrderBy(m => m.FileName), PhotoVision.Read, default);
        var photos = Read();
        var suggested = await db.Recommendations(db.Read().Media, [], PhotoVision.Read, default);
        Require(suggested.Single().Dimension == "日期" && suggested.Single().Members.SetEquals([photos[0].Media.Id, photos[1].Media.Id]),
            "only same-day unmanaged photos group together");
        Require((await db.Recommendations(db.Read().Media, [photos[0].Media.Id], PhotoVision.Read, default)).Count == 0,
            "album members and singletons stay out of recommendations");
        Require(photos[0].Fields.Matches("2024-02", "", [], new("", -33.861, 151.21)) &&
            photos[1].Fields.Matches("", "未知地点", [], null) && photos[2].Fields.Taken == "", "original time, nearby and missing fields");
        HashSet<long> draft = [photos[0].Media.Id, photos[1].Media.Id];
        var scoped = new RecommendationFilter(photos, draft, false, "", "", [], null);
        Require(scoped.Total == 2 && scoped.Dates.Contains("2024-02") && !scoped.Dates.Contains("未知日期")
            && scoped.Places.Contains("未知地点"), "draft excludes out-of-scope filters");
        var outside = new RecommendationFilter(photos, draft, true, "", "", [], null);
        Require(outside.Total == photos.Count - 2 && outside.Dates.Contains("未知日期"), "adding scopes to nonmembers");
        var boundaryFile = Path.Combine(AppContext.BaseDirectory, "test-districts.geojson");
        var boundaryData = new PhotoDistricts(File.ReadAllBytes(boundaryFile));
        Require(boundaryData.NameAt(new("", -33.86, 151.21)) == "海湾区" &&
            boundaryData.NameAt(new("", -32.4, 149.5)) == "海湾区" &&
            boundaryData.NameAt(new("", -33.99, 151.21)) == null &&
            boundaryData.NameAt(new("", -33.6, 150.5)) != boundaryData.NameAt(new("", -33.6, 152.5)),
            "multipart districts, holes and namesakes");
        db.InstallDistricts(boundaryFile);
        Require(db.DistrictState == DistrictStatus.Disabled, "districts must be enabled explicitly");
        db.EnableDistricts(true);
        var districtFields = photos[0].Original with { Location = new("", -32.4, 149.5), Tags = ["adult", "people", "海边"] };
        var tagged = photos.Take(2).Select((item, i) => item with
        {
            Cache = item.Cache! with { Original = districtFields with { Location = i == 0 ? photos[0].Original.Location : districtFields.Location } }
        }).ToList();
        var filterSamples = new[] { tagged[0], tagged[1] with
        {
            Cache = tagged[1].Cache! with { Original = districtFields with { Location = new("海港"), Tags = ["海边", "室内"] } }
        }};
        var near = new RecommendationFilter(filterSamples, draft, false, "", "", [], photos[0].Original.Location);
        Require(near.Results.SequenceEqual([filterSamples[0]]) && !near.Tags.Contains("室内") && near.Places.Contains("海港"),
            "nearby restricts tags but can be replaced by another place");
        var both = new RecommendationFilter(filterSamples, draft, false, "", "", ["海边", "室内"], null);
        Require(both.Results.SequenceEqual([filterSamples[1]]) && both.Places.SetEquals(["海港"]), "tags narrow options by intersection");
        var recommendations = PhotoRecommendation.Groups(tagged, [], [], [], boundaryData);
        Require(recommendations.Single(g => g.Dimension == "地点").Name == "海湾区" &&
            recommendations.Single(g => g.Dimension == "标签").Name == "海边", "district groups and generic people labels");
        db.EnableDistricts(false);
        db.UninstallDistricts();
        Require(db.DistrictState == DistrictStatus.Absent && File.Exists(boundaryFile), "remove installed copy only");
        var fill = new PhotoEdit(PhotoTime.FillDate, "2020-06-01", new("海港"));
        Require(fill.Preview(photos[0]).Next == null && fill.Preview(photos[2]).After.Fields.Location == new PhotoPlace("海港"),
            "fill only missing fields");
        var html = """
            <base href="https://example.org/post/"><meta property="og:title" content="雨后 &amp; 海风">
            <script type="application/ld+json">[{"@type":"Article","url":"2","author":"其他"},
            {"@type":"Article","url":"3","author":{"name":"林一"},"datePublished":"2019-06-03"}]</script>
            <figcaption>浪花</figcaption>
            """;
        var page = PhotoPage.Extract("https://example.org/post/3", html);
        Require(page is { Title: "雨后 & 海风", Author: "林一", Caption: "浪花", Published: "2019-06-03" }, "source attribution");
        foreach (string ip in new[] { "127.0.0.1", "::1", "10.2.1.1", "169.254.1.1", "192.168.0.1" })
            Require(!PhotoPage.IsPublic(System.Net.IPAddress.Parse(ip)), "nonpublic address");
        db.SavePhotos([new PhotoEdit(Source: page.Url, Page: page).Preview(photos[2])]);
        photos = Read();
        Require(photos[2].Fields.Taken == "" && photos[2].Fields.Page == page, "independent publication date");
        db.CacheAnalysis(photos[0], ["原有"], [], [], false, .58);
        photos = Read();
        var edit = new PhotoEdit(PhotoTime.Offset, "30", new("", 35.11, -123.22), false, PhotoTags.Add, ["海边", "假期"]);
        File.SetAttributes(paths[1], FileAttributes.ReadOnly);
        try
        {
            var changes = photos.Select(edit.Preview).ToList();
            var plans = changes.Select(c => db.PlanPhoto(c, PhotoVision.SamePixels)).ToList();
            Require(plans.Select(p => p.Edit != null).SequenceEqual([true, false, false]), string.Join("\n", plans.Select(p => p.Summary)));
            db.SavePhotos(changes);
            Require(File.ReadAllBytes(paths[0]).SequenceEqual(original), "library-only changes leave JPEG intact");
            using (var trigger = new Sqlite(Catalog.GetCatalogPath(directory)))
            {
                trigger.Execute("CREATE TRIGGER reject_photo BEFORE INSERT ON photo_originals BEGIN SELECT RAISE(ABORT,'reject photo'); END");
                try { db.WritePhoto(plans[0]); throw new Exception("failed transaction committed"); }
                catch (Sqlite.Failure e) when (e.Message.Contains("reject photo")) { }
                trigger.Execute("DROP TRIGGER reject_photo");
                Require(File.ReadAllBytes(paths[0]).SequenceEqual(original) && Read()[0].Fields.Taken == changes[0].After.Fields.Taken,
                    "failed database commit must restore the JPEG and retain library edits");
            }
            var backup = db.WritePhoto(plans[0]);
            var updated = Read();
            Require(updated[0].Original.Tags.Contains("原有") && updated[0].Original.Taken == "2024-03-01 00:15:00 +11:00" &&
                updated[1].Original.Taken == photos[1].Original.Taken && updated[1].Fields.Taken == "2024-03-01 00:25:00 +11:00" &&
                updated.All(p => p.Fields.Matches("", "", ["海边", "假期"], null)), "mixed batch");
            var after = File.ReadAllBytes(paths[0]);
            Require(PhotoVision.SamePixels(original, after) && new PhotoJpeg(after).Fields().Location == new PhotoPlace("", 35.11, -123.22),
                "GPS and decoded pixels");
            var path = Path.Combine(backup, "original.jpg");
            var restore = db.PlanPhoto(new(updated[0], updated[0].Saved), PhotoVision.SamePixels, true);
            File.WriteAllBytes(path, [0]);
            try { db.WritePhoto(restore); throw new Exception("corrupted backup accepted"); }
            catch (IOException) { Require(File.ReadAllBytes(paths[0]).SequenceEqual(after), "corrupted backup changed photo"); }
            File.WriteAllBytes(path, original);
            db.WritePhoto(restore);
            var restored = Read();
            Require(File.ReadAllBytes(paths[0]).SequenceEqual(original) && restored[0].Fields.Taken == updated[0].Fields.Taken, "restore bytes");
            Require(restored[0].Original.Tags.Contains("原有"), "restore retained automatic tags");
            db.SavePhotos(restored.Select((p, i) => new PhotoChange(p, photos[i].Saved)).ToList());
            Require(Read()[0].Fields.Taken == photos[0].Fields.Taken, "library undo");
        }
        finally { File.SetAttributes(paths[1], FileAttributes.Normal); }
        photos = Read();
        var a = new FaceSample(new(.1, .1, .2, .2), [1, 0]);
        var b = new FaceSample(new(.5, .1, .2, .2), [0, 1]);
        var samples = photos.Take(3).Select(p => p.Media).ToList();
        int calls = 0;
        Task<(string[], List<FaceSample>)> Analyze(Media image, bool faces)
        {
            calls++;
            Require(faces, "automatic face scan");
            int i = samples.IndexOf(image);
            return Task.FromResult<(string[], List<FaceSample>)>((["合成"], i == 0 ? [a] : i == 1 ? [b] : [a, b]));
        }
        var automatic = await db.Recommendations(samples, [], PhotoVision.Read, default, Analyze);
        Require(automatic.Count(g => g.Dimension == "人物") == 2 && calls == 3, "automatic people recommendations");
        var hidden = automatic.First(g => g.Dimension == "人物");
        db.HideRecommendation(hidden);
        using (var again = new Catalog(directory))
        {
            var visible = await again.Recommendations(samples.AsEnumerable().Reverse().ToList(), [], PhotoVision.Read, default, Analyze);
            Require(calls == 3 && visible.Count(g => g.Dimension == "人物") == 1 &&
                visible.All(g => g.ResultKey != hidden.ResultKey), "dismissal and face cache survive restart");
            again.RestoreRecommendation(again.HiddenRecommendations().Single().Key);
        }
        var groups = db.People();
        Require(groups.Count == 2 && groups.All(g => g.Faces.Count == 2) && db.FaceFeatures().Count == 4, "shared photos");
        suggested = await db.Recommendations(db.Read().Media, [], PhotoVision.Read, default);
        Require(suggested.Count(g => g.Dimension == "人物" && g.Members.Count == 2) == 2 &&
            suggested.Any(g => g.Dimension == "标签" && g.Name == "合成" && g.Members.Count == 2),
            "recommendations include both people in a shared photo and automatic labels");
        Require((hidden with { Members = [..hidden.Members, 999] }).ResultKey != hidden.ResultKey &&
            (hidden with { Name = "同一人" }).ResultKey == hidden.ResultKey &&
            (hidden with { PersonId = groups[1].Id }).ResultKey != hidden.ResultKey, "dismissals are specific to identity and membership");
        db.NamePerson(groups[0].Id, "小林");
        db.SplitPerson(groups[0], [groups[0].Faces[0].Id]);
        db.MergePeople(groups[0].Id, db.People().Last().Id);
        try { db.MergePeople(groups[0].Id, groups[1].Id); throw new Exception("co-occurring faces merged"); }
        catch (IOException) { }
        var album = db.PhotoAlbum("海边", [photos[0], photos[2]]);
        var json = Path.Combine(work, "photo.json");
        db.ExportPortableLibrary(json);
        var document = PortableLibrary.Read(json);
        using var copy = new Catalog(Path.Combine(work, "photo-restored"));
        copy.RestorePortableLibrary(copy.PreviewPortableRestore(document, new Dictionary<long, string> { { source, root } }));
        Require(copy.People().Count == 0 && copy.IndexPhotos(copy.Read().Media, PhotoVision.Read, default).Single(p => p.Media.FileName == "c.png").Fields.Page == page,
            "portable source fields without face data");
        using var reopened = new Catalog(directory);
        Require(reopened.Read().AlbumMembers[album].Count == 2 && reopened.People().First().Name == "小林", "restart");
        Require(reopened.CountPhotoReferences(source) == new PhotoReferences(1, 4, 2), "source cleanup impact");
        var moved = Directory.CreateDirectory(Path.Combine(work, "photo-moved")).FullName;
        db.InstallDistricts(boundaryFile);
        db.CopyWorkspaceTo(moved, default);
        using (var migrated = new Catalog(moved))
        {
            Require(migrated.DistrictState == DistrictStatus.Disabled, "migration retained disabled district data");
            migrated.EnableDistricts(true);
            Require(migrated.People().Count == 2 && migrated.PlanPhoto(new(photos[0], photos[0].Saved), PhotoVision.SamePixels, true).Edit != null,
                "workspace migration retained people and recoverable originals");
        }
        File.WriteAllBytes(paths[0], jpeg);
        try { db.SavePhotos([edit.Preview(photos[0])]); throw new Exception("stale preview accepted"); }
        catch (IOException) { }
        _ = Read();
        Require(db.People().Sum(g => g.Faces.Count) == 3, "replaced image lost old face");
        Console.WriteLine("Windows photo metadata, JPEG recovery, people, source and portable library checks passed.");
    }
}
