import AppKit
import SwiftUI
import iPreviewCore

@MainActor
@Observable
final class PreviewSession {
    let originalItems: [Media]
    private(set) var items: [Media]
    var sort = MediaSort()
    let selection: Int64
    let layout: BrowseLayout
    let video = VideoPlayback()
    var index: Int
    private(set) var closingSelection: Int64?
    var presentedComicSelection: Int64?
    var imageControlsHidden = false
    var imageControlsActivity: Date?
    private var audioSelection: Media?

    var media: Media { audioSelection ?? items[index] }
    var hidesImageControls: Bool { media.kind == .image && imageControlsHidden }

    init(items: [Media], selection: Int64, layout: BrowseLayout) {
        originalItems = items
        self.items = items
        self.selection = selection
        self.layout = layout
        index = items.firstIndex { $0.id == selection }!
    }

    func applyOrder(_ ordered: [Media]) {
        let currentID = items[index].id
        items = ordered
        index = ordered.firstIndex { $0.id == currentID }!
    }

    func selectAudioTrack(_ track: Media) {
        if let destination = items.firstIndex(where: { $0.id == track.id }) {
            moveFromAudio(to: destination)
        } else {
            audioSelection = track
        }
    }

    func moveFromAudio(to destination: Int) {
        audioSelection = nil
        index = destination
    }

    func recordImageControlsActivity() {
        guard let lastActivity = imageControlsActivity else { return }
        if imageControlsHidden || lastActivity.timeIntervalSinceNow < -0.1 {
            imageControlsActivity = .now
        }
    }

    func restorePresentedComicPage() {
        if let presentedComicSelection,
           let presentedIndex = items.firstIndex(where: { $0.id == presentedComicSelection }) {
            index = presentedIndex
        }
        presentedComicSelection = nil
    }

    func dismiss() {
        guard closingSelection == nil else { return }
        restorePresentedComicPage()
        if let audioSelection, items.contains(where: { $0.id == audioSelection.id }) {
            closingSelection = audioSelection.id
        } else {
            closingSelection = items[index].id
        }
    }
}

struct PreviewOrigin {
    let bounds: Anchor<CGRect>
    let cornerRadius: CGFloat
    let image: CGImage?
}

struct PreviewThumbnail {
    let bounds: CGRect
    let visibleBounds: CGRect
    let cornerRadius: CGFloat
    let image: CGImage?

    var aspectRatio: CGFloat? {
        image.map { CGFloat($0.width) / CGFloat($0.height) }
    }
}

struct PreviewOrigins {
    var items: [Int64: PreviewOrigin] = [:]
    var viewport: Anchor<CGRect>?

    func thumbnail(for id: Int64, in geometry: GeometryProxy) -> PreviewThumbnail? {
        guard let item = items[id] else { return nil }
        let bounds = geometry[item.bounds]
        let window = geometry.frame(in: .local)
        let visibleArea = viewport.map { geometry[$0].intersection(window) } ?? window
        let visibleBounds = bounds.intersection(visibleArea)
        guard visibleBounds.width >= 8 && visibleBounds.height >= 8 else { return nil }
        return PreviewThumbnail(bounds: bounds, visibleBounds: visibleBounds, cornerRadius: item.cornerRadius,
                                image: item.image)
    }
}

struct PreviewOriginKey: PreferenceKey {
    static var defaultValue: PreviewOrigins { PreviewOrigins() }

    static func reduce(value: inout PreviewOrigins, nextValue: () -> PreviewOrigins) {
        let next = nextValue()
        value.items.merge(next.items, uniquingKeysWith: { _, latest in latest })
        if let viewport = next.viewport { value.viewport = viewport }
    }
}

extension View {
    func previewScrollViewport() -> some View {
        transformAnchorPreference(key: PreviewOriginKey.self, value: .bounds) { origins, viewport in
            origins.viewport = viewport
        }
    }
}

extension ShortcutAction {
    @MainActor static func previewDirection(for event: NSEvent, timelineFocused: Bool = false) -> KeyEquivalent? {
        if !timelineFocused, previewLeft.matches(event) { return .leftArrow }
        if !timelineFocused, previewRight.matches(event) { return .rightArrow }
        if previewUp.matches(event) { return .upArrow }
        if previewDown.matches(event) { return .downArrow }
        return nil
    }
}

