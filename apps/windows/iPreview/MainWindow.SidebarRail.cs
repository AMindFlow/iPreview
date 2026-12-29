using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;

namespace IPreview;

public sealed partial class MainWindow
{
    private readonly DispatcherTimer sidebarMenuTimer = new() { Interval = TimeSpan.FromMilliseconds(180) };
    private (FrameworkElement Anchor, Action Peek)? pendingSidebarMenu;
    private HoverFlyout? activeSidebarMenu;
    private HoverFlyout? sidebarSourcesHover;
    private HoverFlyout? sidebarAlbumsHover;
    private HoverFlyout? sidebarThemeHover;

    private void QueueSidebarRailMenu(object sender, PointerRoutedEventArgs args)
    {
        var anchor = (FrameworkElement)sender;
        QueueSidebarRailMenu(anchor, args, () => SidebarRailMenu(anchor).Peek());
    }

    private void QueueSidebarRailMenu(FrameworkElement anchor, PointerRoutedEventArgs args, Action peek)
    {
        if (sidebarWindowActive && !busy && args.GetCurrentPoint(anchor).PointerDeviceType == PointerDeviceType.Mouse)
        {
            pendingSidebarMenu = (anchor, peek);
            sidebarMenuTimer.Stop();
            sidebarMenuTimer.Start();
        }
    }

    private void CancelSidebarRailMenu(object sender, PointerRoutedEventArgs args)
    {
        if (ReferenceEquals(pendingSidebarMenu?.Anchor, sender))
            StopSidebarRailMenuDwell();
    }

    private void StopSidebarRailMenuDwell()
    {
        pendingSidebarMenu = null;
        sidebarMenuTimer.Stop();
    }

    private void CompleteSidebarMenuDwell(object? sender, object args)
    {
        var pending = pendingSidebarMenu;
        StopSidebarRailMenuDwell();
        if (pending is { } menu && menu.Anchor.IsLoaded && sidebarWindowActive && !busy && !LibraryOverlayVisible &&
            SidebarRail.Visibility == Visibility.Visible)
            menu.Peek();
    }

    private void OpenSidebarRailMenu(object sender, RoutedEventArgs args)
    {
        StopSidebarRailMenuDwell();
        if (!busy)
            SidebarRailMenu((FrameworkElement)sender).Toggle();
    }

    private HoverFlyout SidebarRailMenu(FrameworkElement anchor)
    {
        const FlyoutPlacementMode placement = FlyoutPlacementMode.RightEdgeAlignedTop;
        var menu = ReferenceEquals(anchor, SidebarRailSourcesButton) ?
            sidebarSourcesHover ??= new(SidebarRailSourcesButton, SidebarRailSourcesMenu, placement) :
            ReferenceEquals(anchor, SidebarRailAlbumsButton) ?
                sidebarAlbumsHover ??= new(SidebarRailAlbumsButton, SidebarRailAlbumsMenu, placement) :
                sidebarThemeHover ??= new(SidebarRailThemeButton, ThemeButton.Flyout, placement);

        if (!ReferenceEquals(activeSidebarMenu, menu))
        {
            activeSidebarMenu?.Hide();
            activeSidebarMenu = menu;
        }
        return menu;
    }

    private void CloseSidebarRailMenus()
    {
        StopSidebarRailMenuDwell();
        activeSidebarMenu?.Hide();
        activeSidebarMenu = null;
    }

