import OhoCore
import SwiftUI

// MARK: - Read Later View

/// Read-later queue list with source badge and multi-select remove/refresh actions.
struct ReadLaterView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: ReadLaterViewModel?
    @State private var state = ReadLaterViewModel.State()
    @State private var sourceNames: [String: String] = [:]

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
                            title: "刷新",
                            systemImage: "arrow.clockwise",
                            isDisabled: state.selection.isEmpty
                        ) {
                            Task { await viewModel?.refreshSelected() }
                        },
                        MultiSelectAction(
                            title: "移除",
                            systemImage: "trash",
                            role: .destructive,
                            isDisabled: state.selection.isEmpty
                        ) {
                            Task { try? await viewModel?.removeSelected() }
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
                        sourceBadge: sourceNames[entry.identity.source] ?? entry.identity.source,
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
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                Task { try? await viewModel?.remove(identities: [entry.identity]) }
                            } label: {
                                Label("移除", systemImage: "trash")
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("稍后再看")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    let next = !state.selection.isActive
                    Task { await viewModel?.setSelecting(next) }
                } label: {
                    Image(systemName: state.selection.isActive ? "checkmark" : "checklist")
                }
                .accessibilityLabel(state.selection.isActive ? "完成" : "多选")
            }
        }
        .refreshable { await reload() }
        .task { await runViewModel() }
        .onChange(of: state.error) { _, error in
            if let error { container.notifications.error(error) }
        }
    }

    private func runViewModel() async {
        let vm: ReadLaterViewModel
        if let existing = viewModel {
            vm = existing
        } else {
            let created = ReadLaterViewModel(
                readLaterRepository: container.readLaterRepository,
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
