import OhoCore
import SwiftUI

/// Manages remote source repositories, previews & validates repository URLs before adding,
/// and supports browsing, installing, and updating comic sources.
public struct SourceRepositoriesView: View {
    @EnvironmentObject private var container: OhoAppContainer

    public var onSourcesChanged: (() -> Void)?

    @State private var repositories: [SourceRepositoryConfig] = []
    @State private var indexes: [String: RemoteSourceIndex] = [:]
    @State private var repoErrors: [String: String] = [:]
    @State private var installedSources: [InstalledSource] = []
    @State private var isBusy: Bool = false
    @State private var errorMessage: String?

    @State private var showAddSheet: Bool = false
    @State private var newRepoURL: String = ""
    @State private var pendingPreview: RemoteSourceIndex?
    @State private var showPreviewConfirm: Bool = false

    @State private var pendingRemoveRepo: SourceRepositoryConfig?
    @State private var showRemoveConfirm: Bool = false

    @State private var pendingInstallEntry: RemoteSourceEntry?
    @State private var pendingInstallRepoName: String = ""
    @State private var pendingInstallReplace: Bool = false
    @State private var showInstallConfirm: Bool = false

    public init(onSourcesChanged: (() -> Void)? = nil) {
        self.onSourcesChanged = onSourcesChanged
    }

