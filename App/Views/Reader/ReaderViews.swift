import Foundation
import OhoCore
import SwiftUI

// MARK: - ReaderView

public struct ReaderView: View {
    public let session: PreparedReadingSession
    public let initialPageOverride: Int?

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: ReaderViewModel?
    @State private var chapter: ChapterInfo
    @State private var pageCount: Int = 0
    @State private var pageIndex: Int = 0
    @State private var sliderValue: Double = 0
    @State private var isDraggingSlider = false
    @State private var settings = ReaderSettings()
    @State private var isControlsVisible = false
    @State private var isLoading = true
    @State private var errorMessage: String?

    @State private var preloadProgress: (completed: Int, total: Int)?
    @State private var hasPreviousChapter = false
    @State private var hasNextChapter = false
    @State private var previousChapterTitle: String?
    @State private var nextChapterTitle: String?

    @State private var pageImages: [Int: Data] = [:]
    @State private var loadingPages: Set<Int> = []
    @State private var isCurrentPageFavorited = false

    @State private var showImageActions = false
    @State private var actionPageIndex: Int = 0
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
                    Text(errorMessage)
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
            } else {
                readerCanvas
            }

            if let preloadProgress, preloadProgress.total > 0 {
                VStack(spacing: 8) {
                    ProgressView(value: Double(preloadProgress.completed), total: Double(preloadProgress.total))
                        .tint(.white)
                        .frame(width: 180)
                    Text("预加载 \(preloadProgress.completed) / \(preloadProgress.total)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white)
                }
                .padding(16)
                .background(.ultraThinMaterial.opacity(0.9), in: RoundedRectangle(cornerRadius: 12))
                .environment(\.colorScheme, .dark)
            }

            if isControlsVisible {
                VStack {
                    topToolbar
                    Spacer()
                    bottomToolbar
                }
                .transition(.opacity)
            }

            if let toastMessage {
                VStack {
                    Spacer()
                    Text(toastMessage)
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.black.opacity(0.8), in: Capsule())
                        .padding(.bottom, isControlsVisible ? 100 : 32)
                }
                .transition(.opacity)
                .onAppear {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        withAnimation {
                            if self.toastMessage == toastMessage {
                                self.toastMessage = nil
                            }
                        }
                    }
                }
            }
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
            ReaderSettingsView(
                onSettingsChanged: { updated in
                    settings = updated
                    Task {
                        if let vm = viewModel {
                            try? await vm.updateSettings(updated)
                        }
                    }
                },
                onPreloadAll: {
                    Task { await triggerPreloadAll() }
                }
            )
        }
        .task {
            await bootstrap()
        }
        .onDisappear {
            Task {
                await viewModel?.flushProgress()
            }
        }
    }

    // MARK: - Canvas Modes

    @ViewBuilder
    private var readerCanvas: some View {
        switch settings.mode {
        case .leftToRight:
            pagedReader(reversed: false)
        case .rightToLeft:
            pagedReader(reversed: true)
        case .continuous:
            continuousReader
        }
    }

    private func pagedReader(reversed: Bool) -> some View {
        let displaySelection = Binding<Int>(
            get: {
                let maxIdx = max(0, pageCount - 1)
                return reversed ? (maxIdx - pageIndex) : pageIndex
            },
            set: { newDisplayIndex in
                let maxIdx = max(0, pageCount - 1)
                let logical = reversed ? (maxIdx - newDisplayIndex) : newDisplayIndex
                Task { await goToPage(logical, offset: 0) }
            }
        )

        return TabView(selection: displaySelection) {
            ForEach(0..<pageCount, id: \.self) { displayIdx in
                let maxIdx = max(0, pageCount - 1)
                let logicalIdx = reversed ? (maxIdx - displayIdx) : displayIdx
                ReaderPageView(
                    index: logicalIdx,
                    imageData: pageImages[logicalIdx],
                    doubleTapZoom: settings.doubleTapZoom,
                    longPressZoom: settings.longPressZoom,
                    tapToTurn: settings.tapToTurn,
                    onRequestLoad: { Task { await ensurePageLoaded(logicalIdx) } },
                    onTapCenter: { toggleControls() },
                    onTapLeft: {
                        if settings.tapToTurn {
                            Task {
                                if reversed {
                                    await stepNextPage()
                                } else {
                                    await stepPreviousPage()
                                }
                            }
                        } else {
                            toggleControls()
                        }
                    },
                    onTapRight: {
                        if settings.tapToTurn {
                            Task {
                                if reversed {
                                    await stepPreviousPage()
                                } else {
                                    await stepNextPage()
                                }
                            }
                        } else {
                            toggleControls()
                        }
                    }
                )
                .tag(displayIdx)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .ignoresSafeArea()
    }

    private var continuousReader: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 2) {
                    if hasPreviousChapter {
                        chapterBoundaryButton(
                            title: previousChapterTitle.map { "上一章: \($0)" } ?? "上一章",
                            systemImage: "arrow.up.circle"
                        ) {
                            Task { await switchAdjacent(-1) }
                        }
                    }

                    ForEach(0..<pageCount, id: \.self) { index in
                        ReaderPageView(
                            index: index,
                            imageData: pageImages[index],
                            doubleTapZoom: settings.doubleTapZoom,
                            longPressZoom: settings.longPressZoom,
                            tapToTurn: false,
                            isContinuous: true,
                            onRequestLoad: { Task { await ensurePageLoaded(index) } },
                            onTapCenter: { toggleControls() },
                            onTapLeft: { toggleControls() },
                            onTapRight: { toggleControls() }
                        )
                        .id(index)
                        .onAppear {
                            Task {
                                await ensurePageLoaded(index)
                                await viewModel?.setPageIndex(index, offset: 0)
                                pageIndex = index
                                if !isDraggingSlider {
                                    sliderValue = Double(index)
                                }
                                await viewModel?.preloadAround(index)
                            }
                        }
                    }

                    if hasNextChapter {
                        chapterBoundaryButton(
                            title: nextChapterTitle.map { "下一章: \($0)" } ?? "下一章",
                            systemImage: "arrow.down.circle"
                        ) {
                            Task { await switchAdjacent(1) }
                        }
                    }
                }
            }
            .ignoresSafeArea()
            .onChange(of: pageIndex) { _, newValue in
                if isDraggingSlider {
                    proxy.scrollTo(newValue, anchor: .top)
                }
            }
        }
    }

    private func chapterBoundaryButton(
        title: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                Text(title)
                    .lineLimit(1)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
            .background(Color.white.opacity(0.08))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Toolbars

    private var topToolbar: some View {
        HStack(spacing: 12) {
            Button {
                Task {
                    await viewModel?.flushProgress()
                    dismiss()
                }
            } label: {
                Image(systemName: "chevron.backward")
                    .font(.headline)
                    .frame(width: 36, height: 36)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(chapter.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(session.comic.title)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            }

            Spacer()

            Button {
                actionPageIndex = pageIndex
                Task {
                    if let vm = viewModel {
                        isCurrentPageFavorited = await vm.isImageFavorited(pageIndex: actionPageIndex)
                    }
                    showImageActions = true
                }
            } label: {
                Image(systemName: "photo.badge.plus")
                    .font(.body)
                    .frame(width: 34, height: 34)
            }
            .accessibilityLabel("图片操作")

            Button {
                showChapters = true
            } label: {
                Image(systemName: "list.bullet")
                    .font(.body)
                    .frame(width: 34, height: 34)
            }
            .accessibilityLabel("章节目录")

            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.body)
                    .frame(width: 34, height: 34)
            }
            .accessibilityLabel("阅读设置")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.75))
    }

    private var bottomToolbar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Button {
                    Task { await switchAdjacent(-1) }
                } label: {
                    Image(systemName: "backward.end.fill")
                        .frame(width: 32, height: 32)
                }
                .disabled(!hasPreviousChapter)
                .opacity(hasPreviousChapter ? 1 : 0.4)

                let maxSlider = Double(max(1, pageCount - 1))
                Slider(
                    value: Binding(
                        get: {
                            settings.mode == .rightToLeft ? (maxSlider - sliderValue) : sliderValue
                        },
                        set: { value in
                            let logical = settings.mode == .rightToLeft ? (maxSlider - value) : value
                            sliderValue = logical
                        }
                    ),
                    in: 0...maxSlider,
                    step: 1
                ) { editing in
                    isDraggingSlider = editing
                    if !editing {
                        let target = Int(sliderValue.rounded())
                        Task { await goToPage(target, offset: 0) }
                    }
                }
                .tint(.white)
                .disabled(pageCount <= 1)

                Button {
                    Task { await switchAdjacent(1) }
                } label: {
                    Image(systemName: "forward.end.fill")
                        .frame(width: 32, height: 32)
                }
                .disabled(!hasNextChapter)
                .opacity(hasNextChapter ? 1 : 0.4)
            }

            HStack {
                Text(settings.mode.label)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.7))
                Spacer()
                Text("\(pageCount == 0 ? 0 : pageIndex + 1) / \(pageCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.75))
    }

    private var imageActionsSheet: some View {
        NavigationStack {
            List {
                if settings.mode == .continuous && pageCount > 1 {
                    Section("目标页码") {
                        Picker("页码", selection: $actionPageIndex) {
                            ForEach(0..<pageCount, id: \.self) { idx in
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
                            Task {
                                guard let vm = viewModel else { return }
                                do {
                                    let nowFavorited = try await vm.toggleImageFavorite(pageIndex: actionPageIndex)
                                    isCurrentPageFavorited = nowFavorited
                                    toastMessage = nowFavorited ? "已收藏图片" : "已取消收藏"
                                } catch {
                                    toastMessage = "操作失败: \(error)"
                                }
                                showImageActions = false
                            }
                        } label: {
                            Label(
                                isCurrentPageFavorited ? "取消收藏图片" : "收藏图片",
                                systemImage: isCurrentPageFavorited ? "heart.slash" : "heart"
                            )
                        }
                    }

                    Button {
                        Task {
                            guard let vm = viewModel else { return }
                            do {
                                let data = try await vm.pageData(at: actionPageIndex)
                                try await PhotosGallerySaver.saveImage(data: data)
                                toastMessage = "已保存到相册"
                            } catch {
                                toastMessage = "保存失败: \(error)"
                            }
                            showImageActions = false
                        }
                    } label: {
                        Label("下载图片到相册", systemImage: "square.and.arrow.down")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("第 \(actionPageIndex + 1) 页操作")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { showImageActions = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: - Actions

    private func bootstrap() async {
        let vm = ReaderViewModel(
            session: session,
            readerPreferences: ReaderPreferences(store: container.preferencesStore),
            comicRepository: container.comicRepository,
            imageFavoritesRepository: container.imageFavoritesRepository
        )
        viewModel = vm
        isLoading = true
        await vm.open()
        if let override = initialPageOverride {
            await vm.setPageIndex(override, offset: 0)
        }
        await syncState(from: vm)
        isLoading = false
        await ensurePageLoaded(pageIndex)
        await vm.preloadAround(pageIndex)
    }

    private func syncState(from vm: ReaderViewModel) async {
        chapter = await vm.chapter
        pageCount = await vm.pageCount
        pageIndex = await vm.pageIndex
        sliderValue = Double(pageIndex)
        settings = await vm.settings
        preloadProgress = await vm.preloadProgress
        hasPreviousChapter = await vm.hasPreviousChapter
        hasNextChapter = await vm.hasNextChapter
        previousChapterTitle = await vm.previousChapterTitle
        nextChapterTitle = await vm.nextChapterTitle
        errorMessage = await vm.error
    }

    private func toggleControls() {
        withAnimation(.easeInOut(duration: 0.2)) {
            isControlsVisible.toggle()
        }
    }

    private func goToPage(_ target: Int, offset: Double) async {
        guard let vm = viewModel else { return }
        let maxIndex = max(0, pageCount - 1)
        let clamped = min(max(target, 0), maxIndex)
        pageIndex = clamped
        if !isDraggingSlider {
            sliderValue = Double(clamped)
        }
        await vm.setPageIndex(clamped, offset: offset)
        await ensurePageLoaded(clamped)
        await vm.preloadAround(clamped)
    }

    private func stepNextPage() async {
        if pageIndex + 1 < pageCount {
            await goToPage(pageIndex + 1, offset: 0)
        } else if hasNextChapter {
            await switchAdjacent(1)
        }
    }

    private func stepPreviousPage() async {
        if pageIndex > 0 {
            await goToPage(pageIndex - 1, offset: 0)
        } else if hasPreviousChapter {
            await switchAdjacent(-1)
        }
    }

    private func switchChapter(_ targetId: String) async {
        guard let vm = viewModel else { return }
        isLoading = true
        pageImages.removeAll()
        loadingPages.removeAll()
        await vm.switchToChapter(targetId)
        await syncState(from: vm)
        isLoading = false
        await ensurePageLoaded(pageIndex)
        await vm.preloadAround(pageIndex)
    }

    private func switchAdjacent(_ direction: Int) async {
        guard let vm = viewModel else { return }
        isLoading = true
        pageImages.removeAll()
        loadingPages.removeAll()
        await vm.switchToAdjacent(direction: direction)
        await syncState(from: vm)
        isLoading = false
        await ensurePageLoaded(pageIndex)
        await vm.preloadAround(pageIndex)
    }

    private func ensurePageLoaded(_ index: Int) async {
        guard index >= 0, index < pageCount,
            pageImages[index] == nil,
            !loadingPages.contains(index),
            let vm = viewModel
        else { return }
        loadingPages.insert(index)
        if let data = try? await vm.pageData(at: index) {
            pageImages[index] = data
        }
        loadingPages.remove(index)
    }

    private func triggerPreloadAll() async {
        guard let vm = viewModel else { return }
        preloadProgress = (completed: 0, total: pageCount)
        await vm.preloadAll()
        for idx in 0..<pageCount {
            if let data = await vm.cachedPageData(at: idx) {
                pageImages[idx] = data
            }
        }
        preloadProgress = nil
        toastMessage = "本章已全部预加载"
    }
}

// MARK: - ReaderPageView

private struct ReaderPageView: View {
    let index: Int
    let imageData: Data?
    let doubleTapZoom: Bool
    let longPressZoom: Bool
    let tapToTurn: Bool
    var isContinuous: Bool = false
    let onRequestLoad: () -> Void
    let onTapCenter: () -> Void
    let onTapLeft: () -> Void
    let onTapRight: () -> Void

    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var isLongPressing = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black

                if let imageData, let uiImage = UIImage(data: imageData) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(isLongPressing ? 2.5 : scale)
                        .offset(scale > 1.0 ? offset : .zero)
                        .frame(width: geo.size.width, height: isContinuous ? nil : geo.size.height)
                        .gesture(magnificationGesture)
                        .simultaneousGesture(scale > 1.0 ? dragGesture : nil)
                        .simultaneousGesture(
                            doubleTapZoom
                                ? TapGesture(count: 2).onEnded {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        if scale > 1.05 {
                                            scale = 1.0
                                            lastScale = 1.0
                                            offset = .zero
                                            lastOffset = .zero
                                        } else {
                                            scale = 2.5
                                            lastScale = 2.5
                                        }
                                    }
                                }
                                : nil
                        )
                        .simultaneousGesture(
                            longPressZoom
                                ? LongPressGesture(minimumDuration: 0.35)
                                    .onEnded { _ in
                                        withAnimation(.easeInOut(duration: 0.15)) {
                                            isLongPressing.toggle()
                                        }
                                    }
                                : nil
                        )
                } else {
                    VStack(spacing: 8) {
                        ProgressView()
                            .tint(.white)
                        Text("\(index + 1)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    .frame(
                        width: geo.size.width, height: isContinuous ? max(geo.size.width * 1.3, 300) : geo.size.height)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .local) { location in
                guard scale <= 1.05 else { return }
                let width = geo.size.width
                if !tapToTurn || isContinuous {
                    onTapCenter()
                } else if location.x < width * 0.33 {
                    onTapLeft()
                } else if location.x > width * 0.67 {
                    onTapRight()
                } else {
                    onTapCenter()
                }
            }
            .onAppear {
                if imageData == nil {
                    onRequestLoad()
                }
            }
        }
        .frame(minHeight: isContinuous ? 300 : nil)
    }

    private var magnificationGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let next = lastScale * value.magnification
                scale = min(max(next, 1.0), 4.0)
            }
            .onEnded { _ in
                if scale <= 1.05 {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        scale = 1.0
                        lastScale = 1.0
                        offset = .zero
                        lastOffset = .zero
                    }
                } else {
                    lastScale = scale
                }
            }
    }

    private var dragGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                offset = CGSize(
                    width: lastOffset.width + value.translation.width,
                    height: lastOffset.height + value.translation.height
                )
            }
            .onEnded { _ in
                lastOffset = offset
            }
    }
}

