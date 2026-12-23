import OhoCore
import SwiftUI

// MARK: - DownloadsView

/// Displays the download queue at either comic-group level (`comic == nil`) or chapter level (`comic != nil`).
public struct DownloadsView: View {
    @EnvironmentObject private var container: OhoAppContainer
    @Environment(\.ohoAccentColor) private var themeAccent

    public let comic: ComicSummary?

    @State private var viewModel: DownloadsViewModel?
    @State private var state = DownloadsViewModel.State()

    public init(comic: ComicSummary? = nil) {
        self.comic = comic
    }

    public var body: some View {
        List {
            if let networkBanner = state.networkBanner {
                Section {
                    Label(networkBanner, systemImage: "wifi.slash")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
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
                if !state.tasks.isEmpty {
                    let hasRunnable = state.overallProgress.runnable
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
            await viewModel?.load()
        }
        .onChange(of: state.error) { _, error in
            if let error { container.notifications.error(error) }
        }
        .task {
            await runViewModel()
        }
    }

    @ViewBuilder
    private var comicGroupsSection: some View {
        if !state.groups.isEmpty {
            Section {
                ForEach(state.groups) { group in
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
                if !state.tasks.isEmpty {
                    Text("总进度：\(state.overallProgress.completed) / \(state.overallProgress.total)")
                }
            }
        }
    }

    @ViewBuilder
    private var chapterTasksSection: some View {
        if !state.tasks.isEmpty {
            Section {
                ForEach(state.tasks) { task in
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
                    try? await viewModel?.controlComic(identity: group.comic.identity, pause: group.progress.runnable)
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
                    Task { try? await viewModel?.pause(taskId: task.id) }
                } label: {
                    Image(systemName: "pause.fill")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("暂停")
            } else if task.state == .paused || task.state == .failed {
                Button {
                    Task { try? await viewModel?.resume(taskId: task.id) }
                } label: {
                    Image(systemName: "play.fill")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("继续")
            }

            Button(role: .destructive) {
                Task { try? await viewModel?.cancel(taskId: task.id) }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("取消任务")
        }
    }

    private func runViewModel() async {
        let vm: DownloadsViewModel
        if let existing = viewModel {
            vm = existing
        } else {
            let connectivity = await container.networkMonitor.connectivity()
            let created = DownloadsViewModel(
                downloadRepository: container.downloadRepository,
                initialConnectivity: connectivity
            )
            if let comic {
                await created.setComicFilter(comic.identity)
            }
            viewModel = created
            vm = created
        }
        let stream = await vm.stateStream()
        let observer = Task {
            for await snapshot in stream {
                state = snapshot
            }
        }
        defer { observer.cancel() }

        await vm.load()
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { break }
            if state.tasks.contains(where: { $0.state == .downloading || $0.state == .queued }) {
                await vm.load()
            }
        }
    }

    private func togglePauseResumeAll(currentlyRunnable: Bool) async {
        guard let viewModel else { return }
        do {
            if currentlyRunnable {
                try await viewModel.pauseAll()
            } else {
                try await viewModel.resumeAll()
            }
        } catch {
            container.notifications.error("\(error)")
        }
    }

    private func moveGroups(from source: IndexSet, to destination: Int) {
        var reordered = state.groups
        reordered.move(fromOffsets: source, toOffset: destination)
        let keys = reordered.map(\.id)
        Task { try? await viewModel?.reorderComics(keys: keys) }
    }

    private func moveTasks(from source: IndexSet, to destination: Int) {
        guard let comic else { return }
        var reordered = state.tasks
        reordered.move(fromOffsets: source, toOffset: destination)
        let taskIds = reordered.map(\.id)
        Task { try? await viewModel?.reorderChapters(comicKey: comic.identity.key, taskIds: taskIds) }
    }
}
