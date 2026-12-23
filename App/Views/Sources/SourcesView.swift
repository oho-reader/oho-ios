import OhoCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - SourcesView

/// Manages installed JavaScript comic sources, install/replace via file importer, reorder,
/// and navigation to each source's dedicated settings page.
public struct SourcesView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: SourcesViewModel?
    @State private var sources: [InstalledSource] = []
    @State private var errorMessage: String?
    @State private var isLoading: Bool = true

    @State private var showFileImporter: Bool = false
    @State private var pendingInstallData: Data?
    @State private var pendingInstallManifest: SourceManifest?
    @State private var showReplaceConfirm: Bool = false
    @State private var pendingDeleteSource: InstalledSource?
    @State private var showDeleteConfirm: Bool = false

    private static let scriptTypes: [UTType] = [.data]

    public init() {}

    public var body: some View {
        List {
            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                }
            }

            if !sources.isEmpty {
                Section {
                    ForEach(sources, id: \.manifest.id) { source in
                        sourceRow(source)
                    }
                    .onMove(perform: moveSources)
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if sources.isEmpty && !isLoading {
                ContentUnavailableView(
                    "暂无漫画源",
                    systemImage: "puzzlepiece.extension",
                    description: Text("点击右上角 + 安装漫画源脚本")
                )
            }
        }
        .navigationTitle("漫画源")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showFileImporter = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("安装漫画源")

                IconEditButton()
            }
        }
        .refreshable {
            await reload()
        }
        .task {
            await initializeIfNeeded()
            await reload()
        }
        .documentPicker(
            isPresented: $showFileImporter,
            contentTypes: Self.scriptTypes,
            asCopy: true,
            allowsMultipleSelection: false,
            onPick: { urls in
                guard let url = urls.first else { return }
                Task { await handleScriptImport(.success(url)) }
            }
        )
        .alert("替换已有漫画源？", isPresented: $showReplaceConfirm) {
            Button("替换", role: .destructive) {
                if let data = pendingInstallData {
                    Task { await commitInstall(data: data, replaceExisting: true) }
                }
                pendingInstallData = nil
                pendingInstallManifest = nil
            }
            Button("取消", role: .cancel) {
                pendingInstallData = nil
                pendingInstallManifest = nil
            }
        } message: {
            if let manifest = pendingInstallManifest {
                Text("检测到已安装「\(manifest.name)」(\(manifest.id))，是否用版本 \(manifest.version) 覆盖？")
            }
        }
        .confirmationDialog(
            "确认删除漫画源「\(pendingDeleteSource?.manifest.name ?? "")」？",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let source = pendingDeleteSource {
                    Task { await removeSource(source.manifest.id) }
                }
                pendingDeleteSource = nil
            }
            Button("取消", role: .cancel) {
                pendingDeleteSource = nil
            }
        }
    }

    @ViewBuilder
    private func sourceRow(_ source: InstalledSource) -> some View {
        NavigationLink {
            SourceSettingsView(
                source: source,
                onSourceUpdated: {
                    Task { await reload() }
                },
                onSourceRemoved: { removedName in
                    Task {
                        await reload()
                        showStatus("已删除漫画源「\(removedName)」")
                    }
                }
            )
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(source.manifest.name)
                            .font(.body.weight(.medium))
                            .foregroundStyle(source.enabled ? .primary : .secondary)
                        Text("v\(source.manifest.version)")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(.tertiarySystemFill), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                    if let error = source.error, !error.isEmpty {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    }
                }

                Spacer(minLength: 8)

                if !source.enabled {
                    Text("已禁用")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                pendingDeleteSource = source
                showDeleteConfirm = true
            } label: {
                Label("删除", systemImage: "trash")
            }

            Button {
                Task { await setEnabled(sourceId: source.manifest.id, enabled: !source.enabled) }
            } label: {
                Label(
                    source.enabled ? "禁用" : "启用",
                    systemImage: source.enabled ? "pause.circle" : "play.circle"
                )
            }
            .tint(source.enabled ? .orange : .accentColor)
        }
    }

    private func initializeIfNeeded() async {
        guard viewModel == nil else { return }
        viewModel = SourcesViewModel(sourceRepository: container.sourceRepository)
    }

    private func reload() async {
        await initializeIfNeeded()
        guard let viewModel else { return }
        isLoading = true
        defer { isLoading = false }
        await viewModel.load()
        sources = await viewModel.sources
        errorMessage = await viewModel.error
    }

    private func setEnabled(sourceId: String, enabled: Bool) async {
        guard let viewModel else { return }
        do {
            try await viewModel.setEnabled(sourceId: sourceId, enabled: enabled)
            sources = await viewModel.sources
            errorMessage = nil
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func moveSources(from source: IndexSet, to destination: Int) {
        sources.move(fromOffsets: source, toOffset: destination)
        let ids = sources.map(\.manifest.id)
        Task {
            guard let viewModel else { return }
            try? await viewModel.reorder(ids: ids)
            sources = await viewModel.sources
        }
    }

    private func removeSource(_ sourceId: String) async {
        guard let viewModel else { return }
        do {
            try await viewModel.remove(sourceId: sourceId)
            sources = await viewModel.sources
            showStatus("已删除漫画源")
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func handleScriptImport(_ result: Result<URL, Error>) async {
        await initializeIfNeeded()
        switch result {
        case .failure(let error):
            errorMessage = "\(error)"
        case .success(let url):
            do {
                let data = try DocumentPickerIO.readSecurityScopedData(from: url)
                guard let script = String(data: data, encoding: .utf8) else {
                    errorMessage = "无法将脚本解码为 UTF-8"
                    return
                }
                let manifest = try SourceManifest.parse(script)
                if sources.contains(where: { $0.manifest.id == manifest.id }) {
                    pendingInstallData = data
                    pendingInstallManifest = manifest
                    showReplaceConfirm = true
                } else {
                    await commitInstall(data: data, replaceExisting: false)
                }
            } catch {
                errorMessage = "\(error)"
            }
        }
    }

    private func commitInstall(data: Data, replaceExisting: Bool) async {
        guard let viewModel else { return }
        do {
            let manifest = try await viewModel.install(scriptData: data, replaceExisting: replaceExisting)
            sources = await viewModel.sources
            await container.displayMetadata.refresh()
            showStatus("已安装「\(manifest.name)」v\(manifest.version)", kind: .success)
            errorMessage = nil
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func showStatus(_ message: String, kind: AppNotification.Kind = .info) {
        container.notifications.notify(message, kind: kind)
    }
}
