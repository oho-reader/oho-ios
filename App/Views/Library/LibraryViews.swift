import OhoCore
import SwiftUI

// MARK: - Following View

/// Followed comics grouped into "有更新" and "其他追更" with manual/auto update checks.
struct FollowingView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var updatedEntries: [FollowingEntry] = []
    @State private var otherEntries: [FollowingEntry] = []
    @State private var autoCheck = false
    @State private var sourceNames: [String: String] = [:]
    @State private var isChecking = false
    @State private var hasLoaded = false
    @State private var isSelecting = false
    @State private var selectedKeys: Set<String> = []
    @State private var showAutoCheckSheet = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !hasLoaded && updatedEntries.isEmpty && otherEntries.isEmpty {
                ProgressView("加载中...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if updatedEntries.isEmpty && otherEntries.isEmpty {
                ContentUnavailableView(
                    "暂无追更",
                    systemImage: "bell.slash",
                    description: Text("在漫画详情页开启追更后，更新会显示在这里")
                )
            } else {
                List {
                    if !updatedEntries.isEmpty {
                        Section("有更新") {
                            ForEach(updatedEntries, id: \.comic.identity.key) { entry in
                                followingRow(entry)
                            }
                        }
                    }

                    if !otherEntries.isEmpty {
                        Section("其他追更") {
                            ForEach(otherEntries, id: \.comic.identity.key) { entry in
                                followingRow(entry)
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }

            if isSelecting {
                MultiSelectToolbar(
                    selectedCount: selectedKeys.count,
                    onSelectAll: {
                        selectedKeys = Set((updatedEntries + otherEntries).map(\.comic.identity.key))
                    },
                    onClear: { selectedKeys.removeAll() },
                    onInvert: {
                        let all = Set((updatedEntries + otherEntries).map(\.comic.identity.key))
                        selectedKeys = all.symmetricDifference(selectedKeys)
                    },
                    actions: [
                        MultiSelectAction(
                            title: "取消追更",
                            systemImage: "bell.slash",
                            role: .destructive,
                            isDisabled: selectedKeys.isEmpty
                        ) {
                            Task { await removeSelected() }
                        }
                    ],
                    onDone: {
                        isSelecting = false
                        selectedKeys.removeAll()
                    }
                )
            }
        }
        .navigationTitle("追更")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Task { await checkAll() }
                } label: {
                    if isChecking {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(isChecking || (updatedEntries.isEmpty && otherEntries.isEmpty))
                .accessibilityLabel("检查全部更新")

                Button {
                    isSelecting.toggle()
                    if !isSelecting { selectedKeys.removeAll() }
                } label: {
                    Image(systemName: isSelecting ? "checkmark" : "checklist")
                }
                .accessibilityLabel(isSelecting ? "完成" : "多选")

                Button {
                    showAutoCheckSheet = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .accessibilityLabel("追更设置")
            }
        }
        .refreshable {
            await load()
        }
        .task {
            await load()
        }
        .sheet(isPresented: $showAutoCheckSheet) {
            NavigationStack {
                Form {
                    Section {
                        Toggle(
                            "自动检查更新",
                            isOn: Binding(
                                get: { autoCheck },
                                set: { value in
                                    autoCheck = value
                                    Task { try? await container.followingPreferences.setEnabled(value) }
                                }
                            ))
                    } footer: {
                        Text("开启后，应用在前台时每日自动检查一次追更列表中的新章节。")
                    }
                }
                .navigationTitle("追更设置")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { showAutoCheckSheet = false }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func followingRow(_ entry: FollowingEntry) -> some View {
        let key = entry.comic.identity.key
        let footerText =
            entry.hasUpdates
            ? "未读 \(entry.unread.count) 章"
            : "已读至最新"
        let row = ComicRowView(
            comic: entry.comic,
            scene: .library,
            footer: footerText,
            sourceBadge: sourceNames[entry.comic.sourceId] ?? entry.comic.sourceId,
            progressBadge: entry.hasUpdates ? "\(entry.unread.count) 新" : nil,
            isSelecting: isSelecting,
            isSelected: selectedKeys.contains(key)
        )

        if isSelecting {
            Button {
                if selectedKeys.contains(key) {
                    selectedKeys.remove(key)
                } else {
                    selectedKeys.insert(key)
                }
            } label: {
                row
            }
            .buttonStyle(.plain)
        } else {
            ChevronlessNavigationRow(value: OhoRoute.comicDetail(entry.comic)) {
                row
            }
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) {
                    Task {
                        try? await container.followingRepository.delete(identities: [entry.comic.identity])
                        await load()
                    }
                } label: {
                    Label("取消追更", systemImage: "bell.slash")
                }
            }
            .contextMenu {
                Button {
                    Task {
                        _ = try? await container.followingCheckCoordinator.check(identity: entry.comic.identity)
                        await load()
                    }
                } label: {
                    Label("检查更新", systemImage: "arrow.clockwise")
                }
                Button {
                    isSelecting = true
                    selectedKeys.insert(key)
                } label: {
                    Label("多选", systemImage: "checkmark.circle")
                }
            }
        }
    }

    private func load() async {
        autoCheck = await container.followingPreferences.isEnabled()
        if let installed = try? await container.sourceRepository.listInstalled() {
            sourceNames = Dictionary(uniqueKeysWithValues: installed.map { ($0.manifest.id, $0.manifest.name) })
        }
        do {
            let entries = try await container.followingRepository.list()
            updatedEntries = entries.filter(\.hasUpdates)
            otherEntries = entries.filter { !$0.hasUpdates }
        } catch {
            errorMessage = "\(error)"
        }
        hasLoaded = true
    }

    private func checkAll() async {
        isChecking = true
        defer { isChecking = false }
        _ = try? await container.followingCheckCoordinator.checkAll()
        await load()
    }

    private func removeSelected() async {
        let targets = (updatedEntries + otherEntries)
            .filter { selectedKeys.contains($0.comic.identity.key) }
            .map(\.comic.identity)
        try? await container.followingRepository.delete(identities: targets)
        selectedKeys.removeAll()
        isSelecting = false
        await load()
    }
}

// MARK: - History View

/// Reading history list showing `"第 N 章 - 第 M 页"` footer, source badge, and multi-select actions.
struct HistoryView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var entries: [HistoryEntry] = []
    @State private var sourceNames: [String: String] = [:]
    @State private var hasLoaded = false
    @State private var isSelecting = false
    @State private var selectedKeys: Set<String> = []
    @State private var showClearConfirm = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
            }

            if !hasLoaded && entries.isEmpty {
                ProgressView("加载中...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entries.isEmpty {
                ContentUnavailableView(
                    "暂无阅读历史",
                    systemImage: "clock",
                    description: Text("阅读过的漫画会自动记录在这里")
                )
            } else {
                List(entries, id: \.identity.key) { entry in
                    let key = entry.identity.key
                    let row = ComicRowView(
                        comic: entry.summary,
                        scene: .library,
                        footer: "第 \(entry.chapterNumber) 章 - 第 \(entry.pageIndex + 1) 页",
                        sourceBadge: sourceNames[entry.source] ?? entry.source,
                        progressBadge: entry.progressLabel,
                        isSelecting: isSelecting,
                        isSelected: selectedKeys.contains(key)
                    )

                    if isSelecting {
                        Button {
                            toggleSelection(key)
                        } label: {
                            row
                        }
                        .buttonStyle(.plain)
                    } else {
                        ChevronlessNavigationRow(value: OhoRoute.comicDetail(entry.summary)) {
                            row
                        }
                        .contextMenu {
                            NavigationLink(
                                value: OhoRoute.reader(
                                    ReaderRoutePayload(
                                        comic: entry.summary,
                                        initialChapterId: entry.chapterId,
                                        initialPageIndex: entry.pageIndex
                                    )
                                )
                            ) {
                                Label("继续阅读", systemImage: "book.pages")
                            }
                            Button(role: .destructive) {
                                Task {
                                    try? await container.historyRepository.delete(identities: [entry.identity])
                                    await load()
                                }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                Task {
                                    try? await container.historyRepository.delete(identities: [entry.identity])
                                    await load()
                                }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }

            if isSelecting {
                MultiSelectToolbar(
                    selectedCount: selectedKeys.count,
                    onSelectAll: { selectedKeys = Set(entries.map(\.identity.key)) },
                    onClear: { selectedKeys.removeAll() },
                    onInvert: {
                        selectedKeys = Set(entries.map(\.identity.key)).symmetricDifference(selectedKeys)
                    },
                    actions: [
                        MultiSelectAction(title: "收藏", systemImage: "bookmark", isDisabled: selectedKeys.isEmpty) {
                            Task { await favoriteSelected() }
                        },
                        MultiSelectAction(
                            title: "刷新",
                            systemImage: "arrow.clockwise",
                            isDisabled: selectedKeys.isEmpty
                        ) {
                            Task { await refreshSelected() }
                        },
                        MultiSelectAction(
                            title: "删除",
                            systemImage: "trash",
                            role: .destructive,
                            isDisabled: selectedKeys.isEmpty
                        ) {
                            showClearConfirm = true
                        },
                    ],
                    onDone: {
                        isSelecting = false
                        selectedKeys.removeAll()
                    }
                )
            }
        }
        .navigationTitle("历史")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    isSelecting.toggle()
                    if !isSelecting { selectedKeys.removeAll() }
                } label: {
                    Image(systemName: isSelecting ? "checkmark" : "checklist")
                }
                .accessibilityLabel(isSelecting ? "完成" : "多选")
            }
        }
        .confirmationDialog("确定删除所选的 \(selectedKeys.count) 条阅读历史？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                Task { await deleteSelected() }
            }
            Button("取消", role: .cancel) {}
        }
        .refreshable { await load() }
        .task { await load() }
        .onAppear {
            Task { await load() }
        }
    }

    private func load() async {
        if let installed = try? await container.sourceRepository.listInstalled() {
            sourceNames = Dictionary(uniqueKeysWithValues: installed.map { ($0.manifest.id, $0.manifest.name) })
        }
        do {
            entries = try await container.historyRepository.list()
        } catch {
            errorMessage = "\(error)"
        }
        hasLoaded = true
    }

    private func toggleSelection(_ key: String) {
        if selectedKeys.contains(key) {
            selectedKeys.remove(key)
        } else {
            selectedKeys.insert(key)
        }
    }

    private func deleteSelected() async {
        let ids = entries.filter { selectedKeys.contains($0.identity.key) }.map(\.identity)
        try? await container.historyRepository.delete(identities: ids)
        selectedKeys.removeAll()
        isSelecting = false
        await load()
    }

    private func favoriteSelected() async {
        let comics = entries.filter { selectedKeys.contains($0.identity.key) }.map(\.summary)
        _ = try? await container.favoritesRepository.copyToLocal(comics: comics)
    }

    private func refreshSelected() async {
        let ids = entries.filter { selectedKeys.contains($0.identity.key) }.map(\.identity)
        for id in ids {
            _ = try? await container.comicRepository.refreshInformation(identity: id)
        }
        await load()
    }
}

