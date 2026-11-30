using System.Security.Cryptography;
using System.Text;
using IPreview;

const string NewTitle = "新标题 🎵";
const string NewArtist = "作家";
const string InitialTitle = "Old Title";
const string InitialArtist = "Old Artist";

var root = Directory.CreateDirectory(Path.Combine(Path.GetTempPath(), "ipreview-mp3-native-" + Guid.NewGuid().ToString("N")));
var source = Directory.CreateDirectory(Path.Combine(root.FullName, "Source"));
var data = Directory.CreateDirectory(Path.Combine(root.FullName, "Data"));
var indexed = new Source(1, source.FullName, Layout.Flat, true);

byte[] audio = new byte[417 * 5];
byte[] header = [0xff, 0xfb, 0x90, 0x64];
for (var i = 0; i < 5; i++)
    header.CopyTo(audio, 417 * i);
byte[] legacy = new byte[128];
Encoding.ASCII.GetBytes("TAGLegacy title").CopyTo(legacy, 0);
byte[] payload = [.. audio, .. legacy];

int id = 0;
Media Add(string filename, byte[] content)
{
    File.WriteAllBytes(Path.Combine(source.FullName, filename), content);
    return new Media(++id, indexed, filename, MediaKind.Audio, true);
}

Media AddTagged(string name, byte version)
{
    var tags = RichFixture(version);
    return Add(name, [.. tags, .. payload]);
}

string PathFor(Media item) => Path.Combine(source.FullName, item.RelativePath);
var neighbor = Add("neighbor.mp3", payload);
var neighborHash = Hash(PathFor(neighbor));

foreach (var (name, item, version) in new[]
{
    ("raw", Add("raw.mp3", payload), (byte)3),
    ("v23", AddTagged("v23.mp3", 3), (byte)3),
    ("v24", AddTagged("v24.mp3", 4), (byte)4),
    ("clear", AddTagged("clear.mp3", 3), (byte)3),
})
{
    var path = PathFor(item);
    var before = File.ReadAllBytes(path);
    var edit = new Mp3MetadataEdit(item);
    var title = name == "clear" ? "" : NewTitle;
    var artist = name == "clear" ? InitialArtist : NewArtist;
    var backup = edit.Save(title, artist, data.FullName) ?? throw new Exception("No backup");
    var updated = File.ReadAllBytes(path);
    var parsed = new Mp3MetadataEdit(item);
    Require(parsed.Title == title && parsed.Artist == artist, name + " round trip");
    Require(updated.AsSpan(PayloadOffset(updated)).SequenceEqual(payload), name + " MPEG and ID3v1");
    Require(updated[3] == version, name + " ID3 version");
    if (name != "raw")
    {
        foreach (var key in new[] { "TALB", "APIC", "TXXX" })
            Require(Frame(before, key).SequenceEqual(Frame(updated, key)), name + " " + key);
    }
    if (name == "clear")
        Require(Frame(updated, "TIT2").Length == 0 && Frame(before, "TPE1").SequenceEqual(Frame(updated, "TPE1")), "clear only TIT2");
    var note = File.ReadAllText(Path.Combine(backup, "恢复说明.txt"));
    var original = Path.Combine(backup, "original.mp3");
    Require(File.ReadAllBytes(original).SequenceEqual(before), name + " verified original");
    Require(note.Contains(path) && note.Contains(Hash(original), StringComparison.OrdinalIgnoreCase), name + " restore instructions");
    Require(parsed.Save(title, artist, data.FullName) is null, name + " unchanged no-op");
    File.Copy(original, path, overwrite: true);
    Require(File.ReadAllBytes(path).SequenceEqual(before), name + " manual restore");
    Console.WriteLine($"{name}: native write, unchanged frames/payload, archive proof and restore");
}

var stale = AddTagged("stale.mp3", 3);
var stalePath = PathFor(stale);
var staleEdit = new Mp3MetadataEdit(stale);
var newer = File.ReadAllBytes(stalePath).Concat(new byte[] { 0x42 }).ToArray();
var replacement = Path.Combine(source.FullName, "external.tmp");
File.WriteAllBytes(replacement, newer);
File.Move(replacement, stalePath, overwrite: true);
Rejected(() => staleEdit.Save(NewTitle, NewArtist, data.FullName), "stale identity");
Require(File.ReadAllBytes(stalePath).SequenceEqual(newer), "new external file preserved");

