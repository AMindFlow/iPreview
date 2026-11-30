using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Graphics.Imaging;
using Windows.Storage.FileProperties;
using Windows.Storage.Streams;

namespace IPreview;

public sealed partial class MainWindow
{
    private const uint NeighborPixelLimit = 220;
    private CancellationTokenSource? previewNeighborLoad;

    private bool LayeredPhotoPreview => previewIndex >= 0 && !BrowsingVideoWork &&
        previewTiles[previewIndex].Media.IsImage && !ComicReadingActive;

    private void InitializePreviewNeighbors()
    {
        PreviewNeighborLayer.SizeChanged += (_, args) =>
        {
            PreviewNeighborLayer.Clip = new RectangleGeometry { Rect = new(0, 0, args.NewSize.Width, args.NewSize.Height) };
            PositionPreviewNeighbors();
        };
        PreviewStage.SizeChanged += (_, _) => PositionPreviewNeighbors();
        MainImage.ImageOpened += (_, _) => PositionPreviewNeighbors();
    }

    private void PositionPreviewNeighbors()
    {
        var width = PreviewStage.ActualWidth;
        var height = PreviewStage.ActualHeight;
        var centerX = PreviewLeftRail.ActualWidth + width / 2;
        var centerY = PreviewTopRail.ActualHeight + height / 2;

        if (LayeredPhotoPreview && MainImage.Visibility == Visibility.Visible &&
            MainImage.Source is BitmapImage { PixelWidth: > 0, PixelHeight: > 0 } photo)
        {
            var bounds = MediaBounds(new(PreviewLeftRail.ActualWidth, PreviewTopRail.ActualHeight, width, height),
                (double)photo.PixelWidth / photo.PixelHeight, fill: false);
            var sideWidth = Math.Min(140, PreviewNeighborLayer.ActualWidth * 0.18);
            var sideHeight = Math.Min(280, bounds.Height * 0.62);
            var edgeWidth = Math.Min(280, bounds.Width * 0.62);
            var edgeHeight = Math.Min(110, PreviewNeighborLayer.ActualHeight * 0.18);
            Place(NeighborLeft, bounds.Left - sideWidth * 0.18, centerY, sideWidth, sideHeight, 0.31);
            Place(NeighborRight, bounds.Right + sideWidth * 0.18, centerY, sideWidth, sideHeight, 0.31);
            Place(NeighborTop, centerX, bounds.Top - edgeHeight * 0.18, edgeWidth, edgeHeight, 0.31);
            Place(NeighborBottom, centerX, bounds.Bottom + edgeHeight * 0.18, edgeWidth, edgeHeight, 0.31);
            return;
        }

        Place(NeighborLeft, PreviewLeftRail.ActualWidth / 2, centerY, 32, 72, 0.20);
        Place(NeighborRight, PreviewLeftRail.ActualWidth + width + PreviewRightRail.ActualWidth / 2, centerY, 32, 72, 0.20);
        Place(NeighborTop, centerX, PreviewTopRail.ActualHeight / 2, 72, 28, 0.20);
        Place(NeighborBottom, centerX, PreviewTopRail.ActualHeight + height + PreviewBottomRail.ActualHeight / 2, 72, 28, 0.20);

        static void Place(Image image, double x, double y, double width, double height, double opacity)
        {
            image.Width = width;
            image.Height = height;
            image.Opacity = opacity;
            Canvas.SetLeft(image, x - width / 2);
            Canvas.SetTop(image, y - height / 2);
        }
    }

    private void CancelPreviewNeighborLoad()
    {
        previewNeighborLoad?.Cancel();
        previewNeighborLoad?.Dispose();
        previewNeighborLoad = null;
    }

    private void RefreshPreviewNeighbors()
    {
        CancelPreviewNeighborLoad();
        var layered = LayeredPhotoPreview;
        PreviewStageSurface.Visibility = layered ? Visibility.Collapsed : Visibility.Visible;
        PositionPreviewNeighbors();
        if (ComicReadingActive || musicPreview is not null)
        {
            NeighborLeft.Source = NeighborRight.Source = NeighborTop.Source = NeighborBottom.Source = null;
            return;
        }

        previewNeighborLoad = new CancellationTokenSource();
        var token = previewNeighborLoad.Token;
        LoadNeighbor(NeighborLeft, BrowseDirection.Left, layered, token);
        LoadNeighbor(NeighborRight, BrowseDirection.Right, layered, token);
        LoadNeighbor(NeighborTop, BrowseDirection.Up, layered, token);
        LoadNeighbor(NeighborBottom, BrowseDirection.Down, layered, token);
    }

