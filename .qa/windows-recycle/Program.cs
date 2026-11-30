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
            return;
        }
        throw new ArgumentException("Shell did not enumerate the recycled item.");
    }
}