var locked = AddTagged("locked.mp3", 3);
var lockedPath = PathFor(locked);
var lockedHash = Hash(lockedPath);
var lockedEdit = new Mp3MetadataEdit(locked);
using (var externalReader = File.Open(lockedPath, FileMode.Open, FileAccess.Read, FileShare.Read))
    Rejected(() => lockedEdit.Save(NewTitle, NewArtist, data.FullName), "Windows sharing blocks replacement");
Require(Hash(lockedPath) == lockedHash, "locked original unchanged");

var blockedData = Directory.CreateDirectory(Path.Combine(root.FullName, "BlockedData"));
File.WriteAllText(Path.Combine(blockedData.FullName, "MP3 Originals"), "pre-existing file blocks backup");
Rejected(() => lockedEdit.Save(NewTitle, NewArtist, blockedData.FullName), "backup unavailable");
Require(Hash(lockedPath) == lockedHash, "backup failure original unchanged");

var readOnly = AddTagged("readonly.mp3", 3);
File.SetAttributes(PathFor(readOnly), FileAttributes.ReadOnly);
Rejected(() => new Mp3MetadataEdit(readOnly), "readonly");
File.SetAttributes(PathFor(readOnly), FileAttributes.Normal);

var fake = Add("fake.mp3", "this text is not mp3"u8.ToArray());
Rejected(() => new Mp3MetadataEdit(fake), "fake format");
var invalid = RichFixture(3);
invalid[5] = 0x80;
var bad = Add("unsupported.mp3", [.. invalid, .. payload]);
Rejected(() => new Mp3MetadataEdit(bad), "unsupported flags");
Require(Hash(PathFor(neighbor)) == neighborHash, "neighbor preserved");
Require(!Directory.EnumerateFiles(source.FullName, ".ipreview-*").Any(), "no dropped staging files");
Console.WriteLine("stale, locked, backup failure, read-only, fake and unsupported tags rejected safely");
Console.WriteLine(root.FullName);

static string Hash(string path) => Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(path)));
static void Require(bool ok, string message)
{
    if (!ok)
        throw new InvalidOperationException(message);
}
static void Rejected(Action action, string message)
{
    try { action(); }
    catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return; }
    throw new InvalidOperationException("Accepted " + message);
}
static int PayloadOffset(byte[] file) =>
    file.AsSpan().StartsWith("ID3"u8) ? 10 + DecodeSize(file.AsSpan(6, 4), 7) : 0;
static int DecodeSize(ReadOnlySpan<byte> bytes, int bits)
{
    int size = 0;
    foreach (var value in bytes)
        size = (size << bits) | value;
    return size;
}
static byte[] Size(int size, int bits)
{
    var mask = (1 << bits) - 1;
    return Enumerable.Range(0, 4).Reverse().Select(i => (byte)((size >> (bits * i)) & mask)).ToArray();
}
static byte[] Frame(byte[] file, string id)
{
    int end = PayloadOffset(file);
    for (int frame = 10; frame + 10 < end;)
    {
        int count = 10 + DecodeSize(file.AsSpan(frame + 4, 4), file[3] == 3 ? 8 : 7);
        if (file.AsSpan(frame, 4).SequenceEqual(Encoding.ASCII.GetBytes(id)))
            return file.AsSpan(frame, count).ToArray();
        frame += count;
    }
    return [];
}
static byte[] RichFixture(byte version)
{
    using var body = new MemoryStream();
    void Add(string name, byte[] data)
    {
        body.Write(Encoding.ASCII.GetBytes(name));
        body.Write(Size(data.Length, version == 3 ? 8 : 7));
        body.Write([0, 0]);
        body.Write(data);
    }
    Add("TIT2", [0, .. Encoding.ASCII.GetBytes(InitialTitle)]);
    Add("TPE1", [0, .. Encoding.ASCII.GetBytes(InitialArtist)]);
    Add("TALB", [0, .. "Keep album"u8]);
    Add("APIC", [0, .. "image/png"u8, 0, 3, 0, 0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
    Add("TXXX", [0, .. "name"u8, 0, .. "Keep custom text"u8]);
    return [.. "ID3"u8, version, 0, 0, .. Size((int)body.Length, 7), .. body.ToArray()];
}