// MARK: - Read Later View

/// Read-later queue list with source badge and multi-select remove/refresh actions.
struct ReadLaterView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var entries: [ReadLaterEntry] = []
    @State private var sourceNames: [String: String] = [:]
    @State private var hasLoaded = false
    @State private var isSelecting = false
    @State private var selectedKeys: Set<String> = []
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
            }

            if !hasLoaded && entries.isEmpty {
                ProgressView("加载中...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entries.isEmpty {
                ContentUnavailableView(
                    "稍后再看为空",
                    systemImage: "bookmark.circle",
                    description: Text("在漫画详情页添加稍后再看")
                )
            } else {
                List(entries, id: \.identity.key) { entry in
                    let key = entry.identity.key
                    let row = ComicRowView(
                        comic: entry.summary,
                        scene: .library,
                        sourceBadge: sourceNames[entry.identity.source] ?? entry.identity.source,
                        isSelecting: isSelecting,
                        isSelected: selectedKeys.contains(key)
                    )

                    if isSelecting {
                        Button {
                            if selectedKeys.contains(key) {
                                selectedKeys.remove(key)
                            } else {
                                selectedKeys.insert(key)
                            }
                        } label: {
                            row
                        }
                        .buttonStyle(.plain)
                    } else {
                        ChevronlessNavigationRow(value: OhoRoute.comicDetail(entry.summary)) {
                            row
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                Task {
                                    try? await container.readLaterRepository.delete(identities: [entry.identity])
                                    await load()
                                }
                            } label: {
                                Label("移除", systemImage: "trash")
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }

            if isSelecting {
                MultiSelectToolbar(
                    selectedCount: selectedKeys.count,
                    onSelectAll: { selectedKeys = Set(entries.map(\.identity.key)) },
                    onClear: { selectedKeys.removeAll() },
                    onInvert: {
                        selectedKeys = Set(entries.map(\.identity.key)).symmetricDifference(selectedKeys)
                    },
                    actions: [
                        MultiSelectAction(
                            title: "刷新",
                            systemImage: "arrow.clockwise",
                            isDisabled: selectedKeys.isEmpty
                        ) {
                            Task {
                                let ids = entries.filter { selectedKeys.contains($0.identity.key) }.map(\.identity)
                                for id in ids {
                                    _ = try? await container.comicRepository.refreshInformation(identity: id)
                                }
                                await load()
                            }
                        },
                        MultiSelectAction(
                            title: "移除",
                            systemImage: "trash",
                            role: .destructive,
                            isDisabled: selectedKeys.isEmpty
                        ) {
                            Task {
                                let ids = entries.filter { selectedKeys.contains($0.identity.key) }.map(\.identity)
                                try? await container.readLaterRepository.delete(identities: ids)
                                selectedKeys.removeAll()
                                isSelecting = false
                                await load()
                            }
                        },
                    ],
                    onDone: {
                        isSelecting = false
                        selectedKeys.removeAll()
                    }
                )
            }
        }
        .navigationTitle("稍后再看")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isSelecting.toggle()
                    if !isSelecting { selectedKeys.removeAll() }
                } label: {
                    Image(systemName: isSelecting ? "checkmark" : "checklist")
                }
                .accessibilityLabel(isSelecting ? "完成" : "多选")
            }
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        if let installed = try? await container.sourceRepository.listInstalled() {
            sourceNames = Dictionary(uniqueKeysWithValues: installed.map { ($0.manifest.id, $0.manifest.name) })
        }
        do {
            entries = try await container.readLaterRepository.list()
        } catch {
            errorMessage = "\(error)"
        }
        hasLoaded = true
    }
}

