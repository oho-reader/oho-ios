import Foundation
import OhoCore
import SwiftUI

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
            let stream = await container.categoryPreferences.watch()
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
    @State private var showJumpAlert = false
    @State private var scrollToTopToken = 0
    @State private var isInlinePaginationVisible = false
    @State private var selectedComic: ComicSummary?
    @State private var openSearchQuery: String?

    public init(entry: CategoryEntry) {
        self.entry = entry
    }

    public var body: some View {
        ScrollViewReader { proxy in
            List {
                if filteredCount > 0 && isLocalFilterEnabled {
                    Section {
                        FilteredItemsBannerView(count: filteredCount) {
                            Task { await setLocalFilterEnabled(false) }
                        }
                    }
                }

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
                await refresh()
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
        .navigationTitle(entry.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Task {
                        if let vm = viewModel {
                            await vm.loadFilters()
                            filters = await vm.filters
                            filterValues = await vm.filterValues
                        }
                        showFilterSheet = true
                    }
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
                showsMatchCount: false,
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
                        Task { await performSeek(request) }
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
        .onAppear {
            Task {
                guard hasLoaded, let vm = viewModel else { return }
                let previous = filterValues
                await vm.loadFilters()
                filters = await vm.filters
                let latest = await vm.filterValues
                if latest != previous {
                    filterValues = latest
                    await refresh()
                }
            }
        }
        .task {
            await bootstrap()
            let stream = await container.searchFilterPreferences.watch()
            for await _ in stream {
                guard let vm = viewModel else { continue }
                await vm.reloadFilterRules()
                await syncState(from: vm)
            }
        }
    }

    private func bootstrap() async {
        if hasLoaded, viewModel != nil {
            return
        }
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
        filters = await vm.filters
        filterValues = await vm.filterValues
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

    private func performPageTurn(_ action: (CategoryListViewModel) async -> Void) async {
        guard let vm = viewModel, !pagination.isLoading else { return }
        pagination.isLoading = true
        await action(vm)
        await syncState(from: vm)
        if let err = errorMessage, !items.isEmpty {
            container.notifications.error(err)
        } else if errorMessage == nil {
            scrollToTopToken += 1
        }
    }

    private func setLocalFilterEnabled(_ enabled: Bool) async {
        guard let vm = viewModel else { return }
        await vm.setLocalSearchFilterEnabled(enabled)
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
