import AppKit
import SwiftUI
import UniformTypeIdentifiers
import iPreviewCore

struct LibraryView: View {
    @Binding var theme: LibraryTheme
    @Binding var settingsSheet: Bool
    @Binding var settingsPage: LibrarySettingsSheet.Page
    let sidebarCollapse: LibrarySidebarCollapse
    let model: LibraryModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var page = LibraryPage.library
    @ViewState private var sidebarVisibility: NavigationSplitViewVisibility = .all
    @ViewState private var sidebarWidth: CGFloat = 200
    @ViewState private var sidebarRevealed = false
    @ViewState private var sourcesExpanded = true
    @ViewState private var albumsExpanded = true
    @ViewState private var sidebarHover = SidebarHover()
    @ViewState private var choosingSourceDirectory = false
    @ViewState private var railFlyout: LibrarySidebarFlyoutKind?
    @ViewState private var railFlyoutFocused = false
    @ViewState private var railFlyoutLocked = false
    @ViewState private var railHoveredIcon: LibrarySidebarFlyoutKind?
    @ViewState private var railHoveredPanel = false
    @ViewState private var railAnchors: [LibrarySidebarFlyoutKind: CGRect] = [:]
    @ViewState private var railHoverTask: Task<Void, Never>?
    @ViewState private var selected: Int64?
    @ViewState private var selectedFolder: LibraryPage?
    @ViewState private var folderScroll = ScrollPosition()
    @ViewState private var folderViewport = CGRect.zero
    @ViewState private var folderCardSize = CGSize.zero
    @ViewState private var browseMode = MediaBrowseMode.list
    @ViewState private var mediaSort = MediaSort()
    @ViewState private var searchDomain: LibrarySearchDomain?
    @ViewState private var mediaToReveal: MediaReveal?
    @ViewState private var mergingRecommendation: PhotoRecommendation?
    @ViewState private var recommendationStack = SearchTagStackPresentation.closed
    @ViewState private var recommendationStatus = ""
    @ViewState private var recentlyHidden = Set<String>()
    @ViewState private var classifyingPhotos = false
    @ViewState private var recommendation: PhotoRecommendation?
    @ViewState private var recommendations: [PhotoRecommendation] = []
    @ViewState private var informationPhotos: [Media] = []
    @ViewState private var multiSelection: Set<Int64> = []
    @ViewState private var rangeAnchor: Int64?
    @ViewState private var creatingAlbum = false
    @ViewState private var albumDeletion: AlbumDeletion?
    @ViewState private var sourceDeletion: SourceDeletion?
    @State private var scanReportSource: Source?
    @ViewState private var mediaTrash: MediaTrashConfirmation?
    @ViewState private var removalInFlight: MediaRemovalSelection?
    @ViewState private var clearedMediaID: Int64?
    @ViewState private var browserPresentation: BrowserPresentation?
    @ViewState private var pendingSourceShortcuts: [PendingSourceShortcut] = []
    @ViewState private var sourceActionRunning = false
    @State private var reconnectPlan: SourceReconnectPlan?
    @State private var cleanupPlan: SourceCleanupPlan?
    @ViewState private var revealedSource: Int64?
    @ViewState private var organizationTarget: AlbumOrganizationTarget?
    @ViewState private var editSourceName: SourceNameEdit?
    @ViewState private var titleEdit: LibraryTitleEdit?
    @ViewState private var titleDraft = ""
    @ViewState private var titleSelection: TextSelection?
    @ViewState private var addAlbumMedia: VirtualAlbum?
    @ViewState private var mediaMetadata: Media?
    @ViewState private var backupSaved = false
    @ViewState private var removalSelection: Set<Int64>?
    @ViewState private var albumOrder = AlbumOrderDrag()
    @ViewState private var preview: PreviewSession?
    @ViewState private var videoWorkPreview: VideoWorkPreviewSession?
    @ViewState private var audio = AudioPlaybackSession()
    @FocusState private var focus: Focus?
    @FocusState private var focusedSidebarFavorite: SourceAlbumKey?
    @FocusState private var focusedRailIcon: LibrarySidebarFlyoutKind?

    enum Focus: Hashable { case browser, searchQuery, searchResults, title }

    private struct AlbumDeletion {
        let album: VirtualAlbum
        let dataVersion: Int64
    }

    private struct SourceDeletion {
        let source: Source
        let dataVersion: Int64
    }

    private struct MediaReveal: Equatable {
        let id: Int64
        var centered = true
        var waitsForOrder = false
        var relativePath: String?
    }

    private struct MediaRemovalSelection {
        let page: LibraryPage
        let targetID: Int64
        let orderedIDs: [Int64]

        func neighbor(in visibleItems: [Media]) -> Int64? {
            guard let index = orderedIDs.firstIndex(of: targetID) else { return nil }
            let visible = Set(visibleItems.map(\.id))
            return orderedIDs.suffix(from: index + 1).first(where: visible.contains)
                ?? orderedIDs.prefix(upTo: index).reversed().first(where: visible.contains)
        }
    }

    private struct MediaTrashConfirmation {
        let target: SourceMediaTrashTarget
        let selection: MediaRemovalSelection
    }

    private struct BrowserPresentation: Equatable {
        let page: LibraryPage
        let items: [Media]
    }

    private enum SourceShortcut { case remove, history(HistoryDirection) }

    private struct PendingSourceShortcut {
        let kind: SourceShortcut
        var page: LibraryPage
        let windowNumber: Int
    }

    private var libraryOverlayShown: Bool { preview != nil || videoWorkPreview != nil || searchDomain != nil }
    private var showsCompactSidebar: Bool { sidebarVisibility == .detailOnly && sidebarCollapse == .compact }
    private var showsFullSidebar: Bool { sidebarVisibility != .detailOnly || sidebarRevealed }
    private var mayRevealSidebar: Bool {
        sidebarVisibility == .detailOnly && sidebarCollapse == .hidden
            && canChooseFolder && titleEdit == nil && !backupSaved
    }
    private var canToggleSidebar: Bool { !libraryOverlayShown && !settingsSheet }
    private static let compactSidebarWidth: CGFloat = 56
    private nonisolated static let railCoordinateSpace = "library-compact-rail"

    private var canChooseFolder: Bool {
        model.canManageBackups && !choosingSourceDirectory && !libraryOverlayShown && model.inspection == nil && model.error == nil
            && !creatingAlbum && !classifyingPhotos && mergingRecommendation == nil && albumDeletion == nil && sourceDeletion == nil && mediaTrash == nil && editSourceName == nil && addAlbumMedia == nil
            && reconnectPlan == nil && cleanupPlan == nil && scanReportSource == nil
            && organizationTarget == nil && mediaMetadata == nil && !settingsSheet && model.compatibilityNotice == nil
    }

    private var canChangeBrowseMode: Bool {
        canChooseFolder && titleEdit == nil && model.contentScope(for: page).folders.isEmpty
    }

    private var mediaBrowseSort: Binding<MediaSort> {
        Binding(get: { mediaSort }, set: { sort in
            guard sort != mediaSort else { return }
            mediaSort = sort
            if let selected {
                mediaToReveal = MediaReveal(id: selected, centered: false, waitsForOrder: true)
            }
        })
    }

    private var searchActions: LibrarySearchActions {
        guard preview == nil, videoWorkPreview == nil, titleEdit == nil, editSourceName == nil,
              !creatingAlbum, !classifyingPhotos, albumDeletion == nil, sourceDeletion == nil, mediaTrash == nil,
              addAlbumMedia == nil, organizationTarget == nil, mediaMetadata == nil, !settingsSheet,
              model.inspection == nil, model.error == nil,
              reconnectPlan == nil, cleanupPlan == nil, scanReportSource == nil else {
            return LibrarySearchActions(show: nil)
        }
        return LibrarySearchActions(show: showSearch)
    }

