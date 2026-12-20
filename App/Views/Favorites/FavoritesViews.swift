import OhoCore
import SwiftUI

// MARK: - Favorites View

/// Favorites screen supporting local folders, network favorite sources, filter/sort,
/// inline search, multi-select actions, folder management, and custom comic reordering.
struct FavoritesView: View {
    @EnvironmentObject private var container: OhoAppContainer

    let drawerController: SideDrawerController?
    var onOpenSources: (() -> Void)?

    init(
        drawerController: SideDrawerController? = nil,
        onOpenSources: (() -> Void)? = nil
    ) {
        self.drawerController = drawerController
        self.onOpenSources = onOpenSources
    }

    private enum Mode: Equatable {
        case local(listId: Int?)
        case network(sourceId: String, folder: NetworkFavoriteFolder?)
    }

    @State private var mode: Mode = .local(listId: nil)
    @State private var snapshot = FavoritesSnapshot()
    @State private var displayedLocal: [FavoriteComic] = []
    @State private var historyByKey: [String: HistoryEntry] = [:]
    @State private var viewSettings = FavoriteViewSettings()
    @State private var searchQuery = ""
    @State private var isSearchBarVisible = false
    @State private var sourceNames: [String: String] = [:]
    @State private var networkSources: [InstalledSource] = []
    @State private var networkOptions: NetworkFavoriteOptions?
    @State private var networkFolders: [NetworkFavoriteFolder] = []
    @State private var isLoadingNetworkFolders = false
    @State private var hasLoadedNetworkFolders = false
    @State private var networkFoldersError: String?
    @State private var networkItems: [NetworkFavoriteComic] = []
    @State private var networkPagination = PaginationCursorState()

    @State private var isSelecting = false
    @State private var selectedKeys: Set<String> = []
    @State private var showFolderSwitcher = false
    @State private var showFilterSort = false
    @State private var showCreateListAlert = false
    @State private var newListName = ""
    @State private var showCreateNetworkFolderAlert = false
    @State private var newNetworkFolderName = ""
    @State private var showRenameListAlert = false
    @State private var renameListName = ""
    @State private var folderPendingRename: NetworkFavoriteFolder?
    @State private var showDeleteListConfirm = false
    @State private var folderPendingDelete: NetworkFavoriteFolder?
    @State private var showListOrderSheet = false
    @State private var showComicOrderSheet = false
    @State private var exportURL: URL?
    @State private var statusMessage: String?
    @State private var statusToastTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var isLoading = true
    @State private var hasLoadedLocal = false
    @State private var hasLoadedNetwork = false
    @State private var isInlineNetworkPaginationVisible = false

    @State private var localVM: FavoritesViewModel?

