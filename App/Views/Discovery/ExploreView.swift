import Foundation
import OhoCore
import SwiftUI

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
    @State private var showJumpAlert = false
    @State private var scrollToTopToken = 0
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
            ToolbarItemGroup(placement: .topBarTrailing) {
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

                NavigationLink(value: OhoRoute.search(SearchRoutePayload())) {
                    Image(systemName: "magnifyingglass")
                }
                .accessibilityLabel("搜索")

                NavigationLink(value: OhoRoute.settings) {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("设置")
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
                    showsMatchCount: false,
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
        .onAppear {
            Task {
                guard let vm = viewModel, let entry = selectedEntry, !entry.hasHome else { return }
                let previous = filterValues
                await vm.loadFilters(for: entry.key)
                filters = await vm.currentFilters
                let latest = await vm.currentFilterValues
                if latest != previous {
                    filterValues = latest
                    await loadSelected(forceRefresh: true)
                }
            }
        }
        .task {
            await bootstrap(preserveCurrentPage: true)
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    let stream = await container.explorePreferences.watch()
                    for await _ in stream {
                        await bootstrap(preserveCurrentPage: true)
                    }
                }
                group.addTask {
                    let stream = await container.searchFilterPreferences.watch()
                    for await _ in stream {
                        await reloadFilterRules()
                    }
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
                    if filteredCount > 0 && isLocalFilterEnabled {
                        FilteredItemsBannerView(count: filteredCount) {
                            Task { await setLocalFilterEnabled(false) }
                        }
                        .padding(.horizontal, 16)
                    }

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
        ScrollViewReader { proxy in
            List {
                if filteredCount > 0 && isLocalFilterEnabled {
                    Section {
                        FilteredItemsBannerView(count: filteredCount) {
                            Task { await setLocalFilterEnabled(false) }
                        }
                    }
                }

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
                            onRequestJump: { showJumpAlert = true },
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
            .onChange(of: scrollToTopToken) { _, _ in
                if let firstId = items.first?.identity.key {
                    proxy.scrollTo(firstId, anchor: .top)
                }
            }
            .smartFloatingPagination(
                pagination: pagination,
                isInlineBarVisible: isInlinePaginationVisible,
                isJumpPresented: $showJumpAlert,
                onPrevious: { Task { await previousPage() } },
                onNext: { Task { await nextPage() } },
                onJumpPage: { page in Task { await jumpToPage(page) } },
                onSeek: pagination.seek != nil ? { showSeekSheet = true } : nil
            )
        }
    }

    private func bootstrap(preserveCurrentPage: Bool = false) async {
        let previousSelectedKey = selectedKey
        if viewModel == nil {
            viewModel = ExploreViewModel(
                exploreRepository: container.exploreRepository,
                preferences: container.explorePreferences,
                filterPreferences: container.searchFilterPreferences
            )
        }
        guard let vm = viewModel else { return }
        if !preserveCurrentPage || previousSelectedKey == nil {
            isLoading = true
        }
        await vm.loadEntries()
        entries = await vm.entries
        selectedKey = await vm.selectedKey
        errorMessage = await vm.error
        isLoading = await vm.isLoading
        guard let entry = selectedEntry else { return }
        let alreadyLoadedSameEntry =
            preserveCurrentPage
            && previousSelectedKey == entry.key
            && (entry.hasHome ? !sections.isEmpty : hasLoadedPage)
        if !alreadyLoadedSameEntry {
            await loadSelected(forceRefresh: false)
        }
    }

    private func reloadFilterRules() async {
        guard let vm = viewModel else { return }
        await vm.reloadFilterRules()
        sections = await vm.currentSections
        items = await vm.currentItems
        filteredCount = await vm.currentFilteredCount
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
            await vm.loadFilters(for: entry.key)
            filters = await vm.currentFilters
            filterValues = await vm.currentFilterValues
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

    private func setLocalFilterEnabled(_ enabled: Bool) async {
        guard let vm = viewModel else { return }
        await vm.setLocalSearchFilterEnabled(enabled)
        isLocalFilterEnabled = await vm.isLocalSearchFilterEnabled
        sections = await vm.currentSections
        items = await vm.currentItems
        filteredCount = await vm.currentFilteredCount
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
        await performPageTurn { vm in
            await vm.nextPage()
        }
    }

    private func previousPage() async {
        await performPageTurn { vm in
            await vm.previousPage()
        }
    }

    private func jumpToPage(_ page: Int) async {
        await performPageTurn { vm in
            await vm.jumpToPage(page)
        }
    }

    private func performSeek(_ request: ComicSeekRequest) async {
        await performPageTurn { vm in
            await vm.seek(request)
        }
    }

    private func performPageTurn(_ action: (ExploreViewModel) async -> Void) async {
        guard let vm = viewModel, !pagination.isLoading else { return }
        pagination.isLoading = true
        await action(vm)
        items = await vm.currentItems
        filteredCount = await vm.currentFilteredCount
        pagination = await vm.currentPagination
        errorMessage = await vm.error
        if let err = errorMessage, !items.isEmpty {
            container.notifications.error(err)
        } else if errorMessage == nil {
            scrollToTopToken += 1
        }
    }
}