    private void PopulateSidebarRailSources(object sender, object args)
    {
        var flyout = (Flyout)sender;
        var rows = SidebarRailRows(flyout, "添加媒体源…", ChooseSource);
        var sourceAlbums = sourceAlbumKeys.Where(key => key.RelativePath.Length > 0)
            .OrderBy(key => key.RelativePath, MediaSearch.NaturalName)
            .ToLookup(key => key.SourceId);
        foreach (var entry in SourceNavigation.Items.OfType<Navigation>().Where(row => row.Folder is null))
        {
            var folders = sourceAlbums[entry.Source!.Value];
            var hasAlbums = folders.Any();
            var row = SidebarRailRow(entry.Label, current.Source == entry.Source ? "\uE73E" : entry.Glyph,
                hasSubmenu: hasAlbums);
            if (!hasAlbums)
                row.Click += (_, _) => SelectSidebarRailEntry(flyout, entry);
            else
            {
                var submenu = new MenuFlyout();
                ToolTipService.SetToolTip(row, $"{entry.Label} · 展开专辑列表（{shortcuts[Shortcut.ExpandAlbums]}）");
                submenu.Items.Add(SidebarRailSubmenuItem(flyout, entry, "打开媒体源", current.Source == entry.Source && current.Folder is null));
                submenu.Items.Add(new MenuFlyoutSeparator());
                foreach (var folder in folders)
                {
                    var name = sourceAlbumIndex.DisplayNames.GetValueOrDefault(folder) ?? SourceRename.SplitPath(folder.RelativePath).Leaf;
                    var destination = new Navigation(name, Source: folder.SourceId, Folder: folder.RelativePath + "/");
                    submenu.Items.Add(SidebarRailSubmenuItem(flyout, destination, name,
                        current.Source == destination.Source && current.Folder == destination.Folder));
                }
                var menu = new HoverFlyout(row, submenu, FlyoutPlacementMode.RightEdgeAlignedTop);
                row.PointerEntered += (_, pointer) => QueueSidebarRailMenu(row, pointer, () =>
                {
                    if (flyout.IsOpen)
                        menu.Peek();
                });
                row.PointerExited += CancelSidebarRailMenu;
                row.Click += (_, _) =>
                {
                    StopSidebarRailMenuDwell();
                    menu.Open();
                };
                row.PreviewKeyDown += (_, key) =>
                {
                    if (Resolve(key, ShortcutScene.Sidebar) == Shortcut.ExpandAlbums)
                    {
                        key.Handled = true;
                        StopSidebarRailMenuDwell();
                        menu.Open();
                    }
                };
            }
            rows.Children.Add(row);
        }
    }

    private void PopulateSidebarRailAlbums(object sender, object args)
    {
        var flyout = (Flyout)sender;
        var rows = SidebarRailRows(flyout, "新建合集…", CreateAlbum);
        railSuggestions = new StackPanel();
        rows.Children.Add(railSuggestions);
        RenderRecommendations(railSuggestions, flyout);
        foreach (var entry in AlbumNavigation.Items.OfType<Navigation>())
        {
            var row = SidebarRailRow(entry.Label, current.Album == entry.Album ? "\uE73E" : "\uE7B8");
            row.Click += (_, _) => SelectSidebarRailEntry(flyout, entry);
            rows.Children.Add(row);
        }
    }

    private StackPanel SidebarRailRows(Flyout flyout, string addLabel, RoutedEventHandler addAction)
    {
        var add = SidebarRailRow(addLabel, "\uE710");
        add.IsEnabled = !busy && catalog is not null;
        add.Click += (sender, args) =>
        {
            flyout.Hide();
            addAction(sender, args);
        };

        var rows = new StackPanel();
        var scroll = new ScrollViewer
        {
            Content = rows,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollMode = ScrollMode.Disabled,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            MaxHeight = Math.Clamp(Root.ActualHeight - 110, 90, 480)
        };
        var panel = new StackPanel { Width = 232, Spacing = 4, XYFocusKeyboardNavigation = XYFocusKeyboardNavigationMode.Enabled };
        panel.Children.Add(add);
        panel.Children.Add(scroll);
        flyout.Content = panel;
        return rows;
    }

    private Button SidebarRailRow(string label, string glyph, bool hasSubmenu = false)
    {
        var content = new Grid { ColumnSpacing = 8 };
        content.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        content.ColumnDefinitions.Add(new ColumnDefinition());
        content.Children.Add(new FontIcon { Glyph = glyph, FontSize = 14 });
        var text = new TextBlock { Text = label, TextTrimming = TextTrimming.CharacterEllipsis };
        Grid.SetColumn(text, 1);
        content.Children.Add(text);
        if (hasSubmenu)
        {
            content.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var chevron = new FontIcon { Glyph = "\uE76C", FontSize = 10 };
            Grid.SetColumn(chevron, 2);
            content.Children.Add(chevron);
        }
        var button = new Button
        {
            Content = content,
            Style = (Style)Root.Resources["LibrarySubtleButton"],
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            IsEnabled = !busy
        };
        AutomationProperties.SetName(button, label);
        if (glyph == "\uE73E")
            AutomationProperties.SetItemStatus(button, "当前");
        return button;
    }

    private MenuFlyoutItem SidebarRailSubmenuItem(Flyout flyout, Navigation target, string label, bool selected)
    {
        var item = new RadioMenuFlyoutItem { Text = label, IsChecked = selected, IsEnabled = !busy };
        item.Click += (_, _) => SelectSidebarRailEntry(flyout, target);
        return item;
    }

    private void SelectSidebarRailEntry(Flyout flyout, Navigation target)
    {
        flyout.Hide();
        if (!busy && (current.Source != target.Source || current.Folder != target.Folder || current.Album != target.Album))
            NavigateFromContent(target);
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