struct MediaPreview: View {
    let session: PreviewSession
    let thumbnail: (Int64) -> PreviewThumbnail?
    let prepareToClose: (Int64, Bool) -> Void
    let close: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var expanded = false
    @ViewState private var closingThumbnail: PreviewThumbnail?
    @ViewState private var videoLocked = false
    @ViewState private var comic = false
    @ViewState private var coverSingle = true
    @ViewState private var comicTurnTarget: Int64?
    @ViewState private var comicGestureActive = false
    @ViewState private var slideState = ImageSlideState.stopped
    @ViewState private var slideInterval = 2.0
    @ViewState private var resolvedImage: Int64?
    @ViewState private var displayedPhotoAspect: CGFloat?
    @ViewState private var resolvedLeftPage: Int64?
    @ViewState private var resolvedRightPage: Int64?
    @FocusState private var focus: Focus?

    private enum Focus: Hashable { case canvas }

    private var media: Media { session.media }
    private var video: VideoPlayback { session.video }

    private var comicSpread: PhotoSpread? {
        guard comic, media.kind == .image else { return nil }
        return PhotoSpread(index: session.index, count: session.items.count, coverSingle: coverSingle) {
            session.items[$0].kind == .image
        }
    }

    private func comicTarget(startingAt index: Int) -> ComicPhotoSpread.Target? {
        guard session.items[index].kind == .image else { return nil }
        let spread = PhotoSpread(index: index, count: session.items.count, coverSingle: coverSingle) {
            session.items[$0].kind == .image
        }
        return ComicPhotoSpread.Target(first: session.items[spread.first],
                                      second: spread.second.map { session.items[$0] },
                                      position: spread.first, activePage: session.items[index].id)
    }

    private var shouldFadeImageControls: Bool {
        media.kind == .image && slideState == .playing && !comicGestureActive && session.closingSelection == nil
    }

    private func revealImageControls() {
        if shouldFadeImageControls { session.recordImageControlsActivity() }
    }

