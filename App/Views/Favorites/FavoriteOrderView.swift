import OhoCore
import SwiftUI
import UIKit

// MARK: - Favorite Order View (Folders)

/// Drag-and-drop reorder list for favorite folders.
struct FavoriteOrderView: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    @State private var items: [(id: String, title: String)]
    let onSave: ([String]) -> Void

    init(title: String, items: [(id: String, title: String)], onSave: @escaping ([String]) -> Void) {
        self.title = title
        self._items = State(initialValue: items)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(items, id: \.id) { item in
                    HStack {
                        Image(systemName: "line.3.horizontal")
                            .foregroundStyle(.secondary)
                        Text(item.title)
                    }
                }
                .onMove { source, destination in
                    items.move(fromOffsets: source, toOffset: destination)
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(items.map(\.id))
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - Favorite Comic Order View

struct FavoriteComicOrderItem: Identifiable, Equatable {
    var id: String { key }
    let key: String
    let summary: ComicSummary
    let addedDateText: String?
    let sourceBadge: String
    let progressBadge: String?
}

/// Full-page comic list reorder screen with long-press interactive drag-and-drop (no edit mode or context menu).
struct FavoriteComicOrderView: View {
    @EnvironmentObject private var container: OhoAppContainer
    @Environment(\.dismiss) private var dismiss

    let title: String
    @State private var items: [FavoriteComicOrderItem]
    let onSave: ([String]) -> Void

    init(
        title: String,
        items: [FavoriteComicOrderItem],
        onSave: @escaping ([String]) -> Void
    ) {
        self.title = title
        self._items = State(initialValue: items)
        self.onSave = onSave
    }

    var body: some View {
        Group {
            if items.isEmpty {
                ContentUnavailableView(
                    "暂无收藏漫画",
                    systemImage: "bookmark",
                    description: Text("当前文件夹暂无可排序的漫画")
                )
            } else {
                FavoriteComicOrderCollectionView(
                    items: items,
                    container: container,
                    onReorder: { newKeys in
                        let byKey = Dictionary(
                            items.map { ($0.key, $0) },
                            uniquingKeysWith: { _, latest in latest }
                        )
                        let reordered = newKeys.compactMap { byKey[$0] }
                        if reordered.count == items.count {
                            items = reordered
                        }
                    }
                )
                .ignoresSafeArea()
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") {
                    dismiss()
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    onSave(items.map(\.key))
                    dismiss()
                }
                .fontWeight(.semibold)
            }
        }
    }
}

// MARK: - Interactive-Reorder Comic Collection View

private struct FavoriteComicOrderCollectionView: UIViewControllerRepresentable {
    let items: [FavoriteComicOrderItem]
    let container: OhoAppContainer
    let onReorder: ([String]) -> Void

    func makeUIViewController(context: Context) -> FavoriteComicOrderCollectionViewController {
        let controller = FavoriteComicOrderCollectionViewController(container: container)
        controller.apply(items: items, onReorder: onReorder, animated: false)
        return controller
    }

    func updateUIViewController(
        _ uiViewController: FavoriteComicOrderCollectionViewController,
        context: Context
    ) {
        uiViewController.apply(items: items, onReorder: onReorder, animated: true)
    }
}

@MainActor
private final class FavoriteComicOrderCollectionViewController: UIViewController {
    private enum Section: Hashable {
        case comics
    }

    private let container: OhoAppContainer
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, String>!

    private var itemsByKey: [String: FavoriteComicOrderItem] = [:]
    private var currentOrder: [String] = []
    private var onReorder: (([String]) -> Void)?
    private var hasAppliedInitialSnapshot = false
    private var isInteractiveMoving = false

    init(container: OhoAppContainer) {
        self.container = container
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let listConfig = UICollectionLayoutListConfiguration(appearance: .plain)
        let layout = UICollectionViewCompositionalLayout.list(using: listConfig)

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .systemBackground
        collectionView.allowsSelection = false
        collectionView.dragInteractionEnabled = false
        collectionView.contentInsetAdjustmentBehavior = .automatic

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.3
        collectionView.addGestureRecognizer(longPress)

        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        let containerRef = container
        let cellRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, FavoriteComicOrderItem> {
            cell, _, item in
            cell.contentConfiguration = UIHostingConfiguration {
                ComicRowView(
                    comic: item.summary,
                    scene: .library,
                    footer: item.addedDateText,
                    sourceBadge: item.sourceBadge,
                    isFavorited: true,
                    progressBadge: item.progressBadge
                )
                .environmentObject(containerRef)
            }
            .margins(.horizontal, 16)
            .margins(.vertical, 4)
            cell.accessories = []
        }

        dataSource = UICollectionViewDiffableDataSource<Section, String>(
            collectionView: collectionView
        ) { [weak self] collectionView, indexPath, key in
            guard let self, let item = self.itemsByKey[key] else {
                return UICollectionViewCell()
            }
            return collectionView.dequeueConfiguredReusableCell(
                using: cellRegistration,
                for: indexPath,
                item: item
            )
        }

        dataSource.reorderingHandlers.canReorderItem = { [weak self] _ in
            guard let self else { return false }
            return self.currentOrder.count > 1
        }

        dataSource.reorderingHandlers.didReorder = { [weak self] transaction in
            guard let self else { return }
            let newKeys = transaction.finalSnapshot.itemIdentifiers(inSection: .comics)
            guard !newKeys.isEmpty, newKeys != self.currentOrder else { return }
            self.currentOrder = newKeys
            self.onReorder?(newKeys)
        }

        if !currentOrder.isEmpty {
            applyCurrentSnapshot(animated: false)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if !hasAppliedInitialSnapshot, dataSource != nil {
            applyCurrentSnapshot(animated: false)
        }
    }

    func apply(
        items: [FavoriteComicOrderItem],
        onReorder: @escaping ([String]) -> Void,
        animated: Bool
    ) {
        self.onReorder = onReorder

        let previousItems = itemsByKey
        let newItemsByKey = Dictionary(
            items.map { ($0.key, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let newOrder = items.map(\.key)

        itemsByKey = newItemsByKey
        currentOrder = newOrder

        guard isViewLoaded, dataSource != nil else { return }

        var snapshot = NSDiffableDataSourceSnapshot<Section, String>()
        if !newOrder.isEmpty {
            snapshot.appendSections([.comics])
            snapshot.appendItems(newOrder, toSection: .comics)
        }

        var keysToReconfigure: [String] = []
        for item in items {
            if let old = previousItems[item.key], old != item {
                keysToReconfigure.append(item.key)
            }
        }
        if !keysToReconfigure.isEmpty {
            snapshot.reconfigureItems(keysToReconfigure)
        }

        let shouldAnimate = animated && hasAppliedInitialSnapshot
        hasAppliedInitialSnapshot = true
        dataSource.apply(snapshot, animatingDifferences: shouldAnimate)
    }

    private func applyCurrentSnapshot(animated: Bool) {
        var snapshot = NSDiffableDataSourceSnapshot<Section, String>()
        if !currentOrder.isEmpty {
            snapshot.appendSections([.comics])
            snapshot.appendItems(currentOrder, toSection: .comics)
        }
        hasAppliedInitialSnapshot = true
        dataSource.apply(snapshot, animatingDifferences: animated)
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        let location = gesture.location(in: collectionView)
        switch gesture.state {
        case .began:
            guard currentOrder.count > 1,
                let indexPath = collectionView.indexPathForItem(at: location)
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
}
