import OhoCore
import SwiftUI
import UniformTypeIdentifiers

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
        .navigationTitle(source.manifest.name)
        .logError(errorMessage, tag: "source", to: container.appLog)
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

        case "multiselect":
            let options = entry["options"]?.arrayValue?.compactMap(\.objectValue) ?? []
            let selected =
                values[key]?.arrayValue?.compactMap(\.stringValue)
                ?? entry["default"]?.arrayValue?.compactMap(\.stringValue)
                ?? []
            let summary = multiselectSummary(options: options, selected: selected)

            NavigationLink {
                SourceMultiselectSettingView(
                    title: label,
                    options: options,
                    initialSelection: selected,
                    isEnabled: isEnabled
                ) { next in
                    await saveSetting(key: key, value: .array(next.map { .string($0) }))
                }
            } label: {
                HStack(spacing: 12) {
                    Text(label)
                        .foregroundStyle(isEnabled ? .primary : .secondary)
                    Spacer()
                    Text(summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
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

    @discardableResult
    private func saveSetting(key: String, value: JSONValue?) async -> Bool {
        await initializeIfNeeded()
        guard let viewModel else { return false }
        isBusy = true
        defer { isBusy = false }
        do {
            try await viewModel.saveSetting(sourceId: sourceId, key: key, value: value)
            try? await viewModel.loadSettings(sourceId: sourceId)
            declarations = await viewModel.selectedSettingDeclarations
            values = await viewModel.selectedSettings
            errorMessage = nil
            return true
        } catch {
            showStatus("\(error)", kind: .warning)
            return false
        }
    }

    private func multiselectSummary(options: [[String: JSONValue]], selected: [String]) -> String {
        let selectedSet = Set(selected)
        let labels = options.compactMap { opt -> String? in
            guard let value = opt["value"]?.stringValue, selectedSet.contains(value) else { return nil }
            return opt["label"]?.stringValue ?? value
        }
        if labels.isEmpty {
            return "未选择"
        }
        if !options.isEmpty && labels.count == options.count {
            return "全部"
        }
        if labels.count <= 2 {
            return labels.joined(separator: "、")
        }
        return "已选 \(labels.count) 项"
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

    private func showStatus(_ message: String, kind: AppNotification.Kind = .info) {
        container.notifications.notify(message, kind: kind)
    }
}

private struct SourceMultiselectSettingView: View {
    let title: String
    let options: [[String: JSONValue]]
    let isEnabled: Bool
    let onSave: ([String]) async -> Bool

    @State private var selected: Set<String>
    @State private var isSaving: Bool = false

    init(
        title: String,
        options: [[String: JSONValue]],
        initialSelection: [String],
        isEnabled: Bool,
        onSave: @escaping ([String]) async -> Bool
    ) {
        self.title = title
        self.options = options
        self.isEnabled = isEnabled
        self.onSave = onSave
        self._selected = State(initialValue: Set(initialSelection))
    }

    private var orderedOptionValues: [String] {
        options.compactMap { $0["value"]?.stringValue }
    }

    var body: some View {
        List {
            ForEach(Array(options.enumerated()), id: \.offset) { _, opt in
                let value = opt["value"]?.stringValue ?? ""
                let optionLabel = opt["label"]?.stringValue ?? value
                let isSelected = selected.contains(value)

                Button {
                    toggle(value)
                } label: {
                    HStack(spacing: 12) {
                        Text(optionLabel)
                            .foregroundStyle(isEnabled ? .primary : .secondary)
                        Spacer()
                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(TintShapeStyle.tint)
                        }
                    }
                }
                .disabled(!isEnabled || isSaving)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func toggle(_ value: String) {
        guard !value.isEmpty else { return }
        let previous = selected
        var next = selected
        if next.contains(value) {
            next.remove(value)
        } else {
            next.insert(value)
        }
        selected = next
        let ordered = orderedOptionValues.filter { next.contains($0) }
        isSaving = true
        Task {
            let ok = await onSave(ordered)
            if !ok {
                selected = previous
            }
            isSaving = false
        }
    }
}