    private async void LoadNeighbor(Image image, BrowseDirection direction, bool layered, CancellationToken token)
    {
        if (previewLayout.NeighborOf(previewIndex, previewTiles.Count, direction) is not int index ||
            previewTiles[index].Media.IsAudio)
        {
            image.Source = null;
            return;
        }

        var media = previewTiles[index].Media;
        if (!layered)
            image.Source = null;
        try
        {
            ImageSource? bitmap = layered ? await DecodeBlurredNeighbor(media, token) : media.IsVideo
                ? await DecodeVideoThumbnail(media, cancellationToken: token)
                : await DecodeImage(media, 24, false, cancellationToken: token);
            if (!token.IsCancellationRequested)
                image.Source = bitmap;
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch (Exception error) when (MediaFailure(error))
        {
            if (!token.IsCancellationRequested)
                image.Source = null;
        }
    }

    private static async Task<StorageItemThumbnail?> OpenVideoThumbnail(Media media, uint width,
        CancellationToken token)
    {
        var file = await OpenMediaFile(media, token);
        var stream = await file.GetThumbnailAsync(ThumbnailMode.VideosView, width, ThumbnailOptions.ResizeThumbnail)
            .AsTask(token);
        if (stream is { Type: ThumbnailType.Image })
            return stream;
        stream?.Dispose();
        return null;
    }

    private static async Task<WriteableBitmap?> DecodeBlurredNeighbor(Media media, CancellationToken token)
    {
        using IRandomAccessStream? stream = media.IsVideo
            ? await OpenVideoThumbnail(media, NeighborPixelLimit, token)
            : await (await OpenMediaFile(media, token)).OpenReadAsync().AsTask(token);
        if (stream is null)
            return null;
        var decoder = await BitmapDecoder.CreateAsync(stream).AsTask(token);
        var scale = Math.Min(1, (double)NeighborPixelLimit / Math.Max(decoder.PixelWidth, decoder.PixelHeight));
        var transform = new BitmapTransform
        {
            ScaledWidth = Math.Max(1, (uint)Math.Round(decoder.PixelWidth * scale)),
            ScaledHeight = Math.Max(1, (uint)Math.Round(decoder.PixelHeight * scale))
        };
        using var bitmap = await decoder.GetSoftwareBitmapAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied,
            transform, ExifOrientationMode.RespectExifOrientation, ColorManagementMode.ColorManageToSRgb).AsTask(token);
        var width = bitmap.PixelWidth;
        var height = bitmap.PixelHeight;
        var pixels = new byte[checked(width * height * 4)];
        bitmap.CopyToBuffer(pixels.AsBuffer());
        await Task.Run(() => BlurNeighborPixels(pixels, width, height), token);
        token.ThrowIfCancellationRequested();
        var blurred = new WriteableBitmap(width, height);
        using var target = blurred.PixelBuffer.AsStream();
        target.Write(pixels);
        blurred.Invalidate();
        return blurred;
    }

    private static void BlurNeighborPixels(byte[] pixels, int width, int height)
    {
        var horizontal = new byte[pixels.Length];
        ApplyPass(pixels, horizontal, alongRows: true);
        ApplyPass(horizontal, pixels, alongRows: false);

        void ApplyPass(byte[] source, byte[] destination, bool alongRows)
        {
            const int radius = 4;
            const int weightSum = (radius + 1) * (radius + 1);
            for (var y = 0; y < height; y++)
            {
                for (var x = 0; x < width; x++)
                {
                    var target = (y * width + x) * 4;
                    for (var channel = 0; channel < 4; channel++)
                    {
                        var sum = 0;
                        for (var offset = -radius; offset <= radius; offset++)
                        {
                            var sampleX = alongRows ? Math.Clamp(x + offset, 0, width - 1) : x;
                            var sampleY = alongRows ? y : Math.Clamp(y + offset, 0, height - 1);
                            var weight = radius + 1 - Math.Abs(offset);
                            sum += source[(sampleY * width + sampleX) * 4 + channel] * weight;
                        }
                        destination[target + channel] = (byte)((sum + weightSum / 2) / weightSum);
                    }
                }
            }
        }
    }
}
