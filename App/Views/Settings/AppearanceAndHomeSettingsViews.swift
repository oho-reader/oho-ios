import OhoCore
import SwiftUI

// MARK: - AppearanceSettingsView

public struct AppearanceSettingsView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: SettingsViewModel?
    @State private var snapshot: SettingsSnapshot = SettingsSnapshot()

    private let columns = [GridItem(.adaptive(minimum: 54), spacing: 12)]

    public init() {}

    public var body: some View {
        List {
            Section("主题模式") {
                Picker(
                    "主题模式",
                    selection: Binding(
                        get: { snapshot.theme.mode },
                        set: { mode in
                            Task {
                                guard let viewModel else { return }
                                try? await viewModel.setThemeMode(mode)
                                snapshot = await viewModel.snapshot
                            }
                        }
                    )
                ) {
                    Text("浅色").tag(ThemeAppearance.light)
                    Text("深色").tag(ThemeAppearance.dark)
                    Text("跟随系统").tag(ThemeAppearance.system)
                }
                .pickerStyle(.segmented)
            }

            Section("主题配色") {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(ThemePalette.allCases, id: \.self) { palette in
                        let isSelected = snapshot.theme.palette == palette
                        Button {
                            Task {
                                guard let viewModel else { return }
                                try? await viewModel.setThemePalette(palette)
                                snapshot = await viewModel.snapshot
                            }
                        } label: {
                            VStack(spacing: 4) {
                                Group {
                                    if palette == .dynamicColors {
                                        Circle()
                                            .fill(
                                                AngularGradient(
                                                    colors: [
                                                        Color(uiColor: .systemBlue),
                                                        Color(uiColor: .systemIndigo),
                                                        Color(uiColor: .systemPurple),
                                                        Color(uiColor: .systemPink),
                                                        Color(uiColor: .systemOrange),
                                                        Color(uiColor: .systemGreen),
                                                        Color(uiColor: .systemTeal),
                                                        Color(uiColor: .systemBlue),
                                                    ],
                                                    center: .center
                                                )
                                            )
                                    } else {
                                        Circle()
                                            .fill(OhoTheme.accentColor(for: palette))
                                    }
                                }
                                .frame(width: 34, height: 34)
                                .overlay {
                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .font(.caption.bold())
                                            .foregroundStyle(.white)
                                    }
                                }
                                .overlay {
                                    Circle()
                                        .stroke(isSelected ? Color.primary : Color.clear, lineWidth: 2)
                                }
                                Text(palette.label)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("卡片角标") {
                Toggle(
                    "显示收藏角标",
                    isOn: Binding(
                        get: { snapshot.comicCard.showFavoriteBadge },
                        set: { value in
                            Task {
                                guard let viewModel else { return }
                                try? await viewModel.setShowFavoriteBadge(value)
                                snapshot = await viewModel.snapshot
                            }
                        }
                    ))

                Toggle(
                    "显示阅读进度角标",
                    isOn: Binding(
                        get: { snapshot.comicCard.showProgressBadge },
                        set: { value in
                            Task {
                                guard let viewModel else { return }
                                try? await viewModel.setShowProgressBadge(value)
                                snapshot = await viewModel.snapshot
                            }
                        }
                    ))
            }

            Section("页面布局") {
                NavigationLink("首页栏目") {
                    HomeSettingsView()
                }
                NavigationLink("探索页面") {
                    ExploreSettingsView()
                }
                NavigationLink("分类来源") {
                    CategorySettingsView()
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("外观与布局")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if viewModel == nil {
                viewModel = makeSettingsViewModel(from: container)
            }
            if let viewModel {
                await viewModel.load()
                snapshot = await viewModel.snapshot
            }
        }
    }
}

// MARK: - HomeSettingsView

public struct HomeSettingsView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: SettingsViewModel?
    @State private var homeState: HomePreferencesState = HomePreferencesState()

    public init() {}

    public var body: some View {
        List {
            Section {
                ForEach(homeState.order, id: \.self) { card in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(card.label)
                            .font(.body.weight(.medium))
                        Toggle(
                            "显示此栏目",
                            isOn: Binding(
                                get: { homeState.isVisible(card) },
                                set: { visible in
                                    Task {
                                        guard let viewModel else { return }
                                        try? await viewModel.setHomeCardVisible(card, visible)
                                        homeState = await viewModel.snapshot.home
                                    }
                                }
                            )
                        )
                        .font(.subheadline)
                        Toggle(
                            "显示缩略图",
                            isOn: Binding(
                                get: { homeState.showsThumbnails(card) },
                                set: { shown in
                                    Task {
                                        guard let viewModel else { return }
                                        try? await viewModel.setHomeCardThumbnails(card, shown)
                                        homeState = await viewModel.snapshot.home
                                    }
                                }
                            )
                        )
                        .font(.subheadline)
                    }
                    .padding(.vertical, 2)
                }
                .onMove(perform: moveCards)
            } header: {
                Text("拖动调整顺序")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("首页栏目")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                IconEditButton()
            }
        }
        .task {
            if viewModel == nil {
                viewModel = makeSettingsViewModel(from: container)
            }
            if let viewModel {
                await viewModel.load()
                homeState = await viewModel.snapshot.home
            }
        }
    }

    private func moveCards(from source: IndexSet, to destination: Int) {
        guard let oldIndex = source.first else { return }
        let targetIndex = destination > oldIndex ? destination - 1 : destination
        homeState.order.move(fromOffsets: source, toOffset: destination)
        Task {
            guard let viewModel else { return }
            try? await viewModel.reorderHomeCards(from: oldIndex, to: targetIndex)
            homeState = await viewModel.snapshot.home
        }
    }
}

// MARK: - ReorderableToggleSettingsView

public struct ReorderableToggleItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public var isEnabled: Bool

    public init(id: String, title: String, isEnabled: Bool) {
        self.id = id
        self.title = title
        self.isEnabled = isEnabled
    }
}

public struct ReorderableToggleSettingsView: View {
    public let title: String
    public let emptyMessage: String
    @Binding public var items: [ReorderableToggleItem]
    public let onToggle: (String, Bool) -> Void
    public let onReorder: ([String]) -> Void

    public init(
        title: String,
        emptyMessage: String = "暂无可配置项",
        items: Binding<[ReorderableToggleItem]>,
        onToggle: @escaping (String, Bool) -> Void,
        onReorder: @escaping ([String]) -> Void
    ) {
        self.title = title
        self.emptyMessage = emptyMessage
        self._items = items
        self.onToggle = onToggle
        self.onReorder = onReorder
    }

    public var body: some View {
        List {
            if !items.isEmpty {
                Section {
                    ForEach($items) { $item in
                        Toggle(
                            item.title,
                            isOn: Binding(
                                get: { item.isEnabled },
                                set: { next in
                                    item.isEnabled = next
                                    onToggle(item.id, next)
                                }
                            ))
                    }
                    .onMove { source, destination in
                        items.move(fromOffsets: source, toOffset: destination)
                        onReorder(items.map(\.id))
                    }
                } header: {
                    Text("拖动调整顺序")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                IconEditButton()
            }
        }
    }
}

// MARK: - ExploreSettingsView / CategorySettingsView / SearchSourceOrderView

public struct ExploreSettingsView: View {
    @EnvironmentObject private var container: OhoAppContainer
    @State private var items: [ReorderableToggleItem] = []

    public init() {}

    public var body: some View {
        ReorderableToggleSettingsView(
            title: "探索页面",
            items: $items,
            onToggle: { id, enabled in
                Task { try? await container.explorePreferences.setEnabled(id, enabled) }
            },
            onReorder: { order in
                Task { try? await container.explorePreferences.setOrder(order) }
            }
        )
        .task {
            let state = await container.explorePreferences.load()
            let all = (try? await container.exploreRepository.allEntries()) ?? []
            items = all.map { entry in
                ReorderableToggleItem(
                    id: entry.key,
                    title: entry.label,
                    isEnabled: state.isEnabled(entry.key)
                )
            }
        }
    }
}

public struct CategorySettingsView: View {
    @EnvironmentObject private var container: OhoAppContainer
    @State private var items: [ReorderableToggleItem] = []

    public init() {}

    public var body: some View {
        ReorderableToggleSettingsView(
            title: "分类来源",
            items: $items,
            onToggle: { id, enabled in
                Task { try? await container.categoryPreferences.setEnabled(id, enabled) }
            },
            onReorder: { order in
                Task { try? await container.categoryPreferences.setOrder(order) }
            }
        )
        .task {
            let state = await container.categoryPreferences.load()
            let sources = (try? await container.sourceRepository.listInstalled()) ?? []
            var mapped: [ReorderableToggleItem] = sources.map { source in
                ReorderableToggleItem(
                    id: source.manifest.id,
                    title: source.manifest.name,
                    isEnabled: state.isEnabled(source.manifest.id)
                )
            }
            if !state.order.isEmpty {
                let rank = Dictionary(uniqueKeysWithValues: state.order.enumerated().map { ($1, $0) })
                mapped.sort { (rank[$0.id] ?? Int.max) < (rank[$1.id] ?? Int.max) }
            }
            items = mapped
        }
    }
}

public struct SearchSourceOrderView: View {
    @EnvironmentObject private var container: OhoAppContainer
    @State private var items: [ReorderableToggleItem] = []

    public init() {}

    public var body: some View {
        ReorderableToggleSettingsView(
            title: "搜索来源顺序",
            items: $items,
            onToggle: { id, enabled in
                Task { try? await container.searchPreferences.setEnabled(id, enabled) }
            },
            onReorder: { order in
                Task { try? await container.searchPreferences.setOrder(order) }
            }
        )
        .task {
            let state = await container.searchPreferences.load()
            let sources = (try? await container.sourceRepository.listInstalled()) ?? []
            var mapped: [ReorderableToggleItem] = sources.map { source in
                ReorderableToggleItem(
                    id: source.manifest.id,
                    title: source.manifest.name,
                    isEnabled: !state.disabled.contains(source.manifest.id)
                )
            }
            if !state.order.isEmpty {
                let rank = Dictionary(uniqueKeysWithValues: state.order.enumerated().map { ($1, $0) })
                mapped.sort { (rank[$0.id] ?? Int.max) < (rank[$1.id] ?? Int.max) }
            }
            items = mapped
        }
    }
}
