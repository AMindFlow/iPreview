using System.Diagnostics;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;

using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Foundation;
using Color = Windows.UI.Color;

namespace IPreview;

public sealed partial class MainWindow
{
    private sealed record ComicFrame(PhotoSpread Spread, long ActivePage, BitmapImage? Left, BitmapImage? Right)
    {
        public bool CanTurn => Left is not null && (Spread.Second is null || Right is not null);

        public Slot Page(bool onRight) => Spread.Second is null
            ? new(Left!, PageSlot.Single)
            : onRight ? new(Right!, PageSlot.Right) : new(Left!, PageSlot.Left);
    }

    private enum PageSlot { Single, Left, Right }

    private sealed record Slot(BitmapImage Image, PageSlot Side)
    {
        public Rect Fit(Size area)
        {
            var slotWidth = Side == PageSlot.Single ? area.Width : area.Width / 2;
            var ratio = (double)Image.PixelWidth / Image.PixelHeight;
            var width = Math.Min(slotWidth, area.Height * ratio);
            var height = width / ratio;
            var x = Side switch
            {
                PageSlot.Single => (area.Width - width) / 2,
                PageSlot.Left => slotWidth - width,
                _ => slotWidth
            };
            return new(x, (area.Height - height) / 2, width, height);
        }
    }

    /// Shows the old and new paper faces over already decoded, stationary pages.
    private sealed class ComicTurn
    {
        private const double Seconds = 0.28;
        private readonly Grid basePages;
        private readonly Grid host;
        private readonly Canvas layer = new() { IsHitTestVisible = false };
        private readonly RectangleGeometry clip = new();
        private readonly Stopwatch clock = Stopwatch.StartNew();
        private readonly TaskCompletionSource finished = new(TaskCreationOptions.RunContinuationsAsynchronously);
        private readonly Func<bool> motionEnabled;
        private readonly bool forward;
        private readonly Slot front;
        private readonly Slot back;
        private readonly Slot? opening;
        private readonly Slot? stationary;
        private readonly Image openingImage = Artwork();
        private readonly Image stationaryImage = Artwork();
        private readonly Image landingImage = Artwork();
        private readonly Border shadow = new();
        private readonly Grid leaf = new();
        private readonly Image leafImage = Artwork();
        private readonly Border crease = new() { VerticalAlignment = VerticalAlignment.Stretch };
        private readonly CompositeTransform projection = new();
        private readonly LinearGradientBrush frontShadow;
        private readonly LinearGradientBrush backShadow;
        private readonly LinearGradientBrush frontCrease;
        private readonly LinearGradientBrush backCrease;
        private Size? previousArea;
        private bool openingAligned;
        private bool landingAligned;
        private bool? showingFront;

        public Task Completion => finished.Task;

        public ComicTurn(Grid basePages, ComicFrame from, ComicFrame to, Func<bool> motionEnabled)
        {
            this.basePages = basePages;
            this.motionEnabled = motionEnabled;
            host = (Grid)basePages.Parent;
            forward = to.Spread.First > from.Spread.First;
            front = from.Page(forward);
            back = to.Page(!forward);
            opening = to.Spread.Second is not null ? to.Page(forward) : null;
            stationary = from.Spread.Second is not null ? from.Page(!forward) : null;
            openingImage.Source = opening?.Image;
            stationaryImage.Source = stationary?.Image;
            landingImage.Source = back.Image;
            layer.Clip = clip;
            AutomationProperties.SetAccessibilityView(layer, AccessibilityView.Raw);
            layer.Children.Add(openingImage);
            layer.Children.Add(stationaryImage);
            layer.Children.Add(landingImage);
            layer.Children.Add(shadow);
            layer.Children.Add(leaf);
            leaf.Children.Add(leafImage);
            leaf.Children.Add(crease);
            leaf.RenderTransform = projection;
            frontShadow = ShadowBrush(forward);
            backShadow = ShadowBrush(!forward);
            frontCrease = CreaseBrush(forward);
            backCrease = CreaseBrush(!forward);
            host.Children.Add(layer);
            basePages.Opacity = 0;
            Draw(0);
            CompositionTarget.Rendering += Render;
        }

        public void Finish()
        {
            if (finished.Task.IsCompleted)
                return;
            CompositionTarget.Rendering -= Render;
            host.Children.Remove(layer);
            basePages.Opacity = 1;
            finished.SetResult();
        }

