import OhoCore
import SwiftUI

// MARK: - History View

/// Reading history list showing `"第 N 章 - 第 M 页"` footer, source badge, and multi-select actions.
struct HistoryView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: HistoryViewModel?
    @State private var state = HistoryViewModel.State()
    @State private var sourceNames: [String: String] = [:]
    @State private var showClearConfirm = false

    var body: some View {
        VStack(spacing: 0) {
            if state.selection.isActive {
                MultiSelectToolbar(
                    selectedCount: state.selection.count,
                    onSelectAll: { Task { await viewModel?.selectAll() } },
                    onClear: { Task { await viewModel?.clearSelectedItems() } },
                    onInvert: { Task { await viewModel?.invertSelection() } },
                    actions: [
                        MultiSelectAction(
                            title: "收藏",
                            systemImage: "bookmark",
                            isDisabled: state.selection.isEmpty
                        ) {
                            Task { try? await viewModel?.favoriteSelected() }
                        },
                        MultiSelectAction(
                            title: "刷新",
                            systemImage: "arrow.clockwise",
                            isDisabled: state.selection.isEmpty
                        ) {
                            Task { await viewModel?.refreshSelected() }
                        },
                        MultiSelectAction(
                            title: "删除",
                            systemImage: "trash",
                            role: .destructive,
                            isDisabled: state.selection.isEmpty
                        ) {
                            showClearConfirm = true
                        },
                    ],
                    onDone: { Task { await viewModel?.clearSelection() } }
                )
                Divider()
            }

            if !state.hasLoaded && state.entries.isEmpty {
                ProgressView("加载中...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(state.entries, id: \.identity.key) { entry in
                    let key = entry.identity.key
                    let row = ComicRowView(
                        comic: entry.summary,
                        scene: .library,
                        footer: "第 \(entry.chapterNumber) 章 - 第 \(entry.pageIndex + 1) 页",
                        sourceBadge: sourceNames[entry.source] ?? entry.source,
                        progressBadge: entry.progressLabel,
                        isSelecting: state.selection.isActive,
                        isSelected: state.selection.contains(key)
                    )

                    if state.selection.isActive {
                        Button {
                            Task { await viewModel?.toggleSelection(key) }
                        } label: {
                            row
                        }
                        .buttonStyle(.plain)
                    } else {
                        ChevronlessNavigationRow(value: OhoRoute.comicDetail(entry.summary)) {
                            row
                        }
                        .contextMenu {
                            NavigationLink(
                                value: OhoRoute.reader(
                                    ReaderRoutePayload(
                                        comic: entry.summary,
                                        initialChapterId: entry.chapterId,
                                        initialPageIndex: entry.pageIndex
                                    )
                                )
                            ) {
                                Label("继续阅读", systemImage: "book.pages")
                            }
                            Button(role: .destructive) {
                                Task { try? await viewModel?.delete(identities: [entry.identity]) }
                            } label: {
                                DestructiveLabel("删除", systemImage: "trash")
                            }
                            .tint(.red)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                Task { try? await viewModel?.delete(identities: [entry.identity]) }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("历史")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    let next = !state.selection.isActive
                    Task { await viewModel?.setSelecting(next) }
                } label: {
                    Image(systemName: state.selection.isActive ? "checkmark" : "checklist")
                }
                .accessibilityLabel(state.selection.isActive ? "完成" : "多选")
            }
        }
        .confirmationDialog(
            "确定删除所选的 \(state.selection.count) 条阅读历史？",
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                Task { try? await viewModel?.deleteSelected() }
            }
            Button("取消", role: .cancel) {}
        }
        .refreshable { await reload() }
        .task { await runViewModel() }
        .onAppear {
            if viewModel != nil {
                Task { await reload() }
            }
        }
        .onChange(of: state.error) { _, error in
            if let error { container.notifications.error(error) }
        }
    }

    private func runViewModel() async {
        let vm: HistoryViewModel
        if let existing = viewModel {
            vm = existing
        } else {
            let created = HistoryViewModel(
                historyRepository: container.historyRepository,
                favoritesRepository: container.favoritesRepository,
                comicRepository: container.comicRepository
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
        await reload()
        await observer.value
    }

    private func reload() async {
        if let installed = try? await container.sourceRepository.listInstalled() {
            sourceNames = Dictionary(uniqueKeysWithValues: installed.map { ($0.manifest.id, $0.manifest.name) })
        }
        await viewModel?.load()
    }
}