    var body: some View {
        VStack(spacing: 0) {
            if isSelecting {
                MultiSelectToolbar(
                    selectedCount: selectedKeys.count,
                    onSelectAll: selectAll,
                    onClear: { selectedKeys.removeAll() },
                    onInvert: invertSelection,
                    actions: multiSelectActions,
                    onDone: {
                        isSelecting = false
                        selectedKeys.removeAll()
                    }
                )
            } else {
                folderControlBar
            }
            Divider()

            if isSearchBarVisible, case .local = mode {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索收藏", text: $searchQuery)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }

            contentList
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("收藏")
        .navigationBarTitleDisplayMode(.large)
        .overlay(alignment: .bottom) {
            if let statusMessage {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.tint)
                    Text(statusMessage)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: Color.black.opacity(0.16), radius: 8, y: 4)
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .onTapGesture {
                    dismissStatusToast()
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: statusMessage)
        .onDisappear {
            statusToastTask?.cancel()
            statusToastTask = nil
            drawerController?.dismiss()
        }
        .onChange(of: searchQuery) { _, newValue in
            Task {
                if case .local = mode, let localVM {
                    await localVM.setSearchQuery(newValue)
                    displayedLocal = await localVM.displayedComics
                }
            }
        }
        .refreshable {
            await reloadCurrent(forceNetworkRefresh: true)
        }
        .task {
            if localVM == nil {
                localVM = FavoritesViewModel(
                    favoritesRepository: container.favoritesRepository,
                    historyRepository: container.historyRepository,
                    snapshotRepository: container.snapshotRepository
                )
            }
            await reloadCurrent(forceNetworkRefresh: false)
        }
        .onAppear {
            Task {
                if localVM != nil {
                    await reloadCurrent(forceNetworkRefresh: false)
                }
            }
        }
        .sheet(isPresented: $showFolderSwitcher) {
            folderDrawerContent
        }
        .sheet(isPresented: $showFilterSort) {
            filterSortSheet
        }
        .sheet(isPresented: $showListOrderSheet) {
            FavoriteOrderView(
                title: "文件夹排序",
                items: snapshot.lists.map { ($0.id.description, $0.name) }
            ) { orderedIds in
                Task {
                    let ids = orderedIds.compactMap { Int($0) }
                    try? await localVM?.reorderLists(ids: ids)
                    await refreshLocalState()
                }
            }
        }
        .sheet(isPresented: $showComicOrderSheet) {
            if case .local(let listId?) = mode {
                let items = snapshot.inList(listId).map { ($0.identity.key, $0.title) }
                FavoriteOrderView(title: "自定义排序", items: items) { orderedKeys in
                    Task {
                        try? await localVM?.reorderComics(listId: listId, keys: orderedKeys)
                        await refreshLocalState()
                    }
                }
            }
        }
        .sheet(
            isPresented: Binding(
                get: { exportURL != nil },
                set: { if !$0 { exportURL = nil } }
            )
        ) {
            if let exportURL {
                ActivityShareSheet(items: [exportURL])
            }
        }
        .alert("新建文件夹", isPresented: $showCreateListAlert) {
            TextField("文件夹名称", text: $newListName)
            Button("取消", role: .cancel) {}
            Button("创建") {
                let name = newListName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                Task {
                    _ = try? await localVM?.createList(name: name)
                    newListName = ""
                    await refreshLocalState()
                }
            }
        }
        .alert("创建文件夹", isPresented: $showCreateNetworkFolderAlert) {
            TextField("文件夹名称", text: $newNetworkFolderName)
            Button("取消", role: .cancel) {
                newNetworkFolderName = ""
            }
            Button("创建") {
                let name = newNetworkFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                newNetworkFolderName = ""
                guard !name.isEmpty, case .network(let sourceId, _) = mode else { return }
                Task {
                    do {
                        _ = try await container.sourceFavoritesRepository.create(
                            sourceId: sourceId,
                            name: name
                        )
                        await refreshNetworkFolders(for: sourceId)
                    } catch {
                        showStatus("创建失败：\(error)")
                    }
                }
            }
        }
        .alert("重命名文件夹", isPresented: $showRenameListAlert) {
            TextField("新名称", text: $renameListName)
            Button("取消", role: .cancel) {
                folderPendingRename = nil
            }
            Button("保存") {
                let name = renameListName.trimmingCharacters(in: .whitespacesAndNewlines)
                let pendingFolder = folderPendingRename
                folderPendingRename = nil
                guard !name.isEmpty else { return }
                Task {
                    switch mode {
                    case .local(let listId?):
                        try? await localVM?.renameList(id: listId, name: name)
                        await refreshLocalState()
                    case .network(let sourceId, let currentFolder):
                        guard let targetFolder = pendingFolder ?? currentFolder else { return }
                        do {
                            try await container.sourceFavoritesRepository.rename(
                                sourceId: sourceId,
                                folderId: targetFolder.id,
                                name: name
                            )
                            await refreshNetworkFolders(for: sourceId)
                            if case .network(let activeSourceId, let activeFolder) = mode,
                                activeSourceId == sourceId,
                                activeFolder?.id == targetFolder.id
                            {
                                let updated =
                                    networkFolders.first(where: { $0.id == targetFolder.id })
                                    ?? NetworkFavoriteFolder(
                                        id: targetFolder.id,
                                        name: name,
                                        count: targetFolder.count,
                                        capabilities: targetFolder.capabilities
                                    )
                                mode = .network(sourceId: sourceId, folder: updated)
                            }
                        } catch {
                            showStatus("重命名失败：\(error)")
                        }
                    default:
                        break
                    }
                }
            }
        }
        .confirmationDialog("确定删除此文件夹？", isPresented: $showDeleteListConfirm, titleVisibility: .visible) {
            Button("删除文件夹", role: .destructive) {
                let pendingFolder = folderPendingDelete
                folderPendingDelete = nil
                Task {
                    switch mode {
                    case .local(let listId?):
                        try? await localVM?.deleteList(id: listId)
                        mode = .local(listId: nil)
                        await refreshLocalState()
                    case .network(let sourceId, let currentFolder):
                        guard let targetFolder = pendingFolder ?? currentFolder else { return }
                        do {
                            try await container.sourceFavoritesRepository.delete(
                                sourceId: sourceId,
                                folderId: targetFolder.id
                            )
                            if case .network(let activeSourceId, let activeFolder) = mode,
                                activeSourceId == sourceId,
                                activeFolder?.id == targetFolder.id
                            {
                                showNetworkFolders(sourceId: sourceId)
                            }
                            await refreshNetworkFolders(for: sourceId)
                        } catch {
                            showStatus("删除失败：\(error)")
                        }
                    default:
                        break
                    }
                }
            }
            Button("取消", role: .cancel) {
                folderPendingDelete = nil
            }
        }
    }

    // MARK: - Secondary Folder Bar

    private var folderControlBar: some View {
        HStack(spacing: 12) {
            if case .network(let sourceId, let folder?) = mode, networkOptions?.hasFolders == true {
                Button {
                    showNetworkFolders(sourceId: sourceId)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left")
                            .font(.subheadline.weight(.semibold))
                        Text(folder.name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("返回文件夹")
            } else {
                Button {
                    openFolderDrawer()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "line.3.horizontal")
                            .font(.subheadline.weight(.medium))
                        Text(currentTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("切换文件夹")
            }

            Spacer(minLength: 8)

            if case .local = mode {
                Button {
                    showFilterSort = true
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .font(.body)
                }
                .accessibilityLabel("筛选与排序")

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isSearchBarVisible.toggle()
                        if !isSearchBarVisible {
                            searchQuery = ""
                        }
                    }
                } label: {
                    Image(systemName: isSearchBarVisible ? "magnifyingglass.circle.fill" : "magnifyingglass")
                        .font(.body)
                }
                .accessibilityLabel("搜索收藏")
            } else if case .network = mode {
                Button {
                    Task { await reloadCurrent(forceNetworkRefresh: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.body)
                }
                .disabled(isLoadingNetworkFolders || networkPagination.isLoading)
                .accessibilityLabel("刷新")
            }

            if !isShowingNetworkFolders {
                Button {
                    isSelecting.toggle()
                    if !isSelecting { selectedKeys.removeAll() }
                } label: {
                    Image(systemName: isSelecting ? "checkmark" : "checklist")
                        .font(.body)
                }
                .accessibilityLabel(isSelecting ? "完成" : "多选")

                folderMenu
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(.systemBackground))
    }

    // MARK: - Content

    @ViewBuilder
    private var contentList: some View {
        switch mode {
        case .local:
            if displayedLocal.isEmpty && (!hasLoadedLocal || isLoading) {
                ProgressView("加载中...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(displayedLocal, id: \.identity.key) { item in
                    let summary = snapshot.summary(for: item)
                    let history = historyByKey[item.identity.key]
                    localRow(item: item, summary: summary, history: history)
                }
                .listStyle(.plain)
            }
        case .network(let sourceId, _):
            if isShowingNetworkFolders {
                networkFoldersContent(sourceId: sourceId)
            } else {
                let filtered = filteredNetworkItems
                if filtered.isEmpty && (!hasLoadedNetwork || isLoading || networkPagination.isLoading) {
                    ProgressView("加载中...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage, filtered.isEmpty {
                    ContentUnavailableView {
                        Label("加载失败", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("重试") {
                            Task { await loadNetworkPage(direction: .reset) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(filtered, id: \.key) { item in
                            networkRow(item: item)
                        }

                        if networkPagination.shouldShowPaginationBar {
                            ComicPaginationBarView(
                                pagination: networkPagination,
                                onPrevious: { Task { await loadNetworkPage(direction: .previous) } },
                                onNext: { Task { await loadNetworkPage(direction: .next) } },
                                onJumpPage: { page in Task { await loadNetworkPage(direction: .jump(page)) } }
                            )
                            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .onAppear { isInlineNetworkPaginationVisible = true }
                            .onDisappear { isInlineNetworkPaginationVisible = false }
                        }
                    }
                    .listStyle(.plain)
                    .smartFloatingPagination(
                        pagination: networkPagination,
                        isInlineBarVisible: isInlineNetworkPaginationVisible,
                        onPrevious: { Task { await loadNetworkPage(direction: .previous) } },
                        onNext: { Task { await loadNetworkPage(direction: .next) } },
                        onJumpPage: { page in Task { await loadNetworkPage(direction: .jump(page)) } }
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func networkFoldersContent(sourceId: String) -> some View {
        if isLoadingNetworkFolders && networkFolders.isEmpty {
            ProgressView("加载中...")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let networkFoldersError, networkFolders.isEmpty {
            ContentUnavailableView {
                Label("加载失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(networkFoldersError)
            } actions: {
                Button("重试") {
                    Task { await loadNetworkSource(sourceId: sourceId) }
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if networkFolders.isEmpty && networkOptions?.canCreate != true {
            ContentUnavailableView {
                Label("暂无文件夹", systemImage: "folder")
            } actions: {
                Button("刷新") {
                    Task { await loadNetworkSource(sourceId: sourceId) }
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(networkFolders) { folder in
                    Button {
                        selectNetworkFolder(sourceId: sourceId, folder: folder)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "folder.fill")
                                .foregroundStyle(.tint)
                            Text(folder.name)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer()
                            if let count = folder.count {
                                folderCountBadge(count)
                            }
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        if folder.capabilities.contains("delete") {
                            Button(role: .destructive) {
                                folderPendingDelete = folder
                                showDeleteListConfirm = true
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                    .contextMenu {
                        if folder.capabilities.contains("rename") {
                            Button {
                                folderPendingRename = folder
                                renameListName = folder.name
                                showRenameListAlert = true
                            } label: {
                                Label("重命名", systemImage: "pencil")
                            }
                        }
                        if folder.capabilities.contains("delete") {
                            Button(role: .destructive) {
                                folderPendingDelete = folder
                                showDeleteListConfirm = true
                            } label: {
                                Label {
                                    Text("删除文件夹")
                                } icon: {
                                    Image(systemName: "trash")
                                        .foregroundStyle(.red)
                                }
                            }
                            .tint(.red)
                        }
                    }
                }

                if networkOptions?.canCreate == true {
                    Button {
                        newNetworkFolderName = ""
                        showCreateNetworkFolderAlert = true
                    } label: {
                        Label("创建文件夹", systemImage: "folder.badge.plus")
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    @ViewBuilder
    private func localRow(item: FavoriteComic, summary: ComicSummary, history: HistoryEntry?) -> some View {
        let key = summary.identity.key
        let addedDateText = Self.formatAddedDate(item.addedAt)
        let row = ComicRowView(
            comic: summary,
            scene: .library,
            footer: addedDateText,
            sourceBadge: sourceNames[summary.sourceId] ?? summary.sourceId,
            isFavorited: true,
            progressBadge: history?.progressLabel,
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
            ChevronlessNavigationRow(value: OhoRoute.comicDetail(summary)) { row }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        Task {
                            if case .local(let listId) = mode {
                                try? await localVM?.removeComic(identity: summary.identity, from: listId)
                                await refreshLocalState()
                            }
                        }
                    } label: {
                        Label("取消收藏", systemImage: "bookmark.slash")
                    }
                }
                .contextMenu {
                    Button {
                        isSelecting = true
                        selectedKeys.insert(key)
                    } label: {
                        Label("多选", systemImage: "checkmark.circle")
                    }
                    Button {
                        Task { await refreshInfo(for: [summary.identity]) }
                    } label: {
                        Label("刷新信息", systemImage: "arrow.clockwise")
                    }
                }
        }
    }

    @ViewBuilder
    private func networkRow(item: NetworkFavoriteComic) -> some View {
        let row = ComicRowView(
            comic: item.summary,
            scene: .source,
            sourceBadge: sourceNames[item.summary.sourceId] ?? item.summary.sourceId,
            isSelecting: isSelecting,
            isSelected: selectedKeys.contains(item.key)
        )

        if isSelecting {
            Button {
                toggleSelection(item.key)
            } label: {
                row
            }
            .buttonStyle(.plain)
        } else {
            ChevronlessNavigationRow(value: OhoRoute.comicDetail(item.summary)) { row }
                .swipeActions(edge: .trailing) {
                    if canRemoveCurrentNetworkItems {
                        Button(role: .destructive) {
                            Task { await removeNetworkItems([item]) }
                        } label: {
                            Label("取消收藏", systemImage: "bookmark.slash")
                        }
                    }
                }
                .contextMenu {
                    Button {
                        isSelecting = true
                        selectedKeys.insert(item.key)
                    } label: {
                        Label("多选", systemImage: "checkmark.circle")
                    }
                    Button {
                        Task {
                            _ = try? await localVM?.copyToLocal(comics: [item.summary])
                            showStatus("已复制到本地收藏")
                        }
                    } label: {
                        Label("添加到本地收藏", systemImage: "bookmark.fill")
                    }
                }
        }
    }

    // MARK: - Menus & Sheets

    private var folderMenu: some View {
        Menu {
            switch mode {
            case .local(let listId):
                Button {
                    isSelecting.toggle()
                    if !isSelecting { selectedKeys.removeAll() }
                } label: {
                    Label(isSelecting ? "退出多选" : "多选", systemImage: "checkmark.circle")
                }
                if let listId, let list = snapshot.lists.first(where: { $0.id == listId }) {
                    Button {
                        renameListName = list.name
                        showRenameListAlert = true
                    } label: {
                        Label("重命名", systemImage: "pencil")
                    }
                    Button {
                        showComicOrderSheet = true
                    } label: {
                        Label("自定义排序", systemImage: "arrow.up.arrow.down")
                    }
                    Button(role: .destructive) {
                        showDeleteListConfirm = true
                    } label: {
                        Label {
                            Text("删除文件夹")
                        } icon: {
                            Image(systemName: "trash")
                                .foregroundStyle(.red)
                        }
                    }
                    .tint(.red)
                }
            case .network(let sourceId, let folder):
                Button {
                    isSelecting.toggle()
                    if !isSelecting { selectedKeys.removeAll() }
                } label: {
                    Label(isSelecting ? "退出多选" : "多选", systemImage: "checkmark.circle")
                }
                Button {
                    let name =
                        (networkOptions?.hasFolders == true ? folder?.name : nil)
                        ?? sourceNames[sourceId]
                        ?? sourceId
                    Task { await convertNetworkFolderToLocal(sourceId: sourceId, folderId: folder?.id, name: name) }
                } label: {
                    Label("转换为本地", systemImage: "square.and.arrow.down.on.square")
                }
                if let folder, folder.capabilities.contains("rename") {
                    Button {
                        folderPendingRename = folder
                        renameListName = folder.name
                        showRenameListAlert = true
                    } label: {
                        Label("重命名", systemImage: "pencil")
                    }
                }
                if let folder, folder.capabilities.contains("delete") {
                    Button(role: .destructive) {
                        folderPendingDelete = folder
                        showDeleteListConfirm = true
                    } label: {
                        Label {
                            Text("删除文件夹")
                        } icon: {
                            Image(systemName: "trash")
                                .foregroundStyle(.red)
                        }
                    }
                    .tint(.red)
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("更多操作")
    }

    private func openFolderDrawer() {
        if let drawerController {
            drawerController.present {
                folderDrawerContent
            }
        } else {
            showFolderSwitcher = true
        }
    }

    private func closeFolderDrawer() {
        if let drawerController {
            drawerController.dismiss()
        } else {
            showFolderSwitcher = false
        }
    }

    private var folderDrawerContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    closeFolderDrawer()
                } label: {
                    Image(systemName: "xmark")
                        .font(.title3.weight(.medium))
                        .foregroundStyle(.primary)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭文件夹")

                Text("文件夹")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.primary)

                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 12)

            ScrollView {
                VStack(spacing: 0) {
                    // Local section header
                    HStack(spacing: 12) {
                        Image(systemName: "bookmark.fill")
                            .font(.body)
                            .foregroundStyle(.tint)
                            .frame(width: 24)
                        Text("本地")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        Spacer()
                        Menu {
                            Button {
                                closeFolderDrawer()
                                newListName = ""
                                showCreateListAlert = true
                            } label: {
                                Label("新建文件夹", systemImage: "folder.badge.plus")
                            }

                            if snapshot.lists.count > 1 {
                                Button {
                                    closeFolderDrawer()
                                    showListOrderSheet = true
                                } label: {
                                    Label("文件夹排序", systemImage: "arrow.up.arrow.down")
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .frame(width: 36, height: 36)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("本地文件夹菜单")
                    }
                    .padding(.leading, 16)
                    .padding(.trailing, 8)
                    .padding(.vertical, 6)

                    drawerFolderTile(
                        title: "全部",
                        selected: mode == .local(listId: nil),
                        count: snapshot.comics.count
                    ) {
                        selectLocalList(nil)
                        closeFolderDrawer()
                    }

                    ForEach(snapshot.lists) { list in
                        drawerFolderTile(
                            title: list.name,
                            selected: mode == .local(listId: list.id),
                            count: snapshot.inList(list.id).count
                        ) {
                            selectLocalList(list.id)
                            closeFolderDrawer()
                        }
                    }

                    Divider()
                        .padding(.vertical, 12)

                    // Network section header
                    HStack(spacing: 12) {
                        Image(systemName: "cloud.fill")
                            .font(.body)
                            .foregroundStyle(.tint)
                            .frame(width: 24)
                        Text("网络")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        Spacer()
                        if let onOpenSources {
                            Button {
                                closeFolderDrawer()
                                onOpenSources()
                            } label: {
                                Image(systemName: "gearshape")
                                    .font(.body)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 36, height: 36)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("网络收藏设置")
                        }
                    }
                    .padding(.leading, 16)
                    .padding(.trailing, 8)
                    .padding(.vertical, 6)

                    ForEach(networkSources, id: \.manifest.id) { source in
                        let isSelected: Bool = {
                            if case .network(let activeSourceId, _) = mode {
                                return activeSourceId == source.manifest.id
                            }
                            return false
                        }()
                        drawerFolderTile(
                            title: source.manifest.name,
                            selected: isSelected,
                            count: nil
                        ) {
                            selectNetworkSource(source.manifest.id)
                            closeFolderDrawer()
                        }
                    }
                }
                .padding(.bottom, 24)
            }
        }
    }

    private func drawerFolderTile(
        title: String,
        selected: Bool,
        count: Int?,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(title)
                    .font(.body.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let count {
                    folderCountBadge(count)
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 12)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if selected {
                    Rectangle().fill(.tint.opacity(0.12))
                }
            }
            .overlay(alignment: .leading) {
                if selected {
                    Rectangle()
                        .fill(.tint)
                        .frame(width: 3)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func folderCountBadge(_ count: Int) -> some View {
        Text("\(count)")
            .font(.subheadline.monospacedDigit().weight(.medium))
            .foregroundStyle(.primary)
            .frame(minWidth: 28)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Color(.secondarySystemFill),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
    }

    private var filterSortSheet: some View {
        NavigationStack {
            Form {
                Section("阅读状态") {
                    ForEach(FavoriteReadState.allCases, id: \.self) { state in
                        Toggle(
                            state.label,
                            isOn: Binding(
                                get: { viewSettings.states.contains(state) },
                                set: { _ in
                                    Task {
                                        try? await localVM?.toggleReadState(state)
                                        await refreshLocalState()
                                    }
                                }
                            ))
                    }
                }

                Section("排序方式") {
                    ForEach(FavoriteSort.allCases, id: \.self) { sort in
                        Button {
                            Task {
                                try? await localVM?.setSort(sort)
                                await refreshLocalState()
                            }
                        } label: {
                            HStack {
                                Text(sort.label)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if viewSettings.sort == sort {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("筛选与排序")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showFilterSort = false }
                }
            }
        }
    }

    // MARK: - Helpers & Actions

    private var isShowingNetworkFolders: Bool {
        guard case .network(_, let folder) = mode else { return false }
        return folder == nil && networkOptions?.hasFolders != false
    }

    private var canRemoveCurrentNetworkItems: Bool {
        guard case .network(_, let folder) = mode else { return true }
        return folder?.capabilities.contains("remove") == true
    }

    private var currentTitle: String {
        switch mode {
        case .local(let listId):
            if let listId, let list = snapshot.lists.first(where: { $0.id == listId }) {
                return list.name
            }
            return "全部收藏"
        case .network(let sourceId, let folder):
            if networkOptions?.hasFolders == true, let folder {
                return folder.name
            }
            return sourceNames[sourceId] ?? sourceId
        }
    }

    private var filteredNetworkItems: [NetworkFavoriteComic] {
        let needle = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return networkItems }
        return networkItems.filter { $0.summary.title.lowercased().contains(needle) }
    }

    private var multiSelectActions: [MultiSelectAction] {
        let disabled = selectedKeys.isEmpty
        return [
            MultiSelectAction(title: "导出", systemImage: "square.and.arrow.up", isDisabled: disabled) {
                Task { await exportSelected() }
            },
            MultiSelectAction(title: "加入收藏", systemImage: "bookmark.badge.plus", isDisabled: disabled) {
                Task { await copySelectedToLocal() }
            },
            MultiSelectAction(title: "刷新信息", systemImage: "arrow.clockwise", isDisabled: disabled) {
                Task { await refreshSelectedInfo() }
            },
            MultiSelectAction(
                title: "取消收藏",
                systemImage: "bookmark.slash",
                role: .destructive,
                isDisabled: disabled || !canRemoveCurrentNetworkItems
            ) {
                Task { await removeSelected() }
            },
        ]
    }

    private func selectLocalList(_ listId: Int?) {
        mode = .local(listId: listId)
        isSelecting = false
        selectedKeys.removeAll()
        Task {
            try? await localVM?.selectList(listId)
            await refreshLocalState()
        }
    }

    private func selectNetworkSource(_ sourceId: String) {
        mode = .network(sourceId: sourceId, folder: nil)
        isSelecting = false
        selectedKeys.removeAll()
        isSearchBarVisible = false
        searchQuery = ""
        networkOptions = nil
        networkFolders = []
        networkFoldersError = nil
        hasLoadedNetworkFolders = false
        networkItems = []
        errorMessage = nil
        hasLoadedNetwork = false
        networkPagination = PaginationCursorState()
        Task {
            await loadNetworkSource(sourceId: sourceId)
        }
    }

    private func selectNetworkFolder(sourceId: String, folder: NetworkFavoriteFolder) {
        mode = .network(sourceId: sourceId, folder: folder)
        isSelecting = false
        selectedKeys.removeAll()
        networkItems = []
        errorMessage = nil
        hasLoadedNetwork = false
        networkPagination = PaginationCursorState()
        Task {
            await loadNetworkPage(direction: .reset)
        }
    }

    private func showNetworkFolders(sourceId: String) {
        mode = .network(sourceId: sourceId, folder: nil)
        isSelecting = false
        selectedKeys.removeAll()
        networkItems = []
        errorMessage = nil
        hasLoadedNetwork = false
        networkPagination = PaginationCursorState()
    }

    private func reloadCurrent(forceNetworkRefresh: Bool) async {
        isLoading = true
        defer { isLoading = false }

        await refreshNetworkSources()

        switch mode {
        case .local:
            errorMessage = nil
            await refreshLocalState()
        case .network(let sourceId, let folder):
            if isShowingNetworkFolders {
                if forceNetworkRefresh || !hasLoadedNetworkFolders {
                    await loadNetworkSource(sourceId: sourceId)
                }
            } else if forceNetworkRefresh || !hasLoadedNetwork {
                if forceNetworkRefresh {
                    await refreshNetworkFolders(for: sourceId)
                    if let folder,
                        let updated = networkFolders.first(where: { $0.id == folder.id })
                    {
                        mode = .network(sourceId: sourceId, folder: updated)
                    }
                }
                await loadNetworkPage(direction: .reset)
            }
        }
    }

    private func refreshNetworkSources() async {
        guard let installed = try? await container.sourceRepository.listInstalled() else { return }
        sourceNames = Dictionary(uniqueKeysWithValues: installed.map { ($0.manifest.id, $0.manifest.name) })
        var capable: [InstalledSource] = []
        for source in installed where source.enabled {
            if let instance = try? await container.sourceRepository.load(sourceId: source.manifest.id) {
                let hasFolders = await instance.supports(.getFavoriteFolders)
                let hasComics = await instance.supports(.getFavoriteComics)
                if hasFolders || hasComics {
                    capable.append(source)
                }
            }
        }
        networkSources = capable
    }

    private func refreshLocalState() async {
        guard let localVM else { return }
        await localVM.load()
        snapshot = await localVM.snapshot
        displayedLocal = await localVM.displayedComics
        historyByKey = await localVM.historyByKey
        viewSettings = await localVM.viewSettings
        errorMessage = await localVM.error
        hasLoadedLocal = true
    }

    private func loadNetworkSource(sourceId: String) async {
        isLoadingNetworkFolders = true
        networkFoldersError = nil
        defer { isLoadingNetworkFolders = false }

        do {
            let data = try await container.sourceFavoritesRepository.folderData(sourceId: sourceId)
            guard case .network(let activeSourceId, _) = mode, activeSourceId == sourceId else { return }
            networkOptions = data.options
            networkFolders = data.folders
            hasLoadedNetworkFolders = true

            if !data.options.hasFolders {
                mode = .network(sourceId: sourceId, folder: data.folders.first)
                await loadNetworkPage(direction: .reset)
            }
        } catch {
            guard case .network(let activeSourceId, _) = mode, activeSourceId == sourceId else { return }
            networkFoldersError = "\(error)"
            hasLoadedNetworkFolders = true
        }
    }

    private func refreshNetworkFolders(for sourceId: String) async {
        do {
            let data = try await container.sourceFavoritesRepository.folderData(sourceId: sourceId)
            guard case .network(let activeSourceId, _) = mode, activeSourceId == sourceId else { return }
            networkOptions = data.options
            networkFolders = data.folders
            networkFoldersError = nil
            hasLoadedNetworkFolders = true
        } catch {
            guard case .network(let activeSourceId, _) = mode, activeSourceId == sourceId else { return }
            networkFoldersError = "\(error)"
        }
    }

    private enum PageDirection {
        case reset, previous, next
        case jump(Int)
    }

    private func loadNetworkPage(direction: PageDirection) async {
        guard case .network(let sourceId, let folder) = mode else { return }
        let navigation: ListNavigation
        let targetPage: Int
        switch direction {
        case .reset:
            navigation = ListNavigation(page: 1)
            targetPage = 1
        case .previous:
            if networkPagination.pagination == "cursor", let cursor = networkPagination.prevCursor {
                navigation = .cursor(cursor)
                targetPage = max(1, networkPagination.page - 1)
            } else {
                targetPage = max(1, networkPagination.page - 1)
                navigation = ListNavigation(page: targetPage)
            }
        case .next:
            if networkPagination.pagination == "cursor", let cursor = networkPagination.nextCursor {
                navigation = .cursor(cursor)
                targetPage = networkPagination.page + 1
            } else {
                targetPage = networkPagination.page + 1
                navigation = ListNavigation(page: targetPage)
            }
        case .jump(let page):
            targetPage = max(1, page)
            navigation = ListNavigation(page: targetPage)
        }

        networkPagination.beginLoad(reset: true)
        errorMessage = nil
        do {
            let result = try await container.sourceFavoritesRepository.page(
                sourceId: sourceId,
                folderId: folder?.id,
                navigation: navigation
            )
            guard case .network(let activeSourceId, let activeFolder) = mode,
                activeSourceId == sourceId,
                activeFolder?.id == folder?.id
            else {
                return
            }
            networkItems = result.items
            hasLoadedNetwork = true
            networkPagination.finishLoad(
                page: targetPage,
                nextCursor: result.nextCursor,
                prevCursor: result.prevCursor,
                totalPages: result.totalPages,
                hasMore: result.pagination == "cursor"
                    ? result.nextCursor != nil
                    : (result.totalPages.map { targetPage < $0 } ?? !result.items.isEmpty),
                pagination: result.pagination,
                position: result.position,
                seek: result.seek
            )
        } catch {
            guard case .network(let activeSourceId, let activeFolder) = mode,
                activeSourceId == sourceId,
                activeFolder?.id == folder?.id
            else {
                return
            }
            hasLoadedNetwork = true
            networkPagination.fail("\(error)")
            errorMessage = "\(error)"
        }
    }

    private func convertNetworkFolderToLocal(sourceId: String, folderId: String?, name: String) async {
        do {
            let all = try await container.sourceFavoritesRepository.allComics(sourceId: sourceId, folderId: folderId)
            _ = try await localVM?.copyToLocal(comics: all.map(\.summary), newListName: name)
            showStatus("已将 \(all.count) 本漫画复制到本地收藏夹“\(name)”")
            await refreshLocalState()
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func toggleSelection(_ key: String) {
        if selectedKeys.contains(key) {
            selectedKeys.remove(key)
        } else {
            selectedKeys.insert(key)
        }
    }

    private func selectAll() {
        switch mode {
        case .local:
            selectedKeys = Set(displayedLocal.map(\.identity.key))
        case .network:
            selectedKeys = Set(filteredNetworkItems.map(\.key))
        }
    }

    private func invertSelection() {
        let all: Set<String>
        switch mode {
        case .local:
            all = Set(displayedLocal.map(\.identity.key))
        case .network:
            all = Set(filteredNetworkItems.map(\.key))
        }
        selectedKeys = all.symmetricDifference(selectedKeys)
    }

    private func removeSelected() async {
        switch mode {
        case .local(let listId):
            let targets = displayedLocal.filter { selectedKeys.contains($0.identity.key) }
            for comic in targets {
                try? await localVM?.removeComic(identity: comic.identity, from: listId)
            }
            selectedKeys.removeAll()
            isSelecting = false
            await refreshLocalState()
        case .network:
            let targets = filteredNetworkItems.filter { selectedKeys.contains($0.key) }
            await removeNetworkItems(targets)
            selectedKeys.removeAll()
            isSelecting = false
        }
    }

    private func removeNetworkItems(_ items: [NetworkFavoriteComic]) async {
        guard case .network(let sourceId, let folder) = mode else { return }
        let favoriteIds = items.map(\.favoriteId)
        try? await container.sourceFavoritesRepository.removeEntries(
            sourceId: sourceId,
            favoriteIds: favoriteIds,
            folderId: folder?.id
        )
        await loadNetworkPage(direction: .reset)
    }

    private func copySelectedToLocal() async {
        let summaries: [ComicSummary]
        switch mode {
        case .local:
            summaries =
                displayedLocal
                .filter { selectedKeys.contains($0.identity.key) }
                .map { snapshot.summary(for: $0) }
        case .network:
            summaries =
                filteredNetworkItems
                .filter { selectedKeys.contains($0.key) }
                .map(\.summary)
        }
        _ = try? await localVM?.copyToLocal(comics: summaries)
        showStatus("已复制 \(summaries.count) 项到本地收藏")
        await refreshLocalState()
    }

    private func refreshSelectedInfo() async {
        let identities: [ComicIdentity]
        switch mode {
        case .local:
            identities =
                displayedLocal
                .filter { selectedKeys.contains($0.identity.key) }
                .map(\.identity)
        case .network:
            identities =
                filteredNetworkItems
                .filter { selectedKeys.contains($0.key) }
                .map(\.summary.identity)
        }
        await refreshInfo(for: identities)
    }

    private func refreshInfo(for identities: [ComicIdentity]) async {
        var count = 0
        for id in identities {
            if (try? await container.comicRepository.refreshInformation(identity: id)) != nil {
                count += 1
            }
        }
        showStatus("已刷新 \(count)/\(identities.count) 项信息")
        await refreshLocalState()
    }

    private func exportSelected() async {
        let lines: [String]
        switch mode {
        case .local:
            lines =
                displayedLocal
                .filter { selectedKeys.contains($0.identity.key) }
                .map { "\($0.title) [\($0.source):\($0.comicId)]" }
        case .network:
            lines =
                filteredNetworkItems
                .filter { selectedKeys.contains($0.key) }
                .map { "\($0.summary.title) [\($0.summary.sourceId):\($0.summary.id)]" }
        }
        let data = Data(lines.joined(separator: "\n").utf8)
        exportURL = try? DocumentPickerIO.writeTemporaryExport(data: data, filename: "oho-favorites.txt")
    }

    private func showStatus(_ message: String) {
        statusToastTask?.cancel()
        statusMessage = message
        statusToastTask = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            statusMessage = nil
        }
    }

    private func dismissStatusToast() {
        statusToastTask?.cancel()
        statusToastTask = nil
        statusMessage = nil
    }

    private static func formatAddedDate(_ timestamp: Int64) -> String? {
        guard timestamp > 0 else { return nil }
        let seconds: TimeInterval
        if timestamp > 1_000_000_000_000_000 {
            seconds = Double(timestamp) / 1_000_000.0
        } else if timestamp > 1_000_000_000_000 {
            seconds = Double(timestamp) / 1000.0
        } else {
            seconds = Double(timestamp)
        }
        let date = Date(timeIntervalSince1970: seconds)
        let components = Calendar.current.dateComponents([.year, .month, .day], from: date)
        guard let year = components.year, let month = components.month, let day = components.day else {
            return nil
        }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }
}

// MARK: - Favorite Selection View

/// Sheet for adding/removing a comic across Local favorite folders and (when supported) Network folders.
struct FavoriteSelectionView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: OhoAppContainer

    let comic: ComicSummary
    var onSaved: () -> Void = {}

    @State private var selectedTab = 0
    @State private var localLists: [FavoriteList] = []
    @State private var selectedLocalIds: Set<Int> = []
    @State private var supportsNetwork = false
    @State private var supportsSetFavorite = false
    @State private var supportsAddRemoveFavorite = false
    @State private var networkFolders: [NetworkFavoriteFolder] = []
    @State private var initialNetworkIds: Set<String> = []
    @State private var selectedNetworkIds: Set<String> = []
    @State private var showCreateLocalAlert = false
    @State private var showCreateNetworkAlert = false
    @State private var newFolderName = ""
    @State private var isSaving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if supportsNetwork {
                    Picker("收藏位置", selection: $selectedTab) {
                        Text("本地").tag(0)
                        Text("网络").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .padding()
                }

                List {
                    if selectedTab == 0 {
                        localSection
                    } else {
                        networkSection
                    }

                    if let errorMessage {
                        Section {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }
                }
            }
            .navigationTitle("收藏到")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task { await save() }
                    }
                    .disabled(isSaving)
                }
            }
            .task {
                await load()
            }
            .alert("新建本地文件夹", isPresented: $showCreateLocalAlert) {
                TextField("文件夹名称", text: $newFolderName)
                Button("取消", role: .cancel) {}
                Button("创建") {
                    let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else { return }
                    Task {
                        if let id = try? await container.favoritesRepository.createList(name: name) {
                            selectedLocalIds.insert(id)
                            let snapshot = try? await container.favoritesRepository.load()
                            localLists = snapshot?.lists ?? []
                        }
                        newFolderName = ""
                    }
                }
            }
            .alert("新建网络文件夹", isPresented: $showCreateNetworkAlert) {
                TextField("文件夹名称", text: $newFolderName)
                Button("取消", role: .cancel) {}
                Button("创建") {
                    let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else { return }
                    Task {
                        if let folder = try? await container.sourceFavoritesRepository.create(
                            sourceId: comic.sourceId,
                            name: name
                        ) {
                            selectedNetworkIds.insert(folder.id)
                            networkFolders =
                                (try? await container.sourceFavoritesRepository.folders(
                                    sourceId: comic.sourceId
                                )) ?? networkFolders
                        }
                        newFolderName = ""
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var localSection: some View {
        Section {
            ForEach(localLists) { list in
                Button {
                    if selectedLocalIds.contains(list.id) {
                        selectedLocalIds.remove(list.id)
                    } else {
                        selectedLocalIds.insert(list.id)
                    }
                } label: {
                    HStack {
                        Text(list.name)
                            .foregroundStyle(.primary)
                        Spacer()
                        if selectedLocalIds.contains(list.id) {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.tint)
                        }
                    }
                }
            }

            Button {
                newFolderName = ""
                showCreateLocalAlert = true
            } label: {
                Label("新建文件夹", systemImage: "plus")
            }
        }
    }

    @ViewBuilder
    private var networkSection: some View {
        Section {
            ForEach(networkFolders) { folder in
                Button {
                    if selectedNetworkIds.contains(folder.id) {
                        selectedNetworkIds.remove(folder.id)
                    } else {
                        selectedNetworkIds.insert(folder.id)
                    }
                } label: {
                    HStack {
                        Text(folder.name)
                            .foregroundStyle(.primary)
                        Spacer()
                        if selectedNetworkIds.contains(folder.id) {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.tint)
                        }
                    }
                }
            }

            Button {
                newFolderName = ""
                showCreateNetworkAlert = true
            } label: {
                Label("新建网络文件夹", systemImage: "plus")
            }
        }
    }

    private func load() async {
        do {
            let snapshot = try await container.favoritesRepository.load()
            localLists = snapshot.lists
            let existingMemberships = snapshot.memberships.filter { $0.identity == comic.identity }
            selectedLocalIds = Set(existingMemberships.map(\.listId))

            let installed = try await container.sourceRepository.listInstalled()
            if let source = installed.first(where: { $0.manifest.id == comic.sourceId }),
                let instance = try? await container.sourceRepository.load(sourceId: source.manifest.id)
            {
                let canSet = await instance.supports(.setFavorite)
                let canAdd = await instance.supports(.addFavorite)
                let canRemove = await instance.supports(.removeFavorite)
                supportsSetFavorite = canSet
                supportsAddRemoveFavorite = canAdd || canRemove
                if canSet || canAdd || canRemove {
                    supportsNetwork = true
                    networkFolders =
                        (try? await container.sourceFavoritesRepository.folders(sourceId: comic.sourceId)) ?? []
                    if await instance.supports(.getFavoriteStates) {
                        let states =
                            (try? await container.sourceFavoritesRepository.states(
                                sourceId: comic.sourceId,
                                comicIds: [comic.id]
                            )) ?? []
                        if let ids = states.first?.folderIds {
                            initialNetworkIds = Set(ids)
                            selectedNetworkIds = Set(ids)
                        }
                    }
                }
            }
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        do {
            // Persist local selection; only call network favorite APIs when the user actually changed network folders.
            let item = FavoriteItem(identity: comic.identity, title: comic.title, summary: comic)
            try await container.favoritesRepository.setLists(item, listIds: selectedLocalIds)
            if supportsNetwork && selectedNetworkIds != initialNetworkIds {
                if supportsSetFavorite {
                    _ = try await container.sourceFavoritesRepository.set(
                        sourceId: comic.sourceId,
                        comicId: comic.id,
                        isFavorited: !selectedNetworkIds.isEmpty,
                        folderIds: Array(selectedNetworkIds)
                    )
                } else if supportsAddRemoveFavorite {
                    for addedId in selectedNetworkIds.subtracting(initialNetworkIds) {
                        try await container.sourceFavoritesRepository.add(
                            sourceId: comic.sourceId,
                            comicId: comic.id,
                            folderId: addedId
                        )
                    }
                    for removedId in initialNetworkIds.subtracting(selectedNetworkIds) {
                        try await container.sourceFavoritesRepository.remove(
                            sourceId: comic.sourceId,
                            comicId: comic.id,
                            folderId: removedId
                        )
                    }
                }
                initialNetworkIds = selectedNetworkIds
            }
            onSaved()
            dismiss()
        } catch {
            errorMessage = "\(error)"
        }
    }
}

// MARK: - Favorite Order View

/// Drag-and-drop reorder list for favorite folders or comics inside a folder.
struct FavoriteOrderView: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    @State private var items: [(id: String, title: String)]
    let onSave: ([String]) -> Void

    init(title: String, items: [(id: String, title: String)], onSave: @escaping ([String]) -> Void) {
        self.title = title
        self._items = State(initialValue: items)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(items, id: \.id) { item in
                    HStack {
                        Image(systemName: "line.3.horizontal")
                            .foregroundStyle(.secondary)
                        Text(item.title)
                    }
                }
                .onMove { source, destination in
                    items.move(fromOffsets: source, toOffset: destination)
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(items.map(\.id))
                        dismiss()
                    }
                }
            }
        }
    }
}