        private void Render(object? sender, object args)
        {
            var progress = clock.Elapsed.TotalSeconds / Seconds;
            if (progress >= 1 || !motionEnabled())
            {
                Finish();
                return;
            }
            Draw(progress);
        }

        private void Draw(double progress)
        {
            var area = new Size(host.ActualWidth, host.ActualHeight);
            var resized = area != previousArea;
            if (resized)
            {
                previousArea = area;
                clip.Rect = new Rect(0, 0, area.Width, area.Height);
                if (opening is not null)
                {
                    var openingBounds = opening.Fit(area);
                    Place(openingImage, openingBounds);
                    openingAligned = openingBounds == front.Fit(area);
                }
                if (stationary is not null)
                {
                    var stationaryBounds = stationary.Fit(area);
                    var landingBounds = back.Fit(area);
                    Place(stationaryImage, stationaryBounds);
                    Place(landingImage, landingBounds);
                    landingAligned = stationaryBounds == landingBounds;
                }
            }

            var phase = progress * progress * (3 - 2 * progress);
            var lift = Math.Sin(Math.PI * phase);
            var isFront = phase < 0.5;
            var foldsToRight = isFront ? forward : !forward;
            openingImage.Opacity = openingAligned ? 1 : Math.Min(1, phase * 5);
            var settling = stationary is null || landingAligned ? 0 : Math.Clamp((phase - 0.84) / 0.16, 0, 1);
            stationaryImage.Opacity = 1 - settling;
            landingImage.Opacity = settling;

            var start = front.Fit(area);
            var end = back.Fit(area);
            var bounds = isFront ? start : end;
            var hinge = foldsToRight ? bounds.Left : bounds.Right;
            var startHinge = forward ? start.Left : start.Right;
            var endHinge = forward ? end.Right : end.Left;
            var currentHinge = startHinge + (endHinge - startHinge) * phase;
            if (showingFront != isFront)
            {
                showingFront = isFront;
                leafImage.Source = isFront ? front.Image : back.Image;
                crease.Background = isFront ? frontCrease : backCrease;
                crease.HorizontalAlignment = foldsToRight ? HorizontalAlignment.Left : HorizontalAlignment.Right;
                shadow.Background = isFront ? frontShadow : backShadow;
                resized = true;
            }
            if (resized)
            {
                Place(leaf, bounds);
                crease.Width = bounds.Width * 0.15;
                projection.CenterX = foldsToRight ? 0 : bounds.Width;
                projection.CenterY = bounds.Height / 2;
            }
            projection.ScaleX = Math.Max(0.0001, Math.Abs(Math.Cos(Math.PI * phase)));
            projection.ScaleY = 1 + lift * 0.025;
            projection.SkewY = lift * (foldsToRight ? -2 : 2);
            projection.TranslateX = currentHinge - hinge;
            crease.Opacity = lift;
            var shadeWidth = bounds.Width * lift * 0.23;
            Place(shadow, new Rect(foldsToRight ? currentHinge : currentHinge - shadeWidth, bounds.Y,
                                   shadeWidth, bounds.Height));
        }

        private static Image Artwork() => new() { Stretch = Stretch.Uniform };

        private static void Place(FrameworkElement element, Rect bounds)
        {
            element.Width = bounds.Width;
            element.Height = bounds.Height;
            Canvas.SetLeft(element, bounds.X);
            Canvas.SetTop(element, bounds.Y);
        }

        private static LinearGradientBrush ShadowBrush(bool right) => Gradient(right,
            Colors.Transparent, Color.FromArgb(59, 0, 0, 0));

        private static LinearGradientBrush CreaseBrush(bool right) => Gradient(right,
            Colors.Transparent, Color.FromArgb(54, 0, 0, 0), Color.FromArgb(46, 255, 255, 255));

        private static LinearGradientBrush Gradient(bool right, Color transparent, Color edge, Color? highlight = null)
        {
            var brush = new LinearGradientBrush
            {
                StartPoint = new Point(right ? 0 : 1, 0.5),
                EndPoint = new Point(right ? 1 : 0, 0.5)
            };
            brush.GradientStops.Add(new GradientStop { Offset = 0, Color = edge });
            if (highlight is Color lit)
                brush.GradientStops.Add(new GradientStop { Offset = 0.4, Color = lit });
            brush.GradientStops.Add(new GradientStop { Offset = 1, Color = transparent });
            return brush;
        }
    }
}
