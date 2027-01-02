import OhoCore
import SwiftUI

// MARK: - Source Filter Groups & Comic Filter Options

/// Renders source-declared `SearchFilter` groups as justified chip rows (matching Flutter's `SourceFilterGroups`).
struct SourceFilterGroupsView: View {
    let filters: [SearchFilter]
    let values: [String: JSONValue]
    let onChanged: (String, JSONValue) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(filters, id: \.key) { filter in
                VStack(alignment: .leading, spacing: 8) {
                    Text(filter.label)
                        .font(.headline)
                    JustifiedFlowLayout(spacing: 8) {
                        ForEach(filter.options, id: \.value) { option in
                            let isSelected = isOptionSelected(filter: filter, optionValue: option.value)
                            Button {
                                toggleOption(filter: filter, optionValue: option.value)
                            } label: {
                                Text(option.label)
                                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                    .lineLimit(1)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .frame(minWidth: 0, maxWidth: .infinity)
                                    .background(
                                        Capsule()
                                            .fill(
                                                isSelected
                                                    ? AnyShapeStyle(TintShapeStyle.tint)
                                                    : AnyShapeStyle(Color(.secondarySystemFill))
                                            )
                                    )
                                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                            }
                            .buttonStyle(.plain)
                            .disabled(!filter.enabled)
                            .opacity(filter.enabled ? 1 : 0.5)
                        }
                    }
                }
            }
        }
    }

    private func isOptionSelected(filter: SearchFilter, optionValue: String) -> Bool {
        if filter.multiple {
            let current = (values[filter.key] ?? filter.defaultValue)?.arrayValue?.compactMap(\.stringValue) ?? []
            return current.contains(optionValue)
        } else {
            let current = (values[filter.key] ?? filter.defaultValue)?.stringValue
            return current == optionValue
        }
    }

    private func toggleOption(filter: SearchFilter, optionValue: String) {
        if filter.multiple {
            var current = (values[filter.key] ?? filter.defaultValue)?.arrayValue?.compactMap(\.stringValue) ?? []
            if let index = current.firstIndex(of: optionValue) {
                current.remove(at: index)
            } else {
                current.append(optionValue)
            }
            onChanged(filter.key, .array(current.map { .string($0) }))
        } else {
            onChanged(filter.key, .string(optionValue))
        }
    }
}

/// Inline banner shown at the top of a filtered list (matching `ComicCommentsView`).
struct FilteredItemsBannerView: View {
    let count: Int
    let onTemporarilyDisable: () -> Void

    var body: some View {
        HStack {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .foregroundStyle(.secondary)
            Text("已过滤 \(count) 项")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("暂时关闭", action: onTemporarilyDisable)
                .font(.caption)
        }
    }
}

