using System.Runtime.InteropServices;
using Windows.Media.Core;
using Windows.Storage;
using Windows.Storage.FileProperties;

namespace IPreview;

internal sealed record MediaMetadata(uint Width, uint Height, TimeSpan Duration, string? Title, string? Author)
{
    internal static async Task<MediaMetadata> ReadAsync(StorageFile file, MediaKind kind, CancellationToken token)
    {
        if (kind == MediaKind.Audio)
            return await ReadAudioAsync(file, token);

        var video = await file.Properties.GetVideoPropertiesAsync().AsTask(token);
        if ((video.Width == 0 || video.Height == 0) && video.Duration <= TimeSpan.Zero)
            throw new InvalidDataException("无法识别视频元信息。");

        return new(video.Width, video.Height, video.Duration, TextValue(video.Title), await ReadAuthorAsync(file, token));
    }

    private static async Task<MediaMetadata> ReadAudioAsync(StorageFile file, CancellationToken token)
    {
        MusicProperties? music = null;
        try
        {
            music = await file.Properties.GetMusicPropertiesAsync().AsTask(token);
        }
        catch (COMException)
        {
            // A playable audio container may lack a Windows property handler.
        }

        var duration = music?.Duration ?? TimeSpan.Zero;
        if (duration <= TimeSpan.Zero)
        {
            using var source = MediaSource.CreateFromStorageFile(file);
            await source.OpenAsync().AsTask(token);
            duration = source.Duration.GetValueOrDefault();
            if (duration <= TimeSpan.Zero)
                throw new InvalidDataException("无法识别音频元信息。");
        }

        string? author;
        try
        {
            author = await ReadAuthorAsync(file, token) ?? TextValue(music?.Artist);
        }
        catch (COMException)
        {
            author = TextValue(music?.Artist);
        }
        var title = TextValue(music?.Title);
        if ((title is null || author is null) && file.FileType.Equals(".wav", StringComparison.OrdinalIgnoreCase))
        {
            using var stream = await file.OpenReadAsync().AsTask(token);
            using var input = stream.AsStreamForRead();
            var tags = await WaveInfo.ReadAsync(input, token);
            title ??= tags.Title;
            author ??= tags.Artist;
        }
        return new(0, 0, duration, title, author);
    }

    private static async Task<string?> ReadAuthorAsync(StorageFile file, CancellationToken token)
    {
        string[] authorKeys = [SystemProperties.Author, SystemProperties.Music.Artist];
        var tags = await file.Properties.RetrievePropertiesAsync(authorKeys).AsTask(token);
        return authorKeys.Select(key => TextValue(tags.TryGetValue(key, out var tag) ? tag : null))
            .FirstOrDefault(value => value is not null);
    }

    private static string? TextValue(object? value)
    {
        var text = value switch
        {
            string single => single.Trim(),
            IEnumerable<string> names => string.Join("、", names.Select(name => name.Trim()).Where(name => name.Length != 0)),
            _ => null,
        };
        return string.IsNullOrEmpty(text) ? null : text;
    }
}
