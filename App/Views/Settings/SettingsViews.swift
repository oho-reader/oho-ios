import OhoCore
import SwiftUI

// MARK: - SettingsView

/// Main Settings screen containing all 8 categories matching `oho`.
public struct SettingsView: View {
    public init() {}

    public var body: some View {
        List {
            Section {
                NavigationLink {
                    AppearanceSettingsView()
                } label: {
                    Label("外观与布局", systemImage: "paintpalette")
                }

                NavigationLink {
                    BrowsingSettingsView()
                } label: {
                    Label("浏览与搜索", systemImage: "magnifyingglass")
                }

                NavigationLink {
                    ReaderSettingsView()
                } label: {
                    Label("阅读器", systemImage: "book")
                }

                NavigationLink {
                    DownloadSettingsView()
                } label: {
                    Label("下载与缓存", systemImage: "arrow.down.circle")
                }
            }

            Section {
                NavigationLink {
                    SourcesView()
                } label: {
                    Label("漫画源", systemImage: "puzzlepiece.extension")
                }

                NavigationLink {
                    BackupView(favoritesOnly: false)
                } label: {
                    Label("备份与恢复", systemImage: "externaldrive")
                }

                NavigationLink {
                    SecurityDiagnosticsView()
                } label: {
                    Label("安全与诊断", systemImage: "lock.shield")
                }
            }

            Section {
                NavigationLink {
                    AboutView()
                } label: {
                    Label("关于", systemImage: "info.circle")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("设置")
    }
}

// MARK: - Shared ViewModel Factory

@MainActor
private func makeSettingsViewModel(from container: OhoAppContainer) -> SettingsViewModel {
    let store = container.preferencesStore
    return SettingsViewModel(
        themePreferences: ThemePreferences(store: store),
        comicCardPreferences: ComicCardPreferences(store: store),
        homePreferences: HomePreferences(store: store),
        favoriteOpenActionPreferences: FavoriteOpenActionPreferences(store: store),
        searchFilterPreferences: container.searchFilterPreferences,
        commentFilterPreferences: CommentFilterPreferences(store: store),
        followingPreferences: container.followingPreferences,
        tagTranslationRepository: container.tagTranslationRepository,
        readerPreferences: ReaderPreferences(store: store),
        downloadPreferences: container.downloadPreferences,
        coverCache: container.coverCache,
        appLockRepository: container.appLockRepository
    )
}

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
            if items.isEmpty {
                ContentUnavailableView(emptyMessage, systemImage: "tray")
                    .listRowBackground(Color.clear)
            } else {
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

// MARK: - BrowsingSettingsView

public struct BrowsingSettingsView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: SettingsViewModel?
    @State private var snapshot: SettingsSnapshot = SettingsSnapshot()
    @State private var isUpdatingTags: Bool = false
    @State private var tagStatusMessage: String?

    public init() {}

    public var body: some View {
        List {
            Section("搜索与过滤") {
                NavigationLink("搜索来源顺序") {
                    SearchSourceOrderView()
                }
                NavigationLink("搜索过滤规则") {
                    SearchFilterSettingsView()
                }
                NavigationLink("评论过滤关键词") {
                    CommentFilterSettingsView()
                }
            }

            Section("收藏与追更") {
                Picker(
                    "点击收藏时",
                    selection: Binding(
                        get: { snapshot.favoriteOpenAction },
                        set: { action in
                            Task {
                                guard let viewModel else { return }
                                try? await viewModel.setFavoriteOpenAction(action)
                                snapshot = await viewModel.snapshot
                            }
                        }
                    )
                ) {
                    ForEach(FavoriteOpenAction.allCases, id: \.self) { action in
                        Text(action.label).tag(action)
                    }
                }

                Toggle(
                    "追更自动检查",
                    isOn: Binding(
                        get: { snapshot.followingAutoCheck },
                        set: { value in
                            Task {
                                guard let viewModel else { return }
                                try? await viewModel.setFollowingAutoCheck(value)
                                snapshot = await viewModel.snapshot
                            }
                        }
                    ))
            }

            Section {
                Toggle(
                    "启用标签翻译",
                    isOn: Binding(
                        get: { snapshot.tagTranslationEnabled },
                        set: { value in
                            Task {
                                guard let viewModel else { return }
                                try? await viewModel.setTagTranslationEnabled(value)
                                snapshot = await viewModel.snapshot
                            }
                        }
                    ))

                Button {
                    Task { await updateTagDatabase() }
                } label: {
                    HStack {
                        Text("更新数据库")
                        Spacer()
                        if isUpdatingTags {
                            ProgressView()
                        }
                    }
                }
                .disabled(isUpdatingTags || !snapshot.tagTranslationEnabled)
            } header: {
                Text("标签翻译")
            } footer: {
                if let tagStatusMessage {
                    Text(tagStatusMessage)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("浏览与搜索")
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

    private func updateTagDatabase() async {
        isUpdatingTags = true
        defer { isUpdatingTags = false }
        let connectivity = await container.networkMonitor.connectivity()
        do {
            let result = try await container.tagTranslationRepository.updateManually(connectivity: connectivity)
            if result.wasUnchanged {
                tagStatusMessage = "已是最新版本（共 \(result.entryCount) 条翻译，无需更新）"
            } else {
                tagStatusMessage = "标签数据库已更新（共 \(result.entryCount) 条翻译）"
            }
        } catch {
            let reason = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            tagStatusMessage = "更新失败：\(reason)"
        }
    }
}

// MARK: - SearchSettingsView / SearchFilterSettingsView / CommentFilterSettingsView

public struct SearchSettingsView: View {
    public init() {}

    public var body: some View {
        List {
            Section {
                NavigationLink {
                    SearchSourceOrderView()
                } label: {
                    Label("搜索源顺序", systemImage: "arrow.up.arrow.down")
                }

                NavigationLink {
                    SearchFilterSettingsView()
                } label: {
                    Label("搜索过滤规则", systemImage: "line.3.horizontal.decrease.circle")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("搜索设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}

public struct SearchFilterSettingsView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var rules: [SearchFilterRule] = []
    @State private var showEditorSheet: Bool = false
    @State private var editingIndex: Int?
    @State private var draftKeyword: String = ""
    @State private var draftScope: SearchFilterScope = .both
    @State private var draftMatch: SearchFilterMatch = .contains

    public init() {}

    public var body: some View {
        List {
            if rules.isEmpty {
                ContentUnavailableView(
                    "暂无搜索过滤规则",
                    systemImage: "line.3.horizontal.decrease.circle",
                    description: Text("添加关键词规则以在搜索结果中隐藏匹配漫画。")
                )
                .listRowBackground(Color.clear)
            } else {
                ForEach(Array(rules.enumerated()), id: \.offset) { index, rule in
                    Button {
                        editingIndex = index
                        draftKeyword = rule.keyword
                        draftScope = rule.scope
                        draftMatch = rule.match
                        showEditorSheet = true
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rule.keyword)
                                .font(.body)
                                .foregroundStyle(.primary)
                            Text("\(rule.scope.label) · \(rule.match.label)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { offsets in
                    rules.remove(atOffsets: offsets)
                    Task { try? await container.searchFilterPreferences.saveRules(rules) }
                }
                .onMove { source, destination in
                    rules.move(fromOffsets: source, toOffset: destination)
                    Task { try? await container.searchFilterPreferences.saveRules(rules) }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("搜索过滤规则")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    editingIndex = nil
                    draftKeyword = ""
                    draftScope = .both
                    draftMatch = .contains
                    showEditorSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                IconEditButton()
            }
        }
        .sheet(isPresented: $showEditorSheet) {
            NavigationStack {
                Form {
                    TextField("关键词", text: $draftKeyword)
                    Picker("范围", selection: $draftScope) {
                        ForEach(SearchFilterScope.allCases, id: \.self) { scope in
                            Text(scope.label).tag(scope)
                        }
                    }
                    Picker("匹配方式", selection: $draftMatch) {
                        ForEach(SearchFilterMatch.allCases, id: \.self) { match in
                            Text(match.label).tag(match)
                        }
                    }
                }
                .navigationTitle(editingIndex == nil ? "添加规则" : "编辑规则")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showEditorSheet = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            saveRule()
                        }
                        .disabled(draftKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .task {
            rules = await container.searchFilterPreferences.loadRules()
        }
    }

    private func saveRule() {
        guard let rule = try? SearchFilterRule(keyword: draftKeyword, scope: draftScope, match: draftMatch) else {
            return
        }
        if let editingIndex, rules.indices.contains(editingIndex) {
            rules[editingIndex] = rule
        } else {
            rules.append(rule)
        }
        showEditorSheet = false
        Task { try? await container.searchFilterPreferences.saveRules(rules) }
    }
}

public struct CommentFilterSettingsView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var prefs: CommentFilterPreferences?
    @State private var keywords: [String] = []
    @State private var newKeyword: String = ""
    @State private var showAddAlert: Bool = false

    public init() {}

    public var body: some View {
        List {
            if keywords.isEmpty {
                ContentUnavailableView(
                    "暂无评论过滤关键词",
                    systemImage: "text.badge.minus",
                    description: Text("点击右上角 + 添加需要屏蔽的评论关键词。")
                )
            } else {
                ForEach(Array(keywords.enumerated()), id: \.offset) { _, word in
                    Text(word)
                }
                .onDelete { offsets in
                    keywords.remove(atOffsets: offsets)
                    Task { try? await prefs?.setKeywords(keywords) }
                }
                .onMove { source, destination in
                    keywords.move(fromOffsets: source, toOffset: destination)
                    Task { try? await prefs?.setKeywords(keywords) }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("评论过滤关键词")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    newKeyword = ""
                    showAddAlert = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("添加屏蔽关键词")

                IconEditButton()
            }
        }
        .alert("添加屏蔽关键词", isPresented: $showAddAlert) {
            TextField("输入屏蔽关键词", text: $newKeyword)
            Button("取消", role: .cancel) {
                newKeyword = ""
            }
            Button("添加") {
                Task { await addKeyword() }
            }
        } message: {
            Text("包含该关键词的评论将被自动隐藏。")
        }
        .task {
            let controller = CommentFilterPreferences(store: container.preferencesStore)
            prefs = controller
            keywords = await controller.loadKeywords()
        }
    }

    private func addKeyword() async {
        let trimmed = newKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let prefs else { return }
        _ = try? await prefs.add(trimmed)
        keywords = await prefs.loadKeywords()
        newKeyword = ""
    }
}

// MARK: - ReaderSettingsView

public struct ReaderSettingsView: View {
    @EnvironmentObject private var container: OhoAppContainer

    public var onSettingsChanged: ((ReaderSettings) -> Void)?
    public var onPreloadAll: (() -> Void)?

    @State private var viewModel: SettingsViewModel?
    @State private var reader: ReaderSettings = ReaderSettings()

    public init(
        onSettingsChanged: ((ReaderSettings) -> Void)? = nil,
        onPreloadAll: (() -> Void)? = nil
    ) {
        self.onSettingsChanged = onSettingsChanged
        self.onPreloadAll = onPreloadAll
    }

    public var body: some View {
        List {
            Section("阅读模式") {
                Picker(
                    "阅读模式",
                    selection: Binding(
                        get: { reader.mode },
                        set: { mode in
                            let updated = reader.with(mode: mode)
                            reader = updated
                            onSettingsChanged?(updated)
                            Task {
                                guard let viewModel else { return }
                                try? await viewModel.setReadingMode(mode)
                                let synced = await viewModel.snapshot.reader
                                reader = synced
                                onSettingsChanged?(synced)
                            }
                        }
                    )
                ) {
                    ForEach(ReadingMode.allCases, id: \.self) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
            }

            Section("手势与操作") {
                Toggle(
                    "点击翻页",
                    isOn: Binding(
                        get: { reader.tapToTurn },
                        set: { enabled in
                            let updated = reader.with(tapToTurn: enabled)
                            reader = updated
                            onSettingsChanged?(updated)
                            Task {
                                guard let viewModel else { return }
                                try? await viewModel.setTapToTurn(enabled)
                                let synced = await viewModel.snapshot.reader
                                reader = synced
                                onSettingsChanged?(synced)
                            }
                        }
                    ))

                Toggle(
                    "双击缩放",
                    isOn: Binding(
                        get: { reader.doubleTapZoom },
                        set: { enabled in
                            let updated = reader.with(doubleTapZoom: enabled)
                            reader = updated
                            onSettingsChanged?(updated)
                            Task {
                                guard let viewModel else { return }
                                try? await viewModel.setDoubleTapZoom(enabled)
                                let synced = await viewModel.snapshot.reader
                                reader = synced
                                onSettingsChanged?(synced)
                            }
                        }
                    ))

                Toggle(
                    "长按缩放",
                    isOn: Binding(
                        get: { reader.longPressZoom },
                        set: { enabled in
                            let updated = reader.with(longPressZoom: enabled)
                            reader = updated
                            onSettingsChanged?(updated)
                            Task {
                                guard let viewModel else { return }
                                try? await viewModel.setLongPressZoom(enabled)
                                let synced = await viewModel.snapshot.reader
                                reader = synced
                                onSettingsChanged?(synced)
                            }
                        }
                    ))
            }

            Section("预加载") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("预加载页数")
                        Spacer()
                        Text("\(reader.preloadPages) 页")
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(reader.preloadPages) },
                            set: { value in
                                let count = Int(value.rounded())
                                let updated = reader.with(preloadPages: count)
                                reader = updated
                                onSettingsChanged?(updated)
                                Task {
                                    guard let viewModel else { return }
                                    try? await viewModel.setPreloadPages(count)
                                }
                            }
                        ),
                        in: 0...Double(ReaderSettings.maxPreloadPages),
                        step: 1
                    )
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("阅读器")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if viewModel == nil {
                viewModel = makeSettingsViewModel(from: container)
            }
            if let viewModel {
                await viewModel.load()
                reader = await viewModel.snapshot.reader
            }
        }
    }
}

// MARK: - DownloadSettingsView

public struct DownloadSettingsView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: SettingsViewModel?
    @State private var concurrency: Int = DownloadPreferences.defaultConcurrency
    @State private var wifiOnly: Bool = false
    @State private var coverCacheBytes: Int = 0
    @State private var isClearing: Bool = false
    @State private var toastMessage: String?

    public init() {}

    public var body: some View {
        List {
            Section("下载设置") {
                Picker(
                    "同时下载数",
                    selection: Binding(
                        get: { concurrency },
                        set: { value in
                            concurrency = value
                            Task {
                                guard let viewModel else { return }
                                try? await viewModel.setDownloadsConcurrency(value)
                                concurrency = await viewModel.snapshot.downloadsConcurrency
                            }
                        }
                    )
                ) {
                    ForEach(1...6, id: \.self) { count in
                        Text("\(count)").tag(count)
                    }
                }

                Toggle(
                    "仅在 Wi-Fi 下下载",
                    isOn: Binding(
                        get: { wifiOnly },
                        set: { value in
                            wifiOnly = value
                            Task {
                                guard let viewModel else { return }
                                try? await viewModel.setDownloadsWifiOnly(value)
                                wifiOnly = await viewModel.snapshot.downloadsWifiOnly
                            }
                        }
                    ))
            }

            Section("缓存") {
                LabeledContent("封面缓存大小", value: formattedBytes(coverCacheBytes))

                Button(role: .destructive) {
                    Task {
                        guard let viewModel else { return }
                        let beforeBytes = coverCacheBytes
                        isClearing = true
                        defer { isClearing = false }
                        await viewModel.clearCoverCache()
                        CoverMemoryCache.shared.clear()
                        coverCacheBytes = await viewModel.coverCacheBytes
                        let freed = max(0, beforeBytes - coverCacheBytes)
                        toastMessage = freed > 0 ? "已清理 \(formattedBytes(freed)) 封面缓存" : "封面缓存已清空"
                    }
                } label: {
                    HStack {
                        Text("清除封面缓存")
                        Spacer()
                        if isClearing {
                            ProgressView()
                        }
                    }
                }
                .disabled(isClearing || coverCacheBytes == 0)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("下载与缓存")
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) {
            if let toastMessage {
                Text(toastMessage)
                    .font(.subheadline)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: toastMessage) {
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        if self.toastMessage == toastMessage {
                            withAnimation {
                                self.toastMessage = nil
                            }
                        }
                    }
            }
        }
        .task {
            if viewModel == nil {
                viewModel = makeSettingsViewModel(from: container)
            }
            if let viewModel {
                await viewModel.load()
                concurrency = await viewModel.snapshot.downloadsConcurrency
                wifiOnly = await viewModel.snapshot.downloadsWifiOnly
                coverCacheBytes = await viewModel.coverCacheBytes
            }
        }
    }

    private func formattedBytes(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(bytes))
    }
}

// MARK: - SecurityDiagnosticsView

public struct SecurityDiagnosticsView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: SettingsViewModel?
    @State private var isAppLockEnabled: Bool = false
    @State private var lastError: String?

    public init() {}

    public var body: some View {
        List {
            Section {
                Toggle(
                    "应用锁（Face ID / 密码）",
                    isOn: Binding(
                        get: { isAppLockEnabled },
                        set: { enabled in
                            Task {
                                guard let viewModel else { return }
                                await viewModel.setAppLockEnabled(enabled)
                                isAppLockEnabled = await viewModel.isAppLockEnabled
                                lastError = await viewModel.lastAppLockError
                            }
                        }
                    ))
            } header: {
                Text("安全")
            } footer: {
                if let lastError, !lastError.isEmpty {
                    Text(lastError)
                        .foregroundStyle(.red)
                } else {
                    Text("开启后，返回应用时需要通过系统生物识别或设备密码解锁。")
                }
            }

            Section("诊断") {
                NavigationLink {
                    DiagnosticsView()
                } label: {
                    Label("诊断日志", systemImage: "doc.text.magnifyingglass")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("安全与诊断")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if viewModel == nil {
                viewModel = makeSettingsViewModel(from: container)
            }
            if let viewModel {
                await viewModel.load()
                isAppLockEnabled = await viewModel.isAppLockEnabled
                lastError = await viewModel.lastAppLockError
            }
        }
    }
}

// MARK: - AboutView & AcknowledgementsView

public struct AboutView: View {
    public init() {}

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    public var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 18)
                        .fill(TintShapeStyle.tint.opacity(0.15))
                        .frame(width: 72, height: 72)
                        .overlay {
                            Image(systemName: "book.pages.fill")
                                .font(.largeTitle)
                                .foregroundStyle(.tint)
                        }
                    Text("Oho")
                        .font(.title2.bold())
                    Text("版本 \(appVersion)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }

            Section {
                NavigationLink("开源许可与致谢") {
                    AcknowledgementsView()
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }
}

public struct AcknowledgementsView: View {
    private struct Acknowledgement: Identifiable {
        let id = UUID()
        let name: String
        let license: String
        let description: String
    }

    private let items: [Acknowledgement] = [
        Acknowledgement(
            name: "SwiftSoup",
            license: "MIT License",
            description: "用于解析和查询 HTML 文档的纯 Swift 解析器。"
        ),
        Acknowledgement(
            name: "Apple System Frameworks",
            license: "Apple SDK",
            description:
                "SwiftUI, SQLite3, JavaScriptCore, CryptoKit, CommonCrypto, ImageIO, CoreGraphics, WebKit, Security, LocalAuthentication, Network, Photos, zlib."
        ),
    ]

    public init() {}

    public var body: some View {
        List {
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(item.name)
                            .font(.body.weight(.semibold))
                        Spacer()
                        Text(item.license)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(item.description)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("开源许可与致谢")
        .navigationBarTitleDisplayMode(.inline)
    }
}
