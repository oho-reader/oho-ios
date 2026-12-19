import OhoCore
import SwiftUI
import UniformTypeIdentifiers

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
    @State private var isLoading: Bool = false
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
            .overlay {
                if items.isEmpty && !isLoading {
                    ContentUnavailableView(
                        "暂无本地漫画",
                        systemImage: "tray",
                        description: Text("导入压缩包或目录，或从漫画详情页下载章节。")
                    )
                }
            }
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
                Label("删除漫画", systemImage: "trash")
            }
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
                Label("删除", systemImage: "trash")
                    .frame(maxWidth: .infinity)
            }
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
                let data = try await viewModel.exportComic(id: target.id, codec: container.deflateCodec)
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
    fileprivate var isImported: Bool {
        if case .imported = self { return true }
        return false
    }

    fileprivate var summary: ComicSummary {
        switch self {
        case .imported(let comic):
            return comic.summary
        case .downloaded(let comic, _):
            return comic
        }
    }
}

// MARK: - LocalChaptersView

/// Displays chapters of a single local (imported or downloaded) comic with multi-select delete/export.
public struct LocalChaptersView: View {
    @EnvironmentObject private var container: OhoAppContainer
    @Environment(\.dismiss) private var dismiss

    public let item: LocalComicItem
    public let onChanged: (() -> Void)?

    @State private var isSelecting: Bool = false
    @State private var selectedIds: Set<String> = []
    @State private var showDeleteConfirm: Bool = false
    @State private var exportURLs: [URL] = []
    @State private var showExportSheet: Bool = false
    @State private var errorMessage: String?

    public init(item: LocalComicItem, onChanged: (() -> Void)? = nil) {
        self.item = item
        self.onChanged = onChanged
    }

    private struct ChapterRow: Identifiable {
        let id: String
        let title: String
        let pageCount: Int
    }

    private var chapterRows: [ChapterRow] {
        switch item {
        case .imported(let comic):
            return comic.chapters.map { ChapterRow(id: $0.id, title: $0.title, pageCount: $0.pageCount) }
        case .downloaded(_, let chapters):
            return chapters.map { ChapterRow(id: $0.id, title: $0.chapter.title, pageCount: $0.pageCount) }
        }
    }

    public var body: some View {
        List {
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.red)
            }

