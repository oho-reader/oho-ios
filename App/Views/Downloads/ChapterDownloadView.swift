import OhoCore
import SwiftUI

// MARK: - ChapterDownloadView

/// Allows picking chapters from a comic to enqueue into the download queue.
public struct ChapterDownloadView: View {
    @EnvironmentObject private var container: OhoAppContainer
    @Environment(\.dismiss) private var dismiss

    public let comic: ComicSummary
    public let chapters: [ChapterInfo]
    public let groups: [ChapterGroupInfo]

    @State private var viewModel: ChapterDownloadsViewModel?
    @State private var state: ChapterDownloadsViewModel.State

    public init(
        comic: ComicSummary,
        chapters: [ChapterInfo],
        groups: [ChapterGroupInfo] = []
    ) {
        self.comic = comic
        self.chapters = chapters
        self.groups = groups
        self._state = State(
            initialValue: ChapterDownloadsViewModel.State(
                chapters: chapters,
                groups: groups,
                selectedGroupId: groups.first?.id,
                isComplete: true
            )
        )
    }

    public var body: some View {
        List {
            if state.groups.count > 1 {
                Section {
                    Picker(
                        "分组",
                        selection: Binding(
                            get: { state.selectedGroupId },
                            set: { newValue in
                                Task { await viewModel?.selectGroup(newValue) }
                            }
                        )
                    ) {
                        ForEach(state.groups, id: \.id) { group in
                            Text(group.title).tag(group.id)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }

            Section {
                ForEach(state.groupChapters, id: \.id) { chapter in
                    let isDownloaded = state.downloadedIds.contains(chapter.id)
                    let isQueued = state.queuedIds.contains(chapter.id)
                    let isDisabled = isDownloaded || isQueued

                    Button {
                        guard !isDisabled else { return }
                        Task { await viewModel?.toggleSelection(chapter.id) }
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
            } header: {
                Text("共 \(state.groupChapters.count) 章")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("选择下载章节")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Task { await viewModel?.selectAllInGroup() }
                } label: {
                    Image(systemName: "checklist.checked")
                }
                .accessibilityLabel("全选")

                Button {
                    Task { await viewModel?.clearGroupSelection() }
                } label: {
                    Image(systemName: "checklist.unchecked")
                }
                .accessibilityLabel("清空")

                Button {
                    Task { await viewModel?.invertSelection() }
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
                    if state.isEnqueuing {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        Text("下载 (\(state.selection.count))")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(state.selection.isEmpty || state.isEnqueuing)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.bar)
        }
        .task {
            await runViewModel()
        }
    }

    private func checkboxIcon(id: String, disabled: Bool) -> String {
        if disabled { return "checkmark.circle.fill" }
        return state.selection.contains(id) ? "checkmark.circle.fill" : "circle"
    }

    private func runViewModel() async {
        let vm: ChapterDownloadsViewModel
        if let existing = viewModel {
            vm = existing
        } else {
            let created = ChapterDownloadsViewModel(
                comic: comic,
                chapters: chapters,
                groups: groups,
                downloadRepository: container.downloadRepository
            )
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
        await observer.value
    }

    private func enqueueSelected() async {
        guard let vm = viewModel else { return }
        do {
            _ = try await vm.enqueueSelected()
            dismiss()
        } catch {
            container.notifications.error("\(error)")
        }
    }
}
