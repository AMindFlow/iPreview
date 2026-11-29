using System;
using System.Diagnostics;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;
using Windows.UI.ViewManagement;
using Color = Windows.UI.Color;
using XamlPath = Microsoft.UI.Xaml.Shapes.Path;

namespace IPreview;

public sealed partial class AudioRecordDeck : UserControl
{
    private const double DiscCenterX = 184.0;
    private const double DiscCenterY = 176.0;
    private const double SpinDegreesPerSecond = 45.0;
    private const double PlayingTonearmAngle = 0.0;
    private const double PausedTonearmAngle = -23.0;

    public static readonly DependencyProperty ArtworkProperty = DependencyProperty.Register(
        nameof(Artwork), typeof(ImageSource), typeof(AudioRecordDeck),
        new PropertyMetadata(null, static (d, e) => ((AudioRecordDeck)d).OnArtworkChanged(e.NewValue as ImageSource)));

    public static readonly DependencyProperty IsPlayingProperty = DependencyProperty.Register(
        nameof(IsPlaying), typeof(bool), typeof(AudioRecordDeck),
        new PropertyMetadata(false, static (d, _) => ((AudioRecordDeck)d).OnIsPlayingChanged()));

    private readonly UISettings uiSettings = new();
    private readonly Stopwatch spinClock = new();
    private double frozenAngle;
    private bool isSpinning;
    private Storyboard? tonearmStoryboard;

    public AudioRecordDeck()
    {
        InitializeComponent();
        BuildBrushedGrain();
        BuildVinylGrooves();
        BuildVinylSpecular();
        Loaded += OnLoaded;
        Unloaded += OnUnloaded;
        UpdateTonearm(animate: false);
    }

    public ImageSource? Artwork
    {
        get => (ImageSource?)GetValue(ArtworkProperty);
        set => SetValue(ArtworkProperty, value);
    }

    public bool IsPlaying
    {
        get => (bool)GetValue(IsPlayingProperty);
        set => SetValue(IsPlayingProperty, value);
    }

    private bool ShouldAnimate => IsLoaded && uiSettings.AnimationsEnabled;

    private void OnLoaded(object sender, RoutedEventArgs e)
    {
        uiSettings.AnimationsEnabledChanged += OnAnimationsEnabledChanged;
        UpdateSpin();
        UpdateTonearm(animate: false);
    }

    private void OnUnloaded(object sender, RoutedEventArgs e)
    {
        uiSettings.AnimationsEnabledChanged -= OnAnimationsEnabledChanged;
        StopSpin();
        tonearmStoryboard?.Stop();
        tonearmStoryboard = null;
        TonearmRotate.Angle = IsPlaying ? PlayingTonearmAngle : PausedTonearmAngle;
    }

    private void OnAnimationsEnabledChanged(UISettings sender, UISettingsAnimationsEnabledChangedEventArgs args)
    {
        DispatcherQueue?.TryEnqueue(() =>
        {
            if (!IsLoaded)
                return;
            UpdateSpin();
            UpdateTonearm(animate: false);
        });
    }

    private void OnArtworkChanged(ImageSource? artwork)
    {
        ArtworkBrush.ImageSource = artwork;
        FallbackLabel.Visibility = artwork is null ? Visibility.Visible : Visibility.Collapsed;
    }

    private void OnIsPlayingChanged()
    {
        UpdateSpin();
        UpdateTonearm(animate: ShouldAnimate);
    }

    private void UpdateSpin()
    {
        if (IsPlaying && ShouldAnimate)
            StartSpin();
        else
            StopSpin();
    }

    private void StartSpin()
    {
        if (isSpinning)
            return;
        isSpinning = true;
        spinClock.Restart();
        CompositionTarget.Rendering += OnRendering;
    }

    private void StopSpin()
    {
        if (!isSpinning)
            return;
        frozenAngle = (frozenAngle + spinClock.Elapsed.TotalSeconds * SpinDegreesPerSecond) % 360.0;
        spinClock.Reset();
        isSpinning = false;
        CompositionTarget.Rendering -= OnRendering;
        LabelRotate.Angle = frozenAngle;
    }

    private void OnRendering(object? sender, object args)
    {
        if (!isSpinning)
            return;
        LabelRotate.Angle = (frozenAngle + spinClock.Elapsed.TotalSeconds * SpinDegreesPerSecond) % 360.0;
    }

    private void UpdateTonearm(bool animate)
    {
        var target = IsPlaying ? PlayingTonearmAngle : PausedTonearmAngle;
        var current = TonearmRotate.Angle;

        tonearmStoryboard?.Stop();
        tonearmStoryboard = null;

        if (!animate || Math.Abs(current - target) < 0.05)
        {
            TonearmRotate.Angle = target;
            return;
        }

        TonearmRotate.Angle = current;
        var animation = new DoubleAnimation
        {
            From = current,
            To = target,
            Duration = new Duration(TimeSpan.FromMilliseconds(450)),
            EasingFunction = new CubicEase { EasingMode = EasingMode.EaseInOut },
            EnableDependentAnimation = true
        };
        Storyboard.SetTarget(animation, TonearmRotate);
        Storyboard.SetTargetProperty(animation, "Angle");

        var storyboard = tonearmStoryboard = new Storyboard();
        storyboard.Children.Add(animation);
        storyboard.Completed += (_, _) =>
        {
            if (!ReferenceEquals(tonearmStoryboard, storyboard))
                return;
            storyboard.Stop();
            TonearmRotate.Angle = target;
            tonearmStoryboard = null;
        };
        storyboard.Begin();
    }

