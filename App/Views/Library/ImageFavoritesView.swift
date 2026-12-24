import OhoCore
import SwiftUI

// MARK: - Image Favorites View & Viewer

/// Gallery of favorited reader pages supporting source/comic filtering, Masonry vs Grid toggle,
/// multi-select save/unfavorite, and a full-screen zoomable viewer.
struct ImageFavoritesView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: ImageFavoritesViewModel?
    @State private var state = ImageFavoritesViewModel.State()
    @State private var showFilterSheet = false

    private let gridColumns = [
        GridItem(.flexible(), spacing: 4),
        GridItem(.flexible(), spacing: 4),
        GridItem(.flexible(), spacing: 4),
    ]

    var body: some View {
        VStack(spacing: 0) {
            if state.selection.isActive {
                MultiSelectToolbar(
                    selectedCount: state.selection.count,
                    onSelectAll: { Task { await viewModel?.selectAll() } },
                    onClear: { Task { await viewModel?.clearSelectedItems() } },
                    onInvert: { Task { await viewModel?.invertSelection() } },
                    actions: [
                        MultiSelectAction(
                            title: "保存到相册",
                            systemImage: "square.and.arrow.down",
                            isDisabled: state.selection.isEmpty
                        ) {
                            Task { await saveSelectedToPhotos() }
                        },
                        MultiSelectAction(
                            title: "取消收藏",
                            systemImage: "heart.slash",
                            role: .destructive,
                            isDisabled: state.selection.isEmpty
                        ) {
                            Task { try? await viewModel?.removeSelected() }
                        },
                    ],
                    onDone: { Task { await viewModel?.clearSelection() } }
                )
                Divider()
            }

            ScrollView {
                if state.isMasonryLayout {
                    masonryLayout
                } else {
                    LazyVGrid(columns: gridColumns, spacing: 4) {
                        ForEach(Array(state.filteredItems.enumerated()), id: \.element.key) { index, item in
                            cellView(item: item, index: index, aspectRatio: 0.75)
                        }
                    }
                    .padding(4)
                }
            }
        }
        .navigationTitle("图片收藏")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Task { try? await viewModel?.toggleLayout() }
                } label: {
                    Image(systemName: state.isMasonryLayout ? "square.grid.3x3" : "rectangle.3.group")
                }
                .accessibilityLabel("切换布局")

                Button {
                    showFilterSheet = true
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                }
                .accessibilityLabel("筛选")

                Button {
                    let next = !state.selection.isActive
                    Task { await viewModel?.setSelecting(next) }
                } label: {
                    Image(systemName: state.selection.isActive ? "checkmark" : "checklist")
                }
                .accessibilityLabel(state.selection.isActive ? "完成" : "多选")
            }
        }
        .sheet(isPresented: $showFilterSheet) {
            filterSheet
        }
        .fullScreenCover(
            isPresented: Binding(
                get: { state.viewerIndex != nil },
                set: { if !$0 { Task { await viewModel?.closeViewer() } } }
            )
        ) {
            if let viewerIndex = state.viewerIndex {
                FavoriteImageViewer(
                    items: state.filteredItems,
                    initialIndex: viewerIndex,
                    onRemoved: {
                        Task { await viewModel?.load() }
                    }
                )
                .environmentObject(container)
            }
        }
        .refreshable { await viewModel?.load() }
        .task { await runViewModel() }
        .onChange(of: state.error) { _, error in
            if let error { container.notifications.error(error) }
        }
    }

    private var masonryLayout: some View {
        let left = state.filteredItems.enumerated().filter { $0.offset % 2 == 0 }
        let right = state.filteredItems.enumerated().filter { $0.offset % 2 == 1 }
        return HStack(alignment: .top, spacing: 12) {
            LazyVStack(spacing: 12) {
                ForEach(left, id: \.element.key) { index, item in
                    masonryCellView(item: item, index: index)
                }
            }
            LazyVStack(spacing: 12) {
                ForEach(right, id: \.element.key) { index, item in
                    masonryCellView(item: item, index: index)
                }
            }
        }
        .padding(16)
    }

    private func masonryCellView(item: ImageFavorite, index: Int) -> some View {
        let isSelected = state.selection.contains(item.key)
        return Button {
            if state.selection.isActive {
                Task { await viewModel?.toggleSelection(item.key) }
            } else {
                Task { await viewModel?.openViewer(at: index) }
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                FavoriteImageThumbnailView(item: item, cornerRadius: 8, preserveAspectRatio: true)

                if state.selection.isActive {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? AnyShapeStyle(TintShapeStyle.tint) : AnyShapeStyle(Color.white))
                        .shadow(radius: 2)
                        .padding(6)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func cellView(item: ImageFavorite, index: Int, aspectRatio: CGFloat) -> some View {
        let isSelected = state.selection.contains(item.key)
        return Button {
            if state.selection.isActive {
                Task { await viewModel?.toggleSelection(item.key) }
            } else {
                Task { await viewModel?.openViewer(at: index) }
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                FavoriteImageThumbnailView(item: item, cornerRadius: 6, aspectRatio: aspectRatio)

                if state.selection.isActive {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? AnyShapeStyle(TintShapeStyle.tint) : AnyShapeStyle(Color.white))
                        .shadow(radius: 2)
                        .padding(6)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var filterSheet: some View {
        NavigationStack {
            Form {
                Section("来源") {
                    Picker(
                        "来源",
                        selection: Binding(
                            get: { state.selectedSourceId },
                            set: { newValue in
                                Task { await viewModel?.setSourceFilter(newValue) }
                            }
                        )
                    ) {
                        Text("全部来源").tag(String?.none)
                        ForEach(state.availableSources, id: \.self) { source in
                            Text(source).tag(String?.some(source))
                        }
                    }
                }

                Section("作品") {
                    Picker(
                        "作品",
                        selection: Binding(
                            get: { state.selectedComicKey },
                            set: { newValue in
                                Task { await viewModel?.setComicFilter(newValue) }
                            }
                        )
                    ) {
                        Text("全部作品").tag(String?.none)
                        ForEach(state.availableComics) { entry in
                            Text(entry.title).tag(String?.some(entry.id))
                        }
                    }
                }
            }
            .navigationTitle("筛选图片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showFilterSheet = false }
                }
            }
        }
    }

    private func runViewModel() async {
        let vm: ImageFavoritesViewModel
        if let existing = viewModel {
            vm = existing
        } else {
            let created = ImageFavoritesViewModel(
                imageFavoritesRepository: container.imageFavoritesRepository,
                preferences: ImageFavoritesPreferences(store: container.preferencesStore)
            )
            viewModel = created
            vm = created
        }
        let stream = await vm.stateStream()
        let observer = Task {
            for await snapshot in stream {
                state = snapshot
            }
        }
        defer { observer.cancel() }
        await vm.load()
        await observer.value
    }

    private func saveSelectedToPhotos() async {
        guard let vm = viewModel else { return }
        let targets = await vm.selectedItems()
        var saved = 0
        for item in targets {
            if let data = try? await container.imageFavoritesRepository.image(for: item) {
                if (try? await PhotosGallerySaver.saveImage(data: data)) != nil {
                    saved += 1
                }
            }
        }
        container.notifications.success("已保存 \(saved)/\(targets.count) 张图片到相册")
        await vm.clearSelection()
    }
}

/// Full-screen paged viewer for favorited images with zoom, open-in-comic, save to Photos, and unfavorite.
struct FavoriteImageViewer: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewerItems: [ImageFavorite]
    let onRemoved: () -> Void

    @State private var currentIndex: Int
    @State private var loadedImages: [String: UIImage] = [:]
    @State private var failedErrors: [String: String] = [:]
    @State private var statusMessage: String?
    @State private var showRemoveConfirm = false
    @State private var openReaderTarget: ImageFavorite?

    init(items: [ImageFavorite], initialIndex: Int, onRemoved: @escaping () -> Void) {
        self._viewerItems = State(initialValue: items)
        self._currentIndex = State(initialValue: max(0, min(initialIndex, max(0, items.count - 1))))
        self.onRemoved = onRemoved
    }

    private var currentItem: ImageFavorite? {
        viewerItems.indices.contains(currentIndex) ? viewerItems[currentIndex] : nil
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                TabView(selection: $currentIndex) {
                    ForEach(Array(viewerItems.enumerated()), id: \.element.key) { index, item in
                        Group {
                            if let image = loadedImages[item.key] {
                                ZoomableImageView(image: image)
                            } else if let error = failedErrors[item.key] {
                                VStack(spacing: 12) {
                                    Image(systemName: "photo.badge.exclamationmark")
                                        .font(.largeTitle)
                                        .foregroundStyle(.white.opacity(0.75))
                                    Text("图片加载失败")
                                        .font(.headline)
                                        .foregroundStyle(.white)
                                    Text(error)
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.65))
                                        .multilineTextAlignment(.center)
                                        .padding(.horizontal, 24)
                                    Button("重试") {
                                        Task { await loadImage(for: item, force: true) }
                                    }
                                    .buttonStyle(.borderedProminent)
                                }
                            } else {
                                ProgressView()
                                    .tint(.white)
                            }
                        }
                        .tag(index)
                        .task(id: item.key) {
                            await loadImage(for: item)
                        }
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))

                if let statusMessage {
                    VStack {
                        Spacer()
                        Text(statusMessage)
                            .font(.caption)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(.bottom, 24)
                    }
                }
            }
            .toolbarBackground(.visible, for: .navigationBar, .bottomBar)
            .toolbarColorScheme(.dark, for: .navigationBar, .bottomBar)
            .navigationTitle(currentItem?.comic.title ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    if let currentItem {
                        Button {
                            openReaderTarget = currentItem
                        } label: {
                            Label("在作品中打开", systemImage: "book.pages")
                        }

                        Spacer()

                        Button {
                            Task { await saveToPhotos(currentItem) }
                        } label: {
                            Label("保存", systemImage: "square.and.arrow.down")
                        }

                        Spacer()

                        Button(role: .destructive) {
                            showRemoveConfirm = true
                        } label: {
                            DestructiveLabel("取消收藏", systemImage: "heart.slash")
                        }
                        .tint(.red)
                    }
                }
            }
            .fullScreenCover(
                isPresented: Binding(
                    get: { openReaderTarget != nil },
                    set: { if !$0 { openReaderTarget = nil } }
                )
            ) {
                if let target = openReaderTarget {
                    NavigationStack {
                        ReaderRouteHostView(
                            comic: target.comic,
                            initialChapterId: target.chapterId,
                            initialPageIndex: target.pageIndex
                        )
                    }
                    .environmentObject(container)
                }
            }
            .confirmationDialog("确定取消收藏这张图片？", isPresented: $showRemoveConfirm, titleVisibility: .visible) {
                Button("取消收藏", role: .destructive) {
                    guard let item = currentItem else { return }
                    Task {
                        try? await container.imageFavoritesRepository.remove(item)
                        onRemoved()
                        viewerItems.removeAll { $0.key == item.key }
                        if viewerItems.isEmpty {
                            dismiss()
                        } else {
                            currentIndex = min(currentIndex, viewerItems.count - 1)
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private func loadImage(for item: ImageFavorite, force: Bool = false) async {
        guard force || loadedImages[item.key] == nil else { return }
        failedErrors[item.key] = nil
        do {
            let data = try await container.imageFavoritesRepository.image(for: item)
            guard !Task.isCancelled else { return }
            if let image = UIImage(data: data) {
                loadedImages[item.key] = image
            } else {
                failedErrors[item.key] = "无法解码图片数据"
            }
        } catch {
            if !Task.isCancelled {
                failedErrors[item.key] = "\(error)"
            }
        }
    }

    private func saveToPhotos(_ item: ImageFavorite) async {
        do {
            let data = try await container.imageFavoritesRepository.image(for: item)
            try await PhotosGallerySaver.saveImage(data: data)
            statusMessage = "已保存到相册"
        } catch {
            statusMessage = "保存失败：\(error)"
        }
    }
}