    public var body: some View {
        List {
            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            if repositories.isEmpty && !isBusy {
                ContentUnavailableView(
                    "暂无漫画源仓库",
                    systemImage: "icloud.and.arrow.down",
                    description: Text("点击右上角 + 输入完整的 index.json 仓库地址")
                )
            } else {
                ForEach(repositories) { repo in
                    Section {
                        if let error = repoErrors[repo.url] {
                            Text("加载失败：\(error)")
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                        if let index = indexes[repo.url] {
                            ForEach(index.sources) { entry in
                                sourceRow(entry: entry, repoName: repo.name)
                            }
                        } else if repoErrors[repo.url] == nil {
                            Text("点击刷新加载漫画源列表")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } header: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(repo.name)
                                    .font(.headline)
                                    .textCase(nil)
                                Text(repo.url)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .textCase(nil)
                            }
                            Spacer()
                            Button {
                                Task { await refreshRepository(url: repo.url) }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .disabled(isBusy)
                            Button(role: .destructive) {
                                pendingRemoveRepo = repo
                                showRemoveConfirm = true
                            } label: {
                                Image(systemName: "trash")
                            }
                            .disabled(isBusy)
                        }
                    }
                }
            }
        }
        .navigationTitle("漫画源仓库")
        .logError(errorMessage, tag: "source", to: container.appLog)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !repositories.isEmpty {
                    Button {
                        Task { await refreshAll() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isBusy)
                    .accessibilityLabel("刷新全部")
                }
                Button {
                    newRepoURL = ""
                    showAddSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .disabled(isBusy)
                .accessibilityLabel("添加仓库")
            }
        }
        .task {
            await loadState(refreshIfEmpty: true)
        }
        .alert("添加漫画源仓库", isPresented: $showAddSheet) {
            TextField("https://.../index.json", text: $newRepoURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("验证") {
                let url = newRepoURL.trimmingCharacters(in: .whitespacesAndNewlines)
                Task { await previewAndConfirm(url: url) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("请输入完整的仓库 index.json 地址")
        }
        .alert("确认添加仓库？", isPresented: $showPreviewConfirm) {
            Button("添加") {
                if let preview = pendingPreview {
                    Task { await commitAddRepository(preview) }
                }
                pendingPreview = nil
            }
            Button("取消", role: .cancel) {
                pendingPreview = nil
            }
        } message: {
            if let preview = pendingPreview {
                Text("\(preview.name)\n共 \(preview.sources.count) 个漫画源")
            }
        }
        .confirmationDialog(
            "移除漫画源仓库「\(pendingRemoveRepo?.name ?? "")」？",
            isPresented: $showRemoveConfirm,
            titleVisibility: .visible
        ) {
            Button("移除", role: .destructive) {
                if let repo = pendingRemoveRepo {
                    Task { await removeRepository(url: repo.url) }
                }
                pendingRemoveRepo = nil
            }
            Button("取消", role: .cancel) {
                pendingRemoveRepo = nil
            }
        }
        .alert(
            pendingInstallReplace ? "替换漫画源？" : "安装漫画源？",
            isPresented: $showInstallConfirm
        ) {
            Button(pendingInstallReplace ? "替换" : "安装") {
                if let entry = pendingInstallEntry {
                    let replace = pendingInstallReplace
                    Task { await commitInstall(entry: entry, replace: replace, isSameOriginUpdate: false) }
                }
                pendingInstallEntry = nil
            }
            Button("取消", role: .cancel) {
                pendingInstallEntry = nil
            }
        } message: {
            if let entry = pendingInstallEntry {
                let desc = entry.description.map { "\n\($0)" } ?? ""
                Text("\(entry.name) · \(entry.version)\(desc)\n来源：\(pendingInstallRepoName)")
            }
        }
    }

    @ViewBuilder
    private func sourceRow(entry: RemoteSourceEntry, repoName: String) -> some View {
        let status = computeStatus(of: entry)
        let incompatible = status == .incompatible
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.name)
                    .font(.body)
                    .foregroundStyle(incompatible ? .secondary : .primary)
                HStack(spacing: 6) {
                    Text("v\(entry.version)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let description = entry.description {
                        Text(description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            Spacer()
            switch status {
            case .incompatible:
                Text("需更新 App")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .updatable:
                Button("更新") {
                    Task { await handleInstallTap(entry: entry, repoName: repoName) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isBusy)
            case .installed:
                Button("已安装") {
                    Task { await handleInstallTap(entry: entry, repoName: repoName) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBusy)
            case .notInstalled:
                Button("安装") {
                    Task { await handleInstallTap(entry: entry, repoName: repoName) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isBusy)
            }
        }
    }

    private func computeStatus(of entry: RemoteSourceEntry) -> RemoteSourceStatus {
        guard entry.isCompatible else { return .incompatible }
        guard let installed = installedSources.first(where: { $0.manifest.id == entry.id }) else {
            return .notInstalled
        }
        if RemoteSourceValidation.isNewerVersion(entry.version, than: installed.manifest.version) {
            return .updatable
        }
        return .installed
    }

    private func isSameOriginUpdate(_ entry: RemoteSourceEntry) -> Bool {
        guard entry.isCompatible,
            let installed = installedSources.first(where: { $0.manifest.id == entry.id })
        else {
            return false
        }
        return installed.repositoryUrl == entry.repositoryUrl
            && RemoteSourceValidation.isNewerVersion(entry.version, than: installed.manifest.version)
    }

    private func loadState(refreshIfEmpty: Bool) async {
        isBusy = true
        defer { isBusy = false }
        do {
            repositories = try await container.remoteSourceRepository.listRepositories()
            installedSources = try await container.sourceRepository.listInstalled()
            indexes = await container.remoteSourceRepository.cachedIndexes()
            repoErrors = await container.remoteSourceRepository.cachedErrors()
            if refreshIfEmpty && !repositories.isEmpty && indexes.isEmpty {
                await container.remoteSourceRepository.refreshAll()
                repositories = try await container.remoteSourceRepository.listRepositories()
                indexes = await container.remoteSourceRepository.cachedIndexes()
                repoErrors = await container.remoteSourceRepository.cachedErrors()
            }
            errorMessage = nil
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func refreshAll() async {
        isBusy = true
        defer { isBusy = false }
        await container.remoteSourceRepository.refreshAll()
        repositories = (try? await container.remoteSourceRepository.listRepositories()) ?? repositories
        indexes = await container.remoteSourceRepository.cachedIndexes()
        repoErrors = await container.remoteSourceRepository.cachedErrors()
    }

    private func refreshRepository(url: String) async {
        isBusy = true
        defer { isBusy = false }
        await container.remoteSourceRepository.refresh(url: url)
        repositories = (try? await container.remoteSourceRepository.listRepositories()) ?? repositories
        indexes = await container.remoteSourceRepository.cachedIndexes()
        repoErrors = await container.remoteSourceRepository.cachedErrors()
    }

    private func previewAndConfirm(url: String) async {
        guard !url.isEmpty else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let preview = try await container.remoteSourceRepository.previewRepository(urlString: url)
            pendingPreview = preview
            showPreviewConfirm = true
            errorMessage = nil
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func commitAddRepository(_ preview: RemoteSourceIndex) async {
        isBusy = true
        defer { isBusy = false }
        do {
            try await container.remoteSourceRepository.addRepository(preview)
            repositories = try await container.remoteSourceRepository.listRepositories()
            indexes = await container.remoteSourceRepository.cachedIndexes()
            repoErrors = await container.remoteSourceRepository.cachedErrors()
            container.notifications.notify("已添加仓库「\(preview.name)」", kind: .success)
            errorMessage = nil
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func removeRepository(url: String) async {
        isBusy = true
        defer { isBusy = false }
        do {
            try await container.remoteSourceRepository.removeRepository(url: url)
            repositories = try await container.remoteSourceRepository.listRepositories()
            indexes = await container.remoteSourceRepository.cachedIndexes()
            repoErrors = await container.remoteSourceRepository.cachedErrors()
            errorMessage = nil
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func handleInstallTap(entry: RemoteSourceEntry, repoName: String) async {
        let status = computeStatus(of: entry)
        guard status != .incompatible else { return }
        if isSameOriginUpdate(entry) {
            await commitInstall(entry: entry, replace: true, isSameOriginUpdate: true)
        } else {
            pendingInstallEntry = entry
            pendingInstallRepoName = repoName
            pendingInstallReplace = (status != .notInstalled)
            showInstallConfirm = true
        }
    }

    private func commitInstall(entry: RemoteSourceEntry, replace: Bool, isSameOriginUpdate: Bool) async {
        isBusy = true
        defer { isBusy = false }
        do {
            _ = try await container.remoteSourceRepository.install(entry: entry, replaceExisting: replace)
            installedSources = try await container.sourceRepository.listInstalled()
            onSourcesChanged?()
            container.notifications.notify(
                isSameOriginUpdate ? "已更新「\(entry.name)」至 v\(entry.version)" : "已安装「\(entry.name)」v\(entry.version)",
                kind: .success
            )
            errorMessage = nil
        } catch {
            errorMessage = "\(error)"
        }
    }
}
