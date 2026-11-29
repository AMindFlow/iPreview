using System.Diagnostics;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;

using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using ShapePath = Microsoft.UI.Xaml.Shapes.Path;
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

    /// Projects a rolling bend into textured strips. The paper on either side of
    /// the bend stays parallel to the spread.
    private sealed class ComicTurn
    {
        private const int StripCount = 36;
        private readonly Grid basePages;
        private readonly Grid host;
        private readonly Canvas layer = new() { IsHitTestVisible = false };
        private readonly RectangleGeometry clip = new();
        private readonly Stopwatch clock = new();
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
        private readonly Strip[] strips = new Strip[StripCount];
        private readonly Sample[] points = new Sample[StripCount + 1];
        private readonly int[] depthOrder = Enumerable.Range(0, StripCount).ToArray();
        private readonly bool interactive;
        private readonly Action? onSettled;
        private Size? previousArea;
        private bool openingAligned;
        private bool landingAligned;
        private double phase;
        private double startPhase;
        private double finalPhase;
        private double duration;

        private readonly record struct Sample(double X, double Top, double Bottom, double Depth, double Angle);

        private sealed class Strip
        {
            public Grid Surface { get; } = new() { Width = 1, Height = 1 };
            public ImageBrush Texture { get; } = new() { Stretch = Stretch.Fill };
            public MatrixTransform UV { get; } = new();
            public MatrixTransform Pose { get; } = new();
            public ShapePath Shade { get; } = new() { Fill = new SolidColorBrush(Colors.Black) };
            public ShapePath Sheen { get; } = new() { Fill = new SolidColorBrush(Colors.White) };
            public PathFigure Outline { get; } = new() { IsClosed = true, IsFilled = true };
            public LineSegment TopRight { get; } = new();
            public LineSegment BottomRight { get; } = new();
            public LineSegment BottomLeft { get; } = new();
            public bool? ShowsFront { get; set; }
            public int DepthOrder { get; set; } = -1;

            public Strip()
            {
                Outline.Segments.Add(TopRight);
                Outline.Segments.Add(BottomRight);
                Outline.Segments.Add(BottomLeft);
                var geometry = new PathGeometry();
                geometry.Figures.Add(Outline);
                Texture.RelativeTransform = UV;
                Surface.RenderTransform = Pose;
                Shade.Data = Sheen.Data = geometry;
                Surface.Children.Add(new ShapePath { Fill = Texture, Data = geometry });
                Surface.Children.Add(Shade);
                Surface.Children.Add(Sheen);
            }
        }

        public Task Completion => finished.Task;

        public ComicTurn(Grid basePages, ComicFrame from, ComicFrame to, Func<bool> motionEnabled,
                         bool interactive = false, Action? onSettled = null)
        {
            this.basePages = basePages;
            this.motionEnabled = motionEnabled;
            this.interactive = interactive;
            this.onSettled = onSettled;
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
            shadow.Background = ShadowBrush();
            layer.Children.Add(shadow);
            for (var index = 0; index < StripCount; index++)
            {
                strips[index] = new Strip();
                layer.Children.Add(strips[index].Surface);
            }
            host.Children.Add(layer);
            basePages.Opacity = 0;
            Draw(0);
            if (!interactive)
                Settle(commit: true);
        }

        public void Drag(double progress)
        {
            if (!finished.Task.IsCompleted && !clock.IsRunning)
                Draw(progress);
        }

        public void Settle(bool commit)
        {
            if (finished.Task.IsCompleted || clock.IsRunning)
                return;
            startPhase = phase;
            finalPhase = commit ? 1 : 0;
            duration = !interactive ? .44 : commit ? .29 : .23;
            clock.Restart();
            CompositionTarget.Rendering += Render;
        }

        public void Finish(bool settled = false)
        {
            if (finished.Task.IsCompleted)
                return;
            CompositionTarget.Rendering -= Render;
            host.Children.Remove(layer);
            basePages.Opacity = 1;
            if (settled)
                onSettled?.Invoke();
            finished.SetResult();
        }

        private void Render(object? sender, object args)
        {
            var progress = clock.Elapsed.TotalSeconds / duration;
            if (progress >= 1 || !motionEnabled())
            {
                Finish(settled: true);
                return;
            }
            var easing = interactive ? 1 - Math.Pow(1 - progress, 3) : progress * progress * (3 - 2 * progress);
            Draw(startPhase + (finalPhase - startPhase) * easing);
        }

        private void Draw(double progress)
        {
            phase = progress;
            var area = new Size(host.ActualWidth, host.ActualHeight);
            var start = front.Fit(area);
            var end = back.Fit(area);
            if (area != previousArea)
            {
                previousArea = area;
                clip.Rect = new Rect(0, 0, area.Width, area.Height);
                if (opening is not null)
                {
                    var openingBounds = opening.Fit(area);
                    Place(openingImage, openingBounds);
                    openingAligned = openingBounds == start;
                }
                if (stationary is not null)
                {
                    var stationaryBounds = stationary.Fit(area);
                    Place(stationaryImage, stationaryBounds);
                    Place(landingImage, end);
                    landingAligned = stationaryBounds == end;
                }
            }

            openingImage.Opacity = openingAligned ? 1 : Math.Min(1, phase * 5);
            var settling = stationary is null || landingAligned ? 0 : Math.Clamp((phase - .84) / .16, 0, 1);
            stationaryImage.Opacity = 1 - settling;
            landingImage.Opacity = settling;
            var direction = forward ? 1 : -1;
            var hinge = Interpolate(forward ? start.Left : start.Right, forward ? end.Right : end.Left);
            var width = Interpolate(start.Width, end.Width);
            var height = Interpolate(start.Height, end.Height);
            var midY = Interpolate(start.Top + start.Height / 2, end.Top + end.Height / 2);
            var lift = Math.Sin(Math.PI * phase);
            const double bendLength = .30;
            const double radius = bendLength / Math.PI;
            var travel = phase + .32 * phase * (1 - phase);
            var bendStart = 1 - (1 + bendLength) * travel;

            (double X, double Depth, double Angle) Profile(double u)
            {
                var offset = u - bendStart;
                var angle = Math.Clamp(offset, 0, bendLength) / radius;
                var x = Math.Min(0, offset) + radius * Math.Sin(angle) - Math.Max(0, offset - bendLength);
                return (x, radius * (1 - Math.Cos(angle)), angle);
            }

            var spine = Profile(0);
            Sample Project(double u)
            {
                var point = Profile(u);
                var depth = point.Depth - spine.Depth;
                var perspective = 1 / (1 - depth * .23);
                var center = midY - depth * height * .028;
                var extent = height * perspective / 2;
                return new Sample(hinge + direction * width * (point.X - spine.X) * perspective,
                                  center - extent, center + extent, depth, point.Angle);
            }

            for (var index = 0; index <= StripCount; index++)
                points[index] = Project((double)index / StripCount);
            var crest = Project(Math.Clamp(bendStart + bendLength / 2, 0, 1));
            var shadowWidth = width * (.17 + crest.Depth * .18);
            Place(shadow, new Rect(crest.X - shadowWidth / 2, midY - height * .47, shadowWidth, height * .94));
            shadow.Opacity = lift;
            Array.Sort(depthOrder, (a, b) =>
                (points[a].Depth + points[a + 1].Depth).CompareTo(points[b].Depth + points[b + 1].Depth));
            for (var z = 0; z < StripCount; z++)
            {
                var index = depthOrder[z];
                var a = points[index];
                var b = points[index + 1];
                var (left, right) = a.X < b.X ? (a, b) : (b, a);
                var strip = strips[index];
                var projectedWidth = right.X - left.X;
                strip.Surface.Opacity = projectedWidth >= .08 ? 1 : 0;
                if (projectedWidth < .08)
                    continue;
                var showsFront = (b.X - a.X) * direction > 0;
                if (strip.ShowsFront != showsFront)
                {
                    strip.ShowsFront = showsFront;
                    strip.Texture.ImageSource = showsFront ? front.Image : back.Image;
                    var texel = forward == showsFront ? index : StripCount - index - 1;
                    strip.UV.Matrix = new Matrix { M11 = StripCount, M22 = 1, OffsetX = -texel };
                }
                if (strip.DepthOrder != z)
                {
                    strip.DepthOrder = z;
                    Canvas.SetZIndex(strip.Surface, z + 1);
                }
                var top = Math.Min(left.Top, right.Top);
                var stripHeight = Math.Max(left.Bottom, right.Bottom) - top;
                if (stripHeight < .08)
                    continue;
                strip.Outline.StartPoint = new Point(0, (left.Top - top) / stripHeight);
                strip.TopRight.Point = new Point(1, (right.Top - top) / stripHeight);
                strip.BottomRight.Point = new Point(1, (right.Bottom - top) / stripHeight);
                strip.BottomLeft.Point = new Point(0, (left.Bottom - top) / stripHeight);
                strip.Pose.Matrix = new Matrix
                {
                    M11 = projectedWidth + .48,
                    M22 = stripHeight,
                    OffsetX = left.X - .24,
                    OffsetY = top
                };
                var normal = Math.Abs(Math.Cos((a.Angle + b.Angle) / 2));
                strip.Shade.Opacity = (1 - normal) * lift * (showsFront ? .23 : .16);
                strip.Sheen.Opacity = lift * .12 * Math.Pow(Math.Max(0, 1 - Math.Abs(normal - .42) / .32), 2);
            }
        }

        private double Interpolate(double from, double to) => from + (to - from) * phase;

        private static Image Artwork() => new() { Stretch = Stretch.Uniform };

        private static void Place(FrameworkElement element, Rect bounds)
        {
            element.Width = bounds.Width;
            element.Height = bounds.Height;
            Canvas.SetLeft(element, bounds.X);
            Canvas.SetTop(element, bounds.Y);
        }

        private static LinearGradientBrush ShadowBrush()
        {
            var brush = new LinearGradientBrush { StartPoint = new Point(0, .5), EndPoint = new Point(1, .5) };
            brush.GradientStops.Add(new GradientStop { Offset = 0, Color = Colors.Transparent });
            brush.GradientStops.Add(new GradientStop { Offset = .5, Color = Color.FromArgb(72, 0, 0, 0) });
            brush.GradientStops.Add(new GradientStop { Offset = 1, Color = Colors.Transparent });
            return brush;
        }
    }
}
