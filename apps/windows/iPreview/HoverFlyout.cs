using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;

namespace IPreview;

internal sealed class HoverFlyout
{
    private readonly FrameworkElement anchor;
    private readonly FlyoutBase flyout;
    private readonly FlyoutPlacementMode? placement;
    private bool openingFromHover;
    private bool transient;

    public HoverFlyout(FrameworkElement anchor, FlyoutBase flyout, FlyoutPlacementMode? placement = null)
    {
        this.anchor = anchor;
        this.flyout = flyout;
        this.placement = placement;
        flyout.Closed += OnClosed;
    }

    public bool IsOpen => flyout.IsOpen || openingFromHover;

    public void Peek(PointerRoutedEventArgs args)
    {
        if (args.GetCurrentPoint(anchor).PointerDeviceType == PointerDeviceType.Mouse)
            Peek();
    }

    public void Peek()
    {
        if (!IsOpen)
            Show(FlyoutShowMode.TransientWithDismissOnPointerMoveAway);
    }

    public void Open()
    {
        if (openingFromHover)
            return;
        if (!flyout.IsOpen)
            Show(FlyoutShowMode.Standard);
        else if (transient)
        {
            openingFromHover = true;
            flyout.Hide();
        }
    }

    public void Toggle()
    {
        if (flyout.IsOpen && !transient)
            Hide();
        else
            Open();
    }

    public void Hide()
    {
        openingFromHover = false;
        flyout.Hide();
    }

    private void OnClosed(object? sender, object args)
    {
        if (!openingFromHover)
        {
            transient = false;
            return;
        }
        openingFromHover = false;
        Show(FlyoutShowMode.Standard);
    }

    private void Show(FlyoutShowMode mode)
    {
        transient = mode != FlyoutShowMode.Standard;
        if (placement is { } alignment)
            flyout.ShowAt(anchor, new FlyoutShowOptions { Placement = alignment, ShowMode = mode });
        else
        {
            flyout.ShowMode = mode;
            flyout.ShowAt(anchor);
        }
    }
}