    private void BuildBrushedGrain()
    {
        const double width = 420.0;
        const double height = 324.0;
        const double cornerRadius = 15.0;

        for (var i = 0; i < 200; i++)
        {
            var y = 1.4 + i * 1.6;
            if (y >= height - 1.0)
                break;

            var inset = 1.2;
            if (y < cornerRadius)
            {
                var dy = cornerRadius - y;
                inset += cornerRadius - Math.Sqrt(Math.Max(0, cornerRadius * cornerRadius - dy * dy));
            }
            else if (y > height - cornerRadius)
            {
                var dy = y - (height - cornerRadius);
                inset += cornerRadius - Math.Sqrt(Math.Max(0, cornerRadius * cornerRadius - dy * dy));
            }

            if (width - inset * 2 <= 4)
                continue;

            var isBright = (i & 1) == 0;
            var mod = (i * 17 + 5) % 11;
            var alpha = (byte)Math.Round(((isBright ? 0.015 : 0.024) + mod * 0.0018) * 255.0);
            var color = isBright ? Color.FromArgb(alpha, 255, 255, 255) : Color.FromArgb(alpha, 0, 0, 0);

            BrushedGrainCanvas.Children.Add(new Line
            {
                X1 = inset,
                Y1 = y,
                X2 = width - inset,
                Y2 = y,
                Stroke = new SolidColorBrush(color),
                StrokeThickness = 0.72
            });
        }
    }

    private void BuildVinylGrooves()
    {
        var darkGapBrush = new SolidColorBrush(Color.FromArgb(115, 0, 0, 0));
        double[] pattern = [1.2, 0.42, 0.85, 0.50, 1.05, 0.36, 0.78];

        for (var step = 0; step <= 74; step++)
        {
            var r = 58.0 + step * 1.11;
            var isTrackGap = Math.Abs(r - 81.5) < 1.15 || Math.Abs(r - 104.5) < 1.15 || Math.Abs(r - 126.5) < 1.15;
            var ring = new Ellipse
            {
                Width = r * 2,
                Height = r * 2,
                StrokeThickness = isTrackGap ? 1.25 : 0.55
            };
            Canvas.SetLeft(ring, DiscCenterX - r);
            Canvas.SetTop(ring, DiscCenterY - r);

            if (isTrackGap)
            {
                ring.Stroke = darkGapBrush;
            }
            else
            {
                var alpha = (byte)Math.Round(0.052 * pattern[step % pattern.Length] * 255.0);
                ring.Stroke = new SolidColorBrush(Color.FromArgb(alpha, 255, 255, 255));
            }

            GroovesCanvas.Children.Add(ring);
        }

        // Subtle deadwax run-out groove
        const double runOutR = 53.5;
        var runOut = new Ellipse
        {
            Width = runOutR * 2,
            Height = runOutR * 2,
            Stroke = new SolidColorBrush(Color.FromArgb(6, 255, 255, 255)),
            StrokeThickness = 0.55
        };
        Canvas.SetLeft(runOut, DiscCenterX - runOutR);
        Canvas.SetTop(runOut, DiscCenterY - runOutR);
        GroovesCanvas.Children.Add(runOut);
    }

    private void BuildVinylSpecular()
    {
        // Upper-right split bow-tie specular reflection
        AddSpecularWedge(-64, 30, 12);
        AddSpecularWedge(-58, 20, 17);
        AddSpecularWedge(-53, 11, 17);
        AddSpecularWedge(-29, 19, 9);
        AddSpecularWedge(-25, 11, 14);

        // Opposing lower-left split bow-tie specular reflection
        AddSpecularWedge(116, 30, 8);
        AddSpecularWedge(123, 17, 13);
        AddSpecularWedge(151, 19, 6);
        AddSpecularWedge(155, 11, 10);
    }

    private void AddSpecularWedge(double startDegrees, double sweepDegrees, byte alpha)
    {
        const double innerRadius = 50.0;
        const double outerRadius = 143.5;

        var startRad = startDegrees * Math.PI / 180.0;
        var endRad = (startDegrees + sweepDegrees) * Math.PI / 180.0;

        var outerStart = new Point(DiscCenterX + outerRadius * Math.Cos(startRad), DiscCenterY + outerRadius * Math.Sin(startRad));
        var outerEnd = new Point(DiscCenterX + outerRadius * Math.Cos(endRad), DiscCenterY + outerRadius * Math.Sin(endRad));
        var innerEnd = new Point(DiscCenterX + innerRadius * Math.Cos(endRad), DiscCenterY + innerRadius * Math.Sin(endRad));
        var innerStart = new Point(DiscCenterX + innerRadius * Math.Cos(startRad), DiscCenterY + innerRadius * Math.Sin(startRad));

        var figure = new PathFigure
        {
            StartPoint = outerStart,
            IsClosed = true,
            IsFilled = true
        };
        figure.Segments.Add(new ArcSegment
        {
            Point = outerEnd,
            Size = new Size(outerRadius, outerRadius),
            SweepDirection = SweepDirection.Clockwise,
            IsLargeArc = sweepDegrees > 180.0
        });
        figure.Segments.Add(new LineSegment { Point = innerEnd });
        figure.Segments.Add(new ArcSegment
        {
            Point = innerStart,
            Size = new Size(innerRadius, innerRadius),
            SweepDirection = SweepDirection.Counterclockwise,
            IsLargeArc = sweepDegrees > 180.0
        });

        var geometry = new PathGeometry();
        geometry.Figures.Add(figure);

        SpecularCanvas.Children.Add(new XamlPath
        {
            Data = geometry,
            Fill = new SolidColorBrush(Color.FromArgb(alpha, 255, 255, 255))
        });
    }
}
