import Foundation
import OhoCore
import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

// MARK: - ReaderView

public struct ReaderView: View {
    public let session: PreparedReadingSession
    public let initialPageOverride: Int?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: ReaderViewModel?
    @State private var cache: ChapterImageCache?
    @State private var chapter: ChapterInfo
    @State private var pageCount: Int = 0
    @State private var pageIndex: Int = 0
    @State private var pageOffset: Double = 0
    @State private var seekNonce: Int = 0
    @State private var sliderValue: Double = 0
    @State private var isDraggingSlider = false
    @State private var settings = ReaderSettings()
    @State private var isControlsVisible = true
    @State private var isLoading = true
    @State private var isSwitchingChapter = false
    @State private var isPreparingAll = false
    @State private var errorMessage: String?

    @State private var canChooseChapters = true
    @State private var canSwitchAdjacent = true
    @State private var hasPreviousChapter: Bool? = nil
    @State private var hasNextChapter: Bool? = nil
    @State private var previousChapterTitle: String?
    @State private var nextChapterTitle: String?

    @State private var visiblePages: [Int] = []
    @State private var edgeButtonDirection: Int = 0
    @State private var isViewportZoomed = false
    @State private var isImageBusy = false
    @State private var isCurrentPageFavorited = false

    @State private var showImageActions = false
    @State private var actionPageIndex: Int = 0
    @State private var actionVisiblePages: [Int] = []
    @State private var showChapters = false
    @State private var showSettings = false
    @State private var toastMessage: String?

    public init(session: PreparedReadingSession, initialPageOverride: Int? = nil) {
        self.session = session
        self.initialPageOverride = initialPageOverride
        _chapter = State(initialValue: session.initialChapter)
    }

