using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Foundation;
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
            var layout = GetPreviewPhotoLayout((double)photo.PixelWidth / photo.PixelHeight);
            var xInset = Math.Max(0, (width - layout.Photo.Width) / 2);
            var yInset = Math.Max(0, (height - layout.Photo.Height) / 2);
            MainImage.Margin = new(xInset, yInset, xInset, yInset);
            Place(NeighborLeft, layout.Left, fit: true);
            Place(NeighborRight, layout.Right, fit: true);
            Place(NeighborTop, layout.Top, fit: true);
            Place(NeighborBottom, layout.Bottom, fit: true);
            return;
        }

        MainImage.Margin = new();
        Place(NeighborLeft, new(PreviewLeftRail.ActualWidth / 2 - 16, centerY - 36, 32, 72), fit: false);
        Place(NeighborRight, new(PreviewLeftRail.ActualWidth + width + PreviewRightRail.ActualWidth / 2 - 16,
            centerY - 36, 32, 72), fit: false);
        Place(NeighborTop, new(centerX - 36, PreviewTopRail.ActualHeight / 2 - 14, 72, 28), fit: false);
        Place(NeighborBottom, new(centerX - 36, PreviewTopRail.ActualHeight + height + PreviewBottomRail.ActualHeight / 2 - 14,
            72, 28), fit: false);

        static void Place(Image image, Rect bounds, bool fit)
        {
            image.Width = bounds.Width;
            image.Height = bounds.Height;
            image.Stretch = fit ? Stretch.Uniform : Stretch.UniformToFill;
            image.Opacity = bounds.Width == 0 || bounds.Height == 0 ? 0 : fit ? 0.31 : 0.20;
            Canvas.SetLeft(image, bounds.X);
            Canvas.SetTop(image, bounds.Y);
        }
    }

    private PreviewPhotoLayout GetPreviewPhotoLayout(double aspect)
    {
        var stage = new Rect(PreviewLeftRail.ActualWidth, PreviewTopRail.ActualHeight, PreviewStage.ActualWidth, PreviewStage.ActualHeight);
        var photo = MediaBounds(stage, aspect, fill: false);
        return PreviewPhotoLayout.Create(new(PreviewNeighborLayer.ActualWidth, PreviewNeighborLayer.ActualHeight), photo,
            PreviewNeighborMedia(BrowseDirection.Left) is not null, PreviewNeighborMedia(BrowseDirection.Right) is not null,
            PreviewNeighborMedia(BrowseDirection.Up) is not null, PreviewNeighborMedia(BrowseDirection.Down) is not null);
    }

    private Media? PreviewNeighborMedia(BrowseDirection direction)
    {
        if (previewLayout.NeighborOf(previewIndex, previewTiles.Count, direction) is not int index)
            return null;
        var media = previewTiles[index].Media;
        return media.IsAudio ? null : media;
    }

    private readonly record struct PreviewPhotoLayout(Rect Photo, Rect Left, Rect Right, Rect Top, Rect Bottom)
    {
        public static PreviewPhotoLayout Create(Size viewport, Rect original, bool left, bool right, bool top, bool bottom)
        {
            const double gap = 8;
            const double outerPadding = 4;
            const double minimumPhotoScale = 0.80;
            const double baselineGrowth = 1.35;
            const double growth = 2.25;
            var halfWidth = original.Width / 2;
            var halfHeight = original.Height / 2;
            var centerX = original.X + halfWidth;
            var centerY = original.Y + halfHeight;
            var crossHeight = 2 * Math.Min(centerY, viewport.Height - centerY) - 2 * outerPadding;
            var crossWidth = 2 * Math.Min(centerX, viewport.Width - centerX) - 2 * outerPadding;
            // Reconstruct the fitted neighbor boxes of the accepted size baseline.
            var sideDepth = Math.Min(140, viewport.Width * 0.18) * 0.68;
            var edgeDepth = Math.Min(110, viewport.Height * 0.18) * 0.68;
            (bool Present, double Space, double HalfPhoto, double LegacyDepth, bool Horizontal)[] sides =
            [
                (left, centerX, halfWidth, sideDepth, true),
                (right, viewport.Width - centerX, halfWidth, sideDepth, true),
                (top, centerY, halfHeight, edgeDepth, false),
                (bottom, viewport.Height - centerY, halfHeight, edgeDepth, false)
            ];
            var availableDepths = sides.Select(side => side.Space - side.HalfPhoto * minimumPhotoScale - gap - outerPadding).ToArray();

            double PrimaryScale(IEnumerable<double> depths)
            {
                var scale = 1d;
                foreach (var (side, depth) in sides.Zip(depths))
                    if (depth > 0)
                        scale = Math.Min(scale, (side.Space - gap - outerPadding - depth) / side.HalfPhoto);
                return scale;
            }

            var baselineDepths = sides.Zip(availableDepths, (side, available) =>
            {
                if (!side.Present)
                    return 0;
                var exposed = Math.Min(side.LegacyDepth, Math.Max(0, side.Space - side.HalfPhoto));
                var depth = Math.Min(baselineGrowth * exposed, Math.Min(available, side.HalfPhoto));
                return depth >= 12 ? depth : 0;
            }).ToArray();
            var baselineScale = PrimaryScale(baselineDepths);
            var baselineSideHeight = Math.Min(baselineGrowth * Math.Min(280, original.Height * 0.62), original.Height * baselineScale);
            var baselineEdgeWidth = Math.Min(baselineGrowth * Math.Min(280, original.Width * 0.62), original.Width * baselineScale);

            var proposed = new (double Depth, double Cross)[sides.Length];
            for (var index = 0; index < sides.Length; index++)
            {
                var depth = baselineDepths[index] * growth;
                var cross = (sides[index].Horizontal ? baselineSideHeight : baselineEdgeWidth) * growth;
                if (depth <= 0 || cross <= 0)
                    continue;
                var crossLimit = sides[index].Horizontal ? crossHeight : crossWidth;
                var sizeScale = Math.Max(0, Math.Min(1, Math.Min(availableDepths[index] / depth, crossLimit / cross)));
                proposed[index] = (depth * sizeScale, cross * sizeScale);
            }

            var proposedScale = PrimaryScale(proposed.Select(size => size.Depth));
            var photoArea = original.Width * original.Height * proposedScale * proposedScale;
            var hasSideNeighbors = proposed[0].Depth > 0 || proposed[1].Depth > 0;
            var hasVerticalNeighbors = proposed[2].Depth > 0 || proposed[3].Depth > 0;
            for (var index = 0; index < sides.Length; index++)
            {
                var (depth, cross) = proposed[index];
                if (depth <= 0)
                    continue;
                var horizontal = sides[index].Horizontal;
                var hasPerpendicularNeighbor = horizontal ? hasVerticalNeighbors : hasSideNeighbors;
                var photoCross = horizontal ? original.Height : original.Width;
                var crossScale = hasPerpendicularNeighbor ? photoCross * proposedScale / cross : 1;
                var sizeScale = Math.Min(1, Math.Min(crossScale, Math.Sqrt(0.9 * photoArea / (depth * cross))));
                proposed[index] = depth * sizeScale >= 12 ? (depth * sizeScale, cross * sizeScale) : (0, 0);
            }

            var scale = PrimaryScale(proposed.Select(size => size.Depth));
            var photo = new Rect(centerX - halfWidth * scale, centerY - halfHeight * scale,
                original.Width * scale, original.Height * scale);
            var (l, r, t, b) = (proposed[0], proposed[1], proposed[2], proposed[3]);
            return new(photo,
                l.Depth == 0 ? new() : new(photo.Left - gap - l.Depth, centerY - l.Cross / 2, l.Depth, l.Cross),
                r.Depth == 0 ? new() : new(photo.Right + gap, centerY - r.Cross / 2, r.Depth, r.Cross),
                t.Depth == 0 ? new() : new(centerX - t.Cross / 2, photo.Top - gap - t.Depth, t.Cross, t.Depth),
                b.Depth == 0 ? new() : new(centerX - b.Cross / 2, photo.Bottom + gap, b.Cross, b.Depth));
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
        if (PreviewNeighborMedia(direction) is not { } media)
        {
            image.Source = null;
            return;
        }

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
