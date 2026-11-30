using System.Runtime.InteropServices;
using IPreview;

internal static class Program
{
    [STAThread]
    private static void Main()
    {
        var directory = Directory.CreateTempSubdirectory("iPreview-Recycle").FullName;
        var path = Path.Combine(directory, $"isolated-recycle-{Guid.NewGuid():N}.png");
        const string payload = "iPreview synthetic recycle fixture";
        File.WriteAllText(path, payload);
        try
        {
            MediaRecycleBin.Recycle(path, 0, () => false);
            throw new ArgumentException("Shell accepted a rejected identity");
        }
        catch (Exception error) when (error is IOException or COMException)
        {
            if (File.ReadAllText(path) != payload)
                throw new ArgumentException("Rejected file contents changed", error);
            Console.WriteLine($"Rejected identity retained source with unchanged contents ({error.GetType().Name}).");
        }

        var validated = false;
        MediaRecycleBin.Recycle(path, 0, () => { validated = true; return true; });
        if (!validated || File.Exists(path))
            throw new ArgumentException("Shell did not validate and recycle the selected file.");
        Console.WriteLine("Shell confirmed a Recycle Bin destination for the checked item.");

        dynamic shell = Activator.CreateInstance(Type.GetTypeFromProgID("Shell.Application", true)!)!;
        dynamic? bin = shell.NameSpace(10);
        if (bin is null)
            throw new ArgumentException("Shell Recycle Bin namespace unavailable.");
        foreach (dynamic item in bin.Items())
        {
            if (!string.Equals((string)item.Name, Path.GetFileName(path), StringComparison.Ordinal) &&
                !string.Equals((string)item.Name, Path.GetFileNameWithoutExtension(path), StringComparison.Ordinal))
                continue;
            item.InvokeVerb("undelete");
            for (var attempt = 0; attempt < 40 && !File.Exists(path); attempt++)
                Thread.Sleep(100);
            if (File.ReadAllText(path) != payload)
                throw new ArgumentException("Restored file contents differ.");
            Console.WriteLine("Shell restored original path and bytes from the Recycle Bin.");
            VerifyCatalog();
            return;
        }
        throw new ArgumentException("Shell did not enumerate the recycled item.");
    }

    private static void VerifyCatalog()
    {
        var directory = Directory.CreateTempSubdirectory("iPreview-CatalogRecycle").FullName;
        var root = Directory.CreateDirectory(Path.Combine(directory, "source")).FullName;
        var data = Path.Combine(directory, "data");
        var names = new[] { "photo.png", "movie.mp4", "sound.mp3" };
        foreach (var name in names)
            File.WriteAllText(Path.Combine(root, name), name);
        using var catalog = new Catalog(data);
        var sourceId = catalog.Import(root, Layout.Flat, MediaFiles.Scan(root, Layout.Flat));
        var items = catalog.Read().Media.OrderBy(item => item.Id).ToArray();
        var ids = items.Select(item => item.Id).ToArray();
        var album = catalog.CreateAlbum("fixture collection");
        catalog.AppendToAlbum(album, ids);

        foreach (var item in items)
        {
            var expected = catalog.PrepareMediaTrash(item);
            var original = expected.Path;
            if (item.Kind == MediaKind.Image)
            {
                var backup = original + ".saved";
                File.Move(original, backup);
                File.WriteAllText(original, "new file");
                try
                {
                    catalog.TrashMedia(expected, 0);
                    throw new ArgumentException("Accepted a replaced file.");
                }
                catch (IOException)
                {
                    if (File.ReadAllText(original) != "new file")
                        throw new ArgumentException("Unexpected change to replacement file.");
                }
                File.Move(original, original + ".replacement");
                File.Move(backup, original);
            }

            string hash() => Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(File.ReadAllBytes(original)));
            var before = hash();
            catalog.TrashMedia(expected, 0);
            var snapshot = catalog.Read();
            if (File.Exists(original) || snapshot.Media.Single(media => media.Id == item.Id).Available ||
                !snapshot.AlbumMembers[album].Select(media => media.Id).SequenceEqual(ids))
                throw new ArgumentException("Catalog did not preserve a missing item's original reference.");
            Restore(original);
            catalog.Rescan(sourceId, MediaFiles.Scan(root, Layout.Flat));
            snapshot = catalog.Read();
            if (hash() != before || !snapshot.Media.Single(media => media.Id == item.Id).Available ||
                !snapshot.AlbumMembers[album].Select(media => media.Id).SequenceEqual(ids))
                throw new ArgumentException("Catalog failed to restore the original indexed item.");
            Console.WriteLine($"{item.Kind}: restored original SHA-256, ID, and collection order.");
        }
        foreach (var item in items.Take(2))
            catalog.RenameSourceItem(sourceId, item.RelativePath, $"renamed-{item.Id}", false, item.Id);
        var renamed = catalog.Read();
        if (!renamed.AlbumMembers[album].Select(item => item.Id).SequenceEqual(ids) ||
            renamed.Media.Count(item => item.FileName.StartsWith("renamed-")) != 2)
            throw new ArgumentException("Consecutive renames did not preserve references.");
        Console.WriteLine("Two consecutive renames preserved IDs and collection references.");
    }

    private static void Restore(string path)
    {
        dynamic shell = Activator.CreateInstance(Type.GetTypeFromProgID("Shell.Application", true)!)!;
        dynamic bin = shell.NameSpace(10);
        foreach (dynamic entry in bin.Items())
        {
            if (!string.Equals((string)entry.Name, Path.GetFileName(path), StringComparison.Ordinal) &&
                !string.Equals((string)entry.Name, Path.GetFileNameWithoutExtension(path), StringComparison.Ordinal))
                continue;
            entry.InvokeVerb("undelete");
            for (var attempt = 0; attempt < 40 && !File.Exists(path); attempt++)
                Thread.Sleep(100);
            if (File.Exists(path))
                return;
        }
        throw new ArgumentException("Unable to restore synthetic item from the Windows Recycle Bin.");
    }
}
