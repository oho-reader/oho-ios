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
    @State private var isLocalFilterEnabled = true
    @State private var filteredCount = 0
    @State private var isLoading = true
    @State private var hasLoadedPage = false
    @State private var errorMessage: String?

    @State private var showFilterSheet = false
    @State private var showSeekSheet = false
    @State private var isInlinePaginationVisible = false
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
                    title: "筛选与排序",
                    filters: entry.hasHome ? [] : filters,
                    initialValues: entry.hasHome ? [:] : filterValues,
                    showsLocalFilterToggle: true,
                    initialLocalFilterEnabled: isLocalFilterEnabled,
                    matchCount: filteredCount,
                    onApply: { updated, localEnabled in
                        Task {
                            await applyFilterSheet(
                                values: updated,
                                localFilterEnabled: localEnabled,
                                isHome: entry.hasHome
                            )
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
            let stream = await container.preferencesStore.changes(for: [
                .exploreOrder, .exploreDisabled, .searchSettings,
            ])
            for await _ in stream {
                await bootstrap()
            }
        }
        .onAppear {
            Task {
                if viewModel != nil {
                    await bootstrap()
                }
            }
        }
    }

    private var exploreTabStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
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
            .fixedSize(horizontal: false, vertical: true)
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
            if let errorMessage {
                ContentUnavailableView(
                    "加载失败",
                    systemImage: "exclamationmark.triangle",
                    description: Text(errorMessage)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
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
                    .frame(maxWidth: .infinity)
                    .padding(.top, 48)
            } else if let errorMessage, sections.isEmpty {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") {
                        Task { await loadSelected(forceRefresh: true) }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity)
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
                                        ComicRowView(comic: comic, sourceBadge: entry.manifest.name)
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
        List {
            if (!hasLoadedPage || isLoading || pagination.isLoading) && items.isEmpty {
                HStack {
                    Spacer()
                    ProgressView("加载中...")
                    Spacer()
                }
                .listRowSeparator(.hidden)
            } else if let errorMessage, items.isEmpty {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") {
                        Task { await loadSelected(forceRefresh: true) }
                    }
                    .buttonStyle(.borderedProminent)
                }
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

                if pagination.shouldShowPaginationBar {
                    ComicPaginationBarView(
                        state: pagination,
                        onPrevious: { Task { await previousPage() } },
                        onNext: { Task { await nextPage() } },
                        onJumpToPage: { page in Task { await jumpToPage(page) } },
                        onOpenSeek: pagination.seek != nil ? { showSeekSheet = true } : nil
                    )
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .onAppear { isInlinePaginationVisible = true }
                    .onDisappear { isInlinePaginationVisible = false }
                }
            }
        }
        .listStyle(.plain)
        .refreshable {
            await loadSelected(forceRefresh: true)
        }
        .smartFloatingPagination(
            pagination: pagination,
            isInlineBarVisible: isInlinePaginationVisible,
            onPrevious: { Task { await previousPage() } },
            onNext: { Task { await nextPage() } },
            onJumpPage: { page in Task { await jumpToPage(page) } },
            onSeek: pagination.seek != nil ? { showSeekSheet = true } : nil
        )
    }

    private func bootstrap() async {
        if viewModel == nil {
            viewModel = ExploreViewModel(
                exploreRepository: container.exploreRepository,
                preferences: container.explorePreferences,
                filterPreferences: container.searchFilterPreferences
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
        isLoading = true
        if entry.hasHome {
            await vm.loadHome(for: entry.key, forceRefresh: forceRefresh)
            sections = await vm.currentSections
            filters = await vm.currentFilters
            filterValues = await vm.currentFilterValues
            isLocalFilterEnabled = await vm.isLocalSearchFilterEnabled
            filteredCount = await vm.currentFilteredCount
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
            isLocalFilterEnabled = await vm.isLocalSearchFilterEnabled
            filteredCount = await vm.currentFilteredCount
            errorMessage = await vm.error
            hasLoadedPage = true
            isLoading = pagination.isLoading
        }
    }

    private func applyFilterSheet(
        values: [String: JSONValue],
        localFilterEnabled: Bool,
        isHome: Bool
    ) async {
        guard let vm = viewModel, let key = selectedKey else { return }
        let filtersChanged = !isHome && values != filterValues
        await vm.setLocalSearchFilterEnabled(localFilterEnabled)
        isLocalFilterEnabled = await vm.isLocalSearchFilterEnabled
        if filtersChanged {
            await vm.setFilterValues(values, for: key)
            filterValues = await vm.currentFilterValues
            await loadSelected(forceRefresh: true)
        } else {
            sections = await vm.currentSections
            items = await vm.currentItems
            filteredCount = await vm.currentFilteredCount
        }
    }

    private func nextPage() async {
        guard let vm = viewModel else { return }
        await vm.nextPage()
        items = await vm.currentItems
        filteredCount = await vm.currentFilteredCount
        pagination = await vm.currentPagination
        errorMessage = await vm.error
    }

    private func previousPage() async {
        guard let vm = viewModel else { return }
        await vm.previousPage()
        items = await vm.currentItems
        filteredCount = await vm.currentFilteredCount
        pagination = await vm.currentPagination
        errorMessage = await vm.error
    }

    private func jumpToPage(_ page: Int) async {
        guard let vm = viewModel else { return }
        await vm.jumpToPage(page)
        items = await vm.currentItems
        filteredCount = await vm.currentFilteredCount
        pagination = await vm.currentPagination
        errorMessage = await vm.error
    }

    private func performSeek(_ request: ComicSeekRequest) async {
        guard let vm = viewModel else { return }
        await vm.seek(request)
        items = await vm.currentItems
        filteredCount = await vm.currentFilteredCount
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
    @State private var isLoading = true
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
                if let errorMessage {
                    ContentUnavailableView(
                        "加载失败",
                        systemImage: "exclamationmark.triangle",
                        description: Text(errorMessage)
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ScrollView {
                    if isLoading && groups.isEmpty {
                        ProgressView("加载分类...")
                            .frame(maxWidth: .infinity)
                            .padding(.top, 48)
                    } else if let errorMessage, groups.isEmpty {
                        ContentUnavailableView {
                            Label("加载失败", systemImage: "exclamationmark.triangle")
                        } description: {
                            Text(errorMessage)
                        } actions: {
                            Button("重试") {
                                Task { await reloadCategories() }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 32)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 20) {
                            ForEach(groups, id: \.title) { group in
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(group.title)
                                        .font(.title3.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .padding(.horizontal, 16)

                                    JustifiedFlowLayout(spacing: 12, justifyRows: false) {
                                        ForEach(group.items, id: \.title) { entry in
                                            Button {
                                                selectedEntry = entry
                                            } label: {
                                                Text(entry.title)
                                                    .font(.subheadline)
                                                    .lineLimit(1)
                                                    .padding(.horizontal, 14)
                                                    .padding(.vertical, 9)
                                                    .background(
                                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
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
            let stream = await container.preferencesStore.changes(for: [
                .categoryOrder, .categoryDisabled,
            ])
            for await _ in stream {
                await bootstrap()
            }
        }
        .onAppear {
            Task {
                if viewModel != nil {
                    await bootstrap()
                }
            }
        }
    }

    private var sourceTabStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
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
        .fixedSize(horizontal: false, vertical: true)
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
    @State private var isLocalFilterEnabled = true
    @State private var filteredCount = 0
    @State private var pagination = PaginationCursorState()
    @State private var isLoading = true
    @State private var hasLoaded = false
    @State private var errorMessage: String?

    @State private var showFilterSheet = false
    @State private var showSeekSheet = false
    @State private var isInlinePaginationVisible = false
    @State private var selectedComic: ComicSummary?
    @State private var openSearchQuery: String?

    public init(entry: CategoryEntry) {
        self.entry = entry
    }

    public var body: some View {
        List {
            if (!hasLoaded || isLoading || pagination.isLoading) && items.isEmpty {
                HStack {
                    Spacer()
                    ProgressView("加载中...")
                    Spacer()
                }
                .listRowSeparator(.hidden)
            } else if let errorMessage, items.isEmpty {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") {
                        Task { await refresh() }
                    }
                    .buttonStyle(.borderedProminent)
                }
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

                if pagination.shouldShowPaginationBar {
                    ComicPaginationBarView(
                        state: pagination,
                        onPrevious: { Task { await previousPage() } },
                        onNext: { Task { await nextPage() } },
                        onJumpToPage: { page in Task { await jumpToPage(page) } },
                        onOpenSeek: pagination.seek != nil ? { showSeekSheet = true } : nil
                    )
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .onAppear { isInlinePaginationVisible = true }
                    .onDisappear { isInlinePaginationVisible = false }
                }
            }
        }
        .listStyle(.plain)
        .refreshable {
            await refresh()
        }
        .smartFloatingPagination(
            pagination: pagination,
            isInlineBarVisible: isInlinePaginationVisible,
            onPrevious: { Task { await previousPage() } },
            onNext: { Task { await nextPage() } },
            onJumpPage: { page in Task { await jumpToPage(page) } },
            onSeek: pagination.seek != nil ? { showSeekSheet = true } : nil
        )
        .navigationTitle(entry.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showFilterSheet = true
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                }
                .disabled(pagination.isLoading)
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
                title: "筛选与排序",
                filters: filters,
                initialValues: filterValues,
                showsLocalFilterToggle: true,
                initialLocalFilterEnabled: isLocalFilterEnabled,
                matchCount: filteredCount,
                onApply: { updated, localEnabled in
                    Task {
                        guard let vm = viewModel else { return }
                        let filtersChanged = updated != filterValues
                        await vm.setLocalSearchFilterEnabled(localEnabled)
                        if filtersChanged {
                            await vm.applyFilters(updated)
                        }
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
            SearchView(initialQuery: query, initialSourceId: entry.source.id)
        }
        .task {
            await bootstrap()
            let stream = await container.preferencesStore.changes(for: [.searchSettings])
            for await _ in stream {
                guard let vm = viewModel else { continue }
                await vm.reloadFilterRules()
                await syncState(from: vm)
            }
        }
    }

    private func bootstrap() async {
        isLoading = true
        if viewModel == nil {
            viewModel = CategoryListViewModel(
                entry: entry,
                categoryRepository: container.categoryRepository,
                preferences: container.categoryPreferences,
                filterPreferences: container.searchFilterPreferences
            )
        }
        guard let vm = viewModel else {
            isLoading = false
            return
        }
        await vm.loadFilters()
        await vm.loadPage(navigation: ListNavigation(page: 1), forceRefresh: false)
        await syncState(from: vm)
        hasLoaded = true
        isLoading = false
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
        isLocalFilterEnabled = await vm.isLocalSearchFilterEnabled
        filteredCount = await vm.filteredCount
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
    @State private var suggestionTask: Task<Void, Never>?
    @State private var resolveInputTask: Task<Void, Never>?
    @State private var isInsertingSuggestion = false
    @State private var showClearHistoryConfirm = false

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

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !inputSuggestions.isEmpty {
                        inputSuggestionsSection
                    }

                    if !suggestions.isEmpty {
                        tagSuggestionsSection
                    }

                    if !sources.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("漫画源")
                                .font(.headline)
                            sourceChipsView
                        }
                    }

                    if let source = selectedSource, !source.filters.isEmpty {
                        ForEach(source.filters, id: \.key) { filter in
                            filterGroupView(filter)
                        }
                    }

                    searchHistorySection
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Color(.systemBackground))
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

    private var inputSuggestionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("直达漫画")
                .font(.headline)
            VStack(spacing: 0) {
                ForEach(Array(inputSuggestions.enumerated()), id: \.element.comic.identity.key) { index, item in
                    Button {
                        selectedComic = item.comic
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "link")
                                .font(.body)
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("打开漫画：\(item.sourceName)")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(item.comic.id)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if index + 1 < inputSuggestions.count {
                        Divider()
                            .padding(.leading, 42)
                    }
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
            )
        }
    }

    private var tagSuggestionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("标签补全")
                .font(.headline)
            LazyVStack(spacing: 0) {
                ForEach(Array(suggestions.enumerated()), id: \.offset) { index, suggestion in
                    HStack(spacing: 8) {
                        Button {
                            applySuggestion(suggestion, exclude: false)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(suggestion.namespace):\(suggestion.name)")
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                if !suggestion.translation.isEmpty && suggestion.translation != suggestion.name {
                                    Text(suggestion.translation)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isInsertingSuggestion)

                        Button {
                            applySuggestion(suggestion, exclude: true)
                        } label: {
                            Text("-排除")
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(Color(.secondarySystemFill)))
                                .foregroundStyle(.primary)
                        }
                        .buttonStyle(.plain)
                        .disabled(isInsertingSuggestion)
                    }
                    .padding(.vertical, 8)
                    if index < suggestions.count - 1 {
                        Divider()
                    }
                }
            }
        }
    }

    private var sourceChipsView: some View {
        JustifiedFlowLayout(spacing: 8) {
            ForEach(sources, id: \.id) { source in
                let isSelected = source.id == selectedSourceId
                    Button {
                        Task {
                            guard let vm = viewModel else { return }
                            await vm.selectSource(source.id)
                            selectedSourceId = await vm.selectedSourceId
                            filterValues = await vm.filterValues
                            scheduleSuggestions(for: query)
                        }
                    } label: {
                    Text(source.name)
                        .font(.subheadline.weight(isSelected ? .semibold : .regular))
                        .lineLimit(1)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .frame(minWidth: 0, maxWidth: .infinity)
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

    private func filterGroupView(_ filter: SearchFilter) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(filter.label)
                .font(.headline)
            JustifiedFlowLayout(spacing: 8) {
                ForEach(filter.options, id: \.value) { option in
                    let isSelected = isFilterOptionSelected(filter: filter, optionValue: option.value)
                    Button {
                        toggleFilterOption(filter: filter, optionValue: option.value)
                    } label: {
                        Text(option.label)
                            .font(.subheadline.weight(isSelected ? .semibold : .regular))
                            .lineLimit(1)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .frame(minWidth: 0, maxWidth: .infinity)
                            .background(
                                Capsule()
                                    .fill(isSelected ? AnyShapeStyle(TintShapeStyle.tint) : AnyShapeStyle(Color(.secondarySystemFill)))
                            )
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(!filter.enabled)
                    .opacity(filter.enabled ? 1 : 0.5)
                }
            }
        }
    }

    private func isFilterOptionSelected(filter: SearchFilter, optionValue: String) -> Bool {
        if filter.multiple {
            let current = (filterValues[filter.key] ?? filter.defaultValue)?.arrayValue?.compactMap(\.stringValue) ?? []
            return current.contains(optionValue)
        } else {
            let current = (filterValues[filter.key] ?? filter.defaultValue)?.stringValue
            return current == optionValue
        }
    }

    private func toggleFilterOption(filter: SearchFilter, optionValue: String) {
        var updated = filterValues
        if filter.multiple {
            var current = (updated[filter.key] ?? filter.defaultValue)?.arrayValue?.compactMap(\.stringValue) ?? []
            if let index = current.firstIndex(of: optionValue) {
                current.remove(at: index)
            } else {
                current.append(optionValue)
            }
            updated[filter.key] = .array(current.map { .string($0) })
        } else {
            updated[filter.key] = .string(optionValue)
        }
        filterValues = updated
        Task {
            guard let vm = viewModel else { return }
            await vm.setFilterValues(updated)
            filterValues = await vm.filterValues
        }
    }

    private var searchHistorySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("搜索历史")
                    .font(.headline)
                Spacer()
                Button {
                    showClearHistoryConfirm = true
                } label: {
                    Image(systemName: "trash")
                        .font(.subheadline)
                        .foregroundStyle(history.isEmpty ? AnyShapeStyle(Color.secondary.opacity(0.4)) : AnyShapeStyle(Color.secondary))
                }
                .buttonStyle(.plain)
                .disabled(history.isEmpty)
                .accessibilityLabel("清空全部")
            }

            if !history.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(history.enumerated()), id: \.element) { index, item in
                        Button {
                            query = item
                            submitSearch(item)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Text(item)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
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

                        if index < history.count - 1 {
                            Divider()
                        }
                    }
                }
            }
        }
    }

    private var searchInputBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索漫画", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($isSearchFocused)
                    .onSubmit {
                        submitSearch(query)
                    }
                    .onChange(of: query) { _, newValue in
                        scheduleSuggestions(for: newValue)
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
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Capsule().fill(Color(.secondarySystemFill)))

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

    private func scheduleSuggestions(for value: String) {
        suggestionTask?.cancel()
        resolveInputTask?.cancel()

        let supportsEhTag = selectedSource?.tagSystem == "ehtag"
        if supportsEhTag && !value.isEmpty {
            suggestionTask = Task {
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard !Task.isCancelled, let vm = viewModel else { return }
                await vm.updateSuggestions(for: value, limit: 60)
                guard !Task.isCancelled else { return }
                suggestions = await vm.suggestions
            }
        } else {
            suggestions = []
        }

        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            inputSuggestions = []
        } else {
            resolveInputTask = Task {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled, let vm = viewModel else { return }
                let resolved = await vm.resolveInput(trimmed)
                guard !Task.isCancelled else { return }
                inputSuggestions = resolved
            }
        }
    }

    private func applySuggestion(_ suggestion: TagSuggestion, exclude: Bool) {
        guard !isInsertingSuggestion, let vm = viewModel else { return }
        let beforeQuery = query
        let activeSourceId = selectedSourceId
        isInsertingSuggestion = true
        Task {
            defer { isInsertingSuggestion = false }
            guard let formatted = try? await vm.formatTagQuery(for: suggestion, exclude: exclude) else {
                return
            }
            guard query == beforeQuery, selectedSourceId == activeSourceId else { return }
            let chars = Array(beforeQuery)
            let start = max(0, min(suggestion.start, chars.count))
            let end = max(start, min(suggestion.end, chars.count))
            let leading = String(chars[..<start])
            let trailing = String(chars[end...])
            let trailingStartsWithSpace = trailing.first?.isWhitespace == true
            let replacement = formatted + (trailingStartsWithSpace ? "" : " ")
            query = leading + replacement + trailing
            suggestions = []
        }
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
    @State private var savedFiltersBySource: [String: [String: JSONValue]] = [:]
    @State private var applyLocalFilters = true
    @State private var filteredCount = 0
    @State private var results: [ComicSummary] = []
    @State private var pagination = PaginationCursorState()
    @State private var isSearching = true
    @State private var hasLoaded = false
    @State private var errorMessage: String?

    @State private var showConditionsSheet = false
    @State private var showSeekSheet = false
    @State private var isInlinePaginationVisible = false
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
                if (!hasLoaded || isSearching || pagination.isLoading) && results.isEmpty {
                    HStack {
                        Spacer()
                        ProgressView("搜索中...")
                        Spacer()
                    }
                    .listRowSeparator(.hidden)
                } else if let errorMessage, results.isEmpty {
                    ContentUnavailableView {
                        Label("搜索失败", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("重试") {
                            Task { await runSearch() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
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

                    if pagination.shouldShowPaginationBar {
                        ComicPaginationBarView(
                            state: pagination,
                            onPrevious: { Task { await previousPage() } },
                            onNext: { Task { await nextPage() } },
                            onJumpToPage: { page in Task { await jumpToPage(page) } },
                            onOpenSeek: pagination.seek != nil ? { showSeekSheet = true } : nil
                        )
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .onAppear { isInlinePaginationVisible = true }
                        .onDisappear { isInlinePaginationVisible = false }
                    }
                }
            }
            .listStyle(.plain)
            .refreshable {
                await runSearch()
            }
            .smartFloatingPagination(
                pagination: pagination,
                isInlineBarVisible: isInlinePaginationVisible,
                onPrevious: { Task { await previousPage() } },
                onNext: { Task { await nextPage() } },
                onJumpPage: { page in Task { await jumpToPage(page) } },
                onSeek: pagination.seek != nil ? { showSeekSheet = true } : nil
            )
        }
        .navigationTitle("搜索结果")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showConditionsSheet) {
            SearchConditionsSheet(
                sources: sources,
                initialSourceId: selectedSourceId,
                savedFiltersBySource: savedFiltersBySource,
                initialFilterValues: filterValues,
                initialApplyLocalFilters: applyLocalFilters,
                matchCount: filteredCount,
                canSubmit: { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
                onApply: { newSourceId, newFilters, newLocalEnabled in
                    Task {
                        guard let vm = viewModel else { return }
                        let prevSourceId = await vm.selectedSourceId
                        let prevFilters = await vm.filterValues
                        let prevQuery = await vm.query
                        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
                        let onlyFilterChanged =
                            newLocalEnabled != applyLocalFilters
                            && trimmedQuery == prevQuery
                            && newSourceId == prevSourceId
                            && newFilters == prevFilters
                        await vm.setApplyLocalFilters(newLocalEnabled)
                        if onlyFilterChanged {
                            await syncState(from: vm)
                            return
                        }
                        if newSourceId != prevSourceId {
                            await vm.selectSource(newSourceId)
                        }
                        await vm.setFilterValues(newFilters)
                        selectedSourceId = await vm.selectedSourceId
                        filterValues = await vm.filterValues
                        savedFiltersBySource = await vm.savedFiltersBySource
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
            let stream = await container.preferencesStore.changes(for: [
                .searchSettings, .searchOrder, .searchDisabled,
            ])
            for await _ in stream {
                guard let vm = viewModel else { continue }
                await vm.loadSources()
                sources = await vm.sources
                await syncState(from: vm)
            }
        }
    }

    private func bootstrap() async {
        isSearching = true
        if viewModel == nil {
            viewModel = SearchViewModel(
                searchRepository: container.searchRepository,
                comicRepository: container.comicRepository
            )
        }
        guard let vm = viewModel else {
            isSearching = false
            return
        }
        await vm.loadSources()
        if let initialSourceId {
            await vm.selectSource(initialSourceId)
        }
        sources = await vm.sources
        selectedSourceId = await vm.selectedSourceId
        filterValues = await vm.filterValues
        savedFiltersBySource = await vm.savedFiltersBySource
        applyLocalFilters = await vm.applyLocalFilters
        await runSearch()
    }

    private func runSearch() async {
        guard let vm = viewModel else { return }
        isSearching = true
        errorMessage = nil
        await vm.search(query, recordHistory: true)
        await syncState(from: vm)
        hasLoaded = true
        isSearching = false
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
        filteredCount = await vm.filteredCount
        applyLocalFilters = await vm.applyLocalFilters
        savedFiltersBySource = await vm.savedFiltersBySource
        pagination = await vm.pagination
        errorMessage = await vm.error
    }
}

// MARK: - SearchConditionsSheet

/// Sheet matching original `oho`'s `SearchConditionsDialog`: justified source chips,
/// justified source filter groups, local filter toggle with filtered count, and search settings shortcut.
public struct SearchConditionsSheet: View {
    public let sources: [SearchSource]
    public let initialSourceId: String?
    public let savedFiltersBySource: [String: [String: JSONValue]]
    public let initialFilterValues: [String: JSONValue]
    public let initialApplyLocalFilters: Bool
    public let matchCount: Int
    public let canSubmit: () -> Bool
    public let onApply: (String, [String: JSONValue], Bool) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var draftSourceId: String?
    @State private var drafts: [String: [String: JSONValue]] = [:]
    @State private var draftApplyLocalFilters: Bool = true
    @State private var validationError: String?

    public init(
        sources: [SearchSource],
        initialSourceId: String?,
        savedFiltersBySource: [String: [String: JSONValue]] = [:],
        initialFilterValues: [String: JSONValue] = [:],
        initialApplyLocalFilters: Bool = true,
        matchCount: Int = 0,
        canSubmit: @escaping () -> Bool = { true },
        onApply: @escaping (String, [String: JSONValue], Bool) -> Void
    ) {
        self.sources = sources
        self.initialSourceId = initialSourceId
        self.savedFiltersBySource = savedFiltersBySource
        self.initialFilterValues = initialFilterValues
        self.initialApplyLocalFilters = initialApplyLocalFilters
        self.matchCount = matchCount
        self.canSubmit = canSubmit
        self.onApply = onApply
        self._draftSourceId = State(initialValue: initialSourceId)
        self._draftApplyLocalFilters = State(initialValue: initialApplyLocalFilters)
        if let initialSourceId {
            self._drafts = State(initialValue: [initialSourceId: initialFilterValues])
        }
    }

    private var currentSource: SearchSource? {
        guard let draftSourceId else { return nil }
        return sources.first { $0.id == draftSourceId }
    }

    private func values(for sourceId: String) -> [String: JSONValue] {
        if let existing = drafts[sourceId] {
            return existing
        }
        if sourceId == initialSourceId {
            return initialFilterValues
        }
        return savedFiltersBySource[sourceId] ?? [:]
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("搜索于")
                            .font(.headline)
                        JustifiedFlowLayout(spacing: 8) {
                            ForEach(sources, id: \.id) { source in
                                let isSelected = source.id == currentSource?.id
                                Button {
                                    draftSourceId = source.id
                                    validationError = nil
                                } label: {
                                    Text(source.name)
                                        .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                        .lineLimit(1)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 7)
                                        .frame(minWidth: 0, maxWidth: .infinity)
                                        .background(
                                            Capsule()
                                                .fill(
                                                    isSelected
                                                        ? AnyShapeStyle(TintShapeStyle.tint)
                                                        : AnyShapeStyle(Color(.secondarySystemFill))
                                                )
                                        )
                                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if let source = currentSource, !source.filters.isEmpty {
                        SourceFilterGroupsView(
                            filters: source.filters,
                            values: values(for: source.id),
                            onChanged: { key, value in
                                var updated = values(for: source.id)
                                updated[key] = value
                                drafts[source.id] = updated
                            }
                        )
                    }

                    ComicFilterOptionsView(
                        enabled: $draftApplyLocalFilters,
                        matchCount: draftApplyLocalFilters == initialApplyLocalFilters ? matchCount : nil
                    )

                    if let validationError {
                        Text(validationError)
                            .font(.subheadline)
                            .foregroundStyle(.red)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(.systemBackground))
            .navigationTitle("搜索选项")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    NavigationLink(destination: SearchSettingsView()) {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("搜索设置")

                    Button("确定") {
                        guard let source = currentSource else { return }
                        if !canSubmit() {
                            validationError = "请输入搜索关键词"
                            return
                        }
                        onApply(source.id, values(for: source.id), draftApplyLocalFilters)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(currentSource == nil)
                }
            }
        }
    }
}
