import OhoCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Navigation Routes

/// All push navigation destinations across the app's `NavigationStack`s.
enum OhoRoute: Hashable {
    case comicDetail(ComicSummary)
    case comicCover(ComicSummary)
    case comicComments(ComicSummary)
    case reader(ReaderRoutePayload)
    case search(SearchRoutePayload)
    case settings
    case homeDestination(HomeCard)
    case downloads(ComicIdentity?)
    case localChapters(ComicIdentity)
    case categoryList(CategoryEntry)
    case sourceLogin(String)
    case chapterDownload(ComicDetails)
    case sources
    case backup
    case diagnostics
}

struct ReaderRoutePayload: Hashable {
    let comic: ComicSummary
    let chapters: [ChapterInfo]
    let initialChapterId: String?
    let initialPageIndex: Int
    let isOffline: Bool

    init(
        comic: ComicSummary,
        chapters: [ChapterInfo] = [],
        initialChapterId: String? = nil,
        initialPageIndex: Int = 0,
        isOffline: Bool = false
    ) {
        self.comic = comic
        self.chapters = chapters
        self.initialChapterId = initialChapterId
        self.initialPageIndex = initialPageIndex
        self.isOffline = isOffline
    }
}

struct SearchRoutePayload: Hashable {
    let query: String
    let sourceId: String?

    init(query: String = "", sourceId: String? = nil) {
        self.query = query
        self.sourceId = sourceId
    }
}

// MARK: - Theme Mapping

enum OhoTheme {
    static func colorScheme(for appearance: ThemeAppearance) -> ColorScheme? {
        switch appearance {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil
        }
    }

    static func accentColor(for palette: ThemePalette) -> Color {
        switch palette {
        case .dynamicColors: return Color.accentColor
        case .pink: return Color(red: 0.91, green: 0.12, blue: 0.39)
        case .red: return Color(red: 0.90, green: 0.22, blue: 0.21)
        case .orange: return Color(red: 0.96, green: 0.49, blue: 0.00)
        case .amber: return Color(red: 1.00, green: 0.70, blue: 0.00)
        case .yellow: return Color(red: 0.92, green: 0.76, blue: 0.00)
        case .lime: return Color(red: 0.69, green: 0.76, blue: 0.16)
        case .lightGreen: return Color(red: 0.49, green: 0.70, blue: 0.26)
        case .green: return Color(red: 0.22, green: 0.56, blue: 0.24)
        case .teal: return Color(red: 0.00, green: 0.59, blue: 0.53)
        case .cyan: return Color(red: 0.00, green: 0.67, blue: 0.76)
        case .lightBlue: return Color(red: 0.01, green: 0.61, blue: 0.90)
        case .blue: return Color(red: 0.13, green: 0.59, blue: 0.95)
        case .indigo: return Color(red: 0.25, green: 0.32, blue: 0.71)
        case .purple: return Color(red: 0.56, green: 0.14, blue: 0.67)
        case .deepPurple: return Color(red: 0.40, green: 0.23, blue: 0.72)
        case .blueGrey: return Color(red: 0.38, green: 0.49, blue: 0.55)
        case .brown: return Color(red: 0.47, green: 0.33, blue: 0.28)
        case .grey: return Color(red: 0.46, green: 0.46, blue: 0.46)
        }
    }
}

// MARK: - Activity Share Sheet

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Document Picker Sheet

/// Native `UIDocumentPickerViewController` wrapper supporting files and folders reliably on iOS.
public struct DocumentPickerSheet: UIViewControllerRepresentable {
    public let contentTypes: [UTType]
    public var allowsMultipleSelection: Bool
    public let onPick: ([URL]) -> Void
    public let onCancel: () -> Void