    var body: some View {
        @Bindable var model = model
        backupLibraryContent
        .onChange(of: settingsSheet) { _, open in
            if !open { focusBrowser() }
        }
        .onDisappear { audio.stopTrack() }
        .task(id: recommendationScan, priority: .utility) {
            guard recommendationScan != nil else { return }
            recentlyHidden.removeAll()
            recommendations = []
            recommendationStatus = "正在整理推荐…"
            await model.loadRecommendations { groups, status in
                recommendations = recentlyHidden.isEmpty ? groups : groups.filter { !recentlyHidden.contains($0.resultKey) }
                recommendationStatus = status
            }
        }
        .task {
            await model.start()
            await model.monitorAutomaticBackups()
        }
        .task {
            await model.monitorSources { canChooseFolder && titleEdit == nil }
        }
        .sheet(item: $model.inspection) { inspection in
            ImportSheet(inspection: inspection) { candidate, displayName in
                Task {
                    await model.register(inspection, candidate: candidate, displayName: displayName)
                    if let imported = model.snapshot.sources.first(where: { $0.path == inspection.root.path }) {
                        navigate(.source(imported.id))
                    }
                }
            }
        }
        .sheet(item: $scanReportSource, onDismiss: focusBrowser) { source in
            if let summary = model.scanSummaries[source.id] {
                VStack(alignment: .leading, spacing: 16) {
                    Text("\(source.name) · 扫描结果").font(.title2.weight(.semibold))
                    SourceScanSummaryView(summary: summary)
                    Button("完成") { scanReportSource = nil }
                        .keyboardShortcut(.defaultAction)
                        .help("完成（↩）")
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(24)
                .frame(width: 460)
            }
        }
        .sheet(item: $reconnectPlan, onDismiss: focusBrowser) { plan in
            SourceMaintenanceSheet(title: "重连「\(plan.source.name)」", path: plan.directory.path,
                                   summary: "匹配 \(plan.matchingCount) 项，失联 \(plan.missingPaths.count) 项。",
                                   paths: plan.missingPaths, action: "重连") {
                reconnectPlan = nil
                Task { await model.reconnect(plan) }
            }
        }
        .sheet(item: $cleanupPlan, onDismiss: focusBrowser) { plan in
            SourceMaintenanceSheet(title: "清理「\(plan.source.name)」的失效索引", path: nil,
                                   summary: "清理 \(plan.paths.count) 条索引、\(plan.collectionReferences) 条合集引用、\(plan.coverReferences) 条封面引用、\(plan.photoCorrections) 条照片修正和 \(plan.personReferences) 处人脸归属。原始文件保持原状。",
                                   paths: plan.paths, action: "清理") {
                cleanupPlan = nil
                Task { await model.cleanMissing(plan) }
            }
        }
        .sheet(item: $mergingRecommendation) { group in
            MergeRecommendationSheet(group: group, albums: model.snapshot.albums) { target in
                let ids = model.snapshot.media.filter { group.members.contains($0.id) }.map(\.id)
                Task {
                    if await model.add(mediaIDs: ids, to: target) { navigate(.virtual(target)) }
                }
            }
        }
        .sheet(isPresented: $classifyingPhotos, onDismiss: {
            recommendation = nil
            informationPhotos = []
            if preview == nil { focusBrowser() }
        }) {
            if let catalog = model.catalog {
                PhotoLibrarySheet(catalog: catalog, media: informationPhotos.isEmpty ? model.snapshot.media : informationPhotos,
                                  albums: model.snapshot.albums, recommendation: recommendation,
                                  editingDirectly: !informationPhotos.isEmpty) { name, ids, destination in
                    let target: Int64?
                    if let destination {
                        target = await model.add(mediaIDs: ids, to: destination) ? destination : nil
                    } else {
                        target = await model.createAlbum(named: name, mediaIDs: ids)
                    }
                    classifyingPhotos = false
                    if let target { navigate(.virtual(target)) }
                }
            }
        }
        .sheet(isPresented: $creatingAlbum, onDismiss: focusBrowser) {
            NewAlbumSheet { name in
                Task {
                    if let id = await model.createAlbum(named: name) {
                        navigate(.virtual(id))
                    }
                }
            }
        }
        .sheet(item: $editSourceName, onDismiss: focusBrowser) { edit in
            SourceNameSheet(edit: edit) { name in
                try await renameSourceItem(edit, to: name)
            }
        }
        .sheet(item: $organizationTarget, onDismiss: focusBrowser) { target in
            SourceAlbumOrganizationSheet(target: target, model: model)
        }
        .sheet(item: $addAlbumMedia) { album in
            AlbumMediaPicker(album: album, model: model)
        }
        .sheet(item: $mediaMetadata, onDismiss: {
            if preview == nil, videoWorkPreview == nil { focusBrowser() }
        }) { media in
            MediaMetadataSheet(media: media, model: model)
        }
        .alert("删除合集", isPresented: Binding(
            get: { albumDeletion != nil },
            set: { if !$0 { albumDeletion = nil } }
        ), presenting: albumDeletion) { target in
            Button("取消", role: .cancel) { focusBrowser() }
                .keyboardShortcut(.defaultAction)
                .help("取消（↩）")
            Button("删除合集", role: .destructive) {
                Task {
                    let albumID = target.album.id
                    let deleted = await model.delete(albumID: albumID, expectedDataVersion: target.dataVersion)
                    if page == .virtual(albumID), deleted || !model.snapshot.albums.contains(where: { $0.id == albumID }) {
                        navigate(.library)
                    }
                }
            }
        } message: { target in
            Text("将删除「\(target.album.name)」及其中的媒体引用。原始媒体文件会保留。")
        }
        .alert("删除媒体源", isPresented: Binding(
            get: { sourceDeletion != nil },
            set: { if !$0 { sourceDeletion = nil } }
        ), presenting: sourceDeletion) { target in
            Button("取消", role: .cancel) { focusBrowser() }
                .keyboardShortcut(.defaultAction)
                .help("取消（↩）")
            Button("删除媒体源", role: .destructive) {
                Task {
                    let source = target.source
                    let deleted = await model.deleteSource(source, expectedDataVersion: target.dataVersion)
                    if page.sourceID == source.id, deleted || !model.snapshot.sources.contains(where: { $0.id == source.id }) {
                        navigate(.library)
                    }
                }
            }
        } message: { target in
            Text("将删除「\(target.source.name)」的索引、照片修正、人物分组信息、专辑组织设置及其在合集中的媒体引用。原始文件会保留。")
        }
        .alert("将文件移到废纸篓？", isPresented: Binding(
            get: { mediaTrash != nil },
            set: { if !$0 { mediaTrash = nil } }
        ), presenting: mediaTrash) { confirmation in
            Button("取消", role: .cancel) {}
                .keyboardShortcut(.defaultAction)
                .help("取消（↩）")
            Button("移到废纸篓", role: .destructive) {
                runMediaRemoval(confirmation.selection) { await model.trashMedia(confirmation.target) }
            }
        } message: { confirmation in
            Text("\(confirmation.target.media.name)\n将原文件移到废纸篓，合集引用保留。可撤销此次回收。")
        }
        .alert("无法完成操作", isPresented: Binding(
            get: { model.error != nil },
            set: { if !$0 { model.error = nil } }
        )) {
            Button("好") { model.error = nil }
        } message: {
            Text(model.error ?? "")
        }
    }

    private var backupLibraryContent: some View {
        libraryContent
            .alert("旧版资料库", isPresented: Binding(
                get: { model.compatibilityNotice != nil },
                set: { if !$0 { model.compatibilityNotice = nil } }
            ), presenting: model.compatibilityNotice) { notice in
                Button("备份旧库…") { saveOldCatalog(notice) }
                Button("关闭", role: .cancel) { }
            } message: { notice in
                Text(compatibilityInstructions(notice))
            }
            .alert("旧库快照已保存", isPresented: $backupSaved) {
                Button("好") { }
            }
    }

    private func libraryNavigation(_ scope: ContentScope) -> some View {
        NavigationSplitView(columnVisibility: $sidebarVisibility) {
            // AppKit still owns the native split, toolbar material and divider. The one
            // live sidebar scroll view is drawn above this slot and above the browser on reveal.
            Color.clear
                .accessibilityHidden(true)
                .navigationSplitViewColumnWidth(min: 170, ideal: 200, max: 260)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    if sidebarVisibility != .detailOnly && width > 0 { sidebarWidth = width }
                }
                .toolbar(removing: .sidebarToggle)
        } detail: {
            HStack(spacing: 0) {
                if showsCompactSidebar {
                    Spacer(minLength: 0)
                        .frame(width: Self.compactSidebarWidth)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 0) {
                    header(scope)
                    content(scope)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(LibraryTitleBarClearance())
            }
            .accessibilityHidden(libraryOverlayShown)
            .disabled(videoWorkPreview != nil)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationSplitViewStyle(.balanced)
        .background {
            LibrarySidebarEdge(enabled: mayRevealSidebar, revealed: sidebarRevealed,
                               width: sidebarWidth, holdsOpen: focusedSidebarFavorite != nil,
                               change: showTemporarySidebar)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityHidden(true)
        }
        .overlay(alignment: .topLeading) {
            sidebarLayers(scope)
                .clipped()
        }
        .onChange(of: mayRevealSidebar) { _, enabled in
            if !enabled { showTemporarySidebar(false) }
        }
        .onChange(of: showsCompactSidebar) { _, visible in
            if !visible { dismissRailFlyout() }
        }
        .onChange(of: libraryOverlayShown || settingsSheet) { _, blocked in
            if blocked { dismissRailFlyout() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            dismissRailFlyout()
            sidebarHover.move(to: nil)
            recommendationStack = .closed
        }
        .onKeyPress(phases: .down) { press in
            if recommendationStack.isExpanded, ShortcutAction.railDismiss.matches(press) {
                recommendationStack = .dismissed
                return .handled
            }
            guard (railFlyout != nil || sidebarRevealed), ShortcutAction.railDismiss.matches(press) else {
                return .ignored
            }
            if railFlyout != nil {
                dismissRailFlyout(returnFocus: railFlyoutFocused)
                return .handled
            }
            if sidebarRevealed {
                showTemporarySidebar(false)
                return .handled
            }
            return .ignored
        }
        .focusedSceneValue(\.libraryBrowseMode, canChangeBrowseMode ? $browseMode : nil)
        .focusedSceneValue(\.libraryImmersiveAction, immersiveAction(in: scope))
        .focusedSceneValue(\.librarySearchActions, searchActions)
        .focusedSceneValue(\.libraryImportAction, canChooseFolder ? chooseFolder : nil)
        .focusedSceneValue(\.libraryMetadataAction, metadataAction(in: scope))
        .focusedSceneValue(\.libraryMediaRemoval, removalCommand(in: scope))
        .focusedSceneValue(\.libraryUndoAction, historyCommands)
        .onChange(of: canReceiveSourceShortcuts) { _, allowed in
            if !allowed { pendingSourceShortcuts.removeAll() }
        }
    }

    private func sidebarLayers(_ scope: ContentScope) -> some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                sidebar(scope)
                    .frame(maxHeight: .infinity)
                sidebarFooter
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: sidebarWidth)
            .background {
                if sidebarVisibility == .detailOnly {
                    Rectangle().fill(.regularMaterial)
                        .shadow(color: .black.opacity(0.16), radius: 10, x: 3)
                }
            }
            .modifier(LibrarySidebarSlide(visible: showsFullSidebar, width: sidebarWidth))
            .disabled(!showsFullSidebar || videoWorkPreview != nil)
            .accessibilityHidden(!showsFullSidebar || libraryOverlayShown)

            compactSidebar
                .frame(width: Self.compactSidebarWidth)
                .frame(maxHeight: .infinity)
                .background(.bar)
                .overlay(alignment: .trailing) { Divider().allowsHitTesting(false) }
                .modifier(LibrarySidebarSlide(visible: showsCompactSidebar, width: Self.compactSidebarWidth))
                .disabled(!showsCompactSidebar)
                .accessibilityHidden(!showsCompactSidebar || libraryOverlayShown)

            if let kind = railFlyout, showsCompactSidebar, !libraryOverlayShown {
                railPanel(kind)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .coordinateSpace(name: Self.railCoordinateSpace)
    }

    private var libraryWithCommands: some View {
        let backupAction: @MainActor () -> Void = { showSettings(.backup) }
        let settingsAction: @MainActor () -> Void = { showSettings() }
        let sidebarCommand = canToggleSidebar
            ? LibrarySidebarCommand(collapsed: sidebarVisibility == .detailOnly, toggle: toggleSidebar) : nil
        return libraryNavigation(model.contentScope(for: page))
            .focusedSceneValue(\.libraryBackupAction, canChooseFolder ? backupAction : nil)
            .focusedSceneValue(\.librarySettingsAction, canChooseFolder ? settingsAction : nil)
            .focusedSceneValue(\.librarySidebarCommand, sidebarCommand)
    }

    private var libraryContent: some View {
        libraryWithCommands
        .toolbarBackgroundVisibility(preview == nil ? .automatic : .hidden, for: .windowToolbar)
        .background {
            LibraryTitleBarControls(sidebarWidth: sidebarVisibility == .detailOnly ? nil : sidebarWidth,
                                    controls: windowControls)
                .frame(width: 0, height: 0)
            if let preview {
                PreviewWindowChrome(session: preview)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
        }
        .overlay {
            if organizationTarget != nil {
                Color.black.opacity(0.20).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .overlay {
            if let searchDomain {
                LibrarySearchPanel(index: model.searchIndex, revision: model.searchRevision, page: page,
                                   sourceAlbums: model.sourceAlbumIndex,
                                   albumMembers: Set(page.virtualMembers(in: model.snapshot)),
                                   domain: searchDomain, isPreviewing: preview != nil,
                                   closingPreviewSelection: preview?.closingSelection, focus: $focus,
                                   switchDomain: { showSearch(searchDomain == .global ? .current : .global) },
                                   dismiss: dismissSearch, open: openSearchResult) { item, results in
                    open(item, among: results, layout: .list)
                }
                .allowsHitTesting(preview == nil)
                .accessibilityHidden(preview != nil)
            }
        }
        .overlay {
            if let videoWorkPreview {
                VideoWorkPreview(session: videoWorkPreview, revision: model.revision) {
                    self.videoWorkPreview = nil
                    focusBrowser()
                }
            }
        }
        .onChange(of: model.snapshot.videoWorks) { _, works in
            guard let videoWorkPreview, !works.contains(videoWorkPreview.work) else { return }
            self.videoWorkPreview = nil
            focusBrowser()
        }
        .onChange(of: model.snapshot.media) { _, media in
            audio.refreshCatalog(media)
        }
        .onChange(of: preview?.media.kind) { _, kind in
            if kind != .audio { audio.leavePreview() }
        }
        .overlayPreferenceValue(PreviewOriginKey.self) { origins in
            if let preview {
                if preview.media.kind == .audio {
                    let album = AudioAlbum(track: preview.media, ordered: preview.items, indexed: model.snapshot.media)
                    AudioAlbumPreview(session: preview, album: album, audio: audio) { selection in
                        if searchDomain == nil,
                           model.contentScope(for: page).items.contains(where: { $0.id == selection }) {
                            selected = selection
                            mediaToReveal = MediaReveal(id: selection)
                        }
                        self.preview = nil
                        focus = searchDomain == nil ? .browser : .searchResults
                    }
                    .id(preview.selection)
                } else {
                    GeometryReader { geometry in
                        let thumbnail: (Int64) -> PreviewThumbnail? = { id in
                            guard searchDomain == nil else { return nil }
                            return origins.thumbnail(for: id, in: geometry)
                        }
                        MediaPreview(session: preview, thumbnail: thumbnail) { selection, hasThumbnail in
                            if searchDomain == nil {
                                selected = selection
                                if !hasThumbnail { mediaToReveal = MediaReveal(id: selection) }
                            }
                        } close: {
                            self.preview = nil
                            focus = searchDomain == nil ? .browser : .searchResults
                        }
                        .id(preview.selection)
                    }
                }
            }
        }
    }

    private var windowControls: some View {
        LibraryThemeButton(theme: $theme)
            .disabled(libraryOverlayShown || showsCompactSidebar)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .frame(height: LibraryTitleBarLayout.buttonSize)
            .opacity(preview == nil && !showsCompactSidebar ? 1 : 0)
            .allowsHitTesting(!showsCompactSidebar)
            .accessibilityHidden(libraryOverlayShown || showsCompactSidebar)
    }

    private var sidebarFooter: some View {
        HStack(alignment: .bottom, spacing: 8) {
            VStack(spacing: 5) {
                sidebarToggle(compact: false)
                settingsButton(compact: false)
            }
            backgroundAudioPlayer(collapsed: false)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private func backgroundAudioPlayer(collapsed: Bool) -> some View {
        if audio.playsInBackground, let track = audio.track, let album = audio.album {
            AudioMiniPlayer(audio: audio, track: track, album: album, collapsed: collapsed, open: openBackgroundAudio)
                .disabled(libraryOverlayShown)
        }
    }

    private func settingsButton(compact: Bool) -> some View {
        Button { showSettings() } label: {
            if compact {
                compactSidebarIcon("设置", symbol: "gearshape", active: false)
            } else {
                Image(systemName: "gearshape")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: LibraryTitleBarLayout.buttonSize, height: LibraryTitleBarLayout.buttonSize)
            }
        }
        .buttonStyle(LibraryIconButtonStyle())
        .accessibilityLabel("设置")
        .accessibilityIdentifier("library-settings")
        .help("设置（\(ShortcutAction.settings.label)）")
        .disabled(!canChooseFolder)
    }

    private func sidebarToggle(compact: Bool) -> some View {
        let collapsed = sidebarVisibility == .detailOnly
        let glyphWidth: CGFloat = compact ? 20 : 16
        let glyphHeight: CGFloat = compact ? 15 : 12
        let title: LocalizedStringKey = collapsed ? "展开侧边栏" : "收起侧边栏"
        return Button(action: toggleSidebar) {
            RoundedRectangle(cornerRadius: 2.5)
                .strokeBorder(lineWidth: 1.25)
                .frame(width: glyphWidth, height: glyphHeight)
                .overlay(alignment: .leading) {
                    Capsule()
                        .frame(width: 1.25, height: collapsed ? 5 : glyphHeight)
                        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: collapsed)
                        .padding(.leading, 4.5)
                }
                .frame(width: compact ? 44 : LibraryTitleBarLayout.buttonSize,
                       height: compact ? 40 : LibraryTitleBarLayout.buttonSize)
        }
        .buttonStyle(LibraryIconButtonStyle())
        .accessibilityLabel(title)
        .accessibilityIdentifier("sidebar-toggle")
        .help(collapsed ? "展开侧边栏（\(ShortcutAction.toggleSidebar.label)）" : "收起侧边栏（\(ShortcutAction.toggleSidebar.label)）")
        .disabled(!canToggleSidebar)
    }

    private func toggleSidebar() {
        if sidebarVisibility != .detailOnly { clearSidebarFocus() }
        if focusedRailIcon != nil || railFlyoutFocused {
            focusedRailIcon = nil
            focusBrowser()
        }
        sidebarVisibility = sidebarVisibility == .detailOnly ? .all : .detailOnly
        sidebarRevealed = false
        dismissRailFlyout()
    }

    private func clearSidebarFocus() {
        revealedSource = nil
        if focusedSidebarFavorite != nil {
            focusedSidebarFavorite = nil
            focusBrowser()
        }
    }

    private func showTemporarySidebar(_ visible: Bool) {
        guard !visible || mayRevealSidebar else { return }
        if !visible && sidebarRevealed { clearSidebarFocus() }
        sidebarRevealed = visible
    }

    private var compactSidebar: some View {
        VStack(spacing: 4) {
            Button { navigate(.library) } label: {
                compactSidebarIcon("媒体库", symbol: "photo.on.rectangle.angled", active: page == .library)
            }
            .buttonStyle(LibraryIconButtonStyle())
            .accessibilityLabel("媒体库")
            .accessibilityAddTraits(page == .library ? .isSelected : [])
            .help("媒体库")
            Button { showSearch(.global) } label: {
                compactSidebarIcon("全局搜索", symbol: "magnifyingglass", active: false)
            }
            .buttonStyle(LibraryIconButtonStyle())
            .accessibilityIdentifier("show-global-search")
            .help("搜索所有媒体源（\(ShortcutAction.searchGlobal.label)）")
            railFlyoutButton(.sources, symbol: "folder", active: page.sourceID != nil)
            railFlyoutButton(.albums, symbol: "square.stack", active: currentAlbumID != nil)

            Spacer(minLength: 5)
            railFlyoutButton(.themes, symbol: theme.symbol, active: false)
            backgroundAudioPlayer(collapsed: true)
            sidebarToggle(compact: true)
            settingsButton(compact: true)
        }
        .padding(.top, 8)
        .padding(.bottom, 10)
        .disabled(libraryOverlayShown)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("简洁侧边栏")
        .accessibilityIdentifier("compact-sidebar")
    }

    private var globalSearchButton: some View {
        Button { showSearch(.global) } label: {
            Image(systemName: "magnifyingglass")
                .frame(width: 27, height: 27)
        }
        .buttonStyle(LibraryIconButtonStyle())
        .accessibilityLabel("全局搜索")
        .accessibilityIdentifier("show-global-search")
        .help("搜索所有媒体源（\(ShortcutAction.searchGlobal.label)）")
    }

    private func railFlyoutButton(_ kind: LibrarySidebarFlyoutKind, symbol: String, active: Bool) -> some View {
        let title = kind == .themes ? "主题：\(theme.title)" : kind.title
        return Button {
            if isRailPointerClick, focusedRailIcon != nil {
                focusedRailIcon = nil
                focusBrowser()
            }
            if kind == .themes && !NSEvent.modifierFlags.contains(.option) {
                theme = theme.next
                dismissRailFlyout()
            } else {
                toggleRailFlyout(kind, keyboard: false)
            }
        } label: {
            compactSidebarIcon(title, symbol: symbol, active: active || railFlyout == kind)
        }
        .buttonStyle(LibraryIconButtonStyle())
        .focusable(interactions: .activate)
        .focused($focusedRailIcon, equals: kind)
        .accessibilityLabel(title)
        .accessibilityValue(railFlyout == kind ? "已展开" : "")
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(railFlyout == kind ? "" : railHelp(title, kind: kind))
        .accessibilityAction(named: Text("打开\(kind.title)列表")) {
            toggleRailFlyout(kind, keyboard: true)
        }
        .onKeyPress(phases: .down) { press in
            guard ShortcutAction.railExpand.matches(press) || ShortcutAction.railReturn.matches(press)
                || ShortcutAction.railSpace.matches(press) else { return unusedButtonKey(press) }
            toggleRailFlyout(kind, keyboard: true)
            return .handled
        }
        .onHover { hovering in updateRailHover(kind, hovering: hovering) }
        .onGeometryChange(for: CGRect.self) { geometry in
            geometry.frame(in: .named(Self.railCoordinateSpace))
        } action: { rect in
            railAnchors[kind] = rect
        }
    }

    private func railPanel(_ kind: LibrarySidebarFlyoutKind) -> some View {
        let panel = LibrarySidebarFlyout(kind: kind, action: railAddAction(kind), rows: railRows(kind),
                                         takesKeyboardFocus: railFlyoutFocused,
                                         dismiss: { dismissRailFlyout(returnFocus: true) },
                                         hover: updateRailPanelHover)
        return GeometryReader { geometry in
            let height = min(panel.naturalHeight, max(1, geometry.size.height - 16))
            let y = min(max(8, railAnchors[kind]?.minY ?? 8), max(8, geometry.size.height - height - 8))
            panel
                .id(kind)
                .frame(height: height)
                .background {
                    if railFlyoutLocked {
                        OutsideClickBoundary {
                            if railFlyout == kind { dismissRailFlyout() }
                        }
                        .allowsHitTesting(false)
                    }
                }
                .offset(x: Self.compactSidebarWidth, y: y)
                .transition(reduceMotion ? .identity : .asymmetric(
                    insertion: .offset(x: -4).combined(with: .opacity), removal: .opacity))
        }
    }

    private var isRailPointerClick: Bool {
        let type = NSApp.currentEvent?.type
        return type == .leftMouseDown || type == .leftMouseUp
    }

    private func railRows(_ kind: LibrarySidebarFlyoutKind) -> [LibrarySidebarFlyout.Row] {
        switch kind {
        case .sources:
            var rows = model.snapshot.sources.map { source in
                let selected = page == .source(source.id)
                return LibrarySidebarFlyout.Row(id: "source-\(source.id)", title: source.name,
                                                 symbol: selected ? "checkmark" : source.layout.sidebarSymbol,
                                                 selected: selected) {
                    dismissRailFlyout()
                    navigate(.source(source.id))
                }
            }
            if let sourceID = page.sourceID {
                let albums = model.sourceAlbumKeys.filter { $0.sourceID == sourceID && !$0.relativePath.isEmpty }.sorted {
                    compareNaturally($0.relativePath, $1.relativePath) == .orderedAscending
                }
                rows += albums.enumerated().map { index, album in
                    let destination = LibraryPage.folder(sourceID, album.relativePath)
                    let title = model.sourceAlbumIndex.displayNames[album]
                        ?? String(album.relativePath.split(separator: "/").last!)
                    return LibrarySidebarFlyout.Row(id: "folder-\(album.relativePath)", title: title,
                                                     symbol: page == destination ? "checkmark" : "photo.on.rectangle",
                                                     selected: page == destination,
                                                     section: index == 0 ? "当前来源的专辑" : nil) {
                        dismissRailFlyout()
                        navigate(destination)
                    }
                }
            }
            return rows
        case .albums:
            let recommended = LibrarySidebarFlyout.Row(id: "recommendations", title: "推荐合集 · 全部照片",
                                                       symbol: "sparkles") { openRecommendation(nil) }
            let suggestions = recommendations.map { group in
                LibrarySidebarFlyout.Row(id: "auto-" + group.id, title: group.name, symbol: "sparkles",
                                         suggestion: recommendationRow(group)) { openRecommendation(group) }
            }
            return model.snapshot.albums.map { album in
                let selected = page == .virtual(album.id)
                return LibrarySidebarFlyout.Row(id: "album-\(album.id)", title: album.name,
                                                 symbol: selected ? "checkmark" : "rectangle.stack", selected: selected) {
                    dismissRailFlyout()
                    navigate(.virtual(album.id))
                }
            } + [recommended] + suggestions
        case .themes:
            return LibraryTheme.allCases.map { option in
                LibrarySidebarFlyout.Row(id: option.rawValue, title: option.title,
                                          symbol: option.symbol, selected: theme == option) {
                    let hasKeyboardFocus = railFlyoutFocused
                    let clicked = isRailPointerClick
                    theme = option
                    dismissRailFlyout(returnFocus: hasKeyboardFocus && !clicked)
                    if hasKeyboardFocus && clicked { focusBrowser() }
                }
            }
        }
    }

    private func railAddAction(_ kind: LibrarySidebarFlyoutKind) -> LibrarySidebarFlyout.Row? {
        switch kind {
        case .sources:
            return .init(id: "add-source", title: "添加媒体源…", symbol: "plus", enabled: canChooseFolder, shortcut: ShortcutAction.importFolder.label) {
                dismissRailFlyout()
                chooseFolder()
            }
        case .albums:
            return .init(id: "create-album", title: "新建合集…", symbol: "plus", enabled: !model.isWorking) {
                dismissRailFlyout()
                creatingAlbum = true
            }
        case .themes:
            return nil
        }
    }

    private func railHelp(_ title: String, kind: LibrarySidebarFlyoutKind) -> String {
        let action = kind == .themes ? "切换主题，打开主题列表" : "打开\(title)列表"
        return "\(action)（\(ShortcutAction.railExpand.label) / \(ShortcutAction.railReturn.label) / \(ShortcutAction.railSpace.label)）"
    }

    private func toggleRailFlyout(_ kind: LibrarySidebarFlyoutKind, keyboard: Bool) {
        if railFlyout == kind && railFlyoutLocked {
            dismissRailFlyout(returnFocus: keyboard)
        } else {
            openRailFlyout(kind, locked: true, keyboard: keyboard)
        }
    }

    private func openRailFlyout(_ kind: LibrarySidebarFlyoutKind, locked: Bool, keyboard: Bool = false) {
        railHoverTask?.cancel()
        let animate = !reduceMotion && railFlyout == nil
        railFlyoutLocked = locked
        railFlyoutFocused = keyboard
        withAnimation(animate ? .easeOut(duration: 0.14) : nil) { railFlyout = kind }
    }

    private func dismissRailFlyout(returnFocus: Bool = false) {
        railHoverTask?.cancel()
        let origin = railFlyout
        railHoveredIcon = nil
        railHoveredPanel = false
        railFlyoutLocked = false
        railFlyoutFocused = false
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.11)) { railFlyout = nil }
        if returnFocus { focusedRailIcon = origin }
    }

    private func updateRailHover(_ kind: LibrarySidebarFlyoutKind, hovering: Bool) {
        if hovering {
            railHoveredIcon = kind
            railHoverTask?.cancel()
            guard !railFlyoutLocked, railFlyout != kind else { return }
            let delay: Duration = .milliseconds(railFlyout == nil ? 180 : 40)
            railHoverTask = Task {
                do { try await Task.sleep(for: delay) }
                catch { return }
                guard railHoveredIcon == kind, showsCompactSidebar, !libraryOverlayShown, !settingsSheet,
                      NSApp.isActive, NSApp.keyWindow != nil, NSApp.keyWindow?.attachedSheet == nil,
                      NSApp.modalWindow == nil else { return }
                openRailFlyout(kind, locked: false)
            }
        } else if railHoveredIcon == kind {
            railHoveredIcon = nil
            railHoverTask?.cancel()
            scheduleRailDismissal()
        }
    }

    private func updateRailPanelHover(_ hovering: Bool) {
        railHoveredPanel = hovering
        if hovering { railHoverTask?.cancel() }
        else { scheduleRailDismissal() }
    }

    private func scheduleRailDismissal() {
        guard railFlyout != nil, !railFlyoutLocked, railHoveredIcon == nil, !railHoveredPanel else { return }
        railHoverTask?.cancel()
        railHoverTask = Task {
            do { try await Task.sleep(for: .milliseconds(220)) }
            catch { return }
            if railHoveredIcon == nil && !railHoveredPanel && !railFlyoutLocked { dismissRailFlyout() }
        }
    }

    private func compactSidebarIcon(_ title: String, symbol: String, active: Bool) -> some View {
        Label(title, systemImage: symbol)
            .labelStyle(.iconOnly)
            .accessibilityLabel(title)
            .font(.system(size: 20, weight: .medium))
            .foregroundStyle(active ? Color.ipreviewAccent : Color.libraryInk)
            .frame(width: 44, height: 40)
            .background(Color.ipreviewAccent.opacity(active ? 0.16 : 0), in: .rect(cornerRadius: 7))
            .contentShape(Rectangle())
    }

    private func sidebar(_ scope: ContentScope) -> some View {
        let currentAlbum = visibleAlbum(in: scope)
        let nestedAlbum = currentAlbum.flatMap { $0.relativePath.isEmpty ? nil : $0 }
        let favorites = model.sourceAlbumIndex.favoriteAlbums.intersection(model.sourceAlbumKeys)
        let rootFavorites = Set(favorites.filter { $0.relativePath.isEmpty }.map(\.sourceID))
        let favoriteChildren = Dictionary(grouping: favorites.filter { !$0.relativePath.isEmpty }, by: \.sourceID)
        let sources = model.snapshot.sources
        let orderedSources = sources.filter { rootFavorites.contains($0.id) }
            + sources.filter { !rootFavorites.contains($0.id) }
        let workAlbums = Set(model.snapshot.videoWorks.map { SourceAlbumKey(media: $0.video) })
        return ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 3) {
                    sidebarRow("媒体库", icon: "photo.on.rectangle.angled", active: page == .library) {
                        navigate(.library)
                    }
                    globalSearchButton
                }
                VStack(alignment: .leading, spacing: 5) {
                    SidebarSectionHeader(title: "源", symbol: "folder", expanded: $sourcesExpanded,
                                         addTitle: "添加媒体源", addHelp: "添加媒体源（\(ShortcutAction.importFolder.label)）",
                                         canAdd: canChooseFolder, hovered: sidebarHover.current == .sources, add: chooseFolder)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: {
                            sidebarHover.update(.sources, frame: $0)
                        }
                    if sourcesExpanded {
                        ForEach(orderedSources) { source in
                            let root = SourceAlbumKey(sourceID: source.id, relativePath: "")
                            let child = nestedAlbum.flatMap { $0.sourceID == source.id ? $0 : nil }
                            let pinned = favoriteChildren[source.id, default: []].sorted {
                                compareNaturally($0.relativePath, $1.relativePath) == .orderedAscending
                            }
                            let rows = pinned + (child.map { favorites.contains($0) ? [] : [$0] } ?? [])
                            SourceSwipeRow(isRevealed: revealedSource == source.id, enabled: canChooseFolder && showsFullSidebar,
                                           setRevealed: { open in
                                               if open { revealedSource = source.id }
                                               else if revealedSource == source.id { revealedSource = nil }
                                           },
                                           rescan: { rescanSource(source) }, reconnect: { chooseReconnectFolder(for: source) },
                                           cleanup: source.isAvailable ? { prepareSourceCleanup(source) } : nil,
                                           delete: { confirmSourceDeletion(source) }) {
                                sidebarRow(source.name, icon: source.layout.sidebarSymbol,
                                           active: page.sourceID == source.id && child == nil,
                                           status: source.isAvailable ? source.layout.title : "\(source.layout.title)，离线",
                                           offline: !source.isAvailable,
                                           album: model.sourceAlbumKeys.contains(root) ? root : nil) {
                                    revealedSource = nil
                                    navigate(.source(source.id))
                                }
                                .help(source.path)
                            }
                            ForEach(rows, id: \.self) { album in
                                let active = album == child
                                let title = model.sourceAlbumIndex.displayNames[album]
                                    ?? String(album.relativePath.split(separator: "/").last!)
                                sidebarRow(title, icon: workAlbums.contains(album) ? "film" : "photo.on.rectangle",
                                           active: active, album: album) {
                                    if !active {
                                        revealedSource = nil
                                        navigate(.folder(source.id, album.relativePath))
                                    }
                                }
                                .padding(.leading, 16)
                                .accessibilityIdentifier(active ? "current-source-album" : "source-album-\(album.sourceID)-\(album.relativePath)")
                            }
                        }
                    }
                }
                .animation(reduceMotion ? nil : .smooth(duration: 0.26), value: favorites)
                .onChange(of: sourcesExpanded) { if !sourcesExpanded { revealedSource = nil } }
                .padding(.top, 11)

                VStack(alignment: .leading, spacing: 5) {
                    SidebarSectionHeader(title: "合集", symbol: "square.stack", expanded: $albumsExpanded,
                                         addTitle: "新建合集", addHelp: "新建合集", canAdd: !model.isWorking,
                                         hovered: sidebarHover.current == .albums) {
                        creatingAlbum = true
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: {
                        sidebarHover.update(.albums, frame: $0)
                    }
                    if albumsExpanded {
                        ForEach(model.snapshot.albums) { album in
                            sidebarRow(album.name, icon: "rectangle.stack", active: page == .virtual(album.id)) {
                                navigate(.virtual(album.id))
                            }
                        }
                        PhotoRecommendations(presentation: $recommendationStack, inside: sidebarHover.current == .recommendations,
                                             groups: recommendations,
                                             status: recommendationStatus, showAll: { openRecommendation(nil) }, row: recommendationRow)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: {
                                sidebarHover.update(.recommendations, frame: $0)
                            }
                            .disabled(!canChooseFolder)
                    }
                }
                .onChange(of: albumsExpanded) {
                    if !albumsExpanded {
                        sidebarHover.update(.recommendations, frame: .null)
                        recommendationStack = .closed
                    }
                }
                .padding(.top, 11)
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 20)
        }
        .scrollIndicators(.hidden)
        .onContinuousHover { phase in
            switch phase {
            case .active(let point):
                if showsFullSidebar && canChooseFolder && NSApp.isActive { sidebarHover.move(to: point) }
            case .ended: sidebarHover.move(to: nil)
            }
        }
        .onChange(of: showsFullSidebar && canChooseFolder) { _, enabled in
            if !enabled { sidebarHover.move(to: nil) }
        }
        .onChange(of: page) { recommendationStack = .closed }
        .accessibilityLabel("媒体库导航")
        .accessibilityHidden(libraryOverlayShown)
    }

    private var recommendationScan: Int? {
        guard model.canManageBackups, !model.isChangingSourceMedia, !classifyingPhotos,
              !settingsSheet, mediaMetadata == nil else { return nil }
        return model.recommendationRevision
    }

    private func openRecommendation(_ group: PhotoRecommendation?) {
        dismissRailFlyout()
        recommendationStack = .closed
        recommendation = group
        classifyingPhotos = true
    }

    private func recommendationRow(_ group: PhotoRecommendation) -> RecommendationRow {
        RecommendationRow(group: group, canMerge: !model.snapshot.albums.isEmpty,
                          open: { openRecommendation(group) }, merge: {
            dismissRailFlyout()
            recommendationStack = .closed
            mergingRecommendation = group
        }, hide: {
            guard let catalog = model.catalog else { return }
            Task {
                do {
                    try await catalog.hideRecommendation(group)
                    recentlyHidden.insert(group.resultKey)
                    recommendations.removeAll { $0.resultKey == group.resultKey }
                } catch { model.error = error.localizedDescription }
            }
        })
    }

    private func rescanSource(_ source: Source) {
        revealedSource = nil
        Task { await model.rescan(source) }
    }

    private func chooseReconnectFolder(for source: Source) {
        guard canChooseFolder else { return }
        revealedSource = nil
        chooseSourceDirectory(title: "重连媒体源", prompt: "扫描") { url in
            reconnectPlan = await model.prepareReconnect(source, to: url)
        }
    }

    private func prepareSourceCleanup(_ source: Source) {
        guard canChooseFolder else { return }
        revealedSource = nil
        Task {
            if let plan = await model.prepareCleanup(source) {
                if plan.paths.isEmpty {
                    model.error = "该媒体源没有已确认缺失的条目。"
                } else {
                    cleanupPlan = plan
                }
            }
        }
    }

    private func confirmSourceDeletion(_ source: Source) {
        revealedSource = nil
        sourceDeletion = SourceDeletion(source: source, dataVersion: model.snapshot.dataVersion)
    }

    private func sidebarRow(_ name: String, icon: String, active: Bool, status: String = "", offline: Bool = false,
                            album: SourceAlbumKey? = nil, action: (() -> Void)? = nil) -> some View {
        let label = HStack(spacing: 9) {
            Image(systemName: icon)
                .frame(width: 17)
                .foregroundStyle(active ? Color.ipreviewAccent : Color.libraryInk.opacity(0.68))
            Text(name)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if offline {
                Image(systemName: "bolt.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .fontWeight(active ? .semibold : .medium)
        .foregroundStyle(.primary)
        .padding(.leading, 10)
        .frame(height: 34)
        .contentShape(Rectangle())

        return HStack(spacing: 3) {
            if let action {
                Button(action: action) { label }
                    .buttonStyle(LibraryIconButtonStyle())
                    .accessibilityValue(status)
                    .accessibilityAddTraits(active ? .isSelected : [])
            } else {
                label.accessibilityAddTraits(.isSelected)
            }
            if let album {
                albumFavorite(album, size: 12, sidebar: true)
                    .focused($focusedSidebarFavorite, equals: album)
                    .accessibilityIdentifier("sidebar-album-favorite-\(album.sourceID)-\(album.relativePath)")
                    .padding(.trailing, 4)
            } else {
                Spacer(minLength: 7).frame(width: 7)
            }
        }
        .background(active ? Color.ipreviewAccent.opacity(0.12) : Color.clear, in: .rect(cornerRadius: 9))
    }

    private func visibleAlbum(in scope: ContentScope) -> SourceAlbumKey? {
        if let work = scope.videoWork {
            return SourceAlbumKey(media: work.video)
        }
        guard let album = page.sourceAlbum(in: scope.source),
              scope.items.contains(where: { SourceAlbumKey(media: $0) == album }) else { return nil }
        return album
    }

    private func albumFavorite(_ album: SourceAlbumKey, size: CGFloat = 18, sidebar: Bool = false) -> some View {
        let favorite = model.sourceAlbumIndex.favoriteAlbums.contains(album)
        return AlbumFavoriteButton(favorite: favorite, size: size) {
            let restoreFocus = sidebar && focusedSidebarFavorite == album
            updateAlbum(onSuccess: {
                guard restoreFocus else { return }
                let isCurrent = page == .folder(album.sourceID, album.relativePath)
                if favorite && !album.relativePath.isEmpty && !isCurrent {
                    focusBrowser()
                } else {
                    Task { @MainActor in
                        await Task.yield()
                        focusedSidebarFavorite = album
                    }
                }
            }) { try await $0.setFavorite(!favorite, for: album) }
        }
        .disabled(model.isWorking || titleEdit != nil)
    }

    private func updateAlbum(onSuccess: @escaping () -> Void = {}, _ action: @escaping (Catalog) async throws -> Void) {
        Task {
            guard !model.isWorking else { return }
            do {
                try await model.organize(action)
                onSuccess()
            } catch {
                model.error = error.localizedDescription
            }
        }
    }

    private func header(_ scope: ContentScope) -> some View {
        let album = visibleAlbum(in: scope)
        return VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 10) {
                if let parent = page.parent(in: scope.source?.layout) {
                    Button { navigate(parent.page, selecting: page) } label: {
                        Image(systemName: "chevron.left")
                    }
                    .buttonStyle(.borderless)
                    .frame(height: 37)
                    .accessibilityLabel(parent.label)
                    .help("\(parent.label)（\(ShortcutAction.browseBack.label)）")
                }
                if let album {
                    let media = scope.items.filter { SourceAlbumKey(media: $0) == album }
                    Button {
                        organizationTarget = .cover(name: scope.title, key: album, media: media)
                    } label: {
                        AlbumCoverArtwork(media: model.sourceAlbumIndex.covers(for: album, members: media),
                                          revision: model.revision)
                            .frame(width: 76, height: 55)
                            .clipShape(.rect(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isWorking || titleEdit != nil)
                    .accessibilityLabel("设置专辑封面")
                    .accessibilityIdentifier("album-cover")
                    .help("设置专辑封面")
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        browserTitle(scope)
                        if let album {
                            albumFavorite(album)
                                .accessibilityIdentifier("album-favorite")
                        }
                        if let source = scope.source, !source.isAvailable {
                            Label("离线", systemImage: "externaldrive.badge.xmark")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        if page == .library {
                            Button {
                                organizationTarget = .tags
                            } label: {
                                Label("管理标签", systemImage: "tag")
                            }
                            .buttonStyle(.borderless)
                            .disabled(model.isWorking)
                        }
                    }
                    if let album {
                        AlbumHeaderRating(ratingHalf: model.sourceAlbumIndex.ratingsHalf[album]) { rating in
                            updateAlbum { try await $0.setRatingHalf(rating, for: album) }
                        }
                        .disabled(model.isWorking || titleEdit != nil)
                        AlbumHeaderTags(tags: model.sourceAlbumIndex.tags(for: album)) {
                            organizationTarget = .addTag(album)
                        } remove: { tag in
                            updateAlbum { try await $0.removeTag(tag.id, from: album) }
                        }
                        .disabled(model.isWorking || titleEdit != nil)
                    }
                }
            }

            if page == .library || scope.source != nil || scope.virtualAlbum != nil {
                HStack(spacing: 10) {
                    Text(scope.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if multiSelection.count > 1, removalSelection == nil {
                        Text("已选 \(multiSelection.count) 项").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 6)
                    if let source = scope.source {
                        if model.scanSummaries[source.id] != nil {
                            Button("扫描结果") { scanReportSource = source }
                                .buttonStyle(.borderless)
                        }
                        Button {
                            Task { await model.rescan(source) }
                        } label: {
                            Label("重新扫描", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .disabled(model.isWorking)
                    }
                    if let work = scope.videoWork {
                        Button("沉浸模式", systemImage: "play.rectangle") {
                            openVideoWork(work)
                        }
                        .buttonStyle(.borderless)
                        .help("沉浸模式（\(ShortcutAction.immersive.label)，按钮聚焦时 \(ShortcutAction.immersiveReturn.label) / \(ShortcutAction.immersiveSpace.label)）")
                        .disabled(model.isWorking)
                        .focusable()
                        .onKeyPress(phases: .down) { press in
                            guard ShortcutAction.immersiveReturn.matches(press)
                                || ShortcutAction.immersiveSpace.matches(press) else { return unusedButtonKey(press) }
                            openVideoWork(work)
                            return .handled
                        }
                    }
                    if let album = scope.virtualAlbum {
                        virtualAlbumActions(album, hasItems: !scope.items.isEmpty)
                    }
                    if !scope.items.isEmpty && scope.folders.isEmpty {
                        if removalSelection == nil {
                            MediaSortMenu(sort: mediaBrowseSort)
                                .disabled(model.isWorking || titleEdit != nil)
                        }
                        LibraryBrowseModePicker(selection: $browseMode)
                    }
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 16)
    }

    @ViewBuilder
    private func browserTitle(_ scope: ContentScope) -> some View {
        Group {
            if let edit = titleEdit, page == edit.page {
                TextField(edit.placeholder, text: $titleDraft, selection: $titleSelection)
                    .textFieldStyle(.roundedBorder)
                    .focused($focus, equals: .title)
                    .frame(minWidth: 105, idealWidth: 210, maxWidth: 320)
                    .accessibilityIdentifier(edit.controlID + "-name")
                    .background {
                        OutsideClickBoundary { finishTitleEdit(edit) }
                            .allowsHitTesting(false)
                    }
                    .task {
                        await Task.yield()
                        focus = .title
                    }
                    .onSubmit {
                        finishTitleEdit(edit)
                        focusBrowser()
                    }
                    .onKeyPress(.escape) {
                        titleEdit = nil
                        focusBrowser()
                        return .handled
                    }
            } else if !model.isWorking, let album = scope.virtualAlbum, removalSelection == nil {
                editableTitle(scope.title, controlID: "virtual-album", hint: "双击标题重命名合集") {
                    beginTitleEdit(.album(album))
                }
            } else if !model.isWorking, let source = scope.source, source.isAvailable,
                      let folder = page.indexedDirectory {
                editableTitle(scope.title, controlID: "source-directory", hint: "双击标题重命名文件夹") {
                    let member = scope.items.first(where: \.isAvailable)
                        ?? scope.folders.first(where: { $0.cover.isAvailable })?.cover
                    beginTitleEdit(.directory(SourceNameEdit(folder: folder, source: source, expectedMember: member)))
                }
            } else {
                Text(scope.title)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .font(.system(size: 28, weight: .bold))
        .lineLimit(1)
        .truncationMode(.tail)
    }

    private func editableTitle(_ title: String, controlID: String, hint: String,
                               start: @escaping () -> Void) -> some View {
        Text(title)
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: start)
            .accessibilityAddTraits([.isHeader, .isButton])
            .accessibilityAction { start() }
            .accessibilityHint(hint)
            .accessibilityIdentifier(controlID + "-title")
            .help(hint)
    }

    @ViewBuilder
    private func virtualAlbumActions(_ album: VirtualAlbum, hasItems: Bool) -> some View {
        if let removalSelection {
            Text("已选 \(removalSelection.count) 项")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("取消") {
                self.removalSelection = nil
                focusBrowser()
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(libraryOverlayShown ? nil : ShortcutAction.removalCancel.shortcut)
            .help("取消（\(ShortcutAction.removalCancel.label)）")
            .disabled(model.isWorking)
            Button("移除引用", role: .destructive) {
                let mediaIDs = Array(removalSelection)
                Task {
                    if await model.remove(mediaIDs: mediaIDs, from: album.id) {
                        self.removalSelection = nil
                        if page == .virtual(album.id), searchDomain == nil { focusBrowser() }
                    }
                }
            }
            .buttonStyle(.bordered)
            .disabled(removalSelection.isEmpty || model.isWorking)
            .help("仅从当前合集移除所选引用")
        } else {
            Button {
                albumDeletion = AlbumDeletion(album: album, dataVersion: model.snapshot.dataVersion)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .disabled(model.isWorking || titleEdit != nil)
            .accessibilityLabel("删除合集")
            .help("删除合集")
            if hasItems {
                Button {
                    addAlbumMedia = album
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("添加媒体")
                .help("添加媒体")
                .disabled(model.isWorking)
                Button("调整") {
                    clearMultiSelection()
                    removalSelection = []
                    focusBrowser()
                }
                .libraryGlassButton()
                .disabled(model.isWorking)
                .help("勾选媒体或按住媒体拖动排序")
            }
        }
    }

    @ViewBuilder
    private func content(_ scope: ContentScope) -> some View {
        if !scope.folders.isEmpty {
            folderGallery(scope.folders, sourceLayout: scope.source?.layout)
        } else if !scope.items.isEmpty {
            SortedMedia(request: MediaSortRequest(items: scope.items, sort: removalSelection == nil ? mediaSort : .init(),
                                                   revision: model.revision)) { items, orderSettled in
                mediaGallery(items, orderSettled: orderSettled, in: scope.virtualAlbum, sourceLayout: scope.source?.layout)
            }
            .id(page)
        } else if model.isWorking {
            ProgressView()
                .accessibilityLabel("正在读取媒体库")
        } else if let album = scope.virtualAlbum {
            VStack(spacing: 14) {
                Button {
                    addAlbumMedia = album
                } label: {
                    ZStack {
                        Image(systemName: "rectangle.stack")
                            .font(.system(size: 35, weight: .light))
                        Image(systemName: "plus")
                            .font(.system(size: 15, weight: .regular))
                            // Center the plus on the front card.
                            .offset(y: 3)
                    }
                    .foregroundStyle(Color.libraryInk.opacity(0.64))
                }
                .buttonStyle(EmptyAlbumAddButtonStyle())
                .accessibilityLabel("添加媒体")
                .help("添加媒体")
                Text("合集为空").font(.title3.weight(.semibold))
            }
        } else if scope.source != nil {
            ContentUnavailableView("没有可显示的媒体", systemImage: "photo.on.rectangle")
                .focusable(page.parent(in: scope.source?.layout) != nil)
                .focusEffectDisabled()
                .focused($focus, equals: .browser)
                .onKeyPress { press in
                    guard ShortcutAction.browseBack.matches(press) else { return .ignored }
                    return backKey(press, sourceLayout: scope.source?.layout)
                }
        } else {
            ContentUnavailableView {
                Label("媒体库为空", systemImage: "photo.on.rectangle")
            } description: {
                Text("导入包含图片、视频或音频的文件夹。")
            } actions: {
                Button("导入文件夹", action: chooseFolder)
                    .help("导入文件夹（\(ShortcutAction.importFolder.label)）")
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
            }
        }
    }

    private static let folderRowSpacing: CGFloat = 18
    private static let folderCoverAspect: CGFloat = 1.47

    private func folderGallery(_ folders: [LibraryFolder], sourceLayout: iPreviewCore.Layout?) -> some View {
        GeometryReader { geometry in
            let grid = columns(for: geometry.size.width)
            let layout = BrowseLayout.grid(columns: grid.count)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVGrid(columns: grid, alignment: .leading, spacing: Self.folderRowSpacing) {
                        ForEach(folders) { folder in
                            folderCard(folder)
                                .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                                    if size != folderCardSize { folderCardSize = size }
                                }
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
                }
                .scrollPosition($folderScroll)
                .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { _, viewport in
                    folderViewport = viewport
                }
                .focusable()
                .focusEffectDisabled()
                .focused($focus, equals: .browser)
                .onKeyPress { press in
                    if ShortcutAction.browseBack.matches(press) { return backKey(press, sourceLayout: sourceLayout) }

                    let index = folders.firstIndex(where: { $0.page == selectedFolder }) ?? 0
                    if ShortcutAction.browseOpen.matches(press) {
                        if press.phase == .down {
                            let destination = folders[index].page
                            if let work = destination.videoWork(in: model.snapshot.videoWorks) {
                                openVideoWork(work)
                            } else {
                                navigate(destination)
                            }
                        }
                    } else if ShortcutAction.rename.matches(press) {
                        if press.phase == .down { beginRename(SourceNameEdit(folder: folders[index])) }
                    } else {
                        guard let key = browseDirection(press) else { return .ignored }
                        guard let destination = layout.neighbor(of: index, toward: key, count: folders.count) else { return .handled }
                        selectedFolder = folders[destination].page
                        revealFolderCover(row: destination / grid.count)
                    }
                    return .handled
                }
                .onChange(of: folders.map(\.page), initial: true) { _, visibleFolders in
                    if let selectedFolder, visibleFolders.contains(selectedFolder) {
                        reader.scrollTo(selectedFolder, anchor: .center)
                    } else {
                        selectedFolder = visibleFolders.first
                        folderScroll.scrollTo(edge: .top)
                    }
                }
            }
        }
    }

    private func revealFolderCover(row: Int) {
        guard folderViewport.height > 0, folderCardSize.height > 0 else { return }
        // Grid rows have a fixed cover ratio and two single-line labels. An offscreen
        // row has the same metrics even when SwiftUI has yet to instantiate its cards.
        let top = CGFloat(row) * (folderCardSize.height + Self.folderRowSpacing)
        let bottom = top + folderCardSize.width / Self.folderCoverAspect
        if top < folderViewport.minY {
            folderScroll.scrollTo(y: top)
        } else if bottom > folderViewport.maxY {
            folderScroll.scrollTo(y: bottom - folderViewport.height)
        }
    }

    private func folderCard(_ folder: LibraryFolder) -> some View {
        let isSelected = selectedFolder == folder.page
        return Button { navigate(folder.page) } label: {
            VStack(alignment: .leading, spacing: 5) {
                folderArtwork(folder)
                    .aspectRatio(Self.folderCoverAspect, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 12))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(isSelected ? Color.ipreviewAccent : .clear, lineWidth: 2)
                    }
                Text(folder.name)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1, reservesSpace: true)
                Text(folder.caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1, reservesSpace: true)
            }
            .foregroundStyle(Color.libraryInk)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .id(folder.page)
    }

    @ViewBuilder
    private func folderArtwork(_ folder: LibraryFolder) -> some View {
        let key = folder.page.sourceAlbum(in: folder.cover.source, workAlbumPath: folder.cover.workAlbumPath)
        let index = model.sourceAlbumIndex
        let covers = key.map { index.covers(for: $0, members: folder.members) } ?? [folder.cover]
        let configured = key.flatMap { index.configuredCovers[$0] } ?? []
        let usesConfiguredCover = !configured.isEmpty && covers.map(\.id) == configured

        if !usesConfiguredCover, case .folder(_, let path) = folder.page,
           let track = folder.members.first(where: { $0.kind == .audio && $0.parentRelativePath == path }),
           folder.members.allSatisfy({ $0.kind != .video }) {
            AudioAlbumCardArtwork(album: AudioAlbum(track: track, ordered: [], indexed: folder.members),
                                  revision: model.revision)
        } else {
            AlbumCoverArtwork(media: covers, revision: model.revision)
        }
    }

    private func mediaGallery(_ items: [Media], orderSettled: Bool, in album: VirtualAlbum?,
                              sourceLayout: iPreviewCore.Layout?) -> some View {
        GeometryReader { geometry in
            let grid = columns(for: geometry.size.width)
            let layout = browseMode.layout(gridColumns: grid.count)
            let reveal = mediaToReveal.flatMap { target -> MediaReveal? in
                guard orderSettled || !target.waitsForOrder,
                      let item = items.first(where: { $0.id == target.id }),
                      target.relativePath.map({ item.relativePath.utf8.elementsEqual($0.utf8) }) ?? true else { return nil }
                return target
            }
            ScrollViewReader { reader in
                mediaBrowser(items, album: album, grid: grid, layout: layout)
                    .albumOrderOverlay(albumOrder)
                    .focusable()
                    .focusEffectDisabled()
                    .focused($focus, equals: .browser)
                    .onKeyPress { press in
                        if removalSelection == nil, press.modifiers == .command, press.key == "a" {
                            multiSelection = Set(items.map(\.id))
                            selected = selected ?? items.first?.id
                            return .handled
                        }
                        if (removalSelection == nil ? ShortcutAction.browseBack : .removalCancel).matches(press) {
                            if albumOrder.cancel() { return .handled }
                            if removalSelection != nil {
                                if press.phase == .down, !model.isWorking { removalSelection = nil }
                                return .handled
                            }
                            return backKey(press, sourceLayout: sourceLayout)
                        }
                        if albumOrder.drag != nil { return .handled }

                        let index = items.firstIndex(where: { $0.id == selected }) ?? 0
                        if (removalSelection == nil ? ShortcutAction.browseOpen : .removalToggle).matches(press) {
                            if press.phase == .down {
                                if removalSelection == nil {
                                    open(items[index], among: items, layout: layout)
                                } else {
                                    toggleRemoval(items[index].id)
                                }
                            }
                        } else if ShortcutAction.rename.matches(press) {
                            if press.phase == .down, removalSelection == nil, multiSelection.count < 2, selected == items[index].id {
                                beginRename(SourceNameEdit(media: items[index]))
                            }
                        } else {
                            let extending = removalSelection == nil && press.modifiers.intersection([.shift, .command, .control, .option]) == .shift
                            guard let key = extending ? press.key : browseDirection(press),
                                  [.upArrow, .downArrow, .leftArrow, .rightArrow].contains(key) else { return .ignored }
                            guard let destination = layout.neighbor(of: index, toward: key, count: items.count) else { return .handled }
                            select(items[destination], among: items, flags: extending ? .shift : [])
                            reader.scrollTo(items[destination].id, anchor: browseMode == .list ? nil : .center)
                        }
                        return .handled
                    }
                    .onChange(of: BrowserPresentation(page: page, items: items), initial: true) { _, updated in
                        browserPresentation = updated
                        if !multiSelection.isEmpty {
                            multiSelection.formIntersection(updated.items.map(\.id))
                            if let survivor = updated.items.first(where: { multiSelection.contains($0.id) }),
                               selected.map(multiSelection.contains) != true {
                                selected = survivor.id
                                rangeAnchor = survivor.id
                            }
                            if multiSelection.count < 2 { multiSelection = [] }
                        }
                        let selectionIsBeingRemoved = removalInFlight?.page == page && removalInFlight?.targetID == selected
                        if !selectionIsBeingRemoved, !updated.items.contains(where: { $0.id == selected }) {
                            selected = updated.items.first(where: { $0.id != clearedMediaID })?.id
                        }
                        runNextSourceShortcut()
                    }
                    .task(id: reveal) {
                        guard let reveal else { return }
                        await Task.yield()
                        guard !Task.isCancelled, mediaToReveal == reveal else { return }
                        if selected == reveal.id, removalInFlight?.targetID != reveal.id {
                            reader.scrollTo(reveal.id, anchor: reveal.centered ? .center : nil)
                        }
                        mediaToReveal = nil
                    }
                    .onChange(of: browseMode) {
                        if let selected {
                            Task { @MainActor in
                                await Task.yield()
                                reader.scrollTo(selected, anchor: .center)
                            }
                        }
                        focusBrowser()
                    }
            }
        }
    }

    @ViewBuilder
    private func mediaBrowser(_ items: [Media], album: VirtualAlbum?, grid: [GridItem], layout: BrowseLayout) -> some View {
        switch browseMode {
        case .icons:
            ScrollView {
                LazyVGrid(columns: grid, alignment: .leading, spacing: 16) {
                    ForEach(items) { item in
                        browseItem(item, among: items, album: album, layout: layout) {
                            MediaTile(media: item, revision: model.revision, selected: isMediaSelected(item.id),
                                      checked: removalSelection?.contains(item.id) == true)
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
            .previewScrollViewport()
            .albumOrderViewport(albumOrder, album: album)
        case .list:
            VStack(spacing: 0) {
                MediaListColumns {
                    Text("名称").padding(.leading, 33)
                } modified: {
                    Text("修改日期")
                } size: {
                    Text("大小")
                } kind: {
                    Text("种类")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(height: 25)
                .padding(.horizontal, 24)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            browseItem(item, among: items, album: album, layout: layout) {
                                MediaListRow(media: item, revision: model.revision, selected: isMediaSelected(item.id),
                                             shaded: !index.isMultiple(of: 2),
                                             checked: removalSelection?.contains(item.id) == true)
                            }
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 6)
                }
                .previewScrollViewport()
                .albumOrderViewport(albumOrder, album: album)
            }
        case .gallery:
            VStack(spacing: 10) {
                if let item = items.first(where: { $0.id == selected }) ?? items.first(where: { $0.id != clearedMediaID }) {
                    InlineGalleryImage(media: item, revision: model.revision) { id in
                        items.contains { $0.id == id && $0.isAvailable }
                    }
                    .id(page)
                }
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 9) {
                        ForEach(items) { item in
                            browseItem(item, among: items, album: album, layout: layout) {
                                MediaTile(media: item, revision: model.revision, selected: isMediaSelected(item.id),
                                          checked: removalSelection?.contains(item.id) == true)
                                    .frame(width: 94)
                            }
                        }
                    }
                    .padding(.vertical, 5)
                }
                .frame(height: 88)
                .previewScrollViewport()
                .albumOrderViewport(albumOrder, album: album)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
        }
    }

    @ViewBuilder
    private func browseItem<Label: View>(_ item: Media, among items: [Media], album: VirtualAlbum?, layout: BrowseLayout,
                                        @ViewBuilder label: () -> Label) -> some View {
        let adjusting = removalSelection != nil
        let click: (Int, NSEvent.ModifierFlags) -> Void = { count, modifiers in
            focus = .browser
            if !adjusting && count == 1 {
                select(item, among: items, flags: modifiers)
                return
            }
            clearMultiSelection()
            selected = item.id
            if adjusting {
                toggleRemoval(item.id)
            } else if count == 2 {
                open(item, among: items, layout: layout)
            }
        }
        let avatar = label()
        let cell = avatar
            .overlay {
                if removalSelection != nil, selected == item.id, focus == .browser {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.ipreviewAccent, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .contextMenu {
                if !adjusting {
                    Button("媒体元信息") { showInformation(item, among: items) }
                        .disabled(!canShowInformation(item, among: items))
                }
                if let album, !adjusting {
                    Button(LibraryMediaRemovalCommand.albumTitle, role: .destructive) {
                        guard canStartSourceMenuAction else { return }
                        removeAlbumMember(mediaRemovalSelection(for: item, among: items), from: album.id)
                    }
                    .disabled(!canStartSourceMenuAction)
                } else if item.isAvailable, !adjusting {
                    Button(LibraryMediaRemovalCommand.trashTitle, role: .destructive) {
                        beginMediaTrash(item, among: items)
                    }
                    .disabled(!canStartSourceMenuAction)
                }
            }
            .help(item.directories.joined(separator: " / ") + " / " + item.name)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.name)
            .accessibilityValue(item.isAvailable ? item.directories.joined(separator: "，") : "不可用")
            .accessibilityAddTraits(isMediaSelected(item.id) ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction {
                if removalSelection != nil {
                    selected = item.id
                    toggleRemoval(item.id)
                } else {
                    open(item, among: items, layout: layout)
                }
            }
            .id(item.id)
        if let album, album.mediaIDs.count > 1 {
            let canReorder = adjusting && !model.isWorking
            AlbumOrderItem(order: albumOrder, album: album, item: item, mode: browseMode, adjusting: adjusting,
                           canReorder: canReorder, content: cell, avatar: avatar, click: click) {
                selected = item.id
                focus = .browser
            } commit: { expected, position in
                Task { await model.move(mediaID: item.id, in: expected, to: position) }
            }
            .accessibilityActions {
                if canReorder {
                    if item.id != album.mediaIDs.first {
                        Button("上移") {
                            Task { await model.move(mediaID: item.id, in: album.id, by: -1) }
                        }
                    }
                    if item.id != album.mediaIDs.last {
                        Button("下移") {
                            Task { await model.move(mediaID: item.id, in: album.id, by: 1) }
                        }
                    }
                }
            }
        } else {
            cell
                .overlay {
                    MediaTileClick(adjusting: adjusting, onClick: click)
                        .accessibilityHidden(true)
                }
        }
    }

    private func isMediaSelected(_ mediaID: Int64) -> Bool {
        removalSelection?.contains(mediaID) ?? (multiSelection.isEmpty ? selected == mediaID : multiSelection.contains(mediaID))
    }

    private func clearMultiSelection() {
        multiSelection = []
        rangeAnchor = nil
    }

    private func select(_ item: Media, among items: [Media], flags: NSEvent.ModifierFlags) {
        if flags.contains(.shift), let anchor = rangeAnchor ?? selected,
           let start = items.firstIndex(where: { $0.id == anchor }),
           let end = items.firstIndex(where: { $0.id == item.id }) {
            rangeAnchor = anchor
            let range = items[min(start, end)...max(start, end)].map(\.id)
            multiSelection = flags.contains(.command) ? multiSelection.union(range) : Set(range)
        } else if flags.contains(.command) {
            rangeAnchor = item.id
            if multiSelection.isEmpty, let selected { multiSelection.insert(selected) }
            if !multiSelection.insert(item.id).inserted {
                multiSelection.remove(item.id)
                selected = items.first { multiSelection.contains($0.id) }?.id
                return
            }
        } else {
            clearMultiSelection()
            rangeAnchor = item.id
        }
        selected = item.id
    }

    private func toggleRemoval(_ mediaID: Int64) {
        guard var selection = removalSelection, !model.isWorking else { return }
        if !selection.insert(mediaID).inserted {
            selection.remove(mediaID)
        }
        removalSelection = selection
    }

    private func columns(for width: CGFloat) -> [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: 148), spacing: 15), count: max(1, Int((width - 33) / 230)))
    }

    private func showSettings(_ page: LibrarySettingsSheet.Page = .general) {
        settingsPage = page
        settingsSheet = true
    }

    private func compatibilityInstructions(_ notice: CatalogCompatibilityError) -> String {
        if model.canManageBackups {
            return notice.reason + "请在原 picosmic 导出组织 JSON，再回到 iPreview 的空资料库中恢复。"
        }
        return notice.reason + "\n\n"
            + "如果原版本支持导出组织 JSON，请在原版本导出，再回到 iPreview 的空资料库中恢复。"
            + "\n退出本版本后，可将旧资料库目录移到保留位置，再启动 iPreview 打开空资料库。"
            + "\n\(notice.file.deletingLastPathComponent().path)"
    }

    private func saveOldCatalog(_ notice: CatalogCompatibilityError) {
        let type = UTType(filenameExtension: notice.file.pathExtension) ?? .data
        guard let destination = LibraryBackupPicker.save(name: "旧资料库-快照", type: type) else {
            return
        }
        Task {
            do {
                try await model.saveCompatibilityBackup(from: notice.file, to: destination)
                backupSaved = true
            } catch {
                model.error = error.localizedDescription
            }
        }
    }

    private func chooseFolder() {
        guard canChooseFolder else { return }
        chooseSourceDirectory(title: "导入媒体目录", prompt: "扫描") { url in
            await model.inspect(url)
        }
    }

    private func chooseSourceDirectory(title: String, prompt: String, selected: @escaping @MainActor (URL) async -> Void) {
        choosingSourceDirectory = true
        sidebarHover.move(to: nil)
        let picker = NSOpenPanel()
        picker.title = title
        picker.prompt = prompt
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = false
        picker.allowsMultipleSelection = false
        let finish: @MainActor (NSApplication.ModalResponse) -> Void = { answer in
            choosingSourceDirectory = false
            focusBrowser()
            if answer == .OK, let url = picker.url {
                Task { await selected(url) }
            }
        }
        if let window = NSApp.keyWindow {
            picker.beginSheetModal(for: window, completionHandler: finish)
        } else {
            picker.begin(completionHandler: finish)
        }
    }

    private func navigate(_ page: LibraryPage, selecting folder: LibraryPage? = nil, selectingMedia mediaID: Int64? = nil) {
        pendingSourceShortcuts.removeAll()
        if page == .library, self.page == page, mediaID == nil {
            focusBrowser()
            return
        }
        clearMultiSelection()
        if self.page != page { folderScroll = ScrollPosition() }
        self.page = page
        removalSelection = nil
        selected = mediaID
        clearedMediaID = nil
        mediaToReveal = mediaID.map { MediaReveal(id: $0) }
        selectedFolder = folder
        focusBrowser()
    }

    private func showSearch(_ domain: LibrarySearchDomain) {
        if searchDomain == nil { focus = nil }
        searchDomain = domain
        focus = .searchQuery
    }

    private func dismissSearch() {
        searchDomain = nil
        focusBrowser()
    }

    private func openSearchResult(_ result: GlobalSearchResult) {
        let domain = searchDomain
        searchDomain = nil
        switch result {
        case .directory(let directory):
            let source = directory.source
            let workPaths = Set(model.snapshot.videoWorks.lazy.filter { $0.video.source.id == source.id }.map(\.relativePath))
            navigate(.directory(in: source, path: directory.relativePath, workPaths: workPaths))
        case .file(let item):
            if domain == .current, case .virtual = page {
                navigate(page, selectingMedia: item.id)
            } else {
                let key = ContentScope.folderKey(item)
                let destination = key.isEmpty ? LibraryPage.source(item.source.id) : .folder(item.source.id, key)
                navigate(destination, selectingMedia: item.id)
            }
        }
    }

    // A focused Button would otherwise still activate on its original keys after a rebind.
    private func unusedButtonKey(_ press: KeyPress) -> KeyPress.Result {
        press.modifiers.isEmpty && (press.key == .space || press.key == .return) ? .handled : .ignored
    }

    private func browseDirection(_ press: KeyPress) -> KeyEquivalent? {
        if ShortcutAction.browseLeft.matches(press) { return .leftArrow }
        if ShortcutAction.browseRight.matches(press) { return .rightArrow }
        if ShortcutAction.browseUp.matches(press) { return .upArrow }
        if ShortcutAction.browseDown.matches(press) { return .downArrow }
        return nil
    }

    private func backKey(_ press: KeyPress, sourceLayout: iPreviewCore.Layout?) -> KeyPress.Result {
        guard preview == nil, let parent = page.parent(in: sourceLayout) else { return .ignored }
        if press.phase == .down { navigate(parent.page, selecting: page) }
        return .handled
    }

    private func beginTitleEdit(_ target: LibraryTitleEdit.Target) {
        let edit = LibraryTitleEdit(page: page, target: target)
        titleDraft = edit.name
        titleSelection = TextSelection(range: titleDraft.startIndex..<titleDraft.endIndex)
        titleEdit = edit
    }

    private func finishTitleEdit(_ edit: LibraryTitleEdit) {
        guard titleEdit?.id == edit.id else { return }
        titleEdit = nil
        let name = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != edit.name else { return }
        Task {
            switch edit.target {
            case .album(let album):
                await model.rename(albumID: album.id, to: name)
            case .directory(let source):
                do {
                    try await renameSourceItem(source, to: name)
                } catch {
                    model.error = error.localizedDescription
                }
            }
        }
    }

    private func renameSourceItem(_ edit: SourceNameEdit, to name: String) async throws {
        let startingPage = page
        let path = try await model.renameSourceItem(edit, to: name)
        guard let folder = edit.folder else {
            if let id = edit.mediaID, page == startingPage {
                selected = id
                mediaToReveal = MediaReveal(id: id, centered: false, waitsForOrder: true, relativePath: path)
            }
            return
        }
        if let updatedPage = page.renamedDirectory(in: edit, to: path) {
            page = updatedPage
            selectedFolder = selectedFolder?.renamedDirectory(in: edit, to: path) ?? selectedFolder
        } else if page == folder.parent(in: edit.source.layout)?.page,
                  selectedFolder == folder {
            selectedFolder = folder.renamedDirectory(in: edit, to: path)
        }
    }

    private var canReceiveSourceShortcuts: Bool {
        canChooseFolder && titleEdit == nil && removalSelection == nil && albumOrder.drag == nil && multiSelection.count < 2
    }

    private var canStartSourceMenuAction: Bool {
        canReceiveSourceShortcuts && !sourceActionRunning && !model.isChangingSourceMedia && pendingSourceShortcuts.isEmpty
    }

    private var sourceShortcutPending: Bool { sourceActionRunning || !pendingSourceShortcuts.isEmpty }

    private func removalCommand(in scope: ContentScope) -> LibraryMediaRemovalCommand {
        let albumID = currentAlbumID
        let title = albumID == nil ? LibraryMediaRemovalCommand.trashTitle : LibraryMediaRemovalCommand.albumTitle
        guard canReceiveSourceShortcuts,
              sourceShortcutPending || selectedRemovalTarget(in: scope.items) != nil else {
            return LibraryMediaRemovalCommand(title: title, perform: nil)
        }
        return LibraryMediaRemovalCommand(title: title) { keyboard in
            if keyboard {
                enqueueSourceShortcut(.remove)
            } else if canStartSourceMenuAction, let browserPresentation, browserPresentation.page == page,
                      let target = selectedRemovalTarget(in: browserPresentation.items) {
                if let albumID {
                    removeAlbumMember(mediaRemovalSelection(for: target, among: browserPresentation.items), from: albumID)
                } else {
                    beginMediaTrash(target, among: browserPresentation.items)
                }
            }
        }
    }

    private var currentAlbumID: Int64? {
        guard case .virtual(let id) = page else { return nil }
        return id
    }

    private func selectedRemovalTarget(in items: [Media]) -> Media? {
        let allowsUnavailable = currentAlbumID != nil
        return items.first { $0.id == selected && (allowsUnavailable || $0.isAvailable) }
    }

    private var historyCommands: LibraryHistoryCommands? {
        guard canReceiveSourceShortcuts else { return nil }
        let undo = historyAction(.undo)
        let redo = historyAction(.redo)
        guard undo != nil || redo != nil else { return nil }
        return LibraryHistoryCommands(undo: undo, redo: redo)
    }

    private func historyAvailable(_ direction: HistoryDirection) -> Bool {
        direction == .undo ? model.canUndoSourceOperation : model.canRedoSourceOperation
    }

    private func historyAction(_ direction: HistoryDirection) -> (@MainActor (Bool) -> Void)? {
        guard sourceShortcutPending || historyAvailable(direction) else { return nil }
        return { keyboard in
            if keyboard {
                enqueueSourceShortcut(.history(direction))
            } else if canStartSourceMenuAction {
                runLibraryHistory(direction)
            }
        }
    }

    private func enqueueSourceShortcut(_ kind: SourceShortcut) {
        guard canReceiveSourceShortcuts, let window = NSApp.keyWindow, !(window.firstResponder is NSTextView) else { return }
        pendingSourceShortcuts.append(PendingSourceShortcut(kind: kind, page: page, windowNumber: window.windowNumber))
        runNextSourceShortcut()
    }

    private func runNextSourceShortcut() {
        guard !sourceActionRunning, !model.isChangingSourceMedia else { return }
        while let next = pendingSourceShortcuts.first {
            guard canReceiveSourceShortcuts, next.page == page, let window = NSApp.keyWindow,
                  window.windowNumber == next.windowNumber, !(window.firstResponder is NSTextView) else {
                pendingSourceShortcuts.removeAll()
                return
            }
            switch next.kind {
            case .remove:
                let visible = model.contentScope(for: page).items
                let albumID = currentAlbumID
                guard let target = selectedRemovalTarget(in: visible) else {
                    pendingSourceShortcuts.removeFirst()
                    continue
                }
                // Wait for the new rows to be displayed after the previous operation, including any active sort.
                guard let browserPresentation, browserPresentation.page == page,
                      Set(browserPresentation.items) == Set(visible) else { return }
                let selection = mediaRemovalSelection(for: target, among: browserPresentation.items)
                pendingSourceShortcuts.removeFirst()
                if let albumID {
                    removeAlbumMember(selection, from: albumID)
                } else {
                    runMediaRemoval(selection) { await model.trashMediaImmediately(target) }
                }
            case .history(let direction):
                pendingSourceShortcuts.removeFirst()
                guard historyAvailable(direction) else { continue }
                runLibraryHistory(direction)
            }
            return
        }
    }

    private func mediaRemovalSelection(for item: Media, among items: [Media]) -> MediaRemovalSelection {
        MediaRemovalSelection(page: page, targetID: item.id, orderedIDs: items.map(\.id))
    }

    private func removeAlbumMember(_ selection: MediaRemovalSelection, from albumID: Int64) {
        guard page == .virtual(albumID) else { return }
        runMediaRemoval(selection) { await model.remove(mediaIDs: [selection.targetID], from: albumID) }
    }

    private func beginMediaTrash(_ item: Media, among items: [Media]) {
        guard canStartSourceMenuAction, currentAlbumID == nil else { return }
        let selection = mediaRemovalSelection(for: item, among: items)
        Task {
            if let target = await model.prepareMediaTrash(item), page == selection.page, canStartSourceMenuAction {
                mediaTrash = MediaTrashConfirmation(target: target, selection: selection)
            }
        }
    }

    private func runMediaRemoval(_ selection: MediaRemovalSelection, action: @escaping @MainActor () async -> Bool) {
        guard !sourceActionRunning, !model.isChangingSourceMedia else { return }
        removalInFlight = selection
        runSourceAction {
            defer { removalInFlight = nil }
            guard await action() else { return false }
            if page == selection.page, selected == selection.targetID {
                let visible = model.contentScope(for: page).items
                selected = selection.neighbor(in: visible)
                clearedMediaID = selected == nil ? selection.targetID : nil
            }
            return true
        }
    }

    private func runLibraryHistory(_ direction: HistoryDirection) {
        let startingPage = page
        let startingSelection = selected
        runSourceAction {
            guard let undone = await model.replayHistory(direction) else { return false }
            switch undone {
            case .media(let id):
                if page == startingPage, selected == startingSelection, canReceiveSourceShortcuts,
                   model.contentScope(for: page).items.contains(where: { $0.id == id }) {
                    selected = id
                    clearedMediaID = nil
                    mediaToReveal = MediaReveal(id: id, centered: false, waitsForOrder: true)
                }
            case .directory(let source, let from, let to):
                let previousPage = page
                if let updatedPage = previousPage.renamedDirectory(source: source, from: from, to: to) {
                    for index in pendingSourceShortcuts.indices where pendingSourceShortcuts[index].page == previousPage {
                        pendingSourceShortcuts[index].page = updatedPage
                    }
                    page = updatedPage
                }
                selectedFolder = selectedFolder?.renamedDirectory(source: source, from: from, to: to) ?? selectedFolder
            case .album(let id, let exists, let addedMediaID):
                if page == .virtual(id) {
                    if !exists {
                        navigate(.library)
                    } else if let addedMediaID, selected == startingSelection {
                        selected = addedMediaID
                        clearedMediaID = nil
                        mediaToReveal = MediaReveal(id: addedMediaID, centered: false, waitsForOrder: true)
                    }
                }
            }
            return true
        }
    }

    private func runSourceAction(_ action: @escaping @MainActor () async -> Bool) {
        sourceActionRunning = true
        Task {
            let succeeded = await action()
            sourceActionRunning = false
            if succeeded {
                runNextSourceShortcut()
            } else {
                pendingSourceShortcuts.removeAll()
            }
        }
    }

    private func beginRename(_ edit: SourceNameEdit) {
        guard !model.isWorking, preview == nil else { return }
        guard edit.source.isAvailable,
              edit.mediaID == nil || model.snapshot.media.contains(where: { $0.id == edit.mediaID && $0.isAvailable }) else {
            model.error = SourceRenameError.unavailable.localizedDescription
            return
        }
        editSourceName = edit
    }

    private func open(_ item: Media, among items: [Media], layout: BrowseLayout) {
        guard !model.isWorking else { return }
        if searchDomain == nil { clearMultiSelection(); selected = item.id }
        preview = PreviewSession(items: items, selection: item.id, layout: layout)
    }

    private func openBackgroundAudio() {
        guard canChooseFolder, let track = audio.track, let album = audio.album else { return }
        preview = PreviewSession(items: album.tracks, selection: track.id, layout: .list)
    }

    private func openVideoWork(_ work: IndexedVideoWork) {
        guard !model.isWorking else { return }
        focus = nil
        videoWorkPreview = VideoWorkPreviewSession(work: work)
    }

    private func immersiveAction(in scope: ContentScope) -> (@MainActor () -> Void)? {
        guard canChooseFolder, titleEdit == nil, removalSelection == nil else { return nil }
        let folder = scope.folders.first { $0.page == selectedFolder }
        guard let work = scope.videoWork ?? folder?.page.videoWork(in: model.snapshot.videoWorks) else { return nil }
        return { openVideoWork(work) }
    }

    private func focusBrowser() {
        Task { @MainActor in
            await Task.yield()
            focus = .browser
        }
    }

    private func metadataAction(in scope: ContentScope) -> (@MainActor () -> Void)? {
        guard mediaMetadata == nil, !classifyingPhotos else { return nil }
        let item: Media?
        if let preview {
            item = preview.closingSelection == nil ? preview.media : nil
        } else if let videoWorkPreview {
            item = videoWorkPreview.browsing ? videoWorkPreview.work.video : nil
        } else {
            guard canChooseFolder, titleEdit == nil, removalSelection == nil else { return nil }
            item = scope.items.first { $0.id == selected }
        }
        guard let item else { return nil }
        let items = preview == nil && videoWorkPreview == nil ? scope.items : [item]
        guard canShowInformation(item, among: items) else { return nil }
        return { showInformation(item, among: items) }
    }

    private func canShowInformation(_ item: Media, among items: [Media]) -> Bool {
        guard multiSelection.count > 1, multiSelection.contains(item.id), items.count > 1 else { return true }
        return items.allSatisfy { !multiSelection.contains($0.id) || $0.kind == .image }
    }

    private func showInformation(_ item: Media, among items: [Media]) {
        guard item.kind == .image else { mediaMetadata = item; return }
        informationPhotos = multiSelection.contains(item.id) ? items.filter { multiSelection.contains($0.id) } : [item]
        classifyingPhotos = true
    }
}

enum LibraryPage: Hashable, Sendable {
    case library
    case source(Int64)
    case creator(Int64, String)
    case folder(Int64, String)
    case virtual(Int64)

    static func directory(in source: Source, path: String, workPaths: Set<String>) -> Self {
        if path.isEmpty { return .source(source.id) }
        if source.layout == .multiCreator, !path.contains("/"),
           !workPaths.contains(path), !workPaths.contains("") {
            return .creator(source.id, path)
        }
        return .folder(source.id, path)
    }

    func virtualMembers(in snapshot: LibrarySnapshot) -> [Int64] {
        guard case .virtual(let id) = self else { return [] }
        return snapshot.albums.first { $0.id == id }?.mediaIDs ?? []
    }

    func contains(_ item: Media, virtualMembers: Set<Int64> = []) -> Bool {
        switch self {
        case .library: false
        case .source(let id): item.source.id == id
        case .creator(let id, let name): item.source.id == id && item.creator == name
        case .folder(let id, let key): item.source.id == id && item.relativePath.hasPrefix(key + "/")
        case .virtual: virtualMembers.contains(item.id)
        }
    }

    func videoWork(in works: [IndexedVideoWork]) -> IndexedVideoWork? {
        switch self {
        case .source(let id):
            works.first { $0.video.source.id == id && $0.relativePath.isEmpty }
        case .folder(let id, let path):
            works.first { $0.video.source.id == id && $0.relativePath == path }
        default:
            nil
        }
    }

    func sourceAlbum(in source: Source?, workAlbumPath: String? = nil) -> SourceAlbumKey? {
        guard let source else { return nil }
        let path: String
        switch self {
        case .folder(_, let relativePath): path = relativePath
        case .source: path = ""
        default: return nil
        }
        let key = SourceAlbumKey(sourceID: source.id, relativePath: path)
        let isAlbum = workAlbumPath.map { SourceAlbumKey(sourceID: source.id, relativePath: $0) == key }
            ?? key.matchesLayout(source.layout)
        return isAlbum ? key : nil
    }

    var sourceID: Int64? {
        switch self {
        case .source(let id), .creator(let id, _), .folder(let id, _): id
        case .library, .virtual: nil
        }
    }

    func parent(in layout: iPreviewCore.Layout?) -> (page: LibraryPage, label: String)? {
        switch self {
        case .creator(let id, _):
            return (.source(id), "返回媒体源")
        case .folder(let id, let key):
            if layout == .multiCreator, let separator = key.firstIndex(of: "/") {
                return (.creator(id, String(key[..<separator])), "返回创作者")
            }
            return (.source(id), "返回媒体源")
        case .library, .source, .virtual:
            return nil
        }
    }
}

struct LibraryFolder: Identifiable {
    let page: LibraryPage
    let name: String
    let members: [Media]
    let caption: String

    var cover: Media { members[0] }

    var id: LibraryPage { page }
}

struct ContentScope {
    let title: String
    let subtitle: String
    let items: [Media]
    let folders: [LibraryFolder]
    let source: Source?
    let virtualAlbum: VirtualAlbum?
    let videoWork: IndexedVideoWork?

    init(page: LibraryPage, snapshot: LibrarySnapshot, albumNames: [SourceAlbumKey: String]) {
        let active = snapshot.media.filter(\.existsInSource)
        let source = page.sourceID.flatMap { id in snapshot.sources.first { $0.id == id } }
        self.source = source
        videoWork = source == nil ? nil : page.videoWork(in: snapshot.videoWorks)
        switch page {
        case .library:
            title = "媒体库"
            items = active
            folders = []
            virtualAlbum = nil
        case .source(let id):
            title = source?.name ?? "媒体源"
            let sourceItems = active.filter { page.contains($0) }
            switch (source?.layout, videoWork == nil) {
            case (.multiCreator, true):
                let workPaths = Set(snapshot.videoWorks.lazy.filter { $0.video.source.id == id }.map(\.relativePath))
                folders = Self.groupFolders(sourceItems, by: \.creator) { name, members in
                    let page = LibraryPage.directory(in: members[0].source, path: name, workPaths: workPaths)
                    let caption = workPaths.contains(name)
                        ? "视频作品 · \(members.count) 项" : "\(Set(members.map(Self.folderKey)).count) 个专辑"
                    let key = SourceAlbumKey(sourceID: id, relativePath: name)
                    return LibraryFolder(page: page, name: albumNames[key] ?? name, members: members, caption: caption)
                }
                items = []
            case (.creator, true):
                folders = Self.albumFolders(sourceItems, albumNames: albumNames)
                items = []
            default:
                folders = []
                items = sourceItems
            }
            virtualAlbum = nil
        case .creator(_, let creator):
            title = creator
            items = []
            folders = Self.albumFolders(active.filter { page.contains($0) }, albumNames: albumNames)
            virtualAlbum = nil
        case .folder(let id, let key):
            items = active.filter { page.contains($0) }
            title = albumNames[SourceAlbumKey(sourceID: id, relativePath: key)]
                ?? key.split(separator: "/").last.map(String.init) ?? key
            folders = []
            virtualAlbum = nil
        case .virtual(let id):
            let album = snapshot.albums.first { $0.id == id }
            let byID = Dictionary(uniqueKeysWithValues: snapshot.media.map { ($0.id, $0) })
            title = album?.name ?? "合集"
            items = album?.mediaIDs.compactMap { byID[$0] } ?? []
            folders = []
            virtualAlbum = album
        }

        if videoWork != nil {
            subtitle = "视频作品 · \(items.count) 项"
        } else if let source {
            let count = switch page {
            case .source where source.layout == .multiCreator: Self.sourceFolderCount(folders)
            case .source where source.layout == .creator: "\(folders.count) 个专辑"
            case .creator: "\(folders.count) 个专辑"
            default: "\(items.count) 项"
            }
            subtitle = "\(source.layout.title) · \(count)"
        } else {
            subtitle = "\(items.count) 项"
        }
    }

    private static func sourceFolderCount(_ folders: [LibraryFolder]) -> String {
        let creators = folders.filter {
            if case .creator = $0.page { return true }
            return false
        }.count
        let works = folders.count - creators
        switch (creators, works) {
        case (_, 0): return "\(creators) 位创作者"
        case (0, _): return "\(works) 部作品"
        default: return "\(creators) 位创作者 · \(works) 部作品"
        }
    }

    private static func albumFolders(_ items: [Media], albumNames: [SourceAlbumKey: String]) -> [LibraryFolder] {
        groupFolders(items, by: folderKey) { key, members in
            let cover = members[0]
            let albumKey = SourceAlbumKey(sourceID: cover.source.id, relativePath: key)
            let name = albumNames[albumKey] ?? key.split(separator: "/").last.map(String.init) ?? cover.source.name
            return LibraryFolder(page: .folder(cover.source.id, key), name: name, members: members,
                                 caption: "\(cover.creator) · \(members.count) 项")
        }
    }

    private static func groupFolders(_ items: [Media], by key: (Media) -> String,
                                     folder: (String, [Media]) -> LibraryFolder) -> [LibraryFolder] {
        let groups = Dictionary(grouping: items, by: key)
        var seen: Set<String> = []
        return items.compactMap {
            let id = key($0)
            return seen.insert(id).inserted ? folder(id, groups[id]!) : nil
        }
    }

    static func folderKey(_ media: Media) -> String {
        SourceAlbumKey(media: media).relativePath
    }
}

private struct MediaTile: View {
    let media: Media
    let revision: Int
    let selected: Bool
    let checked: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            MediaThumbnail(media: media, revision: revision, previewCornerRadius: 12)
                .aspectRatio(1.47, contentMode: .fit)
                .clipShape(.rect(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(selected ? Color.ipreviewAccent : .clear, lineWidth: 2)
                }
                .overlay(alignment: .bottomTrailing) {
                    if checked {
                        MediaSelectionMark()
                            .padding(6)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if media.kind == .video {
                        Image(systemName: "play.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 27, height: 27)
                            .background(.black.opacity(0.55), in: Circle())
                            .padding(8)
                    }
                }
            Text(media.name)
                .font(.caption.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.ipreviewAccent : Color.libraryInk.opacity(0.72))
                .lineLimit(1)
        }
        .contentShape(Rectangle())
    }
}
