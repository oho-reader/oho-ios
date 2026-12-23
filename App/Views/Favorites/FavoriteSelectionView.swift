import OhoCore
import SwiftUI

// MARK: - Favorite Selection View

/// Sheet for adding/removing a comic across Local favorite folders and (when supported) Network folders.
struct FavoriteSelectionView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: OhoAppContainer

    let comic: ComicSummary
    var onSaved: () -> Void = {}

    @State private var viewModel: FavoriteSelectionViewModel?
    @State private var state = FavoriteSelectionViewModel.State()
    @State private var showCreateLocalAlert = false
    @State private var showCreateNetworkAlert = false
    @State private var newFolderName = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if state.supportsNetworkFolders {
                    Picker(
                        "收藏位置",
                        selection: Binding(
                            get: { state.segment },
                            set: { newValue in
                                Task { await viewModel?.setSegment(newValue) }
                            }
                        )
                    ) {
                        Text("本地").tag(FavoriteSelectionViewModel.Segment.local)
                        Text("网络").tag(FavoriteSelectionViewModel.Segment.network)
                    }
                    .pickerStyle(.segmented)
                    .padding()
                }

                List {
                    if state.segment == .local {
                        localSection
                    } else {
                        networkSection
                    }

                    if let errorMessage = state.error {
                        Section {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }
                }
            }
            .navigationTitle("收藏到")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task { await save() }
                    }
                    .disabled(state.isSaving)
                }
            }
            .task {
                await runViewModel()
            }
            .alert("新建本地文件夹", isPresented: $showCreateLocalAlert) {
                TextField("文件夹名称", text: $newFolderName)
                Button("取消", role: .cancel) {}
                Button("创建") {
                    let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                    newFolderName = ""
                    guard !name.isEmpty else { return }
                    Task { _ = try? await viewModel?.createLocalList(name: name) }
                }
            }
            .alert("新建网络文件夹", isPresented: $showCreateNetworkAlert) {
                TextField("文件夹名称", text: $newFolderName)
                Button("取消", role: .cancel) {}
                Button("创建") {
                    let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                    newFolderName = ""
                    guard !name.isEmpty else { return }
                    Task { _ = try? await viewModel?.createNetworkFolder(name: name) }
                }
            }
        }
    }

    @ViewBuilder
    private var localSection: some View {
        Section {
            ForEach(state.localLists) { list in
                Button {
                    Task { await viewModel?.toggleLocalList(list.id) }
                } label: {
                    HStack {
                        Text(list.name)
                            .foregroundStyle(.primary)
                        Spacer()
                        if state.selectedLocalListIds.contains(list.id) {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.tint)
                        }
                    }
                }
            }

            Button {
                newFolderName = ""
                showCreateLocalAlert = true
            } label: {
                Label("新建文件夹", systemImage: "plus")
            }
        }
    }

    @ViewBuilder
    private var networkSection: some View {
        Section {
            ForEach(state.networkFolders) { folder in
                Button {
                    Task { await viewModel?.toggleNetworkFolder(folder.id) }
                } label: {
                    HStack {
                        Text(folder.name)
                            .foregroundStyle(.primary)
                        Spacer()
                        if state.selectedNetworkFolderIds.contains(folder.id) {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.tint)
                        }
                    }
                }
            }

            Button {
                newFolderName = ""
                showCreateNetworkAlert = true
            } label: {
                Label("新建网络文件夹", systemImage: "plus")
            }
        }
    }

    private func runViewModel() async {
        let vm: FavoriteSelectionViewModel
        if let existing = viewModel {
            vm = existing
        } else {
            let created = FavoriteSelectionViewModel(
                comic: comic,
                favoritesRepository: container.favoritesRepository,
                sourceFavoritesRepository: container.sourceFavoritesRepository,
                sourceRepository: container.sourceRepository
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

    private func save() async {
        guard let vm = viewModel else { return }
        do {
            try await vm.save()
            onSaved()
            dismiss()
        } catch {
            // Error is surfaced through `state.error`.
        }
    }
}