    public init(
        contentTypes: [UTType],
        allowsMultipleSelection: Bool = false,
        onPick: @escaping ([URL]) -> Void,
        onCancel: @escaping () -> Void = {}
    ) {
        self.contentTypes = contentTypes
        self.allowsMultipleSelection = allowsMultipleSelection
        self.onPick = onPick
        self.onCancel = onCancel
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    public func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let controller = UIDocumentPickerViewController(
            forOpeningContentTypes: contentTypes,
            asCopy: false
        )
        controller.allowsMultipleSelection = allowsMultipleSelection
        controller.delegate = context.coordinator
        return controller
    }

    public func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    public final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onPick: ([URL]) -> Void
        private let onCancel: () -> Void

        init(onPick: @escaping ([URL]) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        public func documentPicker(
            _ controller: UIDocumentPickerViewController,
            didPickDocumentsAt urls: [URL]
        ) {
            onPick(urls)
        }

        public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}

// MARK: - Comic Cover Image

/// Async cover loader backed by `OhoAppContainer.comicRepository.cover(for:)`.
struct ComicCoverImageView: View {
    @EnvironmentObject private var container: OhoAppContainer

    let comic: ComicSummary
    var width: CGFloat? = 96
    var height: CGFloat? = 128
    var cornerRadius: CGFloat = 8

    @State private var image: UIImage?
    @State private var isLoading = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color(.tertiarySystemFill))

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if isLoading {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: "book.closed")
                    .font(.title3)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color(.separator).opacity(0.35), lineWidth: 0.5)
        }
        .task(id: "\(comic.identity.key)::\(comic.coverUrl ?? "")") {
            await loadCover()
        }
    }

    private func loadCover() async {
        image = nil
        isLoading = true
        defer { isLoading = false }
        if let data = try? await container.comicRepository.cover(for: comic),
            let decoded = UIImage(data: data)
        {
            image = decoded
        }
    }
}

// MARK: - Comic Row View

