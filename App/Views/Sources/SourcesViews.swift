import OhoCore
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// MARK: - SourceStatusToast

private struct SourceStatusToast: Equatable {
    enum Kind: Equatable {
        case success
        case info
        case warning
    }
    let message: String
    let kind: Kind
}

private struct SourceStatusToastOverlay: View {
    let toast: SourceStatusToast?
    let onDismiss: () -> Void

    var body: some View {
        Group {
            if let toast {
                HStack(spacing: 8) {
                    switch toast.kind {
                    case .success:
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.tint)
                    case .warning:
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    case .info:
                        EmptyView()
                    }
                    Text(toast.message)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: Color.black.opacity(0.16), radius: 8, y: 4)
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .onTapGesture(perform: onDismiss)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: toast)
    }
}

// MARK: - SourcesView

/// Manages installed JavaScript comic sources, install/replace via file importer, reorder,
/// and navigation to each source's dedicated settings page.
public struct SourcesView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: SourcesViewModel?
    @State private var sources: [InstalledSource] = []
    @State private var errorMessage: String?
    @State private var statusToast: SourceStatusToast?
    @State private var statusToastTask: Task<Void, Never>?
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
        .overlay(alignment: .bottom) {
            SourceStatusToastOverlay(toast: statusToast, onDismiss: dismissStatusToast)
        }
        .onDisappear {
            statusToastTask?.cancel()
            statusToastTask = nil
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
            await container.refreshDisplayMetadata()
            showStatus("已安装「\(manifest.name)」v\(manifest.version)", kind: .success)
            errorMessage = nil
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func showStatus(_ message: String, kind: SourceStatusToast.Kind = .info) {
        statusToastTask?.cancel()
        statusToast = SourceStatusToast(message: message, kind: kind)
        statusToastTask = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            statusToast = nil
        }
    }

    private func dismissStatusToast() {
        statusToastTask?.cancel()
        statusToastTask = nil
        statusToast = nil
    }
}

// MARK: - SourceSettingsView

/// Dedicated settings page for a single installed comic source.
public struct SourceSettingsView: View {
    @EnvironmentObject private var container: OhoAppContainer
    @Environment(\.dismiss) private var dismiss

    public let sourceId: String
    public let onSourceUpdated: (() -> Void)?
    public let onSourceRemoved: ((String) -> Void)?

    private struct EditingTextField: Identifiable {
        let id: String
        let key: String
        let label: String
        let isSecret: Bool
        let isAddress: Bool
        let declaration: [String: JSONValue]
    }

    @State private var viewModel: SourcesViewModel?
    @State private var source: InstalledSource
    @State private var declarations: [[String: JSONValue]] = []
    @State private var values: [String: JSONValue] = [:]
    @State private var isLoadingSettings: Bool = true
    @State private var isBusy: Bool = false
    @State private var errorMessage: String?
    @State private var statusToast: SourceStatusToast?
    @State private var statusToastTask: Task<Void, Never>?
    @State private var showDeleteConfirm: Bool = false

    @State private var editingField: EditingTextField?
    @State private var editingDraft: String = ""

    public init(
        source: InstalledSource,
        onSourceUpdated: (() -> Void)? = nil,
        onSourceRemoved: ((String) -> Void)? = nil
    ) {
        self.sourceId = source.manifest.id
        self._source = State(initialValue: source)
        self.onSourceUpdated = onSourceUpdated
        self.onSourceRemoved = onSourceRemoved
    }

    private var entries: [[String: JSONValue]] {
        if !declarations.isEmpty {
            return declarations
        }
        return source.manifest.json["settings"]?.arrayValue?.compactMap(\.objectValue) ?? []
    }

    private var visibleEntries: [[String: JSONValue]] {
        let loggedIn = entries.first { $0["role"]?.stringValue == "login" }?["loggedIn"]?.boolValue == true
        return entries.filter { entry in
            let role = entry["role"]?.stringValue
            if role == "login" && loggedIn {
                return false
            }
            if role == "logout" && !loggedIn {
                return false
            }
            if let cond = entry["visibleWhen"]?.objectValue,
                let condKey = cond["key"]?.stringValue
            {
                let current = values[condKey]
                if let expected = cond["equals"], current != expected {
                    return false
                }
            }
            return true
        }
    }

    public var body: some View {
        List {
            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                }
            }

