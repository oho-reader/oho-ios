import OhoCore
import SwiftUI

// MARK: - Following View

/// Followed comics grouped into "有更新" and "其他追更" with manual/auto update checks.
struct FollowingView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: FollowingViewModel?
    @State private var state = FollowingViewModel.State()
    @State private var sourceNames: [String: String] = [:]
    @State private var showAutoCheckSheet = false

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
                            title: "取消追更",
                            systemImage: "bell.slash",
                            role: .destructive,
                            isDisabled: state.selection.isEmpty
                        ) {
                            Task { try? await viewModel?.removeSelected() }
                        }
                    ],
                    onDone: { Task { await viewModel?.clearSelection() } }
                )
                Divider()
            }

            if !state.hasLoaded && state.updatedEntries.isEmpty && state.otherEntries.isEmpty {
                ProgressView("加载中...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if !state.updatedEntries.isEmpty {
                        Section("有更新") {
                            ForEach(state.updatedEntries, id: \.comic.identity.key) { entry in
                                followingRow(entry)
                            }
                        }
                    }

                    if !state.otherEntries.isEmpty {
                        Section("其他追更") {
                            ForEach(state.otherEntries, id: \.comic.identity.key) { entry in
                                followingRow(entry)
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("追更")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Task { await viewModel?.checkAll() }
                } label: {
                    if state.isChecking {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(state.isChecking || state.entries.isEmpty)
                .accessibilityLabel("检查全部更新")

                Button {
                    let next = !state.selection.isActive
                    Task { await viewModel?.setSelecting(next) }
                } label: {
                    Image(systemName: state.selection.isActive ? "checkmark" : "checklist")
                }
                .accessibilityLabel(state.selection.isActive ? "完成" : "多选")

                Button {
                    showAutoCheckSheet = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .accessibilityLabel("追更设置")
            }
        }
        .refreshable {
            await reload()
        }
        .task {
            await runViewModel()
        }
        .onChange(of: state.error) { _, error in
            if let error { container.notifications.error(error) }
        }
        .sheet(isPresented: $showAutoCheckSheet) {
            NavigationStack {
                Form {
                    Section {
                        Toggle(
                            "自动检查更新",
                            isOn: Binding(
                                get: { state.autoCheck },
                                set: { value in
                                    Task { try? await viewModel?.setAutoCheck(value) }
                                }
                            ))
                    } footer: {
                        Text("开启后，应用在前台时每日自动检查一次追更列表中的新章节。")
                    }
                }
                .navigationTitle("追更设置")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { showAutoCheckSheet = false }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func followingRow(_ entry: FollowingEntry) -> some View {
        let key = entry.comic.identity.key
        let footerText =
            entry.hasUpdates
            ? "未读 \(entry.unread.count) 章"
            : "已读至最新"
        let row = ComicRowView(
            comic: entry.comic,
            scene: .library,
            footer: footerText,
            sourceBadge: sourceNames[entry.comic.sourceId] ?? entry.comic.sourceId,
            progressBadge: entry.hasUpdates ? "\(entry.unread.count) 新" : nil,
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
            ChevronlessNavigationRow(value: OhoRoute.comicDetail(entry.comic)) {
                row
            }
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) {
                    Task { try? await viewModel?.remove(identities: [entry.comic.identity]) }
                } label: {
                    Label("取消追更", systemImage: "bell.slash")
                }
            }
            .contextMenu {
                Button {
                    Task { await viewModel?.check(identity: entry.comic.identity) }
                } label: {
                    Label("检查更新", systemImage: "arrow.clockwise")
                }
                Button {
                    Task { await viewModel?.toggleSelection(key) }
                } label: {
                    Label("多选", systemImage: "checkmark.circle")
                }
            }
        }
    }

    private func runViewModel() async {
        let vm: FollowingViewModel
        if let existing = viewModel {
            vm = existing
        } else {
            let created = FollowingViewModel(
                followingRepository: container.followingRepository,
                followingPreferences: container.followingPreferences,
                checkCoordinator: container.followingCheckCoordinator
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
