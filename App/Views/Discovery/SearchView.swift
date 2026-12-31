import Foundation
import OhoCore
import SwiftUI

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
            SearchResultsView(
                initialQuery: target.query,
                initialSourceId: target.sourceId,
                initialFilterValues: target.filterValues
            )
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
                await vm.refreshSharedFilters()
                history = await vm.history
                filterValues = await vm.filterValues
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
                                DestructiveLabel("删除", systemImage: "trash")
                            }
                            .tint(.red)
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
        let initialFilters = selectedSource?.dynamicFilters == true ? filterValues : nil
        submittedSearch = SearchNavigationTarget(
            query: trimmed,
            sourceId: selectedSourceId,
            filterValues: initialFilters
        )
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
    let filterValues: [String: JSONValue]?
}
