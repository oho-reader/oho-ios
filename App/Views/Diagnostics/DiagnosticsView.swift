import OhoCore
import SwiftUI
import UIKit

// MARK: - DiagnosticsView

/// Searchable, filterable diagnostic log viewer with verbose toggle, copy, and export.
public struct DiagnosticsView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: DiagnosticsViewModel?
    @State private var entries: [LogEntry] = []
    @State private var allEntries: [LogEntry] = []
    @State private var filter: LogFilter = LogFilter()
    @State private var searchText: String = ""
    @State private var isVerbose: Bool = false
    @State private var pendingNewCount: Int = 0
    @State private var expandedIds: Set<String> = []
    @State private var showFilterSheet: Bool = false
    @State private var showClearConfirm: Bool = false
    @State private var exportURL: URL?
    @State private var showShareSheet: Bool = false

    public init() {}

    public var body: some View {
        ZStack(alignment: .bottom) {
            List {
                if isVerbose {
                    Section {
                        Label("已开启记录调试日志（仅当前会话生效），记录的信息可能较多。", systemImage: "ladybug.fill")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                    }
                }

                if !entries.isEmpty {
                    Section {
                        ForEach(entries.reversed()) { entry in
                            logRow(entry)
                        }
                    } header: {
                        Text("显示 \(entries.count) / \(allEntries.count) 条")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .overlay {
                if entries.isEmpty {
                    ContentUnavailableView(
                        "暂无日志记录",
                        systemImage: "doc.text.magnifyingglass",
                        description: Text("请尝试调整筛选条件或刷新。")
                    )
                }
            }

            if pendingNewCount > 0 {
                Button {
                    Task {
                        guard let viewModel else { return }
                        await viewModel.applyPendingUpdates()
                        await syncState()
                    }
                } label: {
                    Label("查看新记录 (\(pendingNewCount))", systemImage: "arrow.up.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.tint, in: Capsule())
                        .foregroundStyle(.white)
                        .shadow(radius: 4)
                }
                .padding(.bottom, 16)
            }
        }
        .navigationTitle("诊断日志")
        .searchable(text: $searchText, prompt: "搜索消息、标签或来源")
        .onChange(of: searchText) { _, next in
            Task {
                guard let viewModel else { return }
                await viewModel.setQuery(next)
                await syncState()
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showFilterSheet = true
                } label: {
                    Image(
                        systemName: hasCustomFilter
                            ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .accessibilityLabel("筛选")

                Button {
                    Task { await refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("刷新")

                Menu {
                    Button {
                        Task {
                            guard let viewModel else { return }
                            await viewModel.setVerbose(!isVerbose)
                            await syncState()
                        }
                    } label: {
                        Label("记录调试日志", systemImage: isVerbose ? "checkmark.square.fill" : "square")
                    }
                    Divider()
                    Button {
                        Task { await exportLogs(filteredOnly: false) }
                    } label: {
                        Label("导出全部日志", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        Task { await exportLogs(filteredOnly: true) }
                    } label: {
                        Label("导出当前筛选结果", systemImage: "square.and.arrow.up.on.square")
                    }
                    Divider()
                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        Label {
                            Text("清空全部日志")
                                .foregroundStyle(.red)
                        } icon: {
                            Image(systemName: "trash")
                                .foregroundStyle(.red)
                        }
                    }
                    .tint(.red)
                    .foregroundStyle(.red)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .refreshable {
            await refresh()
        }
        .task {
            if viewModel == nil {
                viewModel = DiagnosticsViewModel(diagnosticsRepository: container.diagnosticsRepository)
            }
            await refresh()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled, let viewModel else { break }
                await viewModel.load(forceRefresh: true)
                await syncState()
            }
        }
        .sheet(isPresented: $showFilterSheet) {
            NavigationStack {
                LogFilterSheet(
                    initialFilter: filter,
                    availableTags: Array(Set(allEntries.map(\.tag))).sorted(),
                    availableSources: Array(Set(allEntries.compactMap(\.sourceId))).sorted()
                ) { next in
                    Task {
                        guard let viewModel else { return }
                        await viewModel.setFilter(next)
                        await syncState()
                    }
                }
            }
        }
        .sheet(isPresented: $showShareSheet) {
            if let exportURL {
                DiagnosticsShareSheet(url: exportURL)
            }
        }
        .confirmationDialog("确认清空全部诊断日志？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                Task {
                    guard let viewModel else { return }
                    await viewModel.clear()
                    await syncState()
                }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private var hasCustomFilter: Bool {
        filter.levels != LogFilter.defaultLevels || !filter.tags.isEmpty || !filter.sources.isEmpty
    }

    @ViewBuilder
    private func logRow(_ entry: LogEntry) -> some View {
        let isExpanded = expandedIds.contains(entry.id)
        VStack(alignment: .leading, spacing: 6) {
            Button {
                if isExpanded {
                    expandedIds.remove(entry.id)
                } else {
                    expandedIds.insert(entry.id)
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(entry.level.label)
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(levelColor(entry.level).opacity(0.16), in: Capsule())
                            .foregroundStyle(levelColor(entry.level))

                        Text(entry.tag)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)

                        if let sourceId = entry.sourceId, !sourceId.isEmpty {
                            Text(sourceId)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                        }

                        Spacer()

                        Text(entry.time.formatted(date: .omitted, time: .standard))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }

                    Text(entry.message)
                        .font(.footnote.monospaced())
                        .foregroundStyle(.primary)
                        .lineLimit(isExpanded ? nil : 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    Text(entry.text)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))

                    Button {
                        UIPasteboard.general.string = entry.text
                    } label: {
                        Label("复制", systemImage: "doc.on.doc")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func levelColor(_ level: LogLevel) -> Color {
        switch level {
        case .debug: return .secondary
        case .info: return .blue
        case .warning: return .orange
        case .error: return .red
        }
    }

    private func refresh() async {
        guard let viewModel else { return }
        await viewModel.refresh()
        await syncState()
    }

    private func syncState() async {
        guard let viewModel else { return }
        allEntries = await viewModel.allEntries
        entries = await viewModel.filteredEntries
        filter = await viewModel.filter
        isVerbose = await viewModel.isVerbose
        pendingNewCount = await viewModel.pendingNewCount
    }

    private func exportLogs(filteredOnly: Bool) async {
        let activeFilter = filteredOnly ? filter : LogFilter()
        let text = await container.diagnosticsRepository.exportText(filter: activeFilter)
        let data = Data(text.utf8)
        let filename = filteredOnly ? "oho-logs-filtered.txt" : "oho-logs-all.txt"
        if let url = try? DocumentPickerIO.writeTemporaryExport(data: data, filename: filename) {
            exportURL = url
            showShareSheet = true
        }
    }
}

// MARK: - LogFilterSheet

private struct LogFilterSheet: View {
    @Environment(\.dismiss) private var dismiss

    let availableTags: [String]
    let availableSources: [String]
    let onApply: (LogFilter) -> Void

    @State private var selectedLevels: Set<LogLevel>
    @State private var selectedTags: Set<String>
    @State private var selectedSources: Set<String>
    private let query: String

    init(
        initialFilter: LogFilter,
        availableTags: [String],
        availableSources: [String],
        onApply: @escaping (LogFilter) -> Void
    ) {
        self.availableTags = availableTags
        self.availableSources = availableSources
        self.onApply = onApply
        self._selectedLevels = State(initialValue: initialFilter.levels)
        self._selectedTags = State(initialValue: initialFilter.tags)
        self._selectedSources = State(initialValue: initialFilter.sources)
        self.query = initialFilter.query
    }

    var body: some View {
        Form {
            Section("日志级别") {
                ForEach(LogLevel.allCases, id: \.self) { level in
                    Button {
                        if selectedLevels.contains(level) {
                            selectedLevels.remove(level)
                        } else {
                            selectedLevels.insert(level)
                        }
                    } label: {
                        HStack {
                            Text(level.label)
                                .foregroundStyle(.primary)
                            Spacer()
                            if selectedLevels.contains(level) {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                }
            }

            if !availableTags.isEmpty {
                Section("标签") {
                    ForEach(availableTags, id: \.self) { tag in
                        Button {
                            if selectedTags.contains(tag) {
                                selectedTags.remove(tag)
                            } else {
                                selectedTags.insert(tag)
                            }
                        } label: {
                            HStack {
                                Text(tag)
                                    .font(.body.monospaced())
                                    .foregroundStyle(.primary)
                                Spacer()
                                if selectedTags.contains(tag) {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                    }
                }
            }

            if !availableSources.isEmpty {
                Section("漫画源") {
                    ForEach(availableSources, id: \.self) { source in
                        Button {
                            if selectedSources.contains(source) {
                                selectedSources.remove(source)
                            } else {
                                selectedSources.insert(source)
                            }
                        } label: {
                            HStack {
                                Text(source)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if selectedSources.contains(source) {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("筛选日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("重置") {
                    selectedLevels = LogFilter.defaultLevels
                    selectedTags.removeAll()
                    selectedSources.removeAll()
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("应用") {
                    onApply(
                        LogFilter(
                            levels: selectedLevels,
                            tags: selectedTags,
                            sources: selectedSources,
                            query: query
                        )
                    )
                    dismiss()
                }
            }
        }
    }
}

// MARK: - ExportLogsButton

/// Standalone reusable button that exports diagnostic logs via the system share sheet.
public struct ExportLogsButton: View {
    @EnvironmentObject private var container: OhoAppContainer

    public let title: String
    @State private var exportURL: URL?
    @State private var showShareSheet: Bool = false

    public init(title: String = "导出日志") {
        self.title = title
    }

    public var body: some View {
        Button {
            Task {
                let text = await container.diagnosticsRepository.exportText(filter: LogFilter())
                let data = Data(text.utf8)
                if let url = try? DocumentPickerIO.writeTemporaryExport(data: data, filename: "oho-logs.txt") {
                    exportURL = url
                    showShareSheet = true
                }
            }
        } label: {
            Label(title, systemImage: "square.and.arrow.up")
        }
        .sheet(isPresented: $showShareSheet) {
            if let exportURL {
                DiagnosticsShareSheet(url: exportURL)
            }
        }
    }
}

private struct DiagnosticsShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
