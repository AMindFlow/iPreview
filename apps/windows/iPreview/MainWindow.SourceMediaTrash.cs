using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace IPreview;

public sealed partial class MainWindow
{
    private async Task ConfirmMediaTrashAsync(Media item)
    {
        if (busy || catalog is null || SelectingAlbumMembers || current.Album is not null)
            return;

        SetBusy(true);
        try
        {
            var target = Database.PrepareMediaTrash(item);
            var dialog = new ContentDialog
            {
                XamlRoot = Root.XamlRoot,
                RequestedTheme = Root.RequestedTheme,
                Title = "将文件移到回收站？",
                Content = new TextBlock
                {
                    Text = $"{item.FileName}\n将原文件移到回收站，保留合集引用。放回原位置后可重新扫描。",
                    TextWrapping = TextWrapping.Wrap,
                },
                PrimaryButtonText = "移到回收站",
                CloseButtonText = "取消",
                DefaultButton = ContentDialogButton.Close,
            };
            if (await dialog.ShowWithShortcutTipsAsync() != ContentDialogResult.Primary)
                return;

            Database.TrashMedia(target, WinRT.Interop.WindowNative.GetWindowHandle(this));
            Reload(item.Id);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidOperationException or COMException)
        {
            ShowNotice("无法回收文件", error.Message);
        }
        finally
        {
            SetBusy(false);
            FocusSelectedMedia();
        }
    }
}
