import OhoCore
import SwiftUI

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
                            .foregroundStyle(Color(.label))
                        Text("\(rule.scope.label) · \(rule.match.label)")
                            .font(.caption)
                            .foregroundStyle(Color(.secondaryLabel))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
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