    private var imageControlsAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.22)
    }

    private struct SlideStep: Equatable {
        let current: Int64
        let next: Int64?
        let seconds: Double
        let comic: Bool
        let coverSingle: Bool
    }

    private var slideStep: SlideStep? {
        guard slideState == .playing, media.kind == .image, session.closingSelection == nil else { return nil }
        if let spread = comicSpread {
            guard !comicGestureActive, comicPagesAreReady(spread) else { return nil }
        } else {
            guard resolvedImage == media.id else { return nil }
        }
        return SlideStep(current: media.id, next: nextSlide.map { session.items[$0].id },
                         seconds: slideInterval, comic: comic, coverSingle: coverSingle)
    }

    private var comicReadingSetting: Binding<Bool> {
        Binding(get: { comic }, set: { reading in
            if !reading {
                session.restorePresentedComicPage()
                comicTurnTarget = nil
                comicGestureActive = false
                resolvedLeftPage = nil
                resolvedRightPage = nil
            }
            comic = reading
        })
    }

    private var comicCoverSetting: Binding<Bool> {
        Binding(get: { coverSingle }, set: { single in
            comicTurnTarget = nil
            coverSingle = single
        })
    }

    private func comicPagesAreReady(_ spread: PhotoSpread) -> Bool {
        resolvedLeftPage == session.items[spread.first].id &&
            (spread.second.map { resolvedRightPage == session.items[$0].id } ?? true)
    }

    private var nextSlide: Int? {
        let next = comicSpread.map { $0.next ?? session.items.count } ?? session.index + 1
        guard next < session.items.count, session.items[next].kind == .image else { return nil }
        return next
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let sideInset: CGFloat = 30
            let topInset: CGFloat = 30
            let bottomInset: CGFloat = 86
            let spread = session.closingSelection == nil ? comicSpread : nil
            let destination = CGRect(x: sideInset, y: topInset, width: max(0, size.width - 2 * sideInset),
                                     height: max(0, size.height - topInset - bottomInset))
            let origin = session.closingSelection == nil ? thumbnail(session.selection) : closingThumbnail
            let showChrome = expanded && !session.hidesImageControls
            let source = reduceMotion ? nil : origin
            let displayedThumbnail = thumbnail(media.id)
            let photoAspect = displayedThumbnail?.aspectRatio ?? displayedPhotoAspect
            let photoLayout: PreviewPhotoLayout? = if spread == nil, media.kind == .image, let photoAspect {
                PreviewPhotoLayout(viewport: size, photo: previewMediaBounds(in: destination, aspectRatio: photoAspect),
                                   left: neighbor(toward: .leftArrow) != nil, right: neighbor(toward: .rightArrow) != nil,
                                   top: neighbor(toward: .upArrow) != nil, bottom: neighbor(toward: .downArrow) != nil)
            } else {
                nil
            }
            let stageAspect = photoLayout == nil ? displayedThumbnail?.aspectRatio : photoAspect
            ZStack {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { focus = .canvas }
                    .accessibilityHidden(true)
                Rectangle()
                    .fill(.regularMaterial)
                    .ignoresSafeArea(.container, edges: .top)
                    .opacity(expanded ? 1 : 0)
                    .allowsHitTesting(false)
                if spread == nil {
                    neighbors(in: size, layout: photoLayout)
                        .opacity(expanded ? 1 : 0)
                }
                PreviewStage(progress: expanded || reduceMotion ? 1 : 0, source: source,
                             destination: photoLayout?.photo ?? destination,
                             aspectRatio: spread == nil ? stageAspect : nil) {
                    if let spread, let target = comicTarget(startingAt: session.index) {
                        ComicPhotoSpread(target: target,
                                         previous: spread.previous.flatMap(comicTarget(startingAt:)),
                                         next: spread.next.flatMap(comicTarget(startingAt:)),
                                         shouldTurn: comicTurnTarget == media.id,
                                         reduceMotion: reduceMotion,
                                         poster: { thumbnail($0)?.image },
                                         presented: { session.presentedComicSelection = $0 },
                                         resolved: { first, second in
                                             resolvedLeftPage = first
                                             resolvedRightPage = second
                                         },
                                         navigate: { target in
                                             if let index = session.items.firstIndex(where: { $0.id == target.activePage }) {
                                                 move(to: index)
                                             }
                                         },
                                         trackpadActivity: { active in
                                             comicGestureActive = active
                                             revealImageControls()
                                         })
                    } else {
                        stage(poster: displayedThumbnail?.image)
                    }
                }
                .opacity(expanded || source != nil ? 1 : 0)
                .accessibilityLabel(media.name)
                .onTapGesture { focus = .canvas }
                if !videoLocked {
                    navigation
                        .opacity(showChrome ? 1 : 0)
                        .allowsHitTesting(showChrome)
                        .accessibilityHidden(!showChrome)
                        .disabled(!showChrome || session.closingSelection != nil)
                }
            }
            .frame(width: size.width, height: size.height)
            .focusable()
            .focusEffectDisabled()
            .focused($focus, equals: .canvas)
            .background { PreviewEvents(handleKey: handleKey).allowsHitTesting(false) }
            .overlay(alignment: .bottom) {
                if media.kind == .video, video.message == nil {
                    playerControls
                        .frame(width: min(size.width * 0.74, 680))
                        .padding(.bottom, 16)
                        .opacity(expanded ? 1 : 0)
                        .disabled(session.closingSelection != nil)
                } else if media.kind == .image {
                    ImagePreviewControls(comic: comicReadingSetting, coverSingle: comicCoverSetting, slideState: $slideState,
                                         interval: $slideInterval, focusCanvas: {
                                             revealImageControls()
                                             focus = .canvas
                                         })
                        .padding(.bottom, 16)
                        .opacity(showChrome ? 1 : 0)
                        .allowsHitTesting(showChrome)
                        .accessibilityHidden(!showChrome)
                        .disabled(!showChrome || session.closingSelection != nil)
                }
            }
            .onContinuousHover { phase in
                if case .active = phase { revealImageControls() }
            }
            .simultaneousGesture(TapGesture().onEnded { revealImageControls() })
        }
        .foregroundStyle(.primary)
        .onChange(of: shouldFadeImageControls) { _, active in
            if active { session.imageControlsActivity = .now }
            else {
                session.imageControlsActivity = nil
                withAnimation(imageControlsAnimation) { session.imageControlsHidden = false }
            }
        }
        .onChange(of: session.imageControlsActivity) { _, _ in
            if session.imageControlsHidden {
                withAnimation(imageControlsAnimation) { session.imageControlsHidden = false }
            }
        }
        .task(id: session.imageControlsActivity) {
            guard shouldFadeImageControls, session.imageControlsActivity != nil else { return }
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                return
            }
            guard !Task.isCancelled, shouldFadeImageControls else { return }
            withAnimation(imageControlsAnimation) { session.imageControlsHidden = true }
            focus = .canvas
        }
        .task(id: slideStep) {
            guard let step = slideStep else { return }
            do {
                try await Task.sleep(for: .seconds(step.seconds))
                try Task.checkCancellation()
            } catch is CancellationError {
                return
            } catch {
                preconditionFailure("Unexpected slideshow timer failure: \(error)")
            }
            guard step == slideStep else { return }
            if let next = nextSlide {
                move(to: next)
            } else {
                slideState = .stopped
            }
        }
        .task {
            await Task.yield()
            guard session.closingSelection == nil else { return }
            focus = .canvas
            withAnimation(transitionAnimation) { expanded = true }
        }
        .task(id: media.id) {
            guard session.closingSelection == nil else { return }
            videoLocked = false
            if media.kind != .image {
                slideState = .stopped
                comic = false
            }
            if media.kind == .video {
                video.start(media)
            } else {
                video.stop()
            }
        }
        .onChange(of: video.message) { _, message in
            if message != nil {
                videoLocked = false
                focus = .canvas
            }
        }
        .onChange(of: session.sort) { _, _ in revealImageControls() }
        .onChange(of: session.closingSelection) { _, selection in
            if let selection { dismiss(returningTo: selection) }
        }
        .onDisappear {
            session.imageControlsActivity = nil
            session.imageControlsHidden = false
            video.stop()
        }
        .focusedSceneValue(\.previewPlayAction, media.kind == .image && session.closingSelection == nil ? toggleSlideshowFromCommand : nil)
        .focusedSceneValue(\.previewPlayLabel, media.kind == .image ? slideState.action : nil)
        .accessibilityIdentifier("media-preview")
    }

    private var transitionAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .easeInOut(duration: 0.24)
    }

    private func dismiss(returningTo selection: Int64) {
        video.prepareToClose()
        closingThumbnail = thumbnail(selection)
        prepareToClose(selection, closingThumbnail != nil)
        withAnimation(transitionAnimation, completionCriteria: .logicallyComplete) {
            expanded = false
        } completion: {
            close()
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard session.closingSelection == nil else { return false }
        if ShortcutAction.previewExit.matches(event) {
            if !event.isARepeat { session.dismiss() }
        } else if media.kind == .video, ShortcutAction.previewLock.matches(event) {
            if !event.isARepeat, video.message == nil { toggleVideoLock() }
        } else if media.kind == .video,
                  ShortcutAction.previewCanvas.matches(event) || ShortcutAction.previewCanvasBack.matches(event) {
            if !event.isARepeat { focus = .canvas }
        } else if videoLocked {
            if ShortcutAction.previewPlay.matches(event) {
                if !event.isARepeat { video.toggle() }
            } else if ShortcutAction.previewBackward.matches(event) {
                video.seek(video.elapsed - 15)
            } else if ShortcutAction.previewForward.matches(event) {
                video.seek(video.elapsed + 15)
            } else {
                return false
            }
        } else if focus == .canvas, ShortcutAction.previewDismiss.matches(event) {
            if !event.isARepeat { session.dismiss() }
        } else if let direction = ShortcutAction.previewDirection(for: event) {
            if let destination = neighbor(toward: direction) { move(to: destination) }
        } else {
            return false
        }
        revealImageControls()
        return true
    }

    private func toggleVideoLock() {
        videoLocked.toggle()
        focus = .canvas
    }

    private func toggleSlideshowFromCommand() {
        if let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat { return }
        slideState.togglePlayback()
    }

    @ViewBuilder
    private func stage(poster: CGImage?) -> some View {
        if media.kind == .video {
            if let message = video.message {
                PreviewError(message: message)
            } else {
                VideoPlaybackCanvas(video: video)
                    .background {
                        if let poster {
                            Image(decorative: poster, scale: 1)
                                .resizable()
                                .scaledToFit()
                        }
                    }
            }
        } else if media.kind == .image {
            PhotoCanvas(media: media, poster: poster, onResolved: { resolvedImage = $0 },
                        onAspectChange: { displayedPhotoAspect = $0 })
        }
    }

    private var navigation: some View {
        ZStack {
            HStack {
                navigationButton(toward: .leftArrow, icon: "chevron.left", label: "左侧媒体", shortcut: .previewLeft)
                Spacer()
                navigationButton(toward: .rightArrow, icon: "chevron.right", label: "右侧媒体", shortcut: .previewRight)
            }
            .padding(.horizontal, 3)
            VStack {
                navigationButton(toward: .upArrow, icon: "chevron.up", label: "上方媒体", shortcut: .previewUp)
                Spacer()
                navigationButton(toward: .downArrow, icon: "chevron.down", label: "下方媒体", shortcut: .previewDown)
            }
            .padding(.top, 3)
            .padding(.bottom, 57)
        }
    }

    @ViewBuilder
    private func navigationButton(toward key: KeyEquivalent, icon: String, label: String, shortcut: ShortcutAction) -> some View {
        if let destination = neighbor(toward: key) {
            Button {
                move(to: destination)
                focus = .canvas
            } label: {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .regular))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .help("\(label)（\(shortcut.label)）")
        }
    }

    private func neighbor(toward key: KeyEquivalent) -> Int? {
        if let spread = comicSpread {
            switch key {
            case .leftArrow: return spread.previous
            case .rightArrow: return spread.next
            default: return nil
            }
        }
        return session.layout.neighbor(of: session.index, toward: key, count: session.items.count)
    }

    private func move(to index: Int) {
        let turningPage = comicSpread != nil && session.items[index].kind == .image
        if turningPage {
            comicTurnTarget = session.items[index].id
        } else {
            comicTurnTarget = nil
            session.presentedComicSelection = nil
        }
        session.index = index
    }

    private func neighbors(in size: CGSize, layout: PreviewPhotoLayout?) -> some View {
        let side = CGSize(width: size.width * 0.27, height: size.height * 0.54)
        let edge = CGSize(width: size.width * 0.54, height: size.height * 0.22)
        let fit = layout != nil
        return ZStack {
            neighborThumbnail(toward: .leftArrow, size: layout?.left.size ?? side, fit: fit)
                .position(x: layout?.left.midX ?? size.width * 0.07, y: layout?.left.midY ?? size.height / 2)
            neighborThumbnail(toward: .rightArrow, size: layout?.right.size ?? side, fit: fit)
                .position(x: layout?.right.midX ?? size.width * 0.93, y: layout?.right.midY ?? size.height / 2)
            neighborThumbnail(toward: .upArrow, size: layout?.top.size ?? edge, fit: fit)
                .position(x: layout?.top.midX ?? size.width / 2, y: layout?.top.midY ?? size.height * 0.07)
            neighborThumbnail(toward: .downArrow, size: layout?.bottom.size ?? edge, fit: fit)
                .position(x: layout?.bottom.midX ?? size.width / 2, y: layout?.bottom.midY ?? size.height * 0.93)
        }
        .frame(width: size.width, height: size.height)
        .opacity(0.31)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func neighborThumbnail(toward key: KeyEquivalent, size: CGSize, fit: Bool) -> some View {
        if let position = neighbor(toward: key) {
            let neighbor = session.items[position]
            PreviewNeighborThumbnail(media: neighbor, poster: thumbnail(neighbor.id)?.image, fit: fit)
                .frame(width: size.width, height: size.height)
                .clipShape(.rect(cornerRadius: fit ? 0 : 12))
                .blur(radius: 7)
                .opacity(size.width > 0 && size.height > 0 ? 1 : 0)
        }
    }

    private var playerControls: some View {
        HStack(spacing: 12) {
            skipButton(seconds: -15, icon: "gobackward.15", label: "后退 15 秒")

            Button {
                video.toggle()
                focus = .canvas
            } label: {
                Image(systemName: video.isPlaying ? "pause.fill" : "play.fill")
                    .font(.callout.weight(.semibold))
                    .frame(width: 20)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(video.isPlaying ? "暂停视频" : "播放视频")
            .help("\(video.isPlaying ? "暂停视频" : "播放视频")\(videoLocked ? "（\(ShortcutAction.previewPlay.label)）" : "")")

            skipButton(seconds: 15, icon: "goforward.15", label: "前进 15 秒")

            VideoTimeline(video: video, focus: $focus, control: .canvas, spacing: 12,
                          showsKeyboardFocus: .constant(false), allowsKeyboardFocus: false)
                .id(media.id)

            Button(action: toggleVideoLock) {
                Label(videoLocked ? "已锁定" : "锁定", systemImage: videoLocked ? "lock.fill" : "lock.open")
                    .foregroundStyle(videoLocked ? Color.ipreviewAccent : .primary)
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("视频锁定")
            .accessibilityValue(videoLocked ? "已锁定" : "未锁定")
            .help("\(videoLocked ? "解除锁定" : "锁定当前视频")（\(ShortcutAction.previewLock.label)）")
        }
        .font(.caption)
        .padding(.horizontal, 15)
        .frame(height: 42)
        .previewGlass(in: Capsule(), interactive: true)
    }

    private func skipButton(seconds: Double, icon: String, label: String) -> some View {
        Button {
            video.seek(video.elapsed + seconds)
            focus = .canvas
        } label: {
            Image(systemName: icon)
                .font(.system(size: 15))
                .frame(width: 23, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(video.duration <= 0)
        .accessibilityLabel(label)
        .help(videoLocked ? "\(label)（\(seconds < 0 ? ShortcutAction.previewBackward.label : ShortcutAction.previewForward.label)）" : label)
    }
}

private struct PreviewNeighborThumbnail: View {
    private struct Load: Equatable {
        let media: Media
        let poster: CGImage?
    }

    let media: Media
    let poster: CGImage?
    var fit = false
    @ViewState private var displayedImage: CGImage?

    var body: some View {
        GeometryReader { geometry in
            if let image = poster ?? displayedImage {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: fit ? .fit : .fill)
                    .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
        .task(id: Load(media: media, poster: poster)) {
            guard !Task.isCancelled else { return }
            if let poster {
                displayedImage = poster
                return
            }
            let load = Task.detached(priority: .utility) { () -> CGImage? in
                guard !Task.isCancelled else { return nil }
                return await MediaImages.thumbnail(for: media)
            }
            let image = await withTaskCancellationHandler {
                await load.value
            } onCancel: {
                load.cancel()
            }
            if !Task.isCancelled { displayedImage = image }
        }
    }
}

private struct PreviewTitleBar: View {
    let session: PreviewSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var feedback: CopyFeedback?

    private struct CopyFeedback: Equatable {
        let mediaID: Int64
        let token = UUID()
    }

    private var didCopy: Bool { feedback?.mediaID == session.media.id }

    var body: some View {
        ZStack {
            Color.clear.contentShape(Rectangle())
                .onTapGesture { session.recordImageControlsActivity() }
                .accessibilityHidden(true)
            titleControls
                .opacity(session.hidesImageControls ? 0 : 1)
                .allowsHitTesting(!session.hidesImageControls)
                .accessibilityHidden(session.hidesImageControls)
                .disabled(session.hidesImageControls)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: session.hidesImageControls)
        .onContinuousHover { phase in
            if case .active = phase { session.recordImageControlsActivity() }
        }
    }

    private var titleControls: some View {
        @Bindable var session = session
        return Group {
            if didCopy {
                Label("已复制", systemImage: "checkmark.circle.fill")
                    .transition(.opacity)
            } else {
                Text(session.media.name)
                    .transition(.opacity)
            }
        }
            .font(.callout.weight(.semibold))
            .lineLimit(1)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: didCopy)
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: copyFilename)
            .accessibilityAddTraits(.isHeader)
            .accessibilityAction(named: Text("复制文件名"), copyFilename)
            .help("双击复制文件名")
            .onChange(of: session.media.id) { _, _ in feedback = nil }
            .task(id: feedback) {
                guard let feedback else { return }
                try? await Task.sleep(for: .seconds(1.2))
                if !Task.isCancelled, self.feedback == feedback { self.feedback = nil }
            }
            .padding(.horizontal, 58)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.regularMaterial)
            .overlay(alignment: .leading) {
                Button {
                    session.dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.callout.weight(.semibold))
                        .frame(width: 32, height: 32)
                        .contentShape(Circle())
                        .previewGlass(in: Circle(), interactive: true)
                }
                .buttonStyle(.plain)
                .disabled(session.closingSelection != nil)
                .accessibilityLabel("关闭预览")
                .help("关闭预览（\(ShortcutAction.previewExit.label)）")
                .padding(.leading, 12)
            }
            .overlay(alignment: .trailing) {
                if session.media.kind == .video {
                    VideoPlaybackSettings(video: session.video)
                        .disabled(session.closingSelection != nil)
                        .padding(.trailing, 12)
                } else if session.media.kind == .image {
                    MediaSortMenu(sort: $session.sort)
                        .disabled(session.items.count < 2 || session.closingSelection != nil)
                        .padding(.trailing, 12)
                }
            }
            .task(id: session.sort) {
                guard session.media.kind != .audio else { return }
                let request = MediaSortRequest(items: session.originalItems, sort: session.sort)
                let ordered = await request.ordered()
                if !Task.isCancelled, session.closingSelection == nil { session.applyOrder(ordered) }
            }
    }

    private func copyFilename() {
        guard session.closingSelection == nil else { return }
        let media = session.media
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        if clipboard.setString(media.name, forType: .string), media.kind == .image || media.kind == .video {
            feedback = CopyFeedback(mediaID: media.id)
        }
    }
}

struct PreviewWindowChrome: NSViewRepresentable {
    let session: PreviewSession

    func makeNSView(context: Context) -> WindowChromeView { WindowChromeView(session: session) }
    func updateNSView(_ view: WindowChromeView, context: Context) { }

    static func dismantleNSView(_ view: WindowChromeView, coordinator: ()) {
        view.uninstallTitleBar()
    }

    final class WindowChromeView: NSView {
        private let session: PreviewSession
        private let titleBar: TitleBarHost
        private var wheelActivityMonitor: Any?
        private var hiddenButtons: [(button: NSButton, wasHidden: Bool)] = []
        private var layoutObservation: NSKeyValueObservation?

        init(session: PreviewSession) {
            self.session = session
            titleBar = TitleBarHost(rootView: PreviewTitleBar(session: session))
            super.init(frame: .zero)
            titleBar.sizingOptions = []
            titleBar.safeAreaRegions = []
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            uninstallTitleBar()
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, let frameView = window.contentView?.superview else { return }
            let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
            for type in types {
                if let button = window.standardWindowButton(type) {
                    hiddenButtons.append((button, button.isHidden))
                    button.isHidden = true
                }
            }
            // Keep the native toolbar installed so the split view and thumbnail coordinates stay put.
            frameView.addSubview(titleBar, positioned: .above, relativeTo: nil)
            titleBar.autoresizingMask = frameView.isFlipped ? [.width, .maxYMargin] : [.width, .minYMargin]
            updateTitleBarFrame()
            wheelActivityMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                if let self, event.window === self.window, event.momentumPhase.isEmpty {
                    session.recordImageControlsActivity()
                }
                return event
            }
            layoutObservation = window.observe(\.contentLayoutRect) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.updateTitleBarFrame() }
            }
        }

        private func updateTitleBarFrame() {
            guard let window, let parent = titleBar.superview else { return }
            let bounds = parent.bounds
            let content = parent.convert(window.contentLayoutRect, from: nil)
            let toolbarHeight = parent.isFlipped ? content.minY - bounds.minY : bounds.maxY - content.maxY
            let height = max(36, toolbarHeight)
            let top = parent.isFlipped ? bounds.minY : bounds.maxY - height
            titleBar.frame = NSRect(x: bounds.minX, y: top, width: bounds.width, height: height)
        }

        func uninstallTitleBar() {
            if let wheelActivityMonitor { NSEvent.removeMonitor(wheelActivityMonitor) }
            wheelActivityMonitor = nil
            layoutObservation = nil
            titleBar.removeFromSuperview()
            for (button, wasHidden) in hiddenButtons { button.isHidden = wasHidden }
            hiddenButtons.removeAll()
        }
    }

    private final class TitleBarHost: NSHostingView<PreviewTitleBar> {
        override var mouseDownCanMoveWindow: Bool { false }
    }
}