// MARK: - ReaderChaptersView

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
    @State private var isAscending = true
    @State private var isComplete = true
    @State private var isLoading = false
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

    private var displayedChapters: [ChapterInfo] {
        let filtered: [ChapterInfo]
        if groups.count > 1 {
            filtered = chapters.filter { $0.groupId == selectedGroupId }
        } else {
            filtered = chapters
        }
        return filtered.sorted { lhs, rhs in
            isAscending ? lhs.order < rhs.order : lhs.order > rhs.order
        }
    }

    public var body: some View {
        NavigationStack {
            List {
                if groups.count > 1 {
                    Section {
                        Picker("分组", selection: $selectedGroupId) {
                            ForEach(groups, id: \.id) { group in
                                Text(group.title).tag(group.id)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                }

                Section("章节 (\(displayedChapters.count))") {
                    ForEach(displayedChapters, id: \.id) { chapter in
                        let isCurrent = chapter.id == currentChapterId
                        let isDownloaded = downloadedIds.contains(chapter.id)
                        Button {
                            onSelectChapter(chapter.id)
                        } label: {
                            HStack {
                                Text(chapter.title)
                                    .font(.body.weight(isCurrent ? .semibold : .regular))
                                    .foregroundStyle(isCurrent ? AnyShapeStyle(TintShapeStyle.tint) : AnyShapeStyle(Color.primary))
                                Spacer()
                                if isDownloaded {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if isCurrent {
                                    Image(systemName: "book.fill")
                                        .font(.caption)
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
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
                                    Text("加载更多")
                                }
                                Spacer()
                            }
                        }
                        .disabled(isLoading)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("目录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        isAscending.toggle()
                    } label: {
                        Image(systemName: isAscending ? "arrow.up" : "arrow.down")
                    }
                    .accessibilityLabel(isAscending ? "升序" : "降序")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task {
                await load()
            }
        }
    }

    private func load() async {
        chapters = await directory.items
        groups = await directory.groups
        isComplete = await directory.complete
        if selectedGroupId == nil {
            selectedGroupId = groups.first?.id
        }
        let downloaded = await container.downloadRepository.forComic(comic.identity)
        downloadedIds = Set(downloaded.map(\.chapter.id))
    }

    private func loadMore() async {
        isLoading = true
        try? await directory.loadNext()
        await load()
        isLoading = false
    }
}

// MARK: - ReaderRouteHostView

/// Async loader that prepares a `PreparedReadingSession` for navigation routes before presenting `ReaderView`.
struct ReaderRouteHostView: View {
    @EnvironmentObject private var container: OhoAppContainer

    let comic: ComicSummary
    let initialChapterId: String?
    let initialPageIndex: Int

    @State private var session: PreparedReadingSession?
    @State private var errorMessage: String?

    init(
        comic: ComicSummary,
        initialChapterId: String? = nil,
        initialPageIndex: Int = 0
    ) {
        self.comic = comic
        self.initialChapterId = initialChapterId
        self.initialPageIndex = initialPageIndex
    }

    var body: some View {
        Group {
            if let session {
                ReaderView(session: session, initialPageOverride: initialPageIndex)
            } else if let errorMessage {
                ContentUnavailableView(
                    "无法打开阅读器",
                    systemImage: "exclamationmark.triangle",
                    description: Text(errorMessage)
                )
            } else {
                ProgressView("正在准备阅读器...")
            }
        }
        .task(id: "\(comic.identity.key)::\(initialChapterId ?? "")::\(initialPageIndex)") {
            await prepare()
        }
    }

    private func prepare() async {
        errorMessage = nil
        do {
            session = try await ReadingSession.prepare(
                comic: comic,
                requestedChapterId: initialChapterId,
                comicRepository: container.comicRepository,
                historyRepository: container.historyRepository
            )
        } catch {
            errorMessage = "\(error)"
        }
    }
}