            Section {
                Toggle(
                    "启用漫画源",
                    isOn: Binding(
                        get: { source.enabled },
                        set: { next in
                            Task { await setEnabled(next) }
                        }
                    )
                )
                .disabled(isBusy)

                LabeledContent("版本", value: "v\(source.manifest.version)")

                if let sourceError = source.error, !sourceError.isEmpty {
                    Label(sourceError, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section {
                if !source.enabled {
                    Text("启用漫画源后可查看和修改设置")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else if isLoadingSettings && entries.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在加载设置...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else if visibleEntries.isEmpty {
                    Text("此漫画源没有设置项")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(visibleEntries.enumerated()), id: \.offset) { _, entry in
                        settingRow(entry)
                    }
                }
            } header: {
                HStack(spacing: 6) {
                    Text("设置")
                    if isBusy {
                        ProgressView()
                            .controlSize(.mini)
                    }
                }
            }

            Section {
                Button(role: .destructive) {
                    showDeleteConfirm = true
                } label: {
                    HStack {
                        Spacer()
                        Text("删除漫画源")
                        Spacer()
                    }
                }
                .disabled(isBusy)
            }
        }
        .listStyle(.insetGrouped)
        .overlay(alignment: .bottom) {
            SourceStatusToastOverlay(toast: statusToast, onDismiss: dismissStatusToast)
        }
        .onDisappear {
            statusToastTask?.cancel()
            statusToastTask = nil
        }
        .navigationTitle(source.manifest.name)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await loadSettings()
        }
        .task(id: sourceId) {
            await loadSettings()
        }
        .alert(
            editingField?.label ?? "",
            isPresented: Binding(
                get: { editingField != nil },
                set: { if !$0 { editingField = nil } }
            )
        ) {
            if let field = editingField {
                if field.isSecret {
                    SecureField(field.label, text: $editingDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } else {
                    TextField(field.label, text: $editingDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(field.isAddress ? .URL : .default)
                }
                Button("取消", role: .cancel) {
                    editingField = nil
                }
                Button("确定") {
                    commitTextEdit(field)
                }
            }
        }
        .confirmationDialog(
            "确认删除漫画源「\(source.manifest.name)」？",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                Task { await removeSource() }
            }
            Button("取消", role: .cancel) {}
        }
    }

    @ViewBuilder
    private func settingRow(_ entry: [String: JSONValue]) -> some View {
        let key = entry["key"]?.stringValue ?? ""
        let label = entry["label"]?.stringValue ?? key
        let type = entry["type"]?.stringValue ?? "textfield"
        let isSecret = type == "secret" || (entry["secret"]?.boolValue == true)
        let isAddress = entry["address"] != nil
        let isEnabled = source.enabled && !isBusy && (entry["enabled"]?.boolValue ?? true)

        switch type {
        case "switch", "toggle":
            Toggle(
                label,
                isOn: Binding(
                    get: { values[key]?.boolValue ?? entry["default"]?.boolValue ?? false },
                    set: { next in
                        Task { await saveSetting(key: key, value: .bool(next)) }
                    }
                )
            )
            .disabled(!isEnabled)

        case "dropdown", "select":
            let options = entry["options"]?.arrayValue?.compactMap(\.objectValue) ?? []
            Picker(
                label,
                selection: Binding(
                    get: {
                        values[key]?.stringValue
                            ?? entry["default"]?.stringValue
                            ?? options.first?["value"]?.stringValue
                            ?? ""
                    },
                    set: { next in
                        Task { await saveSetting(key: key, value: .string(next)) }
                    }
                )
            ) {
                ForEach(Array(options.enumerated()), id: \.offset) { _, opt in
                    let value = opt["value"]?.stringValue ?? ""
                    let title = opt["label"]?.stringValue ?? value
                    Text(title).tag(value)
                }
            }
            .pickerStyle(.menu)
            .disabled(!isEnabled)

        case "button", "action":
            let role = entry["role"]?.stringValue
            let displayLabel: String = {
                switch role {
                case "login": return "登录"
                case "logout": return "注销"
                default: return label
                }
            }()
            let actionLabel = entry["actionLabel"]?.stringValue
            let iconName: String = {
                switch role {
                case "login": return "rectangle.portrait.and.arrow.right"
                case "logout": return "rectangle.portrait.and.arrow.forward"
                default:
                    switch entry["icon"]?.stringValue {
                    case "refresh": return "arrow.clockwise"
                    case "check": return "checkmark"
                    case "login": return "rectangle.portrait.and.arrow.right"
                    case "logout": return "rectangle.portrait.and.arrow.forward"
                    case "play": return "play.fill"
                    default: return "chevron.right"
                    }
                }
            }()

            if let actionLabel, !actionLabel.isEmpty {
                HStack(spacing: 12) {
                    Text(displayLabel)
                        .foregroundStyle(isEnabled ? .primary : .secondary)
                    Spacer()
                    Button(actionLabel) {
                        Task { await runAction(key: key, values: values) }
                    }
                    .font(.subheadline.weight(.medium))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!isEnabled)
                }
            } else {
                Button {
                    Task { await runAction(key: key, values: values) }
                } label: {
                    HStack(spacing: 12) {
                        Text(displayLabel)
                            .foregroundStyle(isEnabled ? .primary : .secondary)
                        Spacer()
                        Image(systemName: iconName)
                            .font(.subheadline)
                            .foregroundStyle(
                                isEnabled ? AnyShapeStyle(TintShapeStyle.tint) : AnyShapeStyle(Color.secondary)
                            )
                    }
                }
                .disabled(!isEnabled)
                .accessibilityLabel(displayLabel)
            }

        case "info", "readonly", "text_info":
            LabeledContent(label, value: entry["value"]?.stringValue ?? values[key]?.stringValue ?? "")

        default:
            let currentValue = values[key]?.stringValue ?? entry["default"]?.stringValue ?? ""
            let displaySubtitle = isSecret
                ? (currentValue.isEmpty ? "未设置" : "已设置")
                : (currentValue.isEmpty ? "未设置" : currentValue)

            Button {
                editingDraft = isSecret ? "" : currentValue
                editingField = EditingTextField(
                    id: key,
                    key: key,
                    label: label,
                    isSecret: isSecret,
                    isAddress: isAddress,
                    declaration: entry
                )
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(label)
                            .foregroundStyle(isEnabled ? .primary : .secondary)
                        Text(displaySubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer()
                    Image(systemName: "pencil")
                        .font(.subheadline)
                        .foregroundStyle(
                            isEnabled ? AnyShapeStyle(TintShapeStyle.tint) : AnyShapeStyle(Color.secondary)
                        )
                }
            }
            .disabled(!isEnabled)
            .accessibilityLabel("编辑 \(label)")
        }
    }