/// Standard 96×128 comic list row matching `oho`'s layout with corner badges, tags, rating, and source badge.
struct ComicRowView: View {
    let comic: ComicSummary
    var subtitle: String? = nil
    var tags: [String] = []
    var rating: ComicRating? = nil
    var footer: String? = nil
    var sourceBadge: String? = nil
    var isFavorited: Bool = false
    var showFavoriteBadge: Bool = true
    var progressBadge: String? = nil
    var showProgressBadge: Bool = true
    var isSelecting: Bool = false
    var isSelected: Bool = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .padding(.top, 4)
            }

            coverWithBadges

            VStack(alignment: .leading, spacing: 5) {
                Text(comic.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                if let resolvedSubtitle = subtitle ?? firstAuthorText, !resolvedSubtitle.isEmpty {
                    Text(resolvedSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                let displayTags = tags.isEmpty ? extractedTags : tags
                if !displayTags.isEmpty {
                    adaptiveTagRow(displayTags)
                }

                if let rating = rating ?? extractedRating {
                    ratingView(rating)
                }

                Spacer(minLength: 0)

                HStack(alignment: .center, spacing: 6) {
                    if let footer, !footer.isEmpty {
                        Text(footer)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if let sourceBadge, !sourceBadge.isEmpty {
                        Text(sourceBadge)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(.secondarySystemFill), in: Capsule())
                            .lineLimit(1)
                    }
                }
            }
            .frame(minHeight: 128, alignment: .topLeading)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private var coverWithBadges: some View {
        ZStack {
            ComicCoverImageView(comic: comic, width: 96, height: 128, cornerRadius: 8)

            if showFavoriteBadge && isFavorited {
                VStack {
                    HStack {
                        Image(systemName: "bookmark.fill")
                            .font(.caption2)
                            .foregroundStyle(.white)
                            .padding(5)
                            .background(Color.accentColor.opacity(0.9), in: Circle())
                        Spacer()
                    }
                    Spacer()
                }
                .padding(4)
            }

            if showProgressBadge, let progressBadge, !progressBadge.isEmpty {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Text(progressBadge)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                .padding(4)
            }
        }
        .frame(width: 96, height: 128)
    }

    private func adaptiveTagRow(_ items: [String]) -> some View {
        HStack(spacing: 4) {
            ForEach(Array(items.prefix(4).enumerated()), id: \.offset) { _, tag in
                Text(tag)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 4))
                    .lineLimit(1)
            }
            if items.count > 4 {
                Text("+\(items.count - 4)")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func starSymbol(index: Int, normalized: Double) -> String {
        if Double(index) + 0.75 <= normalized {
            return "star.fill"
        } else if Double(index) + 0.25 <= normalized {
            return "star.leadinghalf.filled"
        } else {
            return "star"
        }
    }

    private func ratingView(_ rating: ComicRating) -> some View {
        let normalized = rating.max > 0 ? (rating.value / rating.max) * 5.0 : 0
        return HStack(spacing: 2) {
            ForEach(0..<5, id: \.self) { idx in
                Image(systemName: starSymbol(index: idx, normalized: normalized))
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
            }
            Text(String(format: "%.1f", rating.value))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            if let count = rating.count {
                Text("(\(count))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var firstAuthorText: String? {
        guard let field = comic.fields["authors"], !field.items.isEmpty else { return nil }
        let names = field.items.compactMap(\.text)
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    private var extractedTags: [String] {
        guard let field = comic.fields["tags"], !field.items.isEmpty else { return [] }
        return field.items.compactMap(\.text)
    }

    private var extractedRating: ComicRating? {
        comic.fields["rating"]?.items.compactMap(\.rating).first
    }
}

// MARK: - Pagination Bar

/// Prev / Page-jump or Cursor-seek trigger / Next pagination bar.
struct ComicPaginationBarView: View {
    let pagination: PaginationCursorState
    let onPrevious: () -> Void
    let onNext: () -> Void
    var onJumpPage: ((Int) -> Void)? = nil
    var onSeek: (() -> Void)? = nil

    @State private var showJumpAlert = false
    @State private var jumpText = ""

    init(
        pagination: PaginationCursorState,
        onPrevious: @escaping () -> Void,
        onNext: @escaping () -> Void,
        onJumpPage: ((Int) -> Void)? = nil,
        onSeek: (() -> Void)? = nil
    ) {
        self.pagination = pagination
        self.onPrevious = onPrevious
        self.onNext = onNext
        self.onJumpPage = onJumpPage
        self.onSeek = onSeek
    }

    init(
        state: PaginationCursorState,
        onPrevious: @escaping () -> Void,
        onNext: @escaping () -> Void,
        onJumpToPage: ((Int) -> Void)? = nil,
        onOpenSeek: (() -> Void)? = nil
    ) {
        self.pagination = state
        self.onPrevious = onPrevious
        self.onNext = onNext
        self.onJumpPage = onJumpToPage
        self.onSeek = onOpenSeek
    }

    private var isCursorMode: Bool {
        pagination.pagination == "cursor"
    }

    private var canGoPrevious: Bool {
        guard !pagination.isLoading else { return false }
        return isCursorMode ? pagination.prevCursor != nil : pagination.page > 1
    }

    private var canGoNext: Bool {
        guard !pagination.isLoading else { return false }
        return isCursorMode ? pagination.nextCursor != nil : pagination.hasMore
    }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onPrevious) {
                Label("上一页", systemImage: "chevron.left")
                    .labelStyle(.iconOnly)
                    .frame(width: 36, height: 32)
            }
            .buttonStyle(.bordered)
            .disabled(!canGoPrevious)

            Spacer()

            Button {
                if isCursorMode {
                    onSeek?()
                } else if onJumpPage != nil {
                    jumpText = "\(pagination.page)"
                    showJumpAlert = true
                }
            } label: {
                HStack(spacing: 6) {
                    if pagination.isLoading {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Text(centerLabel)
                        .font(.subheadline.monospacedDigit())
                    if isCursorMode && pagination.seek != nil && onSeek != nil {
                        Image(systemName: "slider.horizontal.3")
                            .font(.caption)
                    } else if !isCursorMode && onJumpPage != nil {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(pagination.isLoading || (isCursorMode && (pagination.seek == nil || onSeek == nil)))

            Spacer()

            Button(action: onNext) {
                Label("下一页", systemImage: "chevron.right")
                    .labelStyle(.iconOnly)
                    .frame(width: 36, height: 32)
            }
            .buttonStyle(.bordered)
            .disabled(!canGoNext)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) {
            Divider()
        }
        .alert("跳转到页码", isPresented: $showJumpAlert) {
            TextField("页码", text: $jumpText)
                .keyboardType(.numberPad)
            Button("取消", role: .cancel) {}
            Button("跳转") {
                if let page = Int(jumpText.trimmingCharacters(in: .whitespaces)), page >= 1 {
                    onJumpPage?(page)
                }
            }
        } message: {
            if let total = pagination.totalPages {
                Text("请输入 1 到 \(total) 之间的页码")
            } else {
                Text("请输入目标页码")
            }
        }
    }

    private var centerLabel: String {
        if isCursorMode {
            return pagination.position ?? "第 \(pagination.page) 页"
        }
        if let total = pagination.totalPages {
            return "\(pagination.page) / \(total)"
        }
        return "第 \(pagination.page) 页"
    }
}

// MARK: - Source Filter Sheet

/// Sheet rendering source-declared `SearchFilter` dropdown and multiselect groups.
struct SourceFilterSheet: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    let filters: [SearchFilter]
    let initialValues: [String: JSONValue]
    var showsLocalFilterToggle: Bool = false
    var initialLocalFilterEnabled: Bool = true
    let onApply: ([String: JSONValue], Bool) -> Void

    @State private var values: [String: JSONValue] = [:]
    @State private var localFilterEnabled = true

    init(
        title: String,
        filters: [SearchFilter],
        initialValues: [String: JSONValue],
        showsLocalFilterToggle: Bool = false,
        initialLocalFilterEnabled: Bool = true,
        onApply: @escaping ([String: JSONValue], Bool) -> Void
    ) {
        self.title = title
        self.filters = filters
        self.initialValues = initialValues
        self.showsLocalFilterToggle = showsLocalFilterToggle
        self.initialLocalFilterEnabled = initialLocalFilterEnabled
        self.onApply = onApply
    }

    init(
        title: String,
        filters: [SearchFilter],
        values: [String: JSONValue],
        onApply: @escaping ([String: JSONValue]) -> Void
    ) {
        self.title = title
        self.filters = filters
        self.initialValues = values
        self.showsLocalFilterToggle = false
        self.initialLocalFilterEnabled = true
        self.onApply = { updated, _ in onApply(updated) }
    }

    var body: some View {
        NavigationStack {
            Form {
                if showsLocalFilterToggle {
                    Section {
                        Toggle("启用本地搜索过滤规则", isOn: $localFilterEnabled)
                    }
                }

                if filters.isEmpty {
                    Section {
                        Text("当前来源没有可配置的筛选条件")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(filters, id: \.key) { filter in
                        filterSection(filter)
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        onApply(values, localFilterEnabled)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("重置筛选") {
                        var defaults: [String: JSONValue] = [:]
                        for filter in filters {
                            if let def = filter.defaultValue {
                                defaults[filter.key] = def
                            }
                        }
                        values = defaults
                    }
                }
            }
            .onAppear {
                values = initialValues
                localFilterEnabled = initialLocalFilterEnabled
            }
        }
    }

    @ViewBuilder
    private func filterSection(_ filter: SearchFilter) -> some View {
        if filter.multiple {
            Section(filter.label) {
                let selected = Set(values[filter.key]?.arrayValue?.compactMap(\.stringValue) ?? [])
                ForEach(filter.options, id: \.value) { option in
                    Button {
                        var next = selected
                        if next.contains(option.value) {
                            next.remove(option.value)
                        } else {
                            next.insert(option.value)
                        }
                        values[filter.key] = .array(next.sorted().map { .string($0) })
                    } label: {
                        HStack {
                            Text(option.label)
                                .foregroundStyle(.primary)
                            Spacer()
                            if selected.contains(option.value) {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                    .disabled(!filter.enabled)
                }
            }
        } else {
            Section(filter.label) {
                let current =
                    values[filter.key]?.stringValue
                    ?? filter.defaultValue?.stringValue
                    ?? filter.options.first?.value
                    ?? ""
                Picker(
                    filter.label,
                    selection: Binding(
                        get: { current },
                        set: { values[filter.key] = .string($0) }
                    )
                ) {
                    ForEach(filter.options, id: \.value) { option in
                        Text(option.label).tag(option.value)
                    }
                }
                .pickerStyle(.menu)
                .disabled(!filter.enabled)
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

// MARK: - Zoomable Image View

/// Native SwiftUI pinch-zoom (1×–5×), double-tap zoom, and pan container for images.
struct ZoomableImageView: View {
    let image: UIImage
    var minScale: CGFloat = 1.0
    var maxScale: CGFloat = 5.0
    var doubleTapScale: CGFloat = 2.5

    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        GeometryReader { proxy in
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: proxy.size.width, height: proxy.size.height)
                .scaleEffect(scale)
                .offset(offset)
                .gesture(magnificationGesture(in: proxy.size))
                .simultaneousGesture(scale > 1.01 ? dragGesture(in: proxy.size) : nil)
                .onTapGesture(count: 2) {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        if scale > 1.01 {
                            resetZoom()
                        } else {
                            scale = doubleTapScale
                            lastScale = doubleTapScale
                        }
                    }
                }
        }
        .clipped()
    }

    private func magnificationGesture(in size: CGSize) -> some Gesture {
        MagnificationGesture()
            .onChanged { value in
                let next = min(max(lastScale * value, minScale), maxScale)
                scale = next
                offset = clampedOffset(offset, for: next, in: size)
            }
            .onEnded { _ in
                if scale <= 1.01 {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.9)) {
                        resetZoom()
                    }
                } else {
                    lastScale = scale
                    offset = clampedOffset(offset, for: scale, in: size)
                    lastOffset = offset
                }
            }
    }

    private func dragGesture(in size: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                let proposed = CGSize(
                    width: lastOffset.width + value.translation.width,
                    height: lastOffset.height + value.translation.height
                )
                offset = clampedOffset(proposed, for: scale, in: size)
            }
            .onEnded { _ in
                lastOffset = offset
            }
    }

    private func clampedOffset(_ proposed: CGSize, for currentScale: CGFloat, in size: CGSize) -> CGSize {
        let maxX = max(0, (size.width * (currentScale - 1)) / 2)
        let maxY = max(0, (size.height * (currentScale - 1)) / 2)
        return CGSize(
            width: min(max(proposed.width, -maxX), maxX),
            height: min(max(proposed.height, -maxY), maxY)
        )
    }

    private func resetZoom() {
        scale = 1.0
        lastScale = 1.0
        offset = .zero
        lastOffset = .zero
    }
}

// MARK: - Multi-Select Toolbar

struct MultiSelectAction: Identifiable {
    let id = UUID()
    let title: String
    let systemImage: String
    var role: ButtonRole? = nil
    var isDisabled: Bool = false
    let handler: () -> Void
}

/// Bottom multi-select toolbar with Select All / Clear / Invert and contextual actions.
struct MultiSelectToolbar: View {
    let selectedCount: Int
    let onSelectAll: () -> Void
    let onClear: () -> Void
    let onInvert: () -> Void
    let actions: [MultiSelectAction]
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Text("已选 \(selectedCount) 项")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Spacer()

                Button("全选", action: onSelectAll)
                    .font(.caption)
                Button("反选", action: onInvert)
                    .font(.caption)
                Button("清空", action: onClear)
                    .font(.caption)
                    .disabled(selectedCount == 0)
                Button("完成", action: onDone)
                    .font(.caption.weight(.semibold))
            }

            if !actions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(actions) { action in
                            Button(role: action.role, action: action.handler) {
                                Label(action.title, systemImage: action.systemImage)
                                    .font(.caption.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(action.isDisabled)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) {
            Divider()
        }
    }
}