private struct PreviewPhotoLayout {
    let photo: CGRect
    let left: CGRect
    let right: CGRect
    let top: CGRect
    let bottom: CGRect

    init(viewport: CGSize, photo original: CGRect, left: Bool, right: Bool, top: Bool, bottom: Bool) {
        let gap: CGFloat = 8
        let outerPadding: CGFloat = 4
        let minimumPhotoScale: CGFloat = 0.80
        let baselineGrowth: CGFloat = 1.35
        let growth: CGFloat = 2.25
        let halfWidth = original.width / 2
        let halfHeight = original.height / 2
        let crossHeight = 2 * min(original.midY, viewport.height - original.midY) - 2 * outerPadding
        let crossWidth = 2 * min(original.midX, viewport.width - original.midX) - 2 * outerPadding
        // Reconstruct the fitted neighbor boxes of the accepted size baseline.
        let sideDepth = min(140, viewport.width * 0.18) * 0.68
        let edgeDepth = min(110, viewport.height * 0.18) * 0.68
        let sides: [(present: Bool, space: CGFloat, halfPhoto: CGFloat, legacyDepth: CGFloat, horizontal: Bool)] = [
            (left, original.midX, halfWidth, sideDepth, true),
            (right, viewport.width - original.midX, halfWidth, sideDepth, true),
            (top, original.midY, halfHeight, edgeDepth, false),
            (bottom, viewport.height - original.midY, halfHeight, edgeDepth, false),
        ]
        let availableDepths = sides.map { $0.space - $0.halfPhoto * minimumPhotoScale - gap - outerPadding }

        func primaryScale(for depths: [CGFloat]) -> CGFloat {
            zip(sides, depths).reduce(1) { scale, item in
                let (side, depth) = item
                guard depth > 0 else { return scale }
                return min(scale, (side.space - gap - outerPadding - depth) / side.halfPhoto)
            }
        }

        let baselineDepths = zip(sides, availableDepths).map { side, available -> CGFloat in
            guard side.present else { return 0 }
            let exposed = min(side.legacyDepth, max(0, side.space - side.halfPhoto))
            let depth = min(baselineGrowth * exposed, available, side.halfPhoto)
            return depth >= 12 ? depth : 0
        }
        let baselineScale = primaryScale(for: baselineDepths)
        let baselineSideHeight = min(baselineGrowth * min(280, original.height * 0.62), original.height * baselineScale)
        let baselineEdgeWidth = min(baselineGrowth * min(280, original.width * 0.62), original.width * baselineScale)

        let proposed = sides.indices.map { index -> (depth: CGFloat, cross: CGFloat) in
            let depth = baselineDepths[index] * growth
            let cross = (sides[index].horizontal ? baselineSideHeight : baselineEdgeWidth) * growth
            guard depth > 0, cross > 0 else { return (0, 0) }
            let crossLimit = sides[index].horizontal ? crossHeight : crossWidth
            let scale = max(0, min(1, availableDepths[index] / depth, crossLimit / cross))
            return (depth * scale, cross * scale)
        }
        let proposedScale = primaryScale(for: proposed.map(\.depth))
        let photoArea = original.width * original.height * proposedScale * proposedScale
        let hasSideNeighbors = proposed[0].depth > 0 || proposed[1].depth > 0
        let hasVerticalNeighbors = proposed[2].depth > 0 || proposed[3].depth > 0
        let fitted = sides.indices.map { index -> (depth: CGFloat, cross: CGFloat) in
            let (depth, cross) = proposed[index]
            guard depth > 0 else { return (0, 0) }
            let horizontal = sides[index].horizontal
            let hasPerpendicularNeighbor = horizontal ? hasVerticalNeighbors : hasSideNeighbors
            let photoCross = horizontal ? original.height : original.width
            let crossScale = hasPerpendicularNeighbor ? photoCross * proposedScale / cross : 1
            let scale = min(1, crossScale, sqrt(0.9 * photoArea / (depth * cross)))
            return depth * scale >= 12 ? (depth * scale, cross * scale) : (0, 0)
        }

        let scale = primaryScale(for: fitted.map(\.depth))
        let image = original.insetBy(dx: halfWidth * (1 - scale), dy: halfHeight * (1 - scale))
        photo = image
        let (l, r, t, b) = (fitted[0], fitted[1], fitted[2], fitted[3])
        self.left = l.depth == 0 ? .zero : CGRect(x: image.minX - gap - l.depth, y: image.midY - l.cross / 2,
                                                 width: l.depth, height: l.cross)
        self.right = r.depth == 0 ? .zero : CGRect(x: image.maxX + gap, y: image.midY - r.cross / 2,
                                                  width: r.depth, height: r.cross)
        self.top = t.depth == 0 ? .zero : CGRect(x: image.midX - t.cross / 2, y: image.minY - gap - t.depth,
                                                width: t.cross, height: t.depth)
        self.bottom = b.depth == 0 ? .zero : CGRect(x: image.midX - b.cross / 2, y: image.maxY + gap,
                                                   width: b.cross, height: b.depth)
    }
}

