import OhoCore
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// MARK: - SourcesView

/// Manages installed JavaScript comic sources, install/replace via file importer, reorder, and inline settings.
public struct SourcesView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: SourcesViewModel?
    @State private var sources: [InstalledSource] = []
    @State private var expandedSourceIds: Set<String> = []
    @State private var sourceSettingDeclarations: [String: [[String: JSONValue]]] = [:]
    @State private var sourceSettings: [String: [String: JSONValue]] = [:]
    @State private var errorMessage: String?
    @State private var statusMessage: String?
    @State private var statusToastTask: Task<Void, Never>?
    @State private var isLoading: Bool = false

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
                    "尚未安装漫画源",
                    systemImage: "puzzlepiece.extension",
                    description: Text("点击右上角导入 .js 格式的漫画源脚本。")
                )
            }
        }
        .overlay(alignment: .bottom) {
            if let statusMessage {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.tint)
                    Text(statusMessage)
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
                .onTapGesture {
                    dismissStatusToast()
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: statusMessage)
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
        let sourceId = source.manifest.id
        let isExpanded = expandedSourceIds.contains(sourceId)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    guard source.enabled else { return }
                    Task { await toggleExpanded(sourceId) }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(source.enabled ? .secondary : .quaternary)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(source.manifest.name)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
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
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                Toggle(
                    "",
                    isOn: Binding(
                        get: { source.enabled },
                        set: { next in
                            Task { await setEnabled(sourceId: sourceId, enabled: next) }
                        }
                    )
                )
                .labelsHidden()

                Button(role: .destructive) {
                    pendingDeleteSource = source
                    showDeleteConfirm = true
                } label: {
                    Image(systemName: "trash")
                        .font(.subheadline)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("删除 \(source.manifest.name)")
            }

            if isExpanded {
                SourceSettingsSection(
                    source: source,
                    declarations: sourceSettingDeclarations[sourceId] ?? [],
                    values: sourceSettings[sourceId] ?? [:],
                    onSaveSetting: { key, value in
                        Task { await saveSetting(sourceId: sourceId, key: key, value: value) }
                    },
                    onRunAction: { key, values in
                        Task { await runAction(sourceId: sourceId, key: key, values: values) }
                    }
                )
                .padding(.top, 4)
            }
        }
        .padding(.vertical, 4)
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

    private func toggleExpanded(_ sourceId: String) async {
        if expandedSourceIds.contains(sourceId) {
            expandedSourceIds.remove(sourceId)
            return
        }
        expandedSourceIds.insert(sourceId)
        guard let viewModel else { return }
        do {
            try await viewModel.loadSettings(sourceId: sourceId)
            sourceSettingDeclarations[sourceId] = await viewModel.selectedSettingDeclarations
            sourceSettings[sourceId] = await viewModel.selectedSettings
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
            if expandedSourceIds.contains(sourceId) {
                try? await viewModel.loadSettings(sourceId: sourceId)
                sourceSettingDeclarations[sourceId] = await viewModel.selectedSettingDeclarations
                sourceSettings[sourceId] = await viewModel.selectedSettings
            }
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
            expandedSourceIds.remove(sourceId)
            sourceSettingDeclarations.removeValue(forKey: sourceId)
            sourceSettings.removeValue(forKey: sourceId)
            sources = await viewModel.sources
            showStatus("已删除漫画源")
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func saveSetting(sourceId: String, key: String, value: JSONValue?) async {
        guard let viewModel else { return }
        do {
            try await viewModel.saveSetting(sourceId: sourceId, key: key, value: value)
            sourceSettings[sourceId] = await viewModel.selectedSettings
            errorMessage = nil
            showStatus("设置已保存")
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func runAction(sourceId: String, key: String, values: [String: JSONValue]) async {
        guard let viewModel else { return }
        do {
            let result = try await viewModel.runAction(sourceId: sourceId, key: key, values: values)
            try await viewModel.loadSettings(sourceId: sourceId)
            sourceSettingDeclarations[sourceId] = await viewModel.selectedSettingDeclarations
            sourceSettings[sourceId] = await viewModel.selectedSettings
            errorMessage = nil
            let message =
                result.objectValue?["message"]?.stringValue
                ?? result.stringValue
                ?? "操作已完成"
            showStatus(message)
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
            showStatus("已安装「\(manifest.name)」v\(manifest.version)")
            errorMessage = nil
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func showStatus(_ message: String) {
        statusToastTask?.cancel()
        statusMessage = message
        statusToastTask = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            statusMessage = nil
        }
    }

    private func dismissStatusToast() {
        statusToastTask?.cancel()
        statusToastTask = nil
        statusMessage = nil
    }
}

// MARK: - SourceSettingsSection

/// Renders inline runtime-declared settings (`textfield`, `secret`, `switch`, `dropdown`, `button`).
public struct SourceSettingsSection: View {
    public let source: InstalledSource
    public let declarations: [[String: JSONValue]]
    public let values: [String: JSONValue]
    public let onSaveSetting: (String, JSONValue?) -> Void
    public let onRunAction: (String, [String: JSONValue]) -> Void

    @State private var draftText: [String: String] = [:]

    public init(
        source: InstalledSource,
        declarations: [[String: JSONValue]] = [],
        values: [String: JSONValue],
        onSaveSetting: @escaping (String, JSONValue?) -> Void,
        onRunAction: @escaping (String, [String: JSONValue]) -> Void
    ) {
        self.source = source
        self.declarations = declarations
        self.values = values
        self.onSaveSetting = onSaveSetting
        self.onRunAction = onRunAction
    }

    private var entries: [[String: JSONValue]] {
        if !declarations.isEmpty {
            return declarations
        }
        return source.manifest.json["settings"]?.arrayValue?.compactMap(\.objectValue) ?? []
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !source.enabled && entries.isEmpty {
                Text("启用漫画源后可查看和修改设置")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if entries.isEmpty {
                Text("此漫画源无额外设置")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                    settingRow(entry)
                }
            }
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private func settingRow(_ entry: [String: JSONValue]) -> some View {
        let key = entry["key"]?.stringValue ?? ""
        let label = entry["label"]?.stringValue ?? key
        let type = entry["type"]?.stringValue ?? "textfield"
        let isSecret = type == "secret" || (entry["secret"]?.boolValue == true)
        let isAddress = entry["address"] != nil

        switch type {
        case "switch", "toggle":
            Toggle(
                label,
                isOn: Binding(
                    get: { values[key]?.boolValue ?? entry["default"]?.boolValue ?? false },
                    set: { onSaveSetting(key, .bool($0)) }
                )
            )
            .font(.subheadline)

        case "dropdown", "select":
            let options = entry["options"]?.arrayValue?.compactMap(\.objectValue) ?? []
            Picker(
                label,
                selection: Binding(
                    get: { values[key]?.stringValue ?? entry["default"]?.stringValue ?? "" },
                    set: { onSaveSetting(key, .string($0)) }
                )
            ) {
                ForEach(Array(options.enumerated()), id: \.offset) { _, opt in
                    let value = opt["value"]?.stringValue ?? ""
                    let title = opt["label"]?.stringValue ?? value
                    Text(title).tag(value)
                }
            }
            .font(.subheadline)

        case "button", "action":
            let actionLabel = entry["actionLabel"]?.stringValue ?? label
            let isEnabled = entry["enabled"]?.boolValue ?? true
            HStack {
                Text(label)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                Spacer()
                Button(actionLabel) {
                    onRunAction(key, values)
                }
                .font(.caption.weight(.medium))
                .buttonStyle(.bordered)
                .disabled(!isEnabled)
            }

        case "info", "readonly", "text_info":
            LabeledContent(label, value: entry["value"]?.stringValue ?? values[key]?.stringValue ?? "")
                .font(.subheadline)

        default:
            let isEnabled = entry["enabled"]?.boolValue ?? true
            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    if isSecret {
                        SecureField(label, text: textBinding(for: key))
                            .textFieldStyle(.roundedBorder)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.subheadline)
                            .disabled(!isEnabled)
                    } else {
                        TextField(label, text: textBinding(for: key))
                            .textFieldStyle(.roundedBorder)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(isAddress ? .URL : .default)
                            .font(.subheadline)
                            .disabled(!isEnabled)
                    }
                    Button("保存") {
                        onSaveSetting(key, .string(draftText[key] ?? values[key]?.stringValue ?? ""))
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.bordered)
                    .disabled(!isEnabled)
                }
            }
        }
    }

    private func textBinding(for key: String) -> Binding<String> {
        Binding(
            get: { draftText[key] ?? values[key]?.stringValue ?? "" },
            set: { draftText[key] = $0 }
        )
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
        let store = uiView.configuration.websiteDataStore
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        store.removeData(ofTypes: types, modifiedSince: .distantPast) {}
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