// MARK: - Image Favorites View & Viewer

/// Gallery of favorited reader pages supporting source/comic filtering, Masonry vs Grid toggle,
/// multi-select save/unfavorite, and a full-screen zoomable viewer.
struct ImageFavoritesView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var allItems: [ImageFavorite] = []
    @State private var filteredItems: [ImageFavorite] = []
    @State private var selectedSourceId: String?
    @State private var selectedComicKey: String?
    @State private var isMasonryLayout = false
    @State private var isSelecting = false
    @State private var selectedKeys: Set<String> = []
    @State private var showFilterSheet = false
    @State private var viewerIndex: Int?
    @State private var statusMessage: String?

    private let gridColumns = [
        GridItem(.flexible(), spacing: 4),
        GridItem(.flexible(), spacing: 4),
        GridItem(.flexible(), spacing: 4),
    ]

    var body: some View {
        VStack(spacing: 0) {
            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            }

            if filteredItems.isEmpty {
                ContentUnavailableView(
                    "暂无图片收藏",
                    systemImage: "photo.on.rectangle.angled",
                    description: Text("阅读时可长按或点击菜单收藏喜欢的页面")
                )
            } else {
                ScrollView {
                    if isMasonryLayout {
                        masonryLayout
                    } else {
                        LazyVGrid(columns: gridColumns, spacing: 4) {
                            ForEach(Array(filteredItems.enumerated()), id: \.element.key) { index, item in
                                cellView(item: item, index: index, aspectRatio: 0.75)
                            }
                        }
                        .padding(4)
                    }
                }
            }

            if isSelecting {
                MultiSelectToolbar(
                    selectedCount: selectedKeys.count,
                    onSelectAll: { selectedKeys = Set(filteredItems.map(\.key)) },
                    onClear: { selectedKeys.removeAll() },
                    onInvert: {
                        selectedKeys = Set(filteredItems.map(\.key)).symmetricDifference(selectedKeys)
                    },
                    actions: [
                        MultiSelectAction(
                            title: "保存到相册",
                            systemImage: "square.and.arrow.down",
                            isDisabled: selectedKeys.isEmpty
                        ) {
                            Task { await saveSelectedToPhotos() }
                        },
                        MultiSelectAction(
                            title: "取消收藏",
                            systemImage: "heart.slash",
                            role: .destructive,
                            isDisabled: selectedKeys.isEmpty
                        ) {
                            Task { await removeSelected() }
                        },
                    ],
                    onDone: {
                        isSelecting = false
                        selectedKeys.removeAll()
                    }
                )
            }
        }
        .navigationTitle("图片收藏")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    isMasonryLayout.toggle()
                    Task {
                        let prefs = ImageFavoritesPreferences(store: container.preferencesStore)
                        try? await prefs.setMasonry(isMasonryLayout)
                    }
                } label: {
                    Image(systemName: isMasonryLayout ? "square.grid.3x3" : "rectangle.3.group")
                }
                .accessibilityLabel("切换布局")

                Button {
                    showFilterSheet = true
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                }
                .accessibilityLabel("筛选")

                Button {
                    isSelecting.toggle()
                    if !isSelecting { selectedKeys.removeAll() }
                } label: {
                    Image(systemName: isSelecting ? "checkmark" : "checklist")
                }
                .accessibilityLabel(isSelecting ? "完成" : "多选")
            }
        }
        .sheet(isPresented: $showFilterSheet) {
            filterSheet
        }
        .fullScreenCover(
            isPresented: Binding(
                get: { viewerIndex != nil },
                set: { if !$0 { viewerIndex = nil } }
            )
        ) {
            if let viewerIndex {
                FavoriteImageViewer(
                    items: filteredItems,
                    initialIndex: viewerIndex,
                    onRemoved: {
                        Task { await load() }
                    }
                )
                .environmentObject(container)
            }
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private var masonryLayout: some View {
        let left = filteredItems.enumerated().filter { $0.offset % 2 == 0 }
        let right = filteredItems.enumerated().filter { $0.offset % 2 == 1 }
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
        let isSelected = selectedKeys.contains(item.key)
        return Button {
            if isSelecting {
                if isSelected {
                    selectedKeys.remove(item.key)
                } else {
                    selectedKeys.insert(item.key)
                }
            } else {
                viewerIndex = index
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                FavoriteImageThumbnailView(item: item, cornerRadius: 8, preserveAspectRatio: true)

                if isSelecting {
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
        let isSelected = selectedKeys.contains(item.key)
        return Button {
            if isSelecting {
                if isSelected {
                    selectedKeys.remove(item.key)
                } else {
                    selectedKeys.insert(item.key)
                }
            } else {
                viewerIndex = index
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                FavoriteImageThumbnailView(item: item, cornerRadius: 6)
                    .aspectRatio(aspectRatio, contentMode: .fill)
                    .clipped()

                if isSelecting {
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
        let sources = Array(Set(allItems.map(\.comic.sourceId))).sorted()
        let comics = Dictionary(
            allItems
                .filter { selectedSourceId == nil || $0.comic.sourceId == selectedSourceId }
                .map { ($0.comic.identity.key, $0.comic.title) },
            uniquingKeysWith: { first, _ in first }
        ).sorted { NaturalCompare.compare($0.value, $1.value) == .orderedAscending }

        return NavigationStack {
            Form {
                Section("来源") {
                    Picker("来源", selection: $selectedSourceId) {
                        Text("全部来源").tag(String?.none)
                        ForEach(sources, id: \.self) { source in
                            Text(source).tag(String?.some(source))
                        }
                    }
                    .onChange(of: selectedSourceId) { _, _ in
                        selectedComicKey = nil
                        applyFilter()
                    }
                }

                Section("作品") {
                    Picker("作品", selection: $selectedComicKey) {
                        Text("全部作品").tag(String?.none)
                        ForEach(comics, id: \.key) { entry in
                            Text(entry.value).tag(String?.some(entry.key))
                        }
                    }
                    .onChange(of: selectedComicKey) { _, _ in
                        applyFilter()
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

    private func load() async {
        let prefs = ImageFavoritesPreferences(store: container.preferencesStore)
        isMasonryLayout = await prefs.loadMasonry()
        allItems = (try? await container.imageFavoritesRepository.list()) ?? []
        applyFilter()
    }

    private func applyFilter() {
        filteredItems = allItems.filter { item in
            if let selectedSourceId, item.comic.sourceId != selectedSourceId { return false }
            if let selectedComicKey, item.comic.identity.key != selectedComicKey { return false }
            return true
        }
    }

    private func saveSelectedToPhotos() async {
        let targets = filteredItems.filter { selectedKeys.contains($0.key) }
        var saved = 0
        for item in targets {
            if let data = try? await container.imageFavoritesRepository.image(for: item) {
                if (try? await PhotosGallerySaver.saveImage(data: data)) != nil {
                    saved += 1
                }
            }
        }
        statusMessage = "已保存 \(saved)/\(targets.count) 张图片到相册"
        selectedKeys.removeAll()
        isSelecting = false
    }

    private func removeSelected() async {
        let targets = filteredItems.filter { selectedKeys.contains($0.key) }
        for item in targets {
            try? await container.imageFavoritesRepository.remove(item)
        }
        selectedKeys.removeAll()
        isSelecting = false
        await load()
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
                            Label("取消收藏", systemImage: "heart.slash")
                        }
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
                    ReaderRouteHostView(
                        comic: target.comic,
                        initialChapterId: target.chapterId,
                        initialPageIndex: target.pageIndex
                    )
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

    private func loadImage(for item: ImageFavorite) async {
        guard loadedImages[item.key] == nil else { return }
        if let data = try? await container.imageFavoritesRepository.image(for: item),
            let image = UIImage(data: data)
        {
            loadedImages[item.key] = image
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
