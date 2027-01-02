import Foundation
import OhoCore
import SwiftUI

// MARK: - SearchResultsView

public struct SearchResultsView: View {
    public let initialQuery: String
    public let initialSourceId: String?
    public let initialFilterValues: [String: JSONValue]?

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
    @State private var showFilterSheet = false
    @State private var showSeekSheet = false
    @State private var showJumpAlert = false
    @State private var scrollToTopToken = 0
    @State private var isInlinePaginationVisible = false
    @State private var selectedComic: ComicSummary?

    public init(
        initialQuery: String,
        initialSourceId: String? = nil,
        initialFilterValues: [String: JSONValue]? = nil
    ) {
        self.initialQuery = initialQuery
        self.initialSourceId = initialSourceId
        self.initialFilterValues = initialFilterValues
        _query = State(initialValue: initialQuery)
    }

    private var currentSourceFilters: [SearchFilter] {
        guard let selectedSourceId else { return [] }
        return sources.first { $0.id == selectedSourceId }?.filters ?? []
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

                Button {
                    showFilterSheet = true
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .font(.body)
                }
                .accessibilityLabel("过滤")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(.systemBackground))

            Divider()

            ScrollViewReader { proxy in
                List {
                    if filteredCount > 0 && applyLocalFilters {
                        Section {
                            FilteredItemsBannerView(count: filteredCount) {
                                Task { await setLocalFilterEnabled(false) }
                            }
                        }
                    }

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
                    await runSearch()
                }
                .onChange(of: scrollToTopToken) { _, _ in
                    if let firstId = results.first?.identity.key {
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
        .navigationTitle("搜索结果")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showFilterSheet) {
            let filterSheetGroups = currentSourceFilters.filter(\.isFilterSheetGroup)
            SourceFilterSheet(
                title: "过滤",
                filters: filterSheetGroups,
                initialValues: filterValues,
                showsLocalFilterToggle: true,
                initialLocalFilterEnabled: applyLocalFilters,
                showsMatchCount: false,
                onApply: { updated, localEnabled in
                    Task {
                        guard let vm = viewModel else { return }
                        let filterGroupKeys = Set(filterSheetGroups.map(\.key))
                        var merged = filterValues
                        var remoteFiltersChanged = false
                        for key in filterGroupKeys {
                            let next = updated[key]
                            if next != merged[key] {
                                remoteFiltersChanged = true
                                if let next {
                                    merged[key] = next
                                } else {
                                    merged.removeValue(forKey: key)
                                }
                            }
                        }
                        await vm.setApplyLocalFilters(localEnabled)
                        if remoteFiltersChanged {
                            await vm.setFilterValues(merged)
                            filterValues = await vm.filterValues
                            savedFiltersBySource = await vm.savedFiltersBySource
                            await runSearch()
                        } else {
                            await syncState(from: vm)
                        }
                    }
                }
            )
        }
        .sheet(isPresented: $showConditionsSheet) {
            SearchConditionsSheet(
                sources: sources,
                initialSourceId: selectedSourceId,
                savedFiltersBySource: savedFiltersBySource,
                initialFilterValues: filterValues,
                canSubmit: { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
                onApply: { newSourceId, newFilters in
                    Task {
                        guard let vm = viewModel else { return }
                        let prevSourceId = await vm.selectedSourceId
                        var merged = newFilters
                        if newSourceId == prevSourceId {
                            for filter in currentSourceFilters where filter.isFilterSheetGroup {
                                if let current = filterValues[filter.key] {
                                    merged[filter.key] = current
                                }
                            }
                        }
                        if newSourceId != prevSourceId {
                            await vm.selectSource(newSourceId)
                        }
                        await vm.setFilterValues(merged)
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
                        Task { await performSeek(request) }
                    }
                )
            }
        }
        .navigationDestination(item: $selectedComic) { comic in
            ComicDetailView(identity: comic.identity, initialSummary: comic)
        }
        .task {
            await bootstrap()
            let stream = await container.searchPreferences.watch()
            for await _ in stream {
                guard let vm = viewModel else { continue }
                await vm.loadSources()
                sources = await vm.sources
                await syncState(from: vm)
            }
        }
        .task {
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
        if let initialFilterValues {
            await vm.setFilterValues(initialFilterValues)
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
        if errorMessage == nil {
            scrollToTopToken += 1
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

    private func performPageTurn(_ action: (SearchViewModel) async -> Void) async {
        guard let vm = viewModel, !pagination.isLoading else { return }
        pagination.isLoading = true
        await action(vm)
        await syncState(from: vm)
        if let err = errorMessage, !results.isEmpty {
            container.notifications.error(err)
        } else if errorMessage == nil {
            scrollToTopToken += 1
        }
    }

    private func setLocalFilterEnabled(_ enabled: Bool) async {
        guard let vm = viewModel else { return }
        await vm.setApplyLocalFilters(enabled)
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
/// justified source filter groups, and search settings shortcut.
public struct SearchConditionsSheet: View {
    public let sources: [SearchSource]
    public let initialSourceId: String?
    public let savedFiltersBySource: [String: [String: JSONValue]]
    public let initialFilterValues: [String: JSONValue]
    public let canSubmit: () -> Bool
    public let onApply: (String, [String: JSONValue]) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var draftSourceId: String?
    @State private var drafts: [String: [String: JSONValue]] = [:]
    @State private var validationError: String?

    public init(
        sources: [SearchSource],
        initialSourceId: String?,
        savedFiltersBySource: [String: [String: JSONValue]] = [:],
        initialFilterValues: [String: JSONValue] = [:],
        canSubmit: @escaping () -> Bool = { true },
        onApply: @escaping (String, [String: JSONValue]) -> Void
    ) {
        self.sources = sources
        self.initialSourceId = initialSourceId
        self.savedFiltersBySource = savedFiltersBySource
        self.initialFilterValues = initialFilterValues
        self.canSubmit = canSubmit
        self.onApply = onApply
        self._draftSourceId = State(initialValue: initialSourceId)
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

                    if let source = currentSource {
                        let conditionFilters = source.filters.filter { !$0.isFilterSheetGroup }
                        if !conditionFilters.isEmpty {
                            SourceFilterGroupsView(
                                filters: conditionFilters,
                                values: values(for: source.id),
                                onChanged: { key, value in
                                    var updated = values(for: source.id)
                                    updated[key] = value
                                    drafts[source.id] = updated
                                }
                            )
                        }
                    }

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
                        onApply(source.id, values(for: source.id))
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(currentSource == nil)
                }
            }
        }
    }
}