/// Renders local search-filter toggle, optional match count, and direct link to search filter settings.
struct ComicFilterOptionsView: View {
    @Binding var enabled: Bool
    /// `nil` while the draft toggle no longer matches the currently applied state or when hidden.
    let matchCount: Int?
    var showsSettingsLink: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("过滤")
                .font(.headline)
            Toggle("启用", isOn: $enabled)
            if let matchCount {
                Text(enabled ? "已过滤 \(matchCount) 项" : "未启用过滤")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if showsSettingsLink {
                NavigationLink(destination: SearchFilterSettingsView()) {
                    HStack {
                        Label("搜索过滤规则", systemImage: "line.3.horizontal.decrease.circle")
                            .font(.subheadline)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(.secondarySystemBackground))
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Source Filter Sheet

extension SearchFilter {
    /// Source-declared site-filter bypass controls belong in the filter sheet rather than search conditions.
    var isFilterSheetGroup: Bool {
        key == "bypassSiteFilters"
    }
}

/// Sheet rendering local filter controls (at top) and source-declared `SearchFilter` chip groups.
struct SourceFilterSheet: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    let filters: [SearchFilter]
    let initialValues: [String: JSONValue]
    var showsLocalFilterToggle: Bool = true
    var initialLocalFilterEnabled: Bool = true
    var matchCount: Int = 0
    var showsMatchCount: Bool = true
    let onApply: ([String: JSONValue], Bool) -> Void

    @State private var values: [String: JSONValue] = [:]
    @State private var localFilterEnabled = true

    init(
        title: String = "筛选与排序",
        filters: [SearchFilter],
        initialValues: [String: JSONValue],
        showsLocalFilterToggle: Bool = true,
        initialLocalFilterEnabled: Bool = true,
        matchCount: Int = 0,
        showsMatchCount: Bool = true,
        onApply: @escaping ([String: JSONValue], Bool) -> Void
    ) {
        self.title = title
        self.filters = filters
        self.initialValues = initialValues
        self.showsLocalFilterToggle = showsLocalFilterToggle
        self.initialLocalFilterEnabled = initialLocalFilterEnabled
        self.matchCount = matchCount
        self.showsMatchCount = showsMatchCount
        self.onApply = onApply
        self._values = State(initialValue: initialValues)
        self._localFilterEnabled = State(initialValue: initialLocalFilterEnabled)
    }

    init(
        title: String = "筛选与排序",
        filters: [SearchFilter],
        values: [String: JSONValue],
        onApply: @escaping ([String: JSONValue]) -> Void
    ) {
        self.title = title
        self.filters = filters
        self.initialValues = values
        self.showsLocalFilterToggle = false
        self.initialLocalFilterEnabled = true
        self.matchCount = 0
        self.showsMatchCount = false
        self.onApply = { updated, _ in onApply(updated) }
        self._values = State(initialValue: values)
        self._localFilterEnabled = State(initialValue: true)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if showsLocalFilterToggle {
                        ComicFilterOptionsView(
                            enabled: $localFilterEnabled,
                            matchCount: showsMatchCount && localFilterEnabled == initialLocalFilterEnabled
                                ? matchCount : nil
                        )
                    }

                    if !filters.isEmpty {
                        let orderedFilters =
                            filters.filter(\.isFilterSheetGroup) + filters.filter { !$0.isFilterSheetGroup }
                        SourceFilterGroupsView(
                            filters: orderedFilters,
                            values: values,
                            onChanged: { key, value in
                                values[key] = value
                            }
                        )
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(.systemBackground))
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        onApply(values, localFilterEnabled)
                        dismiss()
                    }
                }
                if filters.contains(where: \.enabled) {
                    ToolbarItem(placement: .bottomBar) {
                        Button("重置") {
                            for filter in filters where filter.enabled {
                                values.removeValue(forKey: filter.key)
                                if let def = filter.defaultValue {
                                    values[filter.key] = def
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Comic Seek Sheet

/// Sheet supporting `timeOffset`, `date`, and `identifier` cursor-seek requests.
struct ComicSeekSheet: View {
    @Environment(\.dismiss) private var dismiss

    let capabilities: ComicSeekCapabilities
    var anchor: String = ""
    let onSeek: (ComicSeekRequest) -> Void

    @State private var selectedKind = ""
    @State private var selectedDirection = ""
    @State private var offsetValue = 1
    @State private var selectedUnit = "day"
    @State private var selectedDate = Date()
    @State private var identifierText = ""
    @State private var errorMessage: String?

    private var activeType: ComicSeekType? {
        capabilities.types.first { $0.kind == selectedKind } ?? capabilities.types.first
    }

    var body: some View {
        NavigationStack {
            Form {
                if capabilities.types.count > 1 {
                    Section("定位方式") {
                        Picker("类型", selection: $selectedKind) {
                            ForEach(capabilities.types, id: \.kind) { type in
                                Text(type.label ?? defaultKindLabel(type.kind)).tag(type.kind)
                            }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: selectedKind) { _, _ in
                            syncDefaultsForType()
                        }
                    }
                }

                if let activeType {
                    Section("方向") {
                        Picker("方向", selection: $selectedDirection) {
                            ForEach(activeType.directions, id: \.self) { dir in
                                Text(capabilities.directions[dir] ?? dir).tag(dir)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    Section("目标值") {
                        switch activeType.kind {
                        case "timeOffset":
                            Stepper("数量：\(offsetValue)", value: $offsetValue, in: 1...365)
                            Picker("单位", selection: $selectedUnit) {
                                ForEach(activeType.units, id: \.self) { unit in
                                    Text(unitLabel(unit)).tag(unit)
                                }
                            }
                        case "date":
                            DatePicker("日期", selection: $selectedDate, displayedComponents: .date)
                        case "identifier":
                            TextField(
                                activeType.format == "digits" ? "输入数字 ID" : "输入标识",
                                text: $identifierText
                            )
                            .keyboardType(activeType.format == "digits" ? .numberPad : .default)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        default:
                            Text("不支持的定位类型：\(activeType.kind)")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("跳转定位")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("跳转") { submit() }
                }
            }
            .onAppear {
                selectedKind = capabilities.types.first?.kind ?? ""
                syncDefaultsForType()
            }
        }
    }

    private func syncDefaultsForType() {
        guard let activeType else { return }
        if !activeType.directions.contains(selectedDirection) {
            selectedDirection = activeType.directions.first ?? ""
        }
        if activeType.kind == "timeOffset" && !activeType.units.contains(selectedUnit) {
            selectedUnit = activeType.units.first ?? "day"
        }
    }

    private func submit() {
        guard let activeType else { return }
        errorMessage = nil
        do {
            let value: JSONValue
            let unit: String?
            switch activeType.kind {
            case "timeOffset":
                value = .int(Int64(offsetValue))
                unit = selectedUnit
            case "date":
                let formatter = DateFormatter()
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.timeZone = TimeZone(secondsFromGMT: 0)
                formatter.dateFormat = "yyyy-MM-dd"
                value = .string(formatter.string(from: selectedDate))
                unit = nil
            case "identifier":
                let trimmed = identifierText.trimmingCharacters(in: .whitespacesAndNewlines)
                if activeType.format == "digits", !SourceConstraints.matchesRegex(trimmed, pattern: #"^[0-9]+$"#) {
                    errorMessage = "请输入纯数字标识"
                    return
                }
                value = .string(trimmed)
                unit = nil
            default:
                errorMessage = "不支持的定位类型"
                return
            }

            let request = try ComicSeekRequest(
                anchor: anchor,
                kind: activeType.kind,
                value: value,
                direction: selectedDirection,
                unit: unit
            )
            onSeek(request)
            dismiss()
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func defaultKindLabel(_ kind: String) -> String {
        switch kind {
        case "timeOffset": return "时间偏移"
        case "date": return "日期"
        case "identifier": return "标识"
        default: return kind
        }
    }

    private func unitLabel(_ unit: String) -> String {
        switch unit {
        case "day": return "天"
        case "week": return "周"
        case "month": return "月"
        case "year": return "年"
        default: return unit
        }
    }
}