    public var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if isLoading {
                ProgressView("加载章节...")
                    .tint(.white)
                    .foregroundStyle(.white)
            } else if let errorMessage, pageCount == 0 {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(.orange)
                    Text("加载章节失败：\(errorMessage)")
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    HStack(spacing: 12) {
                        Button("关闭") { dismiss() }
                            .buttonStyle(.bordered)
                        Button("重试") {
                            Task { await bootstrap() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            } else if pageCount <= 0 {
                VStack(spacing: 16) {
                    topToolbar
                    Spacer()
                    Text("本章没有可读取的图片")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.8))
                    Spacer()
                }
            } else if isPreparingAll, let cache {
                ReaderPreparingView(title: chapter.title, cache: cache, onBack: {
                    Task {
                        await viewModel?.flushProgress()
                        dismiss()
                    }
                })
            } else if let cache {
                ReaderViewportView(
                    cache: cache,
                    mode: settings.mode,
                    pageIndex: pageIndex,
                    pageOffset: pageOffset,
                    seekNonce: seekNonce,
                    tapToTurn: settings.tapToTurn,
                    doubleTapZoom: settings.doubleTapZoom,
                    longPressZoom: settings.longPressZoom,
                    controlsVisible: isControlsVisible,
                    switchingChapter: isSwitchingChapter,
                    canSwitchAdjacent: canSwitchAdjacent,
                    hasPreviousChapter: hasPreviousChapter,
                    hasNextChapter: hasNextChapter,
                    previousChapterTitle: previousChapterTitle,
                    nextChapterTitle: nextChapterTitle,
                    onPageChanged: { newPage in
                        handleViewportPageChanged(newPage)
                    },
                    onPositionChanged: { position in
                        handleViewportPositionChanged(position)
                    },
                    onVisiblePagesChanged: { pages in
                        visiblePages = pages
                    },
                    onToggleControls: {
                        toggleControls()
                    },
                    onPreviousChapter: {
                        Task { await switchAdjacent(-1) }
                    },
                    onNextChapter: {
                        Task { await switchAdjacent(1) }
                    },
                    onEdgeButtonChanged: { direction, zoomed in
                        if edgeButtonDirection != direction {
                            edgeButtonDirection = direction
                        }
                        if isViewportZoomed != zoomed {
                            isViewportZoomed = zoomed
                        }
                    }
                )
                .ignoresSafeArea()

                if isControlsVisible {
                    VStack(spacing: 0) {
                        topToolbar
                        Spacer()
                        bottomToolbar
                    }
                    .transition(.opacity)
                } else if edgeButtonDirection != 0 && !isViewportZoomed {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Button {
                                Task { await switchAdjacent(edgeButtonDirection) }
                            } label: {
                                Image(systemName: edgeButtonDirection < 0 ? "backward.end.fill" : "forward.end.fill")
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 52, height: 52)
                                    .background(Color(white: 0.16).opacity(0.92), in: Circle())
                                    .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
                            }
                            .disabled(isSwitchingChapter)
                            .opacity(isSwitchingChapter ? 0.5 : 1)
                            .accessibilityLabel(edgeButtonDirection < 0 ? "上一章" : "下一章")
                            .padding(.trailing, 20)
                            .padding(.bottom, 28)
                        }
                    }
                    .transition(.opacity)
                }
            }

            if let toastMessage {
                VStack {
                    Spacer()
                    Text(toastMessage)
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.black.opacity(0.85), in: Capsule())
                        .padding(.bottom, isControlsVisible ? 92 : 32)
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }
        }
        .background {
            #if canImport(UIKit)
                InteractivePopGestureEnabler()
            #endif
        }
        .statusBarHidden(!isControlsVisible)
        .sheet(isPresented: $showImageActions) {
            imageActionsSheet
        }
        .sheet(isPresented: $showChapters) {
            ReaderChaptersView(
                directory: session.directory,
                comic: session.comic,
                currentChapterId: chapter.id,
                onSelectChapter: { targetId in
                    showChapters = false
                    Task { await switchChapter(targetId) }
                }
            )
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                ReaderSettingsView(
                    onSettingsChanged: { updated in
                        applyUpdatedSettings(updated)
                    }
                )
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { showSettings = false }
                    }
                }
            }
        }
        .task {
            await bootstrap()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                Task { await viewModel?.flushProgress() }
            }
        }
        .onDisappear {
            cache?.dispose()
            Task {
                await viewModel?.flushProgress()
            }
        }
    }

    // MARK: - Toolbars (1:1 parity with Flutter `_ReaderToolbar`)

    private var topToolbar: some View {
        HStack(spacing: 4) {
            Button {
                Task {
                    await viewModel?.flushProgress()
                    dismiss()
                }
            } label: {
                Image(systemName: "chevron.backward")
                    .font(.body.weight(.semibold))
                    .frame(width: 40, height: 40)
            }
            .accessibilityLabel("返回")

            Text(chapter.title)
                .font(.headline)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                Task { await openImageActions() }
            } label: {
                Image(systemName: "photo")
                    .font(.body)
                    .frame(width: 40, height: 40)
            }
            .disabled(isImageBusy || isSwitchingChapter)
            .opacity(isImageBusy || isSwitchingChapter ? 0.45 : 1)
            .accessibilityLabel("图片操作")

            if canChooseChapters {
                Button {
                    showChapters = true
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.body)
                        .frame(width: 40, height: 40)
                }
                .disabled(isSwitchingChapter)
                .opacity(isSwitchingChapter ? 0.45 : 1)
                .accessibilityLabel("章节")
            }

            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.body)
                    .frame(width: 40, height: 40)
            }
            .accessibilityLabel("阅读器设置")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color(red: 0x22 / 255.0, green: 0x22 / 255.0, blue: 0x22 / 255.0).opacity(0.9))
    }

    private var bottomToolbar: some View {
        HStack(spacing: 8) {
            if canSwitchAdjacent {
                let prevDisabled = isSwitchingChapter || hasPreviousChapter != true
                Button {
                    Task { await switchAdjacent(-1) }
                } label: {
                    Image(systemName: "backward.end.fill")
                        .frame(width: 36, height: 36)
                }
                .disabled(prevDisabled)
                .opacity(prevDisabled ? 0.4 : 1)
                .accessibilityLabel("上一章")
            }

            let maxSlider = Double(max(1, pageCount - 1))
            Slider(
                value: Binding(
                    get: {
                        let current = isDraggingSlider ? sliderValue : Double(pageIndex)
                        return settings.mode == .rightToLeft ? (maxSlider - current) : current
                    },
                    set: { value in
                        let logical = settings.mode == .rightToLeft ? (maxSlider - value) : value
                        sliderValue = logical
                        let target = Int(logical.rounded())
                        if target != pageIndex {
                            seekToPage(target)
                        }
                    }
                ),
                in: 0...maxSlider,
                step: 1
            ) { editing in
                isDraggingSlider = editing
                if !editing {
                    let target = Int(sliderValue.rounded())
                    seekToPage(target)
                }
            }
            .tint(.white)
            .disabled(pageCount <= 1)

            Text("\(pageCount == 0 ? 0 : pageIndex + 1) / \(pageCount)")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.white)
                .fixedSize()

            if canSwitchAdjacent {
                let nextDisabled = isSwitchingChapter || hasNextChapter != true
                Button {
                    Task { await switchAdjacent(1) }
                } label: {
                    Image(systemName: "forward.end.fill")
                        .frame(width: 36, height: 36)
                }
                .disabled(nextDisabled)
                .opacity(nextDisabled ? 0.4 : 1)
                .accessibilityLabel("下一章")
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(red: 0x22 / 255.0, green: 0x22 / 255.0, blue: 0x22 / 255.0).opacity(0.9))
    }

    // MARK: - Image Actions Sheet (1:1 parity with Flutter `_showImageActions`)

    private var imageActionsSheet: some View {
        NavigationStack {
            List {
                if actionVisiblePages.count > 1 {
                    Section {
                        Picker("选择页码", selection: $actionPageIndex) {
                            ForEach(actionVisiblePages, id: \.self) { idx in
                                Text("第 \(idx + 1) 页").tag(idx)
                            }
                        }
                        .onChange(of: actionPageIndex) { _, newValue in
                            Task {
                                if let vm = viewModel {
                                    isCurrentPageFavorited = await vm.isImageFavorited(pageIndex: newValue)
                                }
                            }
                        }
                    }
                }

                Section {
                    if session.comic.sourceId != "local" {
                        Button {
                            Task { await performToggleFavorite(page: actionPageIndex) }
                        } label: {
                            Label(
                                isCurrentPageFavorited ? "取消收藏" : "收藏图片",
                                systemImage: isCurrentPageFavorited ? "bookmark.fill" : "bookmark"
                            )
                        }
                    }

                    Button {
                        Task { await performSaveImage(page: actionPageIndex) }
                    } label: {
                        Label("下载图片", systemImage: "square.and.arrow.down")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("第 \(actionPageIndex + 1) 页")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { showImageActions = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: - Lifecycle & Actions

    private func bootstrap() async {
        let vm = ReaderViewModel(
            session: session,
            readerPreferences: ReaderPreferences(store: container.preferencesStore),
            comicRepository: container.comicRepository,
            imageFavoritesRepository: container.imageFavoritesRepository,
            followingRepository: container.followingRepository,
            readLaterRepository: container.readLaterRepository,
            log: container.appLog
        )
        viewModel = vm
        isLoading = true
        await vm.open()
        if let override = initialPageOverride {
            await vm.setPageIndex(override, offset: 0, completed: false)
        }
        await syncStateAndStartCache(from: vm, resetControls: true)
        isLoading = false
    }

    private func syncStateAndStartCache(from vm: ReaderViewModel, resetControls: Bool) async {
        chapter = await vm.chapter
        pageCount = await vm.pageCount
        pageIndex = await vm.pageIndex
        pageOffset = await vm.pageOffset
        sliderValue = Double(pageIndex)
        settings = await vm.settings
        canChooseChapters = await vm.canChooseChapters
        canSwitchAdjacent = await vm.canSwitchAdjacent
        hasPreviousChapter = await vm.hasPreviousChapterState
        hasNextChapter = await vm.hasNextChapterState
        previousChapterTitle = await vm.previousChapterTitle
        nextChapterTitle = await vm.nextChapterTitle
        errorMessage = await vm.error
        visiblePages = []
        edgeButtonDirection = 0
        if resetControls {
            isControlsVisible = true
        }

        cache?.dispose()
        if let content = await vm.chapterContent, content.pageCount > 0 {
            let nextCache = ChapterImageCache(
                chapter: content,
                ahead: settings.preloadPages,
                log: container.appLog,
                sourceId: session.comic.sourceId,
                comicId: session.comic.id,
                chapterId: chapter.id
            )
            cache = nextCache
            if session.preloadAll {
                isPreparingAll = true
                await nextCache.prepare()
                isPreparingAll = false
            } else {
                isPreparingAll = false
                nextCache.focus(pageIndex)
            }
        } else {
            cache = nil
            isPreparingAll = false
        }
    }

    private func applyUpdatedSettings(_ updated: ReaderSettings) {
        let oldPreload = settings.preloadPages
        settings = updated
        if !session.preloadAll && oldPreload != updated.preloadPages {
            cache?.setAhead(updated.preloadPages, from: pageIndex)
        }
        Task {
            if let vm = viewModel {
                try? await vm.updateSettings(updated)
            }
        }
    }

    private func toggleControls() {
        withAnimation(.easeInOut(duration: 0.18)) {
            isControlsVisible.toggle()
        }
    }

    private func seekToPage(_ target: Int) {
        let clamped = max(0, min(target, max(0, pageCount - 1)))
        let changed = clamped != pageIndex
        pageIndex = clamped
        pageOffset = 0
        if !isDraggingSlider {
            sliderValue = Double(clamped)
        }
        seekNonce += 1
        if !session.preloadAll {
            cache?.focus(clamped)
        }
        if changed, let vm = viewModel {
            let imageLoaded = (clamped < (cache?.pageCount ?? 0)) && cache?[clamped].image != nil
            let completed = imageLoaded && clamped == pageCount - 1
            Task {
                await vm.reportPosition(ReadingPosition(pageIndex: clamped, pageOffset: 0, completed: completed))
            }
        }
    }

    private func handleViewportPageChanged(_ newPage: Int) {
        guard newPage != pageIndex else { return }
        pageIndex = newPage
        if !isDraggingSlider {
            sliderValue = Double(newPage)
        }
        if !session.preloadAll {
            cache?.focus(newPage)
        }
    }

    private func handleViewportPositionChanged(_ position: ReadingPosition) {
        pageOffset = position.pageOffset
        Task {
            await viewModel?.reportPosition(position)
        }
    }

    private func switchChapter(_ targetId: String) async {
        guard let vm = viewModel, !isSwitchingChapter else { return }
        isSwitchingChapter = true
        await vm.switchToChapter(targetId)
        if let err = await vm.error {
            showToast("切换章节失败：\(err)")
        } else {
            await syncStateAndStartCache(from: vm, resetControls: true)
        }
        isSwitchingChapter = false
    }

    private func switchAdjacent(_ direction: Int) async {
        guard let vm = viewModel, !isSwitchingChapter else { return }
        isSwitchingChapter = true
        await vm.switchToAdjacent(direction: direction)
        if let err = await vm.error {
            showToast("切换章节失败：\(err)")
        } else {
            await syncStateAndStartCache(from: vm, resetControls: true)
        }
        isSwitchingChapter = false
    }

    private func openImageActions() async {
        guard !isImageBusy, !isSwitchingChapter, let vm = viewModel else { return }
        isImageBusy = true
        defer { isImageBusy = false }

        let visible: [Int]
        if settings.mode != .continuous || visiblePages.isEmpty {
            visible = [pageIndex]
        } else {
            visible = visiblePages
        }
        var target = pageIndex
        if !visible.contains(target), let first = visible.first {
            target = first
        }
        actionVisiblePages = visible
        actionPageIndex = target
        isCurrentPageFavorited = await vm.isImageFavorited(pageIndex: target)
        showImageActions = true
    }

    private func performToggleFavorite(page: Int) async {
        guard let vm = viewModel else { return }
        showImageActions = false
        do {
            if isCurrentPageFavorited {
                _ = try await vm.toggleImageFavorite(pageIndex: page)
                isCurrentPageFavorited = false
                showToast("已取消收藏")
            } else {
                let rawData: Data
                if let cache {
                    rawData = try await cache.readRawPage(page)
                } else {
                    rawData = try await vm.pageData(at: page)
                }
                let item = try ImageFavorite(
                    comic: session.comic,
                    chapterId: chapter.id,
                    chapterTitle: chapter.title,
                    pageIndex: page,
                    addedAt: Date()
                )
                try await container.imageFavoritesRepository.add(item, data: rawData)
                isCurrentPageFavorited = true
                showToast("图片已收藏")
            }
        } catch {
            await container.appLog.error(
                tag: "reader",
                message: "Toggle image favorite failed",
                error: "\(error)",
                deduplicate: false
            )
            showToast("操作失败：\(error)")
        }
    }

    private func performSaveImage(page: Int) async {
        guard let vm = viewModel else { return }
        showImageActions = false
        do {
            let rawData: Data
            if let cache {
                rawData = try await cache.readRawPage(page)
            } else {
                rawData = try await vm.pageData(at: page)
            }
            try await PhotosGallerySaver.saveImage(data: rawData)
            showToast("图片已保存")
        } catch {
            await container.appLog.error(
                tag: "reader",
                message: "Save image to gallery failed",
                error: "\(error)",
                deduplicate: false
            )
            showToast("操作失败：\(error)")
        }
    }

    private func showToast(_ message: String) {
        withAnimation(.easeInOut(duration: 0.2)) {
            toastMessage = message
        }
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await MainActor.run {
                if toastMessage == message {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        toastMessage = nil
                    }
                }
            }
        }
    }
}

// MARK: - ReaderPreparingView

private struct ReaderPreparingView: View {
    let title: String
    @ObservedObject var cache: ChapterImageCache
    let onBack: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: onBack) {
                    Image(systemName: "chevron.backward")
                        .font(.body.weight(.semibold))
                        .frame(width: 40, height: 40)
                }
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color(red: 0x22 / 255.0, green: 0x22 / 255.0, blue: 0x22 / 255.0).opacity(0.9))

            Spacer()

            VStack(spacing: 16) {
                ProgressView(
                    value: cache.pageCount == 0 ? 1 : Double(cache.completed),
                    total: Double(max(1, cache.pageCount))
                )
                .tint(.white)
                .frame(width: 200)

                Text("正在准备漫画 \(cache.completed) / \(cache.pageCount)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.white)

                Text("整章图片准备完成后开始阅读")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
            }

            Spacer()
        }
    }
}

