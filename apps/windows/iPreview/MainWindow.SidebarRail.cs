using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;

namespace IPreview;

public sealed partial class MainWindow
{
    private void ShowSidebarRailTheme(object sender, RoutedEventArgs args) =>
        ThemeButton.Flyout.ShowAt((FrameworkElement)sender, new FlyoutShowOptions { Placement = FlyoutPlacementMode.RightEdgeAlignedTop });

    private void PopulateSidebarRailSources(object sender, object args)
    {
        var menu = (MenuFlyout)sender;
        menu.Items.Clear();
        var sourceAlbums = sourceAlbumKeys.Where(key => key.RelativePath.Length > 0)
            .OrderBy(key => key.RelativePath, MediaSearch.NaturalName)
            .ToLookup(key => key.SourceId);
        foreach (var entry in SourceNavigation.Items.OfType<Navigation>().Where(row => row.Folder is null))
        {
            var folders = sourceAlbums[entry.Source!.Value];
            if (!folders.Any())
            {
                menu.Items.Add(SidebarRailItem(entry, current.Source == entry.Source));
                continue;
            }

            var source = new MenuFlyoutSubItem { Text = entry.Label };
            if (current.Source == entry.Source)
                source.Icon = new FontIcon { Glyph = "\uE73E" };
            source.Items.Add(SidebarRailItem(entry, current.Source == entry.Source && current.Folder is null, "打开媒体源"));
            source.Items.Add(new MenuFlyoutSeparator());
            foreach (var folder in folders)
            {
                var name = sourceAlbumIndex.DisplayNames.GetValueOrDefault(folder) ?? SourceRename.SplitPath(folder.RelativePath).Leaf;
                var destination = new Navigation(name, Source: folder.SourceId, Folder: folder.RelativePath + "/");
                source.Items.Add(SidebarRailItem(destination, current.Source == destination.Source && current.Folder == destination.Folder));
            }
            menu.Items.Add(source);
        }
        if (menu.Items.Count > 0)
            menu.Items.Add(new MenuFlyoutSeparator());
        var add = new MenuFlyoutItem { Text = "添加媒体源…", IsEnabled = !busy && catalog is not null };
        add.Click += ChooseSource;
        menu.Items.Add(add);
    }

    private void PopulateSidebarRailAlbums(object sender, object args)
    {
        var menu = (MenuFlyout)sender;
        menu.Items.Clear();
        foreach (var entry in AlbumNavigation.Items.OfType<Navigation>())
            menu.Items.Add(SidebarRailItem(entry, current.Album == entry.Album));
        if (menu.Items.Count == 0)
            menu.Items.Add(new MenuFlyoutItem { Text = "暂无合集", IsEnabled = false });
    }

    private MenuFlyoutItem SidebarRailItem(Navigation target, bool selected, string? label = null)
    {
        var item = new RadioMenuFlyoutItem { Text = label ?? target.Label, IsChecked = selected, IsEnabled = !busy };
        item.Click += (_, _) =>
        {
            if (!busy && (current.Source != target.Source || current.Folder != target.Folder || current.Album != target.Album))
                NavigateFromContent(target);
        };
        return item;
    }

    private void UpdateSidebarRailSelection()
    {
        Mark(SidebarRailLibraryButton, SidebarRailLibraryMarker, current.Source is null && current.Album is null);
        Mark(SidebarRailSourcesButton, SidebarRailSourcesMarker, current.Source is not null);
        Mark(SidebarRailAlbumsButton, SidebarRailAlbumsMarker, current.Album is not null);

        static void Mark(Button button, UIElement marker, bool active)
        {
            marker.Visibility = active ? Visibility.Visible : Visibility.Collapsed;
            AutomationProperties.SetItemStatus(button, active ? "当前" : "");
        }
    }
}