    private func initializeIfNeeded() async {
        guard viewModel == nil else { return }
        viewModel = SourcesViewModel(sourceRepository: container.sourceRepository)
    }

    private func loadSettings() async {
        await initializeIfNeeded()
        guard let viewModel else { return }
        isLoadingSettings = true
        defer { isLoadingSettings = false }
        await viewModel.load()
        if let updated = await viewModel.sources.first(where: { $0.manifest.id == sourceId }) {
            source = updated
        }
        guard source.enabled else {
            declarations = []
            values = [:]
            errorMessage = nil
            return
        }
        do {
            try await viewModel.loadSettings(sourceId: sourceId)
            declarations = await viewModel.selectedSettingDeclarations
            values = await viewModel.selectedSettings
            errorMessage = nil
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func setEnabled(_ enabled: Bool) async {
        await initializeIfNeeded()
        guard let viewModel else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await viewModel.setEnabled(sourceId: sourceId, enabled: enabled)
            if let updated = await viewModel.sources.first(where: { $0.manifest.id == sourceId }) {
                source = updated
            }
            if source.enabled {
                try await viewModel.loadSettings(sourceId: sourceId)
                declarations = await viewModel.selectedSettingDeclarations
                values = await viewModel.selectedSettings
            } else {
                declarations = []
                values = [:]
            }
            errorMessage = nil
            onSourceUpdated?()
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func saveSetting(key: String, value: JSONValue?) async {
        await initializeIfNeeded()
        guard let viewModel else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await viewModel.saveSetting(sourceId: sourceId, key: key, value: value)
            try? await viewModel.loadSettings(sourceId: sourceId)
            declarations = await viewModel.selectedSettingDeclarations
            values = await viewModel.selectedSettings
            errorMessage = nil
        } catch {
            showStatus("\(error)", kind: .warning)
        }
    }

    private func runAction(key: String, values: [String: JSONValue]) async {
        await initializeIfNeeded()
        guard let viewModel else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let result = try await viewModel.runAction(sourceId: sourceId, key: key, values: values)
            try await viewModel.loadSettings(sourceId: sourceId)
            declarations = await viewModel.selectedSettingDeclarations
            self.values = await viewModel.selectedSettings
            errorMessage = nil
            if let message = result.objectValue?["message"]?.stringValue ?? result.stringValue,
                !message.isEmpty
            {
                let isFailure = message.contains("失败") || message.contains("错误") || message.contains("异常")
                showStatus(message, kind: isFailure ? .warning : .info)
            }
        } catch {
            try? await viewModel.loadSettings(sourceId: sourceId)
            declarations = await viewModel.selectedSettingDeclarations
            self.values = await viewModel.selectedSettings
            showStatus("\(error)", kind: .warning)
        }
    }

    private func removeSource() async {
        await initializeIfNeeded()
        guard let viewModel else { return }
        isBusy = true
        defer { isBusy = false }
        let removedName = source.manifest.name
        do {
            try await viewModel.remove(sourceId: sourceId)
            onSourceRemoved?(removedName)
            dismiss()
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func commitTextEdit(_ field: EditingTextField) {
        do {
            let normalized = try SourceConstraints.normalizeSourceSetting(field.declaration, value: .string(editingDraft))
            editingField = nil
            Task { await saveSetting(key: field.key, value: normalized ?? .string(editingDraft)) }
        } catch {
            editingField = nil
            showStatus("\(error)", kind: .warning)
        }
    }

    private func showStatus(_ message: String, kind: SourceStatusToast.Kind = .info) {
        statusToastTask?.cancel()
        statusToast = SourceStatusToast(message: message, kind: kind)
        statusToastTask = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            statusToast = nil
        }
    }

    private func dismissStatusToast() {
        statusToastTask?.cancel()
        statusToastTask = nil
        statusToast = nil
    }
}

// MARK: - SourceLoginView

/// Credential login form for a comic source, with optional registration WebView entry.
public struct SourceLoginView: View {
    @Environment(\.dismiss) private var dismiss

    public let sourceName: String
    public let registrationURL: URL?
    public let onLogin: (String, String) async throws -> Void

    @State private var username: String = ""
    @State private var password: String = ""
    @State private var showPassword: Bool = false
    @State private var isSubmitting: Bool = false
    @State private var errorMessage: String?
    @State private var showRegistrationSheet: Bool = false

    public init(
        sourceName: String,
        registrationURL: URL? = nil,
        onLogin: @escaping (String, String) async throws -> Void
    ) {
        self.sourceName = sourceName
        self.registrationURL = registrationURL
        self.onLogin = onLogin
    }

    public var body: some View {
        Form {
            Section {
                TextField("账号 / 邮箱", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                HStack {
                    if showPassword {
                        TextField("密码", text: $password)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else {
                        SecureField("密码", text: $password)
                    }
                    Button {
                        showPassword.toggle()
                    } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(showPassword ? "隐藏密码" : "显示密码")
                }
            } header: {
                Text(sourceName)
            }

            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                }
            }

            if registrationURL != nil {
                Section {
                    Button {
                        showRegistrationSheet = true
                    } label: {
                        Label("创建账号", systemImage: "person.badge.plus")
                    }
                }
            }
        }
        .navigationTitle("登录")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Button {
                Task { await submit() }
            } label: {
                if isSubmitting {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                } else {
                    Text("登录")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(username.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty || isSubmitting)
            .padding(16)
            .background(.bar)
        }
        .sheet(isPresented: $showRegistrationSheet) {
            if let registrationURL {
                NavigationStack {
                    SourceWebViewSheet(
                        options: WebViewOpenOptions(url: registrationURL.absoluteString, title: "创建账号"),
                        onComplete: { _, _, _ in showRegistrationSheet = false },
                        onCancel: { _ in showRegistrationSheet = false }
                    )
                }
            }
        }
    }

    private func submit() async {
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }
        do {
            try await onLogin(username.trimmingCharacters(in: .whitespaces), password)
            dismiss()
        } catch {
            errorMessage = "\(error)"
        }
    }
}

// MARK: - SourceWebViewSheet

/// Ephemeral `WKWebView` sheet backed by `WKWebsiteDataStore.nonPersistent()`,
/// polling `completionScript`, extracting cookies & UA, and wiping data on dismiss.
public struct SourceWebViewSheet: View {
    @Environment(\.dismiss) private var dismiss

    public let options: WebViewOpenOptions
    public let onComplete: (WKWebView?, [String: JSONValue]?, String) -> Void
    public let onCancel: (WKWebView?) -> Void

    @State private var webViewRef: WKWebView?
    @State private var canGoBack: Bool = false
    @State private var pageTitle: String = ""
    @State private var currentAuthority: String = ""
    @State private var isCompleted: Bool = false

    public init(
        options: WebViewOpenOptions,
        onComplete: @escaping (WKWebView?, [String: JSONValue]?, String) -> Void,
        onCancel: @escaping (WKWebView?) -> Void
    ) {
        self.options = options
        self.onComplete = onComplete
        self.onCancel = onCancel
    }

    public var body: some View {
        EphemeralWKWebView(
            options: options,
            onWebViewCreated: { webView in
                webViewRef = webView
            },
            onStateChanged: { title, url, back in
                pageTitle = title
                currentAuthority = url?.host ?? ""
                canGoBack = back
            },
            onCompletionScriptMatched: { result in
                guard !isCompleted else { return }
                isCompleted = true
                onComplete(webViewRef, result, webViewRef?.url?.absoluteString ?? options.url)
            }
        )
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    guard !isCompleted else { return }
                    isCompleted = true
                    onCancel(webViewRef)
                } label: {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("关闭")
            }

            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(options.title ?? (pageTitle.isEmpty ? "网页" : pageTitle))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if !currentAuthority.isEmpty {
                        Text(currentAuthority)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    webViewRef?.goBack()
                } label: {
                    Image(systemName: "chevron.backward")
                }
                .disabled(!canGoBack)
                .accessibilityLabel("后退")

                Button {
                    webViewRef?.reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("刷新")

                Button("完成") {
                    guard !isCompleted else { return }
                    isCompleted = true
                    onComplete(webViewRef, nil, webViewRef?.url?.absoluteString ?? options.url)
                }
                .fontWeight(.semibold)
                .disabled(isCompleted)
            }
        }
        .onDisappear {
            if !isCompleted {
                isCompleted = true
                onCancel(webViewRef)
            }
        }
    }
}