private func previewMediaBounds(in bounds: CGRect, aspectRatio: CGFloat?, fill: Bool = false) -> CGRect {
    guard let aspectRatio else { return bounds }
    let widthLimitedHeight = bounds.width / aspectRatio
    let height = fill ? max(bounds.height, widthLimitedHeight) : min(bounds.height, widthLimitedHeight)
    return bounds.insetBy(dx: (bounds.width - height * aspectRatio) / 2,
                          dy: (bounds.height - height) / 2)
}

private struct PreviewStage<Content: View>: View, Animatable {
    nonisolated var progress: CGFloat
    let source: PreviewThumbnail?
    let destination: CGRect
    let aspectRatio: CGFloat?
    @ViewBuilder let content: () -> Content

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let fitted = previewMediaBounds(in: destination, aspectRatio: aspectRatio)
        let fallback = fitted.insetBy(dx: fitted.width * 0.10, dy: fitted.height * 0.10)
        let clip = interpolate(from: source?.visibleBounds ?? fallback, to: fitted)
        let media = interpolate(from: previewMediaBounds(in: source?.bounds ?? fallback,
                                                         aspectRatio: aspectRatio, fill: true), to: fitted)
        let radius = interpolate(from: source?.cornerRadius ?? 12, to: 12)

        content()
            .frame(width: media.width, height: media.height)
            .position(x: media.midX - clip.minX, y: media.midY - clip.minY)
            .frame(width: clip.width, height: clip.height)
            .clipShape(.rect(cornerRadius: radius))
            .position(x: clip.midX, y: clip.midY)
    }

    private func interpolate(from start: CGRect, to end: CGRect) -> CGRect {
        CGRect(x: interpolate(from: start.minX, to: end.minX),
               y: interpolate(from: start.minY, to: end.minY),
               width: interpolate(from: start.width, to: end.width),
               height: interpolate(from: start.height, to: end.height))
    }

    private func interpolate(from start: CGFloat, to end: CGFloat) -> CGFloat {
        start + (end - start) * progress
    }
}

extension View {
    @ViewBuilder
    func previewGlass(in shape: some Shape, interactive: Bool = false) -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular.interactive(interactive), in: shape)
        } else {
            background(.regularMaterial, in: shape)
        }
    }
}
