import OhoCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - SourcesView

/// Manages installed JavaScript comic sources, install/replace via file importer, reorder,
/// and navigation to each source's dedicated settings page.
public struct SourcesView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: SourcesViewModel?
    @State private var sources: [InstalledSource] = []
    @State private var availableUpdates: [String: RemoteSourceEntry] = [:]
    @State private var hasRepositories: Bool = false
    @State private var errorMessage: String?
    @State private var isLoading: Bool = true
    @State private var isUpdating: Bool = false

    @State private var showFileImporter: Bool = false
    @State private var showRepositories: Bool = false
    @State private var pendingInstallData: Data?
    @State private var pendingInstallManifest: SourceManifest?
    @State private var showReplaceConfirm: Bool = false
    @State private var pendingDeleteSource: InstalledSource?
    @State private var showDeleteConfirm: Bool = false
    @State private var selectedSource: InstalledSource?

    private static let scriptTypes: [UTType] = [.data]

    public init() {}

    public var body: some View {
        SourcesCollectionListView(
            sources: sources,
            errorMessage: errorMessage,
            onSelect: { source in
                selectedSource = source
            },
            onToggleEnabled: { source in
                Task { await setEnabled(sourceId: source.manifest.id, enabled: !source.enabled) }
            },
            onRequestDelete: { source in
                pendingDeleteSource = source
                showDeleteConfirm = true
            },
            onReorder: { ids in
                applyReorderedIds(ids)
            },
            onRefresh: {
                await reload()
            }
        )
        .ignoresSafeArea()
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
        .logError(errorMessage, tag: "source", to: container.appLog)
        .navigationDestination(isPresented: $showRepositories) {
            SourceRepositoriesView(onSourcesChanged: {
                Task {
                    await reload()
                    await container.displayMetadata.refresh()
                }
            })
        }
        .navigationDestination(item: $selectedSource) { source in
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
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !availableUpdates.isEmpty {
                    Button {
                        Task { await updateAllSources() }
                    } label: {
                        Text("全部更新(\(availableUpdates.count))")
                    }
                    .disabled(isUpdating)
                } else if hasRepositories {
                    Button {
                        Task { await checkForUpdates() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isUpdating)
                    .accessibilityLabel("检查更新")
                }
                Button {
                    showRepositories = true
                } label: {
                    Image(systemName: "icloud.and.arrow.down")
                }
                .accessibilityLabel("漫画源仓库")
                Button {
                    showFileImporter = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("导入本地漫画源")
            }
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

    private func initializeIfNeeded() async {
        guard viewModel == nil else { return }
        viewModel = SourcesViewModel(
            sourceRepository: container.sourceRepository,
            remoteSourceRepository: container.remoteSourceRepository
        )
    }

    private func reload() async {
        await initializeIfNeeded()
        guard let viewModel else { return }
        isLoading = true
        defer { isLoading = false }
        await viewModel.load()
        sources = await viewModel.sources
        availableUpdates = await viewModel.availableUpdates
        hasRepositories = await viewModel.hasRepositories
        errorMessage = await viewModel.error
    }

    private func checkForUpdates() async {
        await initializeIfNeeded()
        guard let viewModel else { return }
        isUpdating = true
        defer { isUpdating = false }
        await viewModel.checkForUpdates()
        availableUpdates = await viewModel.availableUpdates
        if availableUpdates.isEmpty {
            showStatus("所有已关联漫画源均为最新版本")
        } else {
            showStatus("发现 \(availableUpdates.count) 个漫画源可更新", kind: .info)
        }
    }

    private func updateAllSources() async {
        guard let viewModel else { return }
        isUpdating = true
        defer { isUpdating = false }
        do {
            let count = try await viewModel.updateAll()
            sources = await viewModel.sources
            availableUpdates = await viewModel.availableUpdates
            await container.displayMetadata.refresh()
            showStatus("已更新 \(count) 个漫画源", kind: .success)
            errorMessage = nil
        } catch {
            errorMessage = "\(error)"
        }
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

    private func applyReorderedIds(_ ids: [String]) {
        let byId = Dictionary(uniqueKeysWithValues: sources.map { ($0.manifest.id, $0) })
        let reordered = ids.compactMap { byId[$0] }
        if reordered.count == sources.count {
            sources = reordered
        }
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

// MARK: - Interactive-Reorder Collection List

/// `UICollectionView` inset-grouped list that uses `beginInteractiveMovementForItem` on long-press
/// instead of `UIDragInteraction`, avoiding the double haptic on the first swap while keeping
/// native inset-grouped styling, disclosure indicators, swipe actions, and pull-to-refresh.
private struct SourcesCollectionListView: UIViewControllerRepresentable {
    let sources: [InstalledSource]
    let errorMessage: String?
    let onSelect: (InstalledSource) -> Void
    let onToggleEnabled: (InstalledSource) -> Void
    let onRequestDelete: (InstalledSource) -> Void
    let onReorder: ([String]) -> Void
    let onRefresh: () async -> Void

    func makeUIViewController(context: Context) -> SourcesCollectionViewController {
        let controller = SourcesCollectionViewController()
        controller.apply(
            sources: sources,
            errorMessage: errorMessage,
            onSelect: onSelect,
            onToggleEnabled: onToggleEnabled,
            onRequestDelete: onRequestDelete,
            onReorder: onReorder,
            onRefresh: onRefresh,
            animated: false
        )
        return controller
    }

    func updateUIViewController(_ uiViewController: SourcesCollectionViewController, context: Context) {
        uiViewController.apply(
            sources: sources,
            errorMessage: errorMessage,
            onSelect: onSelect,
            onToggleEnabled: onToggleEnabled,
            onRequestDelete: onRequestDelete,
            onReorder: onReorder,
            onRefresh: onRefresh,
            animated: true
        )
    }
}

@MainActor
private final class SourcesCollectionViewController: UIViewController, UICollectionViewDelegate {
    private enum Section: Hashable {
        case error
        case sources
    }

    private enum Item: Hashable {
        case error
        case source(String)
    }

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!

    private var sourcesById: [String: InstalledSource] = [:]
    private var currentOrder: [String] = []
    private var currentErrorMessage: String?

    private var onSelect: ((InstalledSource) -> Void)?
    private var onToggleEnabled: ((InstalledSource) -> Void)?
    private var onRequestDelete: ((InstalledSource) -> Void)?
    private var onReorder: (([String]) -> Void)?
    private var onRefresh: (() async -> Void)?

    private var hasAppliedInitialSnapshot = false
    private var isInteractiveMoving = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground

        var listConfig = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
        listConfig.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
            guard let self,
                case .source(let sourceId) = self.dataSource.itemIdentifier(for: indexPath),
                let source = self.sourcesById[sourceId]
            else {
                return nil
            }

            let deleteAction = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, done in
                self?.onRequestDelete?(source)
                done(true)
            }
            deleteAction.image = UIImage(systemName: "trash")

            let toggleTitle = source.enabled ? "禁用" : "启用"
            let toggleAction = UIContextualAction(style: .normal, title: toggleTitle) { [weak self] _, _, done in
                self?.onToggleEnabled?(source)
                done(true)
            }
            toggleAction.image = UIImage(systemName: source.enabled ? "pause.circle" : "play.circle")
            toggleAction.backgroundColor = source.enabled ? .systemOrange : .tintColor

            let config = UISwipeActionsConfiguration(actions: [deleteAction, toggleAction])
            config.performsFirstActionWithFullSwipe = false
            return config
        }

        let layout = UICollectionViewCompositionalLayout.list(using: listConfig)
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .systemGroupedBackground
        collectionView.delegate = self
        collectionView.dragInteractionEnabled = false
        collectionView.contentInsetAdjustmentBehavior = .automatic

        let refreshControl = UIRefreshControl()
        refreshControl.addAction(
            UIAction { [weak self, weak refreshControl] _ in
                Task { @MainActor [weak self, weak refreshControl] in
                    await self?.onRefresh?()
                    refreshControl?.endRefreshing()
                }
            },
            for: .valueChanged
        )
        collectionView.refreshControl = refreshControl

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.35
        collectionView.addGestureRecognizer(longPress)

        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        let errorRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, String> {
            cell, _, message in
            cell.contentConfiguration = UIHostingConfiguration {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            cell.accessories = []
        }

        let sourceRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, InstalledSource> {
            cell, _, source in
            cell.contentConfiguration = UIHostingConfiguration {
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
            cell.accessories = [.disclosureIndicator()]
        }

        dataSource = UICollectionViewDiffableDataSource<Section, Item>(
            collectionView: collectionView
        ) { [weak self] collectionView, indexPath, item in
            guard let self else { return UICollectionViewCell() }
            switch item {
            case .error:
                return collectionView.dequeueConfiguredReusableCell(
                    using: errorRegistration,
                    for: indexPath,
                    item: self.currentErrorMessage ?? ""
                )
            case .source(let id):
                guard let source = self.sourcesById[id] else {
                    return UICollectionViewCell()
                }
                return collectionView.dequeueConfiguredReusableCell(
                    using: sourceRegistration,
                    for: indexPath,
                    item: source
                )
            }
        }

        dataSource.reorderingHandlers.canReorderItem = { [weak self] item in
            guard let self else { return false }
            if case .source = item {
                return self.currentOrder.count > 1
            }
            return false
        }

        dataSource.reorderingHandlers.didReorder = { [weak self] transaction in
            guard let self else { return }
            let newIds = transaction.finalSnapshot.itemIdentifiers(inSection: .sources).compactMap { item -> String? in
                if case .source(let id) = item { return id }
                return nil
            }
            guard !newIds.isEmpty, newIds != self.currentOrder else { return }
            self.currentOrder = newIds
            self.onReorder?(newIds)
        }

        if !currentOrder.isEmpty || currentErrorMessage != nil {
            applyCurrentSnapshot(animated: false)
        }
    }

    func apply(
        sources: [InstalledSource],
        errorMessage: String?,
        onSelect: @escaping (InstalledSource) -> Void,
        onToggleEnabled: @escaping (InstalledSource) -> Void,
        onRequestDelete: @escaping (InstalledSource) -> Void,
        onReorder: @escaping ([String]) -> Void,
        onRefresh: @escaping () async -> Void,
        animated: Bool
    ) {
        self.onSelect = onSelect
        self.onToggleEnabled = onToggleEnabled
        self.onRequestDelete = onRequestDelete
        self.onReorder = onReorder
        self.onRefresh = onRefresh

        let previousSources = sourcesById
        let previousError = currentErrorMessage
        let newSourcesById = Dictionary(
            sources.map { ($0.manifest.id, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let newOrder = sources.map(\.manifest.id)

        sourcesById = newSourcesById
        currentOrder = newOrder
        currentErrorMessage = errorMessage

        guard isViewLoaded, dataSource != nil else { return }

        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        if errorMessage != nil {
            snapshot.appendSections([.error])
            snapshot.appendItems([.error], toSection: .error)
        }
        if !newOrder.isEmpty {
            snapshot.appendSections([.sources])
            snapshot.appendItems(newOrder.map { .source($0) }, toSection: .sources)
        }

        var itemsToReconfigure: [Item] = []
        if errorMessage != nil, previousError != nil, previousError != errorMessage {
            itemsToReconfigure.append(.error)
        }
        for source in sources {
            let id = source.manifest.id
            if let old = previousSources[id], old != source {
                itemsToReconfigure.append(.source(id))
            }
        }
        if !itemsToReconfigure.isEmpty {
            snapshot.reconfigureItems(itemsToReconfigure)
        }

        let shouldAnimate = animated && hasAppliedInitialSnapshot
        hasAppliedInitialSnapshot = true
        dataSource.apply(snapshot, animatingDifferences: shouldAnimate)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if !hasAppliedInitialSnapshot, dataSource != nil {
            applyCurrentSnapshot(animated: false)
        }
    }

    private func applyCurrentSnapshot(animated: Bool) {
        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        if currentErrorMessage != nil {
            snapshot.appendSections([.error])
            snapshot.appendItems([.error], toSection: .error)
        }
        if !currentOrder.isEmpty {
            snapshot.appendSections([.sources])
            snapshot.appendItems(currentOrder.map { .source($0) }, toSection: .sources)
        }
        hasAppliedInitialSnapshot = true
        dataSource.apply(snapshot, animatingDifferences: animated)
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        let location = gesture.location(in: collectionView)
        switch gesture.state {
        case .began:
            guard currentOrder.count > 1,
                let indexPath = collectionView.indexPathForItem(at: location),
                case .source = dataSource.itemIdentifier(for: indexPath)
            else {
                return
            }
            isInteractiveMoving = collectionView.beginInteractiveMovementForItem(at: indexPath)
        case .changed:
            guard isInteractiveMoving else { return }
            collectionView.updateInteractiveMovementTargetPosition(
                CGPoint(x: collectionView.bounds.midX, y: location.y)
            )
        case .ended:
            guard isInteractiveMoving else { return }
            isInteractiveMoving = false
            collectionView.endInteractiveMovement()
        default:
            guard isInteractiveMoving else { return }
            isInteractiveMoving = false
            collectionView.cancelInteractiveMovement()
        }
    }

    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        if case .source = dataSource.itemIdentifier(for: indexPath) {
            return true
        }
        return false
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard case .source(let id) = dataSource.itemIdentifier(for: indexPath),
            let source = sourcesById[id]
        else {
            return
        }
        onSelect?(source)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        targetIndexPathForMoveOfItemFromOriginalIndexPath originalIndexPath: IndexPath,
        toProposedIndexPath proposedIndexPath: IndexPath
    ) -> IndexPath {
        guard let sourceSectionIndex = dataSource.snapshot().indexOfSection(.sources),
            proposedIndexPath.section != sourceSectionIndex
        else {
            return proposedIndexPath
        }
        let targetRow = proposedIndexPath.section < sourceSectionIndex ? 0 : max(0, currentOrder.count - 1)
        return IndexPath(item: targetRow, section: sourceSectionIndex)
    }
}