// MARK: - ReaderChaptersView (1:1 parity with Flutter `ReaderChaptersPage`)

public struct ReaderChaptersView: View {
    public let directory: ChapterDirectory
    public let comic: ComicSummary
    public let currentChapterId: String
    public let onSelectChapter: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: OhoAppContainer

    @State private var chapters: [ChapterInfo] = []
    @State private var groups: [ChapterGroupInfo] = []
    @State private var selectedGroupId: String?
    @State private var descendingGroups: Set<String> = []
    @State private var isComplete = true
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var downloadedIds: Set<String> = []

    public init(
        directory: ChapterDirectory,
        comic: ComicSummary,
        currentChapterId: String,
        onSelectChapter: @escaping (String) -> Void
    ) {
        self.directory = directory
        self.comic = comic
        self.currentChapterId = currentChapterId
        self.onSelectChapter = onSelectChapter
    }

    private var groupKey: String {
        selectedGroupId ?? "__default__"
    }

    private var isDescending: Bool {
        descendingGroups.contains(groupKey)
    }

    private var displayedChapters: [ChapterInfo] {
        let filtered: [ChapterInfo]
        if groups.count > 1 {
            filtered = chapters.filter { $0.groupId == selectedGroupId }
        } else {
            filtered = chapters
        }
        return isDescending ? Array(filtered.reversed()) : filtered
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if groups.count > 1 {
                    Picker("分组", selection: $selectedGroupId) {
                        ForEach(groups, id: \.id) { group in
                            Text(group.title).tag(Optional(group.id))
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(isLoading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }

                if let errorMessage, displayedChapters.isEmpty {
                    ContentUnavailableView {
                        Label("加载失败", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("重试") {
                            Task { await loadInitial() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    ScrollViewReader { proxy in
                        List {
                            ForEach(displayedChapters, id: \.id) { chapter in
                                let isCurrent = chapter.id == currentChapterId
                                let isDownloaded = downloadedIds.contains(chapter.id)
                                Button {
                                    onSelectChapter(chapter.id)
                                } label: {
                                    HStack {
                                        Text(chapter.title)
                                            .font(.body.weight(isCurrent ? .semibold : .regular))
                                            .foregroundStyle(
                                                isCurrent
                                                    ? AnyShapeStyle(TintShapeStyle.tint)
                                                    : AnyShapeStyle(Color.primary)
                                            )
                                        Spacer()
                                        if isDownloaded {
                                            Image(systemName: "arrow.down.circle.fill")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .listRowBackground(
                                    isCurrent ? Color.accentColor.opacity(0.12) : nil
                                )
                                .id(chapter.id)
                            }

                            if !isComplete {
                                Button {
                                    Task { await loadMore() }
                                } label: {
                                    HStack {
                                        Spacer()
                                        if isLoading {
                                            ProgressView()
                                        } else {
                                            Text(errorMessage == nil ? "加载更多" : "重试")
                                        }
                                        Spacer()
                                    }
                                }
                                .disabled(isLoading)
                            }
                        }
                        .listStyle(.insetGrouped)
                        .onChange(of: chapters.count) { _, _ in
                            scrollToCurrent(proxy)
                        }
                        .onAppear {
                            scrollToCurrent(proxy)
                        }
                    }
                }
            }
            .overlay {
                if isLoading && displayedChapters.isEmpty {
                    ProgressView()
                }
            }
            .navigationTitle("章节")
            .logError(errorMessage, tag: "reader", to: container.appLog)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(isDescending ? "倒序" : "正序") {
                        Task { await toggleSortOrder() }
                    }
                    .disabled(isLoading)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task {
                await loadInitial()
            }
        }
    }

    private func scrollToCurrent(_ proxy: ScrollViewProxy) {
        if displayedChapters.contains(where: { $0.id == currentChapterId }) {
            proxy.scrollTo(currentChapterId, anchor: .center)
        }
    }

    private func loadInitial() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        do {
            while true {
                let currentItems = await directory.items
                let complete = await directory.complete
                if complete || currentItems.contains(where: { $0.id == currentChapterId }) {
                    break
                }
                try await directory.loadNext()
            }
            if await directory.groups.count > 1 {
                try await directory.loadAll()
            }
        } catch {
            errorMessage = "\(error)"
        }
        await refreshFromDirectory()
        isLoading = false
    }

    private func loadMore() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        do {
            try await directory.loadNext()
        } catch {
            errorMessage = "\(error)"
        }
        await refreshFromDirectory()
        isLoading = false
    }

    private func toggleSortOrder() async {
        guard !isLoading else { return }
        if !isDescending && !isComplete {
            isLoading = true
            errorMessage = nil
            do {
                try await directory.loadAll()
            } catch {
                errorMessage = "\(error)"
            }
            await refreshFromDirectory()
            isLoading = false
        }
        guard errorMessage == nil else { return }
        if isDescending {
            descendingGroups.remove(groupKey)
        } else {
            descendingGroups.insert(groupKey)
        }
    }

    private func refreshFromDirectory() async {
        chapters = await directory.items
        groups = await directory.groups
        isComplete = await directory.complete
        if selectedGroupId == nil {
            if let current = chapters.first(where: { $0.id == currentChapterId }) {
                selectedGroupId = current.groupId ?? groups.first?.id
            } else {
                selectedGroupId = groups.first?.id
            }
        }
        let downloaded = await container.downloadRepository.forComic(comic.identity)
        downloadedIds = Set(downloaded.map(\.chapter.id))
    }
}

// MARK: - ReaderRouteHostView

/// Async loader that prepares a `PreparedReadingSession` for navigation routes before presenting `ReaderView`.
struct ReaderRouteHostView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: OhoAppContainer

    let comic: ComicSummary
    let initialChapterId: String?
    let initialPageIndex: Int?
    let isOffline: Bool
    let resumePolicy: ReadingResumePolicy

    @State private var session: PreparedReadingSession?
    @State private var errorMessage: String?

    init(
        comic: ComicSummary,
        initialChapterId: String? = nil,
        initialPageIndex: Int? = nil,
        isOffline: Bool = false,
        resumePolicy: ReadingResumePolicy = .firstAvailableChapter
    ) {
        self.comic = comic
        self.initialChapterId = initialChapterId
        self.initialPageIndex = initialPageIndex
        self.isOffline = isOffline
        self.resumePolicy = resumePolicy
    }

    var body: some View {
        Group {
            if let session {
                ReaderView(session: session, initialPageOverride: initialPageIndex)
                    .toolbar(.hidden, for: .navigationBar)
                    .navigationBarBackButtonHidden(true)
            } else if let errorMessage {
                ContentUnavailableView {
                    Label("无法打开阅读器", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") {
                        Task { await prepare() }
                    }
                    .buttonStyle(.borderedProminent)

                    Button("返回") {
                        dismiss()
                    }
                    .buttonStyle(.bordered)
                }
            } else {
                ProgressView("正在准备阅读器...")
            }
        }
        .toolbar {
            if session == nil {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .task(
            id:
                "\(comic.identity.key)::\(initialChapterId ?? "")::\(initialPageIndex.map(String.init) ?? "saved")::\(isOffline)::\(resumePolicy.rawValue)"
        ) {
            await prepare()
        }
    }

    private func prepare() async {
        errorMessage = nil
        do {
            session = try await ReadingSession.prepare(
                comic: comic,
                requestedChapterId: initialChapterId,
                policy: resumePolicy,
                isOffline: isOffline,
                comicRepository: container.comicRepository,
                historyRepository: container.historyRepository
            )
        } catch {
            await container.appLog.error(
                tag: "reader",
                message: "Prepare reading session failed",
                sourceId: comic.sourceId,
                fields: ["comicId": comic.id],
                error: "\(error)",
                deduplicate: false
            )
            errorMessage = "\(error)"
        }
    }
}

#if canImport(UIKit)
    /// Re-enables `UINavigationController.interactivePopGestureRecognizer` when a pushed
    /// SwiftUI view hides the navigation bar / back button (e.g. `ReaderView`).
    private struct InteractivePopGestureEnabler: UIViewControllerRepresentable {
        func makeUIViewController(context: Context) -> Controller {
            Controller()
        }

        func updateUIViewController(_ uiViewController: Controller, context: Context) {
            uiViewController.attachIfNeeded()
        }

        static func dismantleUIViewController(_ uiViewController: Controller, coordinator: ()) {
            uiViewController.restoreIfNeeded()
        }

        final class Controller: UIViewController, UIGestureRecognizerDelegate {
            private weak var attachedNavController: UINavigationController?
            private weak var previousDelegate: (any UIGestureRecognizerDelegate)?
            private var previousIsEnabled: Bool = true
            private var didInstall = false

            override func viewWillAppear(_ animated: Bool) {
                super.viewWillAppear(animated)
                attachIfNeeded()
            }

            override func viewDidAppear(_ animated: Bool) {
                super.viewDidAppear(animated)
                attachIfNeeded()
            }

            override func viewWillDisappear(_ animated: Bool) {
                super.viewWillDisappear(animated)
                if let coordinator = transitionCoordinator {
                    coordinator.notifyWhenInteractionChanges { [weak self] context in
                        if !context.isCancelled {
                            self?.restoreIfNeeded()
                        }
                    }
                } else if isMovingFromParent || isBeingDismissed {
                    restoreIfNeeded()
                }
            }

            func attachIfNeeded() {
                guard let nav = resolvedNavigationController(),
                    let popGesture = nav.interactivePopGestureRecognizer
                else { return }
                if !didInstall || attachedNavController !== nav {
                    restoreIfNeeded()
                    attachedNavController = nav
                    previousDelegate = popGesture.delegate
                    previousIsEnabled = popGesture.isEnabled
                    didInstall = true
                }
                popGesture.isEnabled = true
                popGesture.delegate = self
            }

            func restoreIfNeeded() {
                guard didInstall else { return }
                if let popGesture = attachedNavController?.interactivePopGestureRecognizer,
                    popGesture.delegate === self
                {
                    popGesture.delegate = previousDelegate
                    popGesture.isEnabled = previousIsEnabled
                }
                attachedNavController = nil
                previousDelegate = nil
                didInstall = false
            }

            private func resolvedNavigationController() -> UINavigationController? {
                if let nav = navigationController {
                    return nav
                }
                var current: UIViewController? = parent
                while let vc = current {
                    if let nav = vc as? UINavigationController {
                        return nav
                    }
                    if let nav = vc.navigationController {
                        return nav
                    }
                    current = vc.parent
                }
                return nil
            }

            func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
                guard let nav = attachedNavController else { return false }
                return nav.viewControllers.count > 1
            }
        }
    }
#endif