private struct EphemeralWKWebView: UIViewRepresentable {
    let options: WebViewOpenOptions
    let onWebViewCreated: (WKWebView) -> Void
    let onStateChanged: (String, URL?, Bool) -> Void
    let onCompletionScriptMatched: ([String: JSONValue]?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            completionScript: options.completionScript,
            onStateChanged: onStateChanged,
            onCompletionScriptMatched: onCompletionScriptMatched
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewSourceSession.makeEphemeralConfiguration()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        context.coordinator.startPolling(webView: webView)
        onWebViewCreated(webView)
        if let url = URL(string: options.url),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https"
        {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.stopPolling()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private let completionScript: String?
        private let onStateChanged: (String, URL?, Bool) -> Void
        private let onCompletionScriptMatched: ([String: JSONValue]?) -> Void
        private var pollTimer: Timer?
        private var didComplete = false

        init(
            completionScript: String?,
            onStateChanged: @escaping (String, URL?, Bool) -> Void,
            onCompletionScriptMatched: @escaping ([String: JSONValue]?) -> Void
        ) {
            self.completionScript = completionScript
            self.onStateChanged = onStateChanged
            self.onCompletionScriptMatched = onCompletionScriptMatched
        }

        func startPolling(webView: WKWebView) {
            guard let script = completionScript, !script.isEmpty else { return }
            pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self, weak webView] _ in
                Task { @MainActor in
                    guard let self, let webView, !self.didComplete else { return }
                    if let raw = try? await webView.evaluateJavaScript(script) {
                        if let dict = raw as? [String: Any],
                            let data = try? JSONSerialization.data(withJSONObject: dict),
                            let parsed = try? JSONValue.parse(data: data),
                            let obj = parsed.objectValue
                        {
                            self.didComplete = true
                            self.stopPolling()
                            self.onCompletionScriptMatched(obj)
                        } else if let boolVal = raw as? Bool, boolVal {
                            self.didComplete = true
                            self.stopPolling()
                            self.onCompletionScriptMatched(nil)
                        }
                    }
                }
            }
        }

        func stopPolling() {
            pollTimer?.invalidate()
            pollTimer = nil
        }

        @MainActor
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            guard let scheme = navigationAction.request.url?.scheme?.lowercased() else {
                decisionHandler(.cancel)
                return
            }
            if scheme == "http" || scheme == "https" || scheme == "about" {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onStateChanged(webView.title ?? "", webView.url, webView.canGoBack)
        }
    }
}
