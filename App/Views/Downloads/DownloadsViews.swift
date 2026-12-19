import OhoCore
import SwiftUI

// MARK: - DownloadsView

/// Displays the download queue at either comic-group level (`comic == nil`) or chapter level (`comic != nil`).
public struct DownloadsView: View {
    @EnvironmentObject private var container: OhoAppContainer
    @Environment(\.ohoAccentColor) private var themeAccent

    public let comic: ComicSummary?

    @State private var viewModel: DownloadsViewModel?
    @State private var groups: [DownloadComicGroup] = []
    @State private var tasks: [DownloadTask] = []
    @State private var overallProgress: DownloadProgress = DownloadProgress([])
    @State private var networkBanner: String?
    @State private var errorMessage: String?
    @State private var isLoading: Bool = false

    public init(comic: ComicSummary? = nil) {
        self.comic = comic
    }

    public var body: some View {
        List {
            if let networkBanner {
                Section {
                    Label(networkBanner, systemImage: "wifi.slash")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                }
            }

            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                }
            }

            if comic == nil {
                comicGroupsSection
            } else {
                chapterTasksSection
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(comic?.title ?? "下载队列")
        .navigationBarTitleDisplayMode(comic == nil ? .large : .inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !tasks.isEmpty {
                    let hasRunnable = overallProgress.runnable
                    Button {
                        Task { await togglePauseResumeAll(currentlyRunnable: hasRunnable) }
                    } label: {
                        Label(
                            hasRunnable ? "全部暂停" : "全部继续",
                            systemImage: hasRunnable ? "pause.circle" : "play.circle"
                        )
                    }
                }
                IconEditButton()
            }
        }
        .refreshable {
            await reload()
        }
        .task {
            await initializeIfNeeded()
            await reload()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { break }
                if tasks.contains(where: { $0.state == .downloading || $0.state == .queued }) {
                    await reload()
                }
            }
        }
    }

    @ViewBuilder
    private var comicGroupsSection: some View {
        if groups.isEmpty && !isLoading {
            ContentUnavailableView(
                "暂无下载任务",
                systemImage: "arrow.down.circle",
                description: Text("在漫画详情页选择章节即可开始离线下载。")
            )
            .listRowBackground(Color.clear)
        } else {
            Section {
                ForEach(groups) { group in
                    NavigationLink {
                        DownloadsView(comic: group.comic)
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            ComicCoverImageView(comic: group.comic, width: 48, height: 64, cornerRadius: 6)

                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(group.comic.title)
                                        .font(.body.weight(.medium))
                                        .lineLimit(1)
                                    Spacer()
                                    Text("\(group.tasks.count) 章")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                progressBar(for: group.progress)

                                HStack {
                                    statusLabel(for: group.progress)
                                    Spacer()
                                    controlButtonsForGroup(group)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                .onMove(perform: moveGroups)
            } header: {
                if !tasks.isEmpty {
                    Text("总进度：\(overallProgress.completed) / \(overallProgress.total)")
                }
            }
        }
    }

    @ViewBuilder
    private var chapterTasksSection: some View {
        if tasks.isEmpty && !isLoading {
            ContentUnavailableView(
                "暂无章节任务",
                systemImage: "checkmark.circle",
                description: Text("该漫画的所有下载任务已完成或已移除。")
            )
            .listRowBackground(Color.clear)
        } else {
            Section {
                ForEach(tasks) { task in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(task.content.chapter.title)
                                .font(.body)
                                .lineLimit(1)
                            Spacer()
                            taskStateBadge(task.state)
                        }

                        if task.content.pageCount > 0 {
                            ProgressView(
                                value: Double(min(task.completed, task.content.pageCount)),
                                total: Double(task.content.pageCount)
                            )
                        } else if task.state == .downloading {
                            ProgressView()
                                .progressViewStyle(.linear)
                        }

                        HStack {
                            Text(
                                "\(task.completed)/\(task.content.pageCount > 0 ? "\(task.content.pageCount)" : "?") 页"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            if let error = task.error, !error.isEmpty {
                                Text(error)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                    .lineLimit(1)
                            }
                            Spacer()
                            taskActionButtons(for: task)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .onMove(perform: moveTasks)
            }
        }
    }

    @ViewBuilder
    private func progressBar(for progress: DownloadProgress) -> some View {
        if let value = progress.value {
            ProgressView(value: value)
        } else if progress.downloading {
            ProgressView()
                .progressViewStyle(.linear)
        } else {
            ProgressView(value: 0)
        }
    }

    @ViewBuilder
    private func statusLabel(for progress: DownloadProgress) -> some View {
        if progress.downloading {
            Text("下载中 · \(progress.completed)/\(progress.total)")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if progress.failed {
            Text("有失败任务")
                .font(.caption)
                .foregroundStyle(.red)
        } else if progress.paused {
            Text("已暂停")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Text("等待中")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func controlButtonsForGroup(_ group: DownloadComicGroup) -> some View {
        HStack(spacing: 12) {
            Button {
                Task {
                    guard let viewModel else { return }
                    try? await viewModel.controlComic(identity: group.comic.identity, pause: group.progress.runnable)
                    await syncState()
                }
            } label: {
                Image(systemName: group.progress.runnable ? "pause.fill" : "play.fill")
                    .font(.subheadline)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(group.progress.runnable ? "暂停该漫画" : "继续该漫画")
        }
    }

    @ViewBuilder
    private func taskStateBadge(_ state: DownloadState) -> some View {
        let (title, color): (String, Color) = {
            switch state {
            case .queued: return ("等待中", .secondary)
            case .downloading: return ("下载中", themeAccent)
            case .paused: return ("已暂停", .orange)
            case .failed: return ("失败", .red)
            case .completed: return ("已完成", .green)
            }
        }()
        Text(title)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }

    @ViewBuilder
    private func taskActionButtons(for task: DownloadTask) -> some View {
        HStack(spacing: 14) {
            if task.state == .downloading || task.state == .queued {
                Button {
                    Task {
                        guard let viewModel else { return }
                        try? await viewModel.pause(taskId: task.id)
                        await syncState()
                    }
                } label: {
                    Image(systemName: "pause.fill")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("暂停")
            } else if task.state == .paused || task.state == .failed {
                Button {
                    Task {
                        guard let viewModel else { return }
                        try? await viewModel.resume(taskId: task.id)
                        await syncState()
                    }
                } label: {
                    Image(systemName: "play.fill")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("继续")
            }

            Button(role: .destructive) {
                Task {
                    guard let viewModel else { return }
                    try? await viewModel.cancel(taskId: task.id)
                    await syncState()
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("取消任务")
        }
    }

    private func initializeIfNeeded() async {
        guard viewModel == nil else { return }
        let connectivity = await container.networkMonitor.connectivity()
        let vm = DownloadsViewModel(
            downloadRepository: container.downloadRepository,
            initialConnectivity: connectivity
        )
        if let comic {
            await vm.setComicFilter(comic.identity)
        }
        viewModel = vm
    }

    private func reload() async {
        await initializeIfNeeded()
        guard let viewModel else { return }
        isLoading = true
        defer { isLoading = false }
        await viewModel.load()
        await syncState()
    }

    private func syncState() async {
        guard let viewModel else { return }
        groups = await viewModel.groups
        tasks = await viewModel.tasks
        overallProgress = await viewModel.overallProgress
        networkBanner = await viewModel.networkBanner
        errorMessage = await viewModel.error
    }

    private func togglePauseResumeAll(currentlyRunnable: Bool) async {
        guard let viewModel else { return }
        do {
            if currentlyRunnable {
                try await viewModel.pauseAll()
            } else {
                try await viewModel.resumeAll()
            }
            await syncState()
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func moveGroups(from source: IndexSet, to destination: Int) {
        groups.move(fromOffsets: source, toOffset: destination)
        let keys = groups.map(\.id)
        Task {
            guard let viewModel else { return }
            try? await viewModel.reorderComics(keys: keys)
            await syncState()
        }
    }

    private func moveTasks(from source: IndexSet, to destination: Int) {
        guard let comic else { return }
        tasks.move(fromOffsets: source, toOffset: destination)
        let taskIds = tasks.map(\.id)
        Task {
            guard let viewModel else { return }
            try? await viewModel.reorderChapters(comicKey: comic.identity.key, taskIds: taskIds)
            await syncState()
        }
    }
}

// MARK: - ChapterDownloadView

/// Allows picking chapters from a comic to enqueue into the download queue.
public struct ChapterDownloadView: View {
    @EnvironmentObject private var container: OhoAppContainer
    @Environment(\.dismiss) private var dismiss

    public let comic: ComicSummary
    public let chapters: [ChapterInfo]
    public let groups: [ChapterGroupInfo]
    public let hasMore: Bool
    public let onLoadMore: (() async -> [ChapterInfo])?

    @State private var allChapters: [ChapterInfo]
    @State private var selectedGroupId: String?
    @State private var selectedChapterIds: Set<String> = []
    @State private var downloadedChapterIds: Set<String> = []
    @State private var queuedChapterIds: Set<String> = []
    @State private var isLoadingMore: Bool = false
    @State private var isSubmitting: Bool = false
    @State private var errorMessage: String?

    public init(
        comic: ComicSummary,
        chapters: [ChapterInfo],
        groups: [ChapterGroupInfo] = [],
        hasMore: Bool = false,
        onLoadMore: (() async -> [ChapterInfo])? = nil
    ) {
        self.comic = comic
        self.chapters = chapters
        self.groups = groups
        self.hasMore = hasMore
        self.onLoadMore = onLoadMore
        self._allChapters = State(initialValue: chapters)
        self._selectedGroupId = State(initialValue: groups.first?.id)
    }

    private var visibleChapters: [ChapterInfo] {
        guard groups.count > 1, let selectedGroupId else {
            return allChapters
        }
        return allChapters.filter { $0.groupId == selectedGroupId }
    }

    private var selectableIds: [String] {
        visibleChapters
            .filter { !downloadedChapterIds.contains($0.id) && !queuedChapterIds.contains($0.id) }
            .map(\.id)
    }

    public var body: some View {
        List {
            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                }
            }

            if groups.count > 1 {
                Section {
                    Picker("分组", selection: $selectedGroupId) {
                        ForEach(groups, id: \.id) { group in
                            Text(group.title).tag(group.id)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }

            Section {
                ForEach(visibleChapters, id: \.id) { chapter in
                    let isDownloaded = downloadedChapterIds.contains(chapter.id)
                    let isQueued = queuedChapterIds.contains(chapter.id)
                    let isDisabled = isDownloaded || isQueued

                    Button {
                        guard !isDisabled else { return }
                        if selectedChapterIds.contains(chapter.id) {
                            selectedChapterIds.remove(chapter.id)
                        } else {
                            selectedChapterIds.insert(chapter.id)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: checkboxIcon(id: chapter.id, disabled: isDisabled))
                                .font(.title3)
                                .foregroundStyle(isDisabled ? AnyShapeStyle(Color.secondary) : AnyShapeStyle(TintShapeStyle.tint))

                            Text(chapter.title)
                                .font(.body)
                                .foregroundStyle(isDisabled ? .secondary : .primary)

                            Spacer()

                            if isDownloaded {
                                Text("已下载")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.green.opacity(0.15), in: Capsule())
                                    .foregroundStyle(.green)
                            } else if isQueued {
                                Text("队列中")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.orange.opacity(0.15), in: Capsule())
                                    .foregroundStyle(.orange)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isDisabled)
                }

                if hasMore, let onLoadMore {
                    Button {
                        Task {
                            isLoadingMore = true
                            defer { isLoadingMore = false }
                            let next = await onLoadMore()
                            allChapters = next
                        }
                    } label: {
                        HStack {
                            Spacer()
                            if isLoadingMore {
                                ProgressView()
                            } else {
                                Text("加载更多章节")
                            }
                            Spacer()
                        }
                    }
                    .disabled(isLoadingMore)
                }
            } header: {
                Text("共 \(visibleChapters.count) 章")
            } footer: {
                if hasMore {
                    Text("目录尚未加载完整，加载全部章节后可使用全选")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("选择下载章节")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    selectedChapterIds.formUnion(selectableIds)
                } label: {
                    Image(systemName: "checklist.checked")
                }
                .disabled(hasMore)
                .accessibilityLabel("全选")

                Button {
                    selectedChapterIds.subtract(selectableIds)
                } label: {
                    Image(systemName: "checklist.unchecked")
                }
                .accessibilityLabel("清空")

                Button {
                    for id in selectableIds {
                        if selectedChapterIds.contains(id) {
                            selectedChapterIds.remove(id)
                        } else {
                            selectedChapterIds.insert(id)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                }
                .accessibilityLabel("反选")
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 12) {
                Button("取消") {
                    dismiss()
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)

                Button {
                    Task { await enqueueSelected() }
                } label: {
                    if isSubmitting {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        Text("下载 (\(selectedChapterIds.count))")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedChapterIds.isEmpty || isSubmitting)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.bar)
        }
        .task {
            await loadExistingState()
        }
    }

    private func checkboxIcon(id: String, disabled: Bool) -> String {
        if disabled { return "checkmark.circle.fill" }
        return selectedChapterIds.contains(id) ? "checkmark.circle.fill" : "circle"
    }

    private func loadExistingState() async {
        let downloaded = await container.downloadRepository.downloaded()
        let queued = await container.downloadRepository.tasks()
        let key = comic.identity.key

        downloadedChapterIds = Set(
            downloaded.filter { $0.comic.identity.key == key }.map(\.chapter.id)
        )
        queuedChapterIds = Set(
            queued.filter { $0.content.comic.identity.key == key }.map(\.content.chapter.id)
        )
    }

    private func enqueueSelected() async {
        let chosen = allChapters.filter { selectedChapterIds.contains($0.id) }
        guard !chosen.isEmpty else { return }
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }
        do {
            for chapter in chosen {
                _ = try await container.downloadRepository.enqueue(comic: comic, chapter: chapter)
            }
            dismiss()
        } catch {
            errorMessage = "\(error)"
        }
    }
}