            ForEach(chapterRows) { row in
                if isSelecting {
                    Button {
                        if selectedIds.contains(row.id) {
                            selectedIds.remove(row.id)
                        } else {
                            selectedIds.insert(row.id)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: selectedIds.contains(row.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selectedIds.contains(row.id) ? AnyShapeStyle(TintShapeStyle.tint) : AnyShapeStyle(Color.secondary))
                            Text(row.title)
                                .font(.body)
                                .foregroundStyle(.primary)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    NavigationLink(
                        value: OhoRoute.reader(
                            ReaderRoutePayload(
                                comic: item.summary,
                                initialChapterId: row.id,
                                isOffline: true
                            )
                        )
                    ) {
                        Text(row.title)
                            .font(.body)
                            .foregroundStyle(.primary)
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(item.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isSelecting.toggle()
                    if !isSelecting { selectedIds.removeAll() }
                } label: {
                    Image(systemName: isSelecting ? "checkmark" : "checklist")
                }
                .accessibilityLabel(isSelecting ? "完成" : "多选")
            }
        }
        .safeAreaInset(edge: .bottom) {
            if isSelecting {
                HStack(spacing: 12) {
                    Button {
                        Task { await exportComicArchive() }
                    } label: {
                        Label("导出", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(selectedIds.isEmpty)

                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label("删除 (\(selectedIds.count))", systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(selectedIds.isEmpty)
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.bar)
            }
        }
        .sheet(isPresented: $showExportSheet) {
            LocalActivityShareView(items: exportURLs)
        }
        .confirmationDialog(
            "确认删除所选的 \(selectedIds.count) 个章节？",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                Task { await deleteSelectedChapters() }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func deleteSelectedChapters() async {
        let ids = Array(selectedIds)
        guard !ids.isEmpty else { return }
        let deletedAll = ids.count >= chapterRows.count
        do {
            switch item {
            case .imported(let comic):
                try await container.importedComicsRepository.deleteChapters(comicId: comic.id, chapterIds: ids)
            case .downloaded:
                try await container.downloadRepository.deleteChapters(ids: ids)
            }
            selectedIds.removeAll()
            isSelecting = false
            onChanged?()
            if deletedAll {
                dismiss()
            }
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func exportComicArchive() async {
        do {
            let vm = LocalComicsViewModel(
                downloadRepository: container.downloadRepository,
                importedComicsRepository: container.importedComicsRepository
            )
            await vm.load()
            let data = try await vm.exportComic(id: item.id, codec: container.deflateCodec)
            let url = try DocumentPickerIO.writeTemporaryExport(data: data, filename: "\(item.title).cbz")
            exportURLs = [url]
            showExportSheet = true
        } catch {
            errorMessage = "\(error)"
        }
    }
}

// MARK: - ImportComicsSheet

private enum ComicImportMode: String, Identifiable, CaseIterable {
    case singleArchive
    case singleDirectory
    case multipleArchive
    case multipleDirectory

    var id: String { rawValue }

    var title: String {
        switch self {
        case .singleArchive: return "单部漫画（压缩包）"
        case .singleDirectory: return "单部漫画（目录）"
        case .multipleArchive: return "多部漫画（总压缩包）"
        case .multipleDirectory: return "多部漫画（目录）"
        }
    }

    var subtitle: String {
        switch self {
        case .singleArchive: return "选择单个 .zip / .cbz 压缩包导入"
        case .singleDirectory: return "选择包含图片或章节子目录的漫画文件夹"
        case .multipleArchive: return "选择包含多部漫画目录或压缩包的总压缩包"
        case .multipleDirectory: return "选择包含多部漫画子目录或压缩包的父文件夹"
        }
    }

    var systemImage: String {
        switch self {
        case .singleArchive: return "doc.zipper"
        case .singleDirectory: return "folder"
        case .multipleArchive: return "archivebox"
        case .multipleDirectory: return "folder.badge.plus"
        }
    }

    var contentTypes: [UTType] {
        switch self {
        case .singleArchive, .multipleArchive: return [.data]
        case .singleDirectory, .multipleDirectory: return [.folder]
        }
    }

    var asCopy: Bool {
        switch self {
        case .singleArchive, .multipleArchive: return true
        case .singleDirectory, .multipleDirectory: return false
        }
    }
}

/// Guides the user through picking archives or directories in all 4 import modes, previewing conflicts, and importing.
public struct ImportComicsSheet: View {
    @EnvironmentObject private var container: OhoAppContainer
    @Environment(\.dismiss) private var dismiss

    @State private var selectedPickerMode: ComicImportMode = .singleArchive
    @State private var showDocumentPicker: Bool = false
    @State private var isWorking: Bool = false
    @State private var candidates: [ImportCandidate] = []
    @State private var selectedCandidateIndices: Set<Int> = []
    @State private var replaceExisting: Bool = false
    @State private var result: ImportResult?
    @State private var errorMessage: String?

    public init() {}

    public var body: some View {
        List {
            if isWorking {
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("正在扫描并解析漫画...")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }

            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                }
            }

            if let result {
                resultSection(result)
            } else if !candidates.isEmpty {
                candidatesSections
            } else if !isWorking {
                modeSelectionSection
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("导入漫画")
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(isWorking)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(result == nil ? "取消" : "关闭") {
                    dismiss()
                }
                .disabled(isWorking)
            }
            ToolbarItem(placement: .confirmationAction) {
                if result == nil && !candidates.isEmpty {
                    Button("导入") {
                        Task { await commitImport() }
                    }
                    .disabled(isWorking || selectedCandidateIndices.isEmpty)
                }
            }
        }
        .documentPicker(
            isPresented: $showDocumentPicker,
            contentTypes: selectedPickerMode.contentTypes,
            asCopy: selectedPickerMode.asCopy,
            allowsMultipleSelection: false,
            onPick: { urls in
                guard let url = urls.first else { return }
                let mode = selectedPickerMode
                Task { await handlePickedURL(url, mode: mode) }
            }
        )
    }

    @ViewBuilder
    private func resultSection(_ result: ImportResult) -> some View {
        Section("导入结果") {
            LabeledContent("已导入", value: "\(result.imported.count)")
            LabeledContent("已跳过", value: "\(result.skipped.count)")
            LabeledContent("失败", value: "\(result.failed.count)")
            if !result.failed.isEmpty {
                ForEach(Array(result.failed.enumerated()), id: \.offset) { _, entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.0)
                            .font(.subheadline.weight(.medium))
                        Text(entry.1)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var candidatesSections: some View {
        Section {
            Toggle("替换已存在", isOn: $replaceExisting)
        } footer: {
            Text("开启后，同名漫画将被新导入的漫画覆盖。")
        }

        Section("预览清单 (\(selectedCandidateIndices.count)/\(candidates.count))") {
            ForEach(Array(candidates.enumerated()), id: \.offset) { index, candidate in
                candidateRow(index: index, candidate: candidate)
            }
        }
    }

    private func candidateRow(index: Int, candidate: ImportCandidate) -> some View {
        let isSelected = selectedCandidateIndices.contains(index)
        let pageTotal = candidate.chapters.reduce(0) { $0 + $1.pages.count }
        return Button {
            if isSelected {
                selectedCandidateIndices.remove(index)
            } else {
                selectedCandidateIndices.insert(index)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? AnyShapeStyle(TintShapeStyle.tint) : AnyShapeStyle(Color.secondary))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(candidate.title)
                            .font(.body)
                            .foregroundStyle(.primary)
                        if candidate.isConflict {
                            Text("已存在")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.18), in: Capsule())
                                .foregroundStyle(.orange)
                        }
                    }
                    Text("\(candidate.chapters.count) 章节 · \(pageTotal) 页")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var modeSelectionSection: some View {
        Section {
            ForEach(ComicImportMode.allCases) { mode in
                modeRow(mode)
            }
        } header: {
            Text("选择导入方式")
        } footer: {
            Text("支持读取图片文件夹、.zip / .cbz 压缩包及可选的 ComicInfo.xml 元数据。")
        }
    }

    private func modeRow(_ mode: ComicImportMode) -> some View {
        Button {
            selectedPickerMode = mode
            showDocumentPicker = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: mode.systemImage)
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(mode.title)
                        .font(.body)
                        .foregroundStyle(.primary)
                    Text(mode.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func handlePickedURL(_ url: URL, mode: ComicImportMode) async {
        isWorking = true
        errorMessage = nil
        result = nil
        defer { isWorking = false }

        do {
            let prepared: [ImportCandidate]
            switch mode {
            case .singleArchive:
                let data = try DocumentPickerIO.readSecurityScopedData(from: url)
                let candidate = try await container.importedComicsRepository.prepareZIPImport(
                    archiveData: data,
                    filename: url.lastPathComponent,
                    codec: container.deflateCodec
                )
                prepared = [candidate]
            case .multipleArchive:
                let data = try DocumentPickerIO.readSecurityScopedData(from: url)
                prepared = try await container.importedComicsRepository.prepareMultiZIPImport(
                    archiveData: data,
                    filename: url.lastPathComponent,
                    codec: container.deflateCodec
                )
            case .singleDirectory:
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                prepared = try await container.importedComicsRepository.prepareDirectoryImport(
                    directoryURL: url,
                    multiple: false,
                    codec: container.deflateCodec
                )
            case .multipleDirectory:
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                prepared = try await container.importedComicsRepository.prepareDirectoryImport(
                    directoryURL: url,
                    multiple: true,
                    codec: container.deflateCodec
                )
            }
            candidates = prepared
            selectedCandidateIndices = Set(prepared.indices)
        } catch {
            errorMessage = "\(url.lastPathComponent): \(error)"
        }
    }

    private func commitImport() async {
        let chosen = candidates.enumerated()
            .filter { selectedCandidateIndices.contains($0.offset) }
            .map(\.element)
        guard !chosen.isEmpty else { return }

        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            result = try await container.importedComicsRepository.importCandidates(
                chosen,
                replaceConflicts: replaceExisting
            )
            candidates = []
            selectedCandidateIndices = []
        } catch {
            errorMessage = "\(error)"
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
