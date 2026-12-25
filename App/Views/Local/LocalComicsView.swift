import OhoCore
import SwiftUI

// MARK: - LocalComicsView

/// Displays locally imported comics alongside downloaded offline chapters.
public struct LocalComicsView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: LocalComicsViewModel?
    @State private var items: [LocalComicItem] = []
    @State private var searchText: String = ""
    @State private var isSearchBarVisible: Bool = false
    @State private var isSelecting: Bool = false
    @State private var selectedIds: Set<String> = []
    @State private var isLoading: Bool = true
    @State private var errorMessage: String?
    @State private var statusBanner: String?
    @State private var statusToastTask: Task<Void, Never>?

    @State private var showImportSheet: Bool = false
    @State private var selectedForChapters: LocalComicItem?
    @State private var showChaptersDestination: Bool = false
    @State private var deleteTargets: [LocalComicItem] = []
    @State private var showDeleteConfirm: Bool = false
    @State private var exportURLs: [URL] = []
    @State private var showExportSheet: Bool = false

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            if isSearchBarVisible {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索本地漫画", text: $searchText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Capsule().fill(Color(.secondarySystemFill)))
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }

            List {
                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                }

                if !items.isEmpty {
                    ForEach(items) { item in
                        row(for: item)
                    }
                }
            }
            .listStyle(.plain)
        }
        .overlay(alignment: .bottom) {
            if let statusBanner {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.tint)
                    Text(statusBanner)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: Color.black.opacity(0.16), radius: 8, y: 4)
                .padding(.horizontal, 20)
                .padding(.bottom, isSelecting ? 64 : 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .onTapGesture {
                    dismissStatusToast()
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: statusBanner)
        .onDisappear {
            statusToastTask?.cancel()
            statusToastTask = nil
        }
        .navigationTitle("本地")
        .logError(errorMessage, tag: "local", to: container.appLog)
        .onChange(of: searchText) { _, next in
            Task { await applySearch(next) }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if isSelecting {
                    Button {
                        selectedIds = Set(items.map(\.id))
                    } label: {
                        Image(systemName: "checklist.checked")
                    }
                    .accessibilityLabel("全选")

                    Button {
                        isSelecting = false
                        selectedIds.removeAll()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .accessibilityLabel("完成")
                } else {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isSearchBarVisible.toggle()
                            if !isSearchBarVisible {
                                searchText = ""
                            }
                        }
                    } label: {
                        Image(systemName: isSearchBarVisible ? "magnifyingglass.circle.fill" : "magnifyingglass")
                    }
                    .accessibilityLabel("搜索本地漫画")

                    NavigationLink(value: OhoRoute.downloads(nil)) {
                        Image(systemName: "arrow.down.circle")
                    }
                    .accessibilityLabel("下载")

                    Button {
                        isSelecting = true
                        selectedIds.removeAll()
                    } label: {
                        Image(systemName: "checklist")
                    }
                    .accessibilityLabel("多选")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if isSelecting {
                selectionBar
            }
        }
        .refreshable {
            await reload()
        }
        .task {
            await initializeIfNeeded()
            await reload()
        }
        .sheet(
            isPresented: $showImportSheet,
            onDismiss: {
                Task { await reload() }
            }
        ) {
            NavigationStack {
                ImportComicsSheet()
            }
        }
        .navigationDestination(isPresented: $showChaptersDestination) {
            if let item = selectedForChapters {
                LocalChaptersView(item: item) {
                    Task { await reload() }
                }
            }
        }
        .sheet(isPresented: $showExportSheet) {
            LocalActivityShareView(items: exportURLs)
        }
        .confirmationDialog(
            deleteTargets.count == 1 ? "确认删除「\(deleteTargets[0].title)」？" : "确认删除所选的 \(deleteTargets.count) 本漫画？",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                let targets = deleteTargets
                deleteTargets = []
                Task { await deleteItems(targets) }
            }
            Button("取消", role: .cancel) {
                deleteTargets = []
            }
        }
    }

    @ViewBuilder
    private func row(for item: LocalComicItem) -> some View {
        let rowContent = ComicRowView(
            comic: item.summary,
            scene: .library,
            sourceBadge: item.isImported ? "Local" : item.summary.sourceId,
            isSelecting: isSelecting,
            isSelected: selectedIds.contains(item.id)
        )
        .contentShape(Rectangle())

        Group {
            if isSelecting {
                Button {
                    toggleSelection(item.id)
                } label: {
                    rowContent
                }
                .buttonStyle(.plain)
            } else if item.isImported {
                ChevronlessNavigationRow(value: OhoRoute.comicDetail(item.summary)) {
                    rowContent
                }
            } else {
                ChevronlessNavigationRow(
                    value: OhoRoute.reader(
                        ReaderRoutePayload(comic: item.summary, isOffline: true)
                    )
                ) {
                    rowContent
                }
            }
        }
        .contextMenu {
            Button {
                selectedForChapters = item
                showChaptersDestination = true
            } label: {
                Label("查看章节", systemImage: "list.bullet")
            }

            if case .downloaded(let comic, _) = item {
                NavigationLink(value: OhoRoute.comicDetail(comic)) {
                    Label("跳转详情", systemImage: "info.circle")
                }
            }

            Button {
                Task { await addToFavorites([item]) }
            } label: {
                Label("添加收藏", systemImage: "star")
            }

            Button {
                Task { await exportItems([item]) }
            } label: {
                Label("导出漫画", systemImage: "square.and.arrow.up")
            }

            Divider()

            Button(role: .destructive) {
                deleteTargets = [item]
                showDeleteConfirm = true
            } label: {
                DestructiveLabel("删除漫画", systemImage: "trash")
            }
            .tint(.red)
        }
    }

    private var selectionBar: some View {
        let targets = items.filter { selectedIds.contains($0.id) }
        return HStack(spacing: 12) {
            Button {
                Task { await exportItems(targets) }
            } label: {
                Label("导出 ZIP", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .disabled(targets.isEmpty)

            Button {
                Task { await addToFavorites(targets) }
            } label: {
                Label("添加收藏", systemImage: "star")
                    .frame(maxWidth: .infinity)
            }
            .disabled(targets.isEmpty)

            Button(role: .destructive) {
                deleteTargets = targets
                showDeleteConfirm = true
            } label: {
                DestructiveLabel("删除", systemImage: "trash")
                    .frame(maxWidth: .infinity)
            }
            .tint(.red)
            .disabled(targets.isEmpty)
        }
        .font(.subheadline.weight(.medium))
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private func initializeIfNeeded() async {
        guard viewModel == nil else { return }
        viewModel = LocalComicsViewModel(
            downloadRepository: container.downloadRepository,
            importedComicsRepository: container.importedComicsRepository
        )
    }

    private func reload() async {
        await initializeIfNeeded()
        guard let viewModel else { return }
        isLoading = true
        defer { isLoading = false }
        await viewModel.load()
        items = await viewModel.filteredItems
        errorMessage = await viewModel.error
    }

    private func applySearch(_ query: String) async {
        guard let viewModel else { return }
        await viewModel.setSearchQuery(query)
        items = await viewModel.filteredItems
    }

    private func toggleSelection(_ id: String) {
        if selectedIds.contains(id) {
            selectedIds.remove(id)
        } else {
            selectedIds.insert(id)
        }
    }

    private func deleteItems(_ targets: [LocalComicItem]) async {
        guard let viewModel else { return }
        do {
            for target in targets {
                try await viewModel.deleteComic(id: target.id)
            }
            selectedIds.removeAll()
            isSelecting = false
            items = await viewModel.filteredItems
            showStatus("已删除 \(targets.count) 本漫画")
            errorMessage = nil
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func addToFavorites(_ targets: [LocalComicItem]) async {
        guard !targets.isEmpty else { return }
        do {
            let favItems: [FavoriteItem] = targets.map { item in
                switch item {
                case .imported(let comic):
                    return FavoriteItem(identity: .local(comic.id), title: comic.title, summary: comic.summary)
                case .downloaded(let comic, _):
                    return FavoriteItem(identity: comic.identity, title: comic.title, summary: comic)
                }
            }
            let snapshot = try await container.favoritesRepository.load()
            let targetListId: Int
            if let existing = snapshot.lists.first {
                targetListId = existing.id
            } else {
                targetListId = try await container.favoritesRepository.createList(name: "默认收藏")
            }
            for item in favItems {
                try await container.favoritesRepository.add(item, to: [targetListId])
            }
            selectedIds.removeAll()
            isSelecting = false
            showStatus("已添加 \(targets.count) 本漫画到收藏")
            errorMessage = nil
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func exportItems(_ targets: [LocalComicItem]) async {
        guard let viewModel, !targets.isEmpty else { return }
        do {
            var urls: [URL] = []
            for target in targets {
                let data = try await viewModel.exportComic(id: target.id)
                let filename = sanitizeFilename("\(target.title).cbz")
                let url = try DocumentPickerIO.writeTemporaryExport(data: data, filename: filename)
                urls.append(url)
            }
            exportURLs = urls
            showExportSheet = !urls.isEmpty
            errorMessage = nil
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func sanitizeFilename(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\?%*|\"<>:")
        let cleaned = raw.components(separatedBy: invalid).joined(separator: "_")
        return cleaned.isEmpty ? "comic.cbz" : cleaned
    }

    private func showStatus(_ message: String) {
        statusToastTask?.cancel()
        statusBanner = message
        statusToastTask = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            statusBanner = nil
        }
    }

    private func dismissStatusToast() {
        statusToastTask?.cancel()
        statusToastTask = nil
        statusBanner = nil
    }
}

extension LocalComicItem {
    var isImported: Bool {
        if case .imported = self { return true }
        return false
    }

    var summary: ComicSummary {
        switch self {
        case .imported(let comic):
            return comic.summary
        case .downloaded(let comic, _):
            return comic
        }
    }
}

// MARK: - Share Sheet Helper

struct LocalActivityShareView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
