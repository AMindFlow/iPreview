using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;

namespace IPreview;

internal static class ContentDialogShortcutTips
{
    public static IAsyncOperation<ContentDialogResult> ShowWithShortcutTipsAsync(this ContentDialog dialog)
    {
        dialog.Opened += SetTips;
        return dialog.ShowAsync();
    }

    private static void SetTips(ContentDialog dialog, ContentDialogOpenedEventArgs args)
    {
        dialog.Opened -= SetTips;
        // WinUI owns the dialog commands, so decorate its default template buttons after opening.
        SetTemplateButtonTips(dialog, dialog);
    }

    private static void SetTemplateButtonTips(DependencyObject element, ContentDialog dialog)
    {
        if (ReferenceEquals(element, dialog.Content))
            return;
        if (element is Button { Content: string label } button)
        {
            var role = button.Name switch
            {
                "PrimaryButton" => ContentDialogButton.Primary,
                "SecondaryButton" => ContentDialogButton.Secondary,
                "CloseButton" => ContentDialogButton.Close,
                _ => ContentDialogButton.None
            };
            if (role == ContentDialogButton.Close && label.Length > 0)
            {
                var shortcut = dialog.DefaultButton == role ? "Esc / Enter" : "Esc";
                ToolTipService.SetToolTip(button, $"{label}（{shortcut}）");
            }
            else if (role != ContentDialogButton.None && role == dialog.DefaultButton && label.Length > 0)
                ToolTipService.SetToolTip(button, $"{label}（Enter）");
        }

        for (var index = 0; index < VisualTreeHelper.GetChildrenCount(element); index++)
            SetTemplateButtonTips(VisualTreeHelper.GetChild(element, index), dialog);
    }
}
