import Foundation
import OhoCore
import SwiftUI

#if canImport(UIKit)
    import UIKit
#endif

// MARK: - ExploreView

public struct ExploreView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: ExploreViewModel?
    @State private var entries: [SourceExplore] = []
    @State private var selectedKey: String?
    @State private var sections: [ExploreSection] = []
    @State private var items: [ComicSummary] = []
    @State private var pagination = PaginationCursorState()
    @State private var filters: [SearchFilter] = []
    @State private var filterValues: [String: JSONValue] = [:]
    @State private var isLoading = false
    @State private var errorMessage: String?

    @State private var showFilterSheet = false
    @State private var showSeekSheet = false
    @State private var selectedCategoryEntry: CategoryEntry?
    @State private var selectedComic: ComicSummary?

    public init() {}

    private var selectedEntry: SourceExplore? {
        guard let selectedKey else { return nil }
        return entries.first { $0.key == selectedKey }
    }

    public var body: some View {
        VStack(spacing: 0) {
            if !entries.isEmpty {
                exploreTabStrip
                Divider()
            }

            contentArea
        }
        .navigationTitle("探索")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task {
                        if let vm = viewModel, let key = selectedKey {
                            await vm.loadFilters(for: key)
                            filters = await vm.currentFilters
                            filterValues = await vm.currentFilterValues
                        }
                        showFilterSheet = true
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                }
                .disabled(selectedEntry == nil)
                .accessibilityLabel("筛选")
            }
        }
        .sheet(isPresented: $showFilterSheet) {
            if let entry = selectedEntry {
                SourceFilterSheet(
                    title: "\(entry.title) 筛选",
                    filters: filters,
                    values: filterValues,
                    onApply: { updated in
                        Task {
                            await applyFilters(updated)
                        }
                    }
                )
            }
        }
        .sheet(isPresented: $showSeekSheet) {
            if let seek = pagination.seek {
                ComicSeekSheet(
                    capabilities: seek,
                    onSeek: { request in
                        Task {
                            await performSeek(request)
                        }
                    }
                )
            }
        }
        .navigationDestination(item: $selectedCategoryEntry) { entry in
            CategoryListView(entry: entry)
        }
        .navigationDestination(item: $selectedComic) { comic in
            ComicDetailView(identity: comic.identity, initialSummary: comic)
        }
        .task {
            await bootstrap()
        }
    }

    private var exploreTabStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(entries, id: \.key) { entry in
                        let isSelected = entry.key == selectedKey
                        Button {
                            Task {
                                await selectTab(entry.key)
                            }
                        } label: {
                            Text(entry.label)
                                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(
                                    Capsule()
                                        .fill(isSelected ? AnyShapeStyle(TintShapeStyle.tint) : AnyShapeStyle(Color(.secondarySystemFill)))
                                )
                                .foregroundStyle(isSelected ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)
                        .id(entry.key)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .onChange(of: selectedKey) { _, newValue in
                if let newValue {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo(newValue, anchor: .center)
                    }
                }
            }
        }
        .background(Color(.systemBackground))
    }

    @ViewBuilder
    private var contentArea: some View {
        if entries.isEmpty && isLoading {
            ProgressView("加载发现源...")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if entries.isEmpty {
            ContentUnavailableView(
                "暂无发现内容",
                systemImage: "safari",
                description: Text(errorMessage ?? "请先在设置中安装并启用支持发现的漫画源")
            )
        } else if let entry = selectedEntry, entry.hasHome {
            homeSectionsView(entry: entry)
        } else {
            listModeView
        }
    }

    private func homeSectionsView(entry: SourceExplore) -> some View {
        ScrollView {
            if isLoading && sections.isEmpty {
                ProgressView("加载中...")
                    .padding(.top, 48)
            } else if let errorMessage, sections.isEmpty {
                ContentUnavailableView(
                    "加载失败",
                    systemImage: "exclamationmark.triangle",
                    description: Text(errorMessage)
                )
                .padding(.top, 32)
            } else {
                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(sections, id: \.id) { section in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(section.title)
                                    .font(.title3.weight(.semibold))
                                Spacer()
                                if let more = section.more {
                                    Button {
                                        let categorySource = CategorySource(
                                            id: entry.sourceId,
                                            name: entry.manifest.name,
                                            revision: entry.revision,
                                            filters: entry.commonFilters,
                                            pagination: entry.pagination
                                        )
                                        selectedCategoryEntry = CategoryEntry(
                                            source: categorySource,
                                            title: section.title,
                                            target: more
                                        )
                                    } label: {
                                        HStack(spacing: 2) {
                                            Text("更多")
                                            Image(systemName: "chevron.right")
                                                .font(.caption.weight(.semibold))
                                        }
                                        .font(.subheadline)
                                    }
                                }
                            }
                            .padding(.horizontal, 16)

                            LazyVStack(spacing: 8) {
                                ForEach(section.comics, id: \.identity.key) { comic in
                                    Button {
                                        selectedComic = comic
                                    } label: {
                                        ComicRowView(comic: comic)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                }
                .padding(.vertical, 12)
            }
        }
        .refreshable {
            await loadSelected(forceRefresh: true)
        }
    }

    private var listModeView: some View {
        VStack(spacing: 0) {
            List {
                if pagination.isLoading && items.isEmpty {
                    HStack {
                        Spacer()
                        ProgressView("加载中...")
                        Spacer()
                    }
                    .listRowSeparator(.hidden)
                } else if let errorMessage, items.isEmpty {
                    ContentUnavailableView(
                        "加载失败",
                        systemImage: "exclamationmark.triangle",
                        description: Text(errorMessage)
                    )
                    .listRowSeparator(.hidden)
                } else if items.isEmpty {
                    ContentUnavailableView(
                        "暂无漫画",
                        systemImage: "books.vertical"
                    )
                    .listRowSeparator(.hidden)
                } else {
                    ForEach(items, id: \.identity.key) { comic in
                        Button {
                            selectedComic = comic
                        } label: {
                            ComicRowView(comic: comic)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .listStyle(.plain)
            .refreshable {
                await loadSelected(forceRefresh: true)
            }

            if !items.isEmpty || pagination.page > 1 || pagination.hasMore {
                Divider()
                ComicPaginationBarView(
                    state: pagination,
                    onPrevious: { Task { await previousPage() } },
                    onNext: { Task { await nextPage() } },
                    onJumpToPage: { page in Task { await jumpToPage(page) } },
                    onOpenSeek: pagination.seek != nil ? { showSeekSheet = true } : nil
                )
            }
        }
    }

    private func bootstrap() async {
        if viewModel == nil {
            viewModel = ExploreViewModel(
                exploreRepository: container.exploreRepository,
                preferences: container.explorePreferences
            )
        }
        guard let vm = viewModel else { return }
        isLoading = true
        await vm.loadEntries()
        entries = await vm.entries
        selectedKey = await vm.selectedKey
        errorMessage = await vm.error
        isLoading = await vm.isLoading
        if selectedKey != nil {
            await loadSelected(forceRefresh: false)
        }
    }

    private func selectTab(_ key: String) async {
        guard let vm = viewModel, key != selectedKey else { return }
        await vm.selectTab(key)
        selectedKey = await vm.selectedKey
        errorMessage = nil
        await loadSelected(forceRefresh: false)
    }

    private func loadSelected(forceRefresh: Bool) async {
        guard let vm = viewModel, let entry = selectedEntry else { return }
        if entry.hasHome {
            isLoading = true
            await vm.loadHome(for: entry.key, forceRefresh: forceRefresh)
            sections = await vm.currentSections
            filters = await vm.currentFilters
            filterValues = await vm.currentFilterValues
            errorMessage = await vm.error
            isLoading = await vm.isLoading
        } else {
            await vm.loadPage(
                for: entry.key,
                navigation: ListNavigation(page: 1),
                forceRefresh: forceRefresh
            )
            items = await vm.currentItems
            pagination = await vm.currentPagination
            filters = await vm.currentFilters
            filterValues = await vm.currentFilterValues
            errorMessage = await vm.error
            isLoading = pagination.isLoading
        }
    }

    private func applyFilters(_ values: [String: JSONValue]) async {
        guard let vm = viewModel, let key = selectedKey else { return }
        await vm.setFilterValues(values, for: key)
        filterValues = await vm.currentFilterValues
        await loadSelected(forceRefresh: true)
    }

    private func nextPage() async {
        guard let vm = viewModel else { return }
        await vm.nextPage()
        items = await vm.currentItems
        pagination = await vm.currentPagination
        errorMessage = await vm.error
    }

    private func previousPage() async {
        guard let vm = viewModel else { return }
        await vm.previousPage()
        items = await vm.currentItems
        pagination = await vm.currentPagination
        errorMessage = await vm.error
    }

    private func jumpToPage(_ page: Int) async {
        guard let vm = viewModel else { return }
        await vm.jumpToPage(page)
        items = await vm.currentItems
        pagination = await vm.currentPagination
        errorMessage = await vm.error
    }

    private func performSeek(_ request: ComicSeekRequest) async {
        guard let vm = viewModel else { return }
        await vm.seek(request)
        items = await vm.currentItems
        pagination = await vm.currentPagination
        errorMessage = await vm.error
    }
}

// MARK: - CategoryView

public struct CategoryView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: CategoryViewModel?
    @State private var sources: [CategorySource] = []
    @State private var selectedSourceId: String?
    @State private var groups: [CategoryGroup] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var selectedEntry: CategoryEntry?

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            if !sources.isEmpty {
                sourceTabStrip
                Divider()
            }

            if sources.isEmpty && isLoading {
                ProgressView("加载分类源...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if sources.isEmpty {
                ContentUnavailableView(
                    "暂无分类源",
                    systemImage: "square.grid.2x2",
                    description: Text(errorMessage ?? "请先安装并启用支持分类的漫画源")
                )
            } else {
                ScrollView {
                    if isLoading && groups.isEmpty {
                        ProgressView("加载分类...")
                            .padding(.top, 48)
                    } else if let errorMessage, groups.isEmpty {
                        ContentUnavailableView(
                            "加载失败",
                            systemImage: "exclamationmark.triangle",
                            description: Text(errorMessage)
                        )
                        .padding(.top, 32)
                    } else if groups.isEmpty {
                        ContentUnavailableView(
                            "该源暂无分类",
                            systemImage: "tray"
                        )
                        .padding(.top, 32)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 20) {
                            ForEach(groups, id: \.title) { group in
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(group.title)
                                        .font(.headline)
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 16)

                                    LazyVGrid(
                                        columns: [GridItem(.adaptive(minimum: 96), spacing: 8)],
                                        alignment: .leading,
                                        spacing: 8
                                    ) {
                                        ForEach(group.items, id: \.title) { entry in
                                            Button {
                                                selectedEntry = entry
                                            } label: {
                                                Text(entry.title)
                                                    .font(.subheadline)
                                                    .lineLimit(1)
                                                    .frame(maxWidth: .infinity)
                                                    .padding(.horizontal, 12)
                                                    .padding(.vertical, 8)
                                                    .background(
                                                        Capsule()
                                                            .fill(Color(.secondarySystemFill))
                                                    )
                                                    .foregroundStyle(.primary)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(.horizontal, 16)
                                }
                            }
                        }
                        .padding(.vertical, 16)
                    }
                }
                .refreshable {
                    await reloadCategories()
                }
            }
        }
        .navigationTitle("分类")
        .navigationBarTitleDisplayMode(.large)
        .navigationDestination(item: $selectedEntry) { entry in
            CategoryListView(entry: entry)
        }
        .task {
            await bootstrap()
        }
    }

    private var sourceTabStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                ForEach(sources, id: \.id) { source in
                    let isSelected = source.id == selectedSourceId
                    Button {
                        Task {
                            await selectSource(source.id)
                        }
                    } label: {
                        Text(source.name)
                            .font(.subheadline.weight(isSelected ? .semibold : .regular))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(
                                Capsule()
                                    .fill(isSelected ? AnyShapeStyle(TintShapeStyle.tint) : AnyShapeStyle(Color(.secondarySystemFill)))
                            )
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(Color(.systemBackground))
    }

    private func bootstrap() async {
        if viewModel == nil {
            viewModel = CategoryViewModel(categoryRepository: container.categoryRepository)
        }
        guard let vm = viewModel else { return }
        isLoading = true
        await vm.loadSources()
        sources = await vm.sources
        selectedSourceId = await vm.selectedSourceId
        errorMessage = await vm.error
        isLoading = await vm.isLoading
        if selectedSourceId != nil {
            await reloadCategories()
        }
    }

    private func selectSource(_ id: String) async {
        guard let vm = viewModel, id != selectedSourceId else { return }
        await vm.selectSource(id)
        selectedSourceId = await vm.selectedSourceId
        await reloadCategories()
    }

    private func reloadCategories() async {
        guard let vm = viewModel, let selectedSourceId else { return }
        isLoading = true
        await vm.loadCategories(for: selectedSourceId)
        groups = await vm.currentGroups
        errorMessage = await vm.error
        isLoading = await vm.isLoading
    }
}

// MARK: - CategoryListView

public struct CategoryListView: View {
    public let entry: CategoryEntry

    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: CategoryListViewModel?
    @State private var items: [ComicSummary] = []
    @State private var filters: [SearchFilter] = []
    @State private var filterValues: [String: JSONValue] = [:]
    @State private var pagination = PaginationCursorState()
    @State private var errorMessage: String?

    @State private var showFilterSheet = false
    @State private var showSeekSheet = false
    @State private var selectedComic: ComicSummary?
    @State private var openSearchQuery: String?

    public init(entry: CategoryEntry) {
        self.entry = entry
    }

    public var body: some View {
        VStack(spacing: 0) {
            List {
                if pagination.isLoading && items.isEmpty {
                    HStack {
                        Spacer()
                        ProgressView("加载中...")
                        Spacer()
                    }
                    .listRowSeparator(.hidden)
                } else if let errorMessage, items.isEmpty {
                    ContentUnavailableView(
                        "加载失败",
                        systemImage: "exclamationmark.triangle",
                        description: Text(errorMessage)
                    )
                    .listRowSeparator(.hidden)
                } else if items.isEmpty {
                    ContentUnavailableView(
                        "暂无漫画",
                        systemImage: "books.vertical"
                    )
                    .listRowSeparator(.hidden)
                } else {
                    ForEach(items, id: \.identity.key) { comic in
                        Button {
                            selectedComic = comic
                        } label: {
                            ComicRowView(comic: comic)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .listStyle(.plain)
            .refreshable {
                await refresh()
            }

            if !items.isEmpty || pagination.page > 1 || pagination.hasMore {
                Divider()
                ComicPaginationBarView(
                    state: pagination,
                    onPrevious: { Task { await previousPage() } },
                    onNext: { Task { await nextPage() } },
                    onJumpToPage: { page in Task { await jumpToPage(page) } },
                    onOpenSeek: pagination.seek != nil ? { showSeekSheet = true } : nil
                )
            }
        }
        .navigationTitle(entry.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showFilterSheet = true
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                }
                .accessibilityLabel("筛选")

                Menu {
                    Button {
                        Task { await refresh() }
                    } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }

                    Button {
                        openSearchQuery = entry.title
                    } label: {
                        Label("在搜索页打开", systemImage: "magnifyingglass")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $showFilterSheet) {
            SourceFilterSheet(
                title: "\(entry.title) 筛选",
                filters: filters,
                values: filterValues,
                onApply: { updated in
                    Task {
                        guard let vm = viewModel else { return }
                        await vm.applyFilters(updated)
                        await syncState(from: vm)
                    }
                }
            )
        }
        .sheet(isPresented: $showSeekSheet) {
            if let seek = pagination.seek {
                ComicSeekSheet(
                    capabilities: seek,
                    onSeek: { request in
                        Task {
                            guard let vm = viewModel else { return }
                            await vm.seek(request)
                            await syncState(from: vm)
                        }
                    }
                )
            }
        }
        .navigationDestination(item: $selectedComic) { comic in
            ComicDetailView(identity: comic.identity, initialSummary: comic)
        }
        .navigationDestination(item: $openSearchQuery) { query in
            SearchResultsView(initialQuery: query, initialSourceId: entry.source.id)
        }
        .task {
            await bootstrap()
        }
    }

    private func bootstrap() async {
        if viewModel == nil {
            viewModel = CategoryListViewModel(
                entry: entry,
                categoryRepository: container.categoryRepository,
                preferences: container.categoryPreferences
            )
        }
        guard let vm = viewModel else { return }
        await vm.loadFilters()
        await vm.loadPage(navigation: ListNavigation(page: 1), forceRefresh: false)
        await syncState(from: vm)
    }

    private func refresh() async {
        guard let vm = viewModel else { return }
        await vm.refresh()
        await syncState(from: vm)
    }

    private func nextPage() async {
        guard let vm = viewModel else { return }
        await vm.nextPage()
        await syncState(from: vm)
    }

    private func previousPage() async {
        guard let vm = viewModel else { return }
        await vm.previousPage()
        await syncState(from: vm)
    }

    private func jumpToPage(_ page: Int) async {
        guard let vm = viewModel else { return }
        await vm.jumpToPage(page)
        await syncState(from: vm)
    }

    private func syncState(from vm: CategoryListViewModel) async {
        items = await vm.items
        filters = await vm.filters
        filterValues = await vm.filterValues
        pagination = await vm.pagination
        errorMessage = await vm.error
    }
}

// MARK: - SearchView

public struct SearchView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: SearchViewModel?
    @State private var query: String = ""
    @State private var sources: [SearchSource] = []
    @State private var selectedSourceId: String?
    @State private var filterValues: [String: JSONValue] = [:]
    @State private var history: [String] = []
    @State private var suggestions: [TagSuggestion] = []
    @State private var inputSuggestions: [ComicInputSuggestion] = []
    @State private var showClearHistoryConfirm = false
    @State private var showFilterSheet = false

    @State private var submittedSearch: SearchNavigationTarget?
    @State private var selectedComic: ComicSummary?
    @FocusState private var isSearchFocused: Bool

    public init(initialQuery: String = "", initialSourceId: String? = nil) {
        self._query = State(initialValue: initialQuery)
        self._selectedSourceId = State(initialValue: initialSourceId)
    }

    private var selectedSource: SearchSource? {
        guard let selectedSourceId else { return nil }
        return sources.first { $0.id == selectedSourceId }
    }

    public var body: some View {
        VStack(spacing: 0) {
            searchInputBar
            Divider()

            List {
                if !sources.isEmpty {
                    Section("搜索来源") {
                        sourceChipsRow
                            .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                    }
                }

                if let source = selectedSource, !source.filters.isEmpty {
                    Section("筛选条件") {
                        Button {
                            showFilterSheet = true
                        } label: {
                            HStack {
                                Label("配置来源筛选", systemImage: "line.3.horizontal.decrease.circle")
                                Spacer()
                                Text(filterValues.isEmpty ? "默认" : "已选 \(filterValues.count) 项")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }

                if !inputSuggestions.isEmpty {
                    Section("直达漫画") {
                        ForEach(inputSuggestions, id: \.comic.identity.key) { item in
                            Button {
                                selectedComic = item.comic
                            } label: {
                                HStack(spacing: 12) {
                                    ComicCoverImageView(comic: item.comic)
                                        .frame(width: 40, height: 56)
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.comic.title)
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(2)
                                        Text("\(item.sourceName) · \(item.comic.id)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.up.right.square")
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !suggestions.isEmpty {
                    Section("标签补全") {
                        ForEach(Array(suggestions.enumerated()), id: \.offset) { _, suggestion in
                            HStack(spacing: 8) {
                                Button {
                                    applySuggestion(suggestion, exclude: false)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(suggestion.translation.isEmpty ? suggestion.name : suggestion.translation)
                                            .font(.subheadline)
                                        Text("\(suggestion.namespace):\(suggestion.name)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .buttonStyle(.plain)

                                Button {
                                    applySuggestion(suggestion, exclude: true)
                                } label: {
                                    Text("-排除")
                                        .font(.caption.weight(.medium))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Capsule().fill(Color(.secondarySystemFill)))
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }

                if !history.isEmpty {
                    Section {
                        ForEach(history, id: \.self) { item in
                            Button {
                                query = item
                                submitSearch(item)
                            } label: {
                                HStack {
                                    Image(systemName: "clock.arrow.circlepath")
                                        .foregroundStyle(.secondary)
                                    Text(item)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer()
                                }
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    Task {
                                        guard let vm = viewModel else { return }
                                        await vm.removeHistory(item)
                                        history = await vm.history
                                    }
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                            .contextMenu {
                                Button {
                                    copyToPasteboard(item)
                                } label: {
                                    Label("复制", systemImage: "doc.on.doc")
                                }
                                Button(role: .destructive) {
                                    Task {
                                        guard let vm = viewModel else { return }
                                        await vm.removeHistory(item)
                                        history = await vm.history
                                    }
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Text("搜索历史")
                            Spacer()
                            Button("清空全部", role: .destructive) {
                                showClearHistoryConfirm = true
                            }
                            .font(.caption)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
        }
        .navigationTitle("搜索")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("确定清空全部搜索历史？", isPresented: $showClearHistoryConfirm, titleVisibility: .visible) {
            Button("清空全部", role: .destructive) {
                Task {
                    guard let vm = viewModel else { return }
                    await vm.clearHistory()
                    history = []
                }
            }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $showFilterSheet) {
            if let source = selectedSource {
                SourceFilterSheet(
                    title: "\(source.name) 搜索筛选",
                    filters: source.filters,
                    values: filterValues,
                    onApply: { updated in
                        Task {
                            guard let vm = viewModel else { return }
                            await vm.setFilterValues(updated)
                            filterValues = await vm.filterValues
                        }
                    }
                )
            }
        }
        .navigationDestination(item: $submittedSearch) { target in
            SearchResultsView(initialQuery: target.query, initialSourceId: target.sourceId)
        }
        .navigationDestination(item: $selectedComic) { comic in
            ComicDetailView(identity: comic.identity, initialSummary: comic)
        }
        .task {
            await bootstrap()
        }
        .onAppear {
            Task {
                guard let vm = viewModel else { return }
                await vm.loadHistory()
                history = await vm.history
            }
        }
    }

    private var searchInputBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索漫画、作者、标签或粘贴链接", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($isSearchFocused)
                    .onSubmit {
                        submitSearch(query)
                    }
                    .onChange(of: query) { _, newValue in
                        Task {
                            await onQueryChanged(newValue)
                        }
                    }
                if !query.isEmpty {
                    Button {
                        query = ""
                        suggestions = []
                        inputSuggestions = []
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemFill)))

            Button("搜索") {
                submitSearch(query)
            }
            .font(.subheadline.weight(.semibold))
            .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(.systemBackground))
    }

    private var sourceChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(sources, id: \.id) { source in
                    let isSelected = source.id == selectedSourceId
                    Button {
                        Task {
                            guard let vm = viewModel else { return }
                            await vm.selectSource(source.id)
                            selectedSourceId = await vm.selectedSourceId
                            filterValues = await vm.filterValues
                            if !query.isEmpty {
                                _ = await vm.resolveInput(query)
                                inputSuggestions = await vm.inputSuggestions
                            }
                        }
                    } label: {
                        Text(source.name)
                            .font(.caption.weight(isSelected ? .semibold : .regular))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                Capsule()
                                    .fill(isSelected ? AnyShapeStyle(TintShapeStyle.tint) : AnyShapeStyle(Color(.secondarySystemFill)))
                            )
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func bootstrap() async {
        if viewModel == nil {
            viewModel = SearchViewModel(
                searchRepository: container.searchRepository,
                comicRepository: container.comicRepository
            )
        }
        guard let vm = viewModel else { return }
        await vm.loadSources()
        await vm.loadHistory()
        sources = await vm.sources
        selectedSourceId = await vm.selectedSourceId
        filterValues = await vm.filterValues
        history = await vm.history
    }

    private func onQueryChanged(_ value: String) async {
        guard let vm = viewModel else { return }
        await vm.updateSuggestions(for: value)
        suggestions = await vm.suggestions
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            inputSuggestions = []
        } else {
            inputSuggestions = await vm.resolveInput(trimmed)
        }
    }

    private func applySuggestion(_ suggestion: TagSuggestion, exclude: Bool) {
        let prefix = exclude ? "-" : ""
        let token = "\(prefix)\(suggestion.namespace):\"\(suggestion.name)$\" "
        let chars = Array(query)
        let start = max(0, min(suggestion.start, chars.count))
        let end = max(start, min(suggestion.end, chars.count))
        let leading = String(chars[..<start])
        let trailing = String(chars[end...])
        query = leading + token + trailing
    }

    private func submitSearch(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSearchFocused = false
        Task {
            try? await container.searchRepository.addHistory(trimmed)
            if let vm = viewModel {
                await vm.loadHistory()
                history = await vm.history
            }
        }
        submittedSearch = SearchNavigationTarget(query: trimmed, sourceId: selectedSourceId)
    }

    private func copyToPasteboard(_ text: String) {
        #if canImport(UIKit)
            UIPasteboard.general.string = text
        #endif
    }
}

private struct SearchNavigationTarget: Identifiable, Hashable {
    var id: String { "\(sourceId ?? "")|\(query)" }
    let query: String
    let sourceId: String?
}

// MARK: - SearchResultsView

public struct SearchResultsView: View {
    public let initialQuery: String
    public let initialSourceId: String?

    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: SearchViewModel?
    @State private var query: String
    @State private var sources: [SearchSource] = []
    @State private var selectedSourceId: String?
    @State private var filterValues: [String: JSONValue] = [:]
    @State private var applyLocalFilters = true
    @State private var results: [ComicSummary] = []
    @State private var pagination = PaginationCursorState()
    @State private var errorMessage: String?

    @State private var showConditionsSheet = false
    @State private var showSeekSheet = false
    @State private var selectedComic: ComicSummary?

    public init(initialQuery: String, initialSourceId: String? = nil) {
        self.initialQuery = initialQuery
        self.initialSourceId = initialSourceId
        _query = State(initialValue: initialQuery)
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .onSubmit {
                            Task { await runSearch() }
                        }
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemFill)))

                Button {
                    showConditionsSheet = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.body)
                }
                .accessibilityLabel("搜索条件")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(.systemBackground))

            Divider()

            List {
                if pagination.isLoading && results.isEmpty {
                    HStack {
                        Spacer()
                        ProgressView("搜索中...")
                        Spacer()
                    }
                    .listRowSeparator(.hidden)
                } else if let errorMessage, results.isEmpty {
                    ContentUnavailableView(
                        "搜索失败",
                        systemImage: "exclamationmark.triangle",
                        description: Text(errorMessage)
                    )
                    .listRowSeparator(.hidden)
                } else if results.isEmpty {
                    ContentUnavailableView(
                        "无匹配结果",
                        systemImage: "magnifyingglass"
                    )
                    .listRowSeparator(.hidden)
                } else {
                    ForEach(results, id: \.identity.key) { comic in
                        Button {
                            selectedComic = comic
                        } label: {
                            ComicRowView(comic: comic)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .listStyle(.plain)
            .refreshable {
                await runSearch()
            }

            if !results.isEmpty || pagination.page > 1 || pagination.hasMore {
                Divider()
                ComicPaginationBarView(
                    state: pagination,
                    onPrevious: { Task { await previousPage() } },
                    onNext: { Task { await nextPage() } },
                    onJumpToPage: { page in Task { await jumpToPage(page) } },
                    onOpenSeek: pagination.seek != nil ? { showSeekSheet = true } : nil
                )
            }
        }
        .navigationTitle("搜索结果")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showConditionsSheet) {
            SearchConditionsSheet(
                sources: sources,
                selectedSourceId: $selectedSourceId,
                filterValues: $filterValues,
                applyLocalFilters: $applyLocalFilters,
                onApply: {
                    Task {
                        guard let vm = viewModel else { return }
                        if let sid = selectedSourceId {
                            await vm.selectSource(sid)
                        }
                        await vm.setFilterValues(filterValues)
                        await vm.setApplyLocalFilters(applyLocalFilters)
                        await runSearch()
                    }
                }
            )
        }
        .sheet(isPresented: $showSeekSheet) {
            if let seek = pagination.seek {
                ComicSeekSheet(
                    capabilities: seek,
                    onSeek: { request in
                        Task {
                            guard let vm = viewModel else { return }
                            await vm.seek(request)
                            await syncState(from: vm)
                        }
                    }
                )
            }
        }
        .navigationDestination(item: $selectedComic) { comic in
            ComicDetailView(identity: comic.identity, initialSummary: comic)
        }
        .task {
            await bootstrap()
        }
    }

    private func bootstrap() async {
        if viewModel == nil {
            viewModel = SearchViewModel(
                searchRepository: container.searchRepository,
                comicRepository: container.comicRepository
            )
        }
        guard let vm = viewModel else { return }
        await vm.loadSources()
        if let initialSourceId {
            await vm.selectSource(initialSourceId)
        }
        sources = await vm.sources
        selectedSourceId = await vm.selectedSourceId
        filterValues = await vm.filterValues
        applyLocalFilters = await vm.applyLocalFilters
        await runSearch()
    }

    private func runSearch() async {
        guard let vm = viewModel else { return }
        await vm.search(query, recordHistory: true)
        await syncState(from: vm)
    }

    private func nextPage() async {
        guard let vm = viewModel else { return }
        await vm.nextPage()
        await syncState(from: vm)
    }

    private func previousPage() async {
        guard let vm = viewModel else { return }
        await vm.previousPage()
        await syncState(from: vm)
    }

    private func jumpToPage(_ page: Int) async {
        guard let vm = viewModel else { return }
        await vm.jumpToPage(page)
        await syncState(from: vm)
    }

    private func syncState(from vm: SearchViewModel) async {
        results = await vm.results
        pagination = await vm.pagination
        errorMessage = await vm.error
    }
}

// MARK: - SearchConditionsSheet

public struct SearchConditionsSheet: View {
    public let sources: [SearchSource]
    @Binding public var selectedSourceId: String?
    @Binding public var filterValues: [String: JSONValue]
    @Binding public var applyLocalFilters: Bool
    public let onApply: () -> Void

    @Environment(\.dismiss) private var dismiss

    public init(
        sources: [SearchSource],
        selectedSourceId: Binding<String?>,
        filterValues: Binding<[String: JSONValue]>,
        applyLocalFilters: Binding<Bool>,
        onApply: @escaping () -> Void
    ) {
        self.sources = sources
        _selectedSourceId = selectedSourceId
        _filterValues = filterValues
        _applyLocalFilters = applyLocalFilters
        self.onApply = onApply
    }

    private var currentSource: SearchSource? {
        sources.first { $0.id == selectedSourceId }
    }

    public var body: some View {
        NavigationStack {
            List {
                if !sources.isEmpty {
                    Section("搜索来源") {
                        Picker("来源", selection: $selectedSourceId) {
                            ForEach(sources, id: \.id) { source in
                                Text(source.name).tag(Optional(source.id))
                            }
                        }
                    }
                }

                if let source = currentSource, !source.filters.isEmpty {
                    ForEach(source.filters, id: \.key) { filter in
                        Section(filter.label) {
                            if filter.multiple {
                                let selected = Set(
                                    filterValues[filter.key]?.arrayValue?.compactMap(\.stringValue) ?? [])
                                ForEach(filter.options, id: \.value) { option in
                                    let isOn = selected.contains(option.value)
                                    Button {
                                        var updated = selected
                                        if isOn {
                                            updated.remove(option.value)
                                        } else {
                                            updated.insert(option.value)
                                        }
                                        filterValues[filter.key] = .array(updated.sorted().map { .string($0) })
                                    } label: {
                                        HStack {
                                            Text(option.label)
                                                .foregroundStyle(.primary)
                                            Spacer()
                                            if isOn {
                                                Image(systemName: "checkmark")
                                                    .foregroundStyle(.tint)
                                            }
                                        }
                                    }
                                }
                            } else {
                                let current = filterValues[filter.key]?.stringValue
                                ForEach(filter.options, id: \.value) { option in
                                    let isOn = current == option.value
                                    Button {
                                        filterValues[filter.key] = .string(option.value)
                                    } label: {
                                        HStack {
                                            Text(option.label)
                                                .foregroundStyle(.primary)
                                            Spacer()
                                            if isOn {
                                                Image(systemName: "checkmark")
                                                    .foregroundStyle(.tint)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                Section("本地过滤") {
                    Toggle("启用本地搜索过滤规则", isOn: $applyLocalFilters)
                    NavigationLink(destination: SearchSettingsView()) {
                        Label("搜索设置与过滤规则", systemImage: "gearshape")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("搜索条件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        onApply()
                        dismiss()
                    }
                }
            }
        }
    }
}
