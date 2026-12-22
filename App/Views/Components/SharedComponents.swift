import ImageIO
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
    let initialPageIndex: Int?
    let isOffline: Bool

    init(
        comic: ComicSummary,
        chapters: [ChapterInfo] = [],
        initialChapterId: String? = nil,
        initialPageIndex: Int? = nil,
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
        guard let lightHex = palette.lightAccentHex, let darkHex = palette.darkAccentHex else {
            return Color(uiColor: .systemBlue)
        }
        return Color(
            uiColor: UIColor { traits in
                let hex = traits.userInterfaceStyle == .dark ? darkHex : lightHex
                let red = CGFloat((hex >> 16) & 0xFF) / 255.0
                let green = CGFloat((hex >> 8) & 0xFF) / 255.0
                let blue = CGFloat(hex & 0xFF) / 255.0
                return UIColor(red: red, green: green, blue: blue, alpha: 1.0)
            }
        )
    }
}

private struct OhoAccentColorKey: EnvironmentKey {
    static let defaultValue: Color = Color(uiColor: .systemBlue)
}

extension EnvironmentValues {
    var ohoAccentColor: Color {
        get { self[OhoAccentColorKey.self] }
        set { self[OhoAccentColorKey.self] = newValue }
    }
}

// MARK: - Unified App Notification

public struct AppNotification: Identifiable, Equatable, Sendable {
    public enum Kind: Sendable, Equatable {
        case info
        case success
        case warning
        case error
    }

    public let id: UUID
    public let kind: Kind
    public let message: String

    public init(id: UUID = UUID(), kind: Kind = .info, message: String) {
        self.id = id
        self.kind = kind
        self.message = message
    }
}

struct AppNotificationHostView: View {
    @ObservedObject var container: OhoAppContainer

    var body: some View {
        Group {
            if let notification = container.activeNotification {
                HStack(spacing: 10) {
                    Image(systemName: iconName(for: notification.kind))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(iconColor(for: notification.kind))

                    Text(notification.message)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(borderColor(for: notification.kind), lineWidth: 0.75)
                }
                .shadow(color: Color.black.opacity(0.16), radius: 10, y: 4)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
                .onTapGesture {
                    container.dismissNotification()
                }
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: container.activeNotification?.id)
    }

    private func iconName(for kind: AppNotification.Kind) -> String {
        switch kind {
        case .info: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.circle.fill"
        }
    }

    private func iconColor(for kind: AppNotification.Kind) -> Color {
        switch kind {
        case .info: return .accentColor
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }

    private func borderColor(for kind: AppNotification.Kind) -> Color {
        switch kind {
        case .error: return Color.red.opacity(0.35)
        case .warning: return Color.orange.opacity(0.35)
        case .info, .success: return Color(.separator).opacity(0.45)
        }
    }
}

// MARK: - Icon Edit Button

/// Icon-only edit/reorder mode toggle (`arrow.up.arrow.down` / `checkmark`) for consistent toolbar styling.
public struct IconEditButton: View {
    @Environment(\.editMode) private var editMode

    public init() {}

    public var body: some View {
        let isEditing = editMode?.wrappedValue.isEditing == true
        Button {
            withAnimation {
                editMode?.wrappedValue = isEditing ? .inactive : .active
            }
        } label: {
            Image(systemName: isEditing ? "checkmark" : "arrow.up.arrow.down")
        }
        .accessibilityLabel(isEditing ? "完成编辑" : "排序与编辑")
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

// MARK: - Document Picker Presenter

/// Presents a native `UIDocumentPickerViewController` modally via UIKit (`present(_:animated:)`),
/// avoiding SwiftUI `.sheet` child-controller issues on iOS 17/18+.
public struct DocumentPickerPresenter: UIViewControllerRepresentable {
    @Binding public var isPresented: Bool
    public let contentTypes: [UTType]
    public var asCopy: Bool
    public var allowsMultipleSelection: Bool
    public let onPick: ([URL]) -> Void
    public let onCancel: () -> Void

    public init(
        isPresented: Binding<Bool>,
        contentTypes: [UTType],
        asCopy: Bool = true,
        allowsMultipleSelection: Bool = false,
        onPick: @escaping ([URL]) -> Void,
        onCancel: @escaping () -> Void = {}
    ) {
        self._isPresented = isPresented
        self.contentTypes = contentTypes
        self.asCopy = asCopy
        self.allowsMultipleSelection = allowsMultipleSelection
        self.onPick = onPick
        self.onCancel = onCancel
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    public func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.backgroundColor = .clear
        controller.view.isUserInteractionEnabled = false
        return controller
    }

    public func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        context.coordinator.parent = self

        if isPresented {
            guard !context.coordinator.isPresenting else { return }
            guard uiViewController.view.window != nil else { return }

            var host: UIViewController = uiViewController
            while let presented = host.presentedViewController, !presented.isBeingDismissed {
                host = presented
            }
            guard !(host is UIDocumentPickerViewController) else { return }

            let includesDirectory = contentTypes.contains { $0.conforms(to: .directory) }
            let effectiveAsCopy = includesDirectory ? false : asCopy
            let picker = UIDocumentPickerViewController(
                forOpeningContentTypes: contentTypes,
                asCopy: effectiveAsCopy
            )
            picker.allowsMultipleSelection = allowsMultipleSelection
            picker.shouldShowFileExtensions = true
            picker.delegate = context.coordinator
            picker.presentationController?.delegate = context.coordinator

            context.coordinator.isPresenting = true
            context.coordinator.presentedPicker = picker
            host.present(picker, animated: true)
        } else if context.coordinator.isPresenting,
            let picker = context.coordinator.presentedPicker,
            !picker.isBeingDismissed
        {
            context.coordinator.isPresenting = false
            context.coordinator.presentedPicker = nil
            picker.dismiss(animated: true)
        }
    }

    @MainActor
    public final class Coordinator: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        var parent: DocumentPickerPresenter
        var isPresenting = false
        weak var presentedPicker: UIDocumentPickerViewController?

        init(parent: DocumentPickerPresenter) {
            self.parent = parent
        }

        public func documentPicker(
            _ controller: UIDocumentPickerViewController,
            didPickDocumentsAt urls: [URL]
        ) {
            isPresenting = false
            presentedPicker = nil
            let onPick = parent.onPick
            parent.isPresented = false
            onPick(urls)
        }

        public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            finishCancel()
        }

        public func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            finishCancel()
        }

        private func finishCancel() {
            guard isPresenting else { return }
            isPresenting = false
            presentedPicker = nil
            let onCancel = parent.onCancel
            parent.isPresented = false
            onCancel()
        }
    }
}

public extension View {
    /// Modally presents a native `UIDocumentPickerViewController` anchored to this view.
    func documentPicker(
        isPresented: Binding<Bool>,
        contentTypes: [UTType],
        asCopy: Bool = true,
        allowsMultipleSelection: Bool = false,
        onPick: @escaping ([URL]) -> Void,
        onCancel: @escaping () -> Void = {}
    ) -> some View {
        background(
            DocumentPickerPresenter(
                isPresented: isPresented,
                contentTypes: contentTypes,
                asCopy: asCopy,
                allowsMultipleSelection: allowsMultipleSelection,
                onPick: onPick,
                onCancel: onCancel
            )
            .frame(width: 0, height: 0)
        )
    }
}

// MARK: - In-Memory Cover Image Cache

/// Process-wide decoded `UIImage` cache preventing cover reload flicker across view push/pop and scrolling.
@MainActor
final class CoverMemoryCache {
    static let shared = CoverMemoryCache()

    private let cache: NSCache<NSString, UIImage> = {
        let store = NSCache<NSString, UIImage>()
        store.countLimit = 400
        store.totalCostLimit = 80 * 1024 * 1024
        return store
    }()

    func image(forKey key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func store(_ image: UIImage, forKey key: String) {
        let pixels = Int(image.size.width * image.scale * image.size.height * image.scale)
        let cost = max(1, pixels * 4)
        cache.setObject(image, forKey: key as NSString, cost: cost)
    }

    func clear() {
        cache.removeAllObjects()
    }
}

/// Off-main-thread downsampled cover decoder matching Flutter's `ResizeImage` / `decodeComicThumbnail`.
func decodeCoverThumbnail(data: Data, maxPixelSize: CGFloat) async -> UIImage? {
    let targetPixels = max(128, min(maxPixelSize, 2048))
    return await Task.detached(priority: .utility) {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: targetPixels,
        ]
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
            let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        {
            return UIImage(cgImage: cgImage)
        }
        if let fallback = UIImage(data: data) {
            return await fallback.byPreparingForDisplay() ?? fallback
        }
        return nil
    }.value
}

// MARK: - Justified Flow Layout

/// Wraps chips at natural width and optionally justifies full rows (matching Flutter's `JustifiedChoices`).
struct JustifiedFlowLayout: Layout {
    var spacing: CGFloat = 8
    var runSpacing: CGFloat? = nil
    var justifyRows: Bool = true
    var maxLines: Int? = nil

    private var verticalSpacing: CGFloat {
        runSpacing ?? spacing
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = computeRows(maxWidth: maxWidth, subviews: subviews)
        let totalHeight = rows.reduce(CGFloat(0)) { partial, row in
            partial + row.height
        } + CGFloat(max(0, rows.count - 1)) * verticalSpacing
        let widestRow = rows.map(\.usedWidth).max() ?? 0
        let finalWidth = maxWidth.isFinite ? maxWidth : widestRow
        return CGSize(width: finalWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = computeRows(maxWidth: bounds.width, subviews: subviews)
        var placedIndices: Set<Int> = []
        var y = bounds.minY
        for (rowIndex, row) in rows.enumerated() {
            let isLastRow = rowIndex == rows.count - 1
            let extraPerItem: CGFloat = (justifyRows && !isLastRow && row.items.count > 1)
                ? max(0, bounds.width - row.usedWidth) / CGFloat(row.items.count)
                : 0
            var x = bounds.minX
            for item in row.items {
                placedIndices.insert(item.index)
                let width = item.width + extraPerItem
                subviews[item.index].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: width, height: row.height)
                )
                x += width + spacing
            }
            y += row.height + verticalSpacing
        }
        // Hide any overflow subviews when maxLines is capped.
        if maxLines != nil {
            for index in subviews.indices where !placedIndices.contains(index) {
                subviews[index].place(
                    at: CGPoint(x: bounds.minX, y: bounds.maxY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: 0, height: 0)
                )
            }
        }
    }

    private struct RowItem {
        let index: Int
        let width: CGFloat
    }

    private struct Row {
        var items: [RowItem] = []
        var usedWidth: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()

        for (index, subview) in subviews.enumerated() {
            let measured = subview.sizeThatFits(.unspecified)
            let itemWidth = min(measured.width, maxWidth)
            let nextWidth = current.items.isEmpty ? itemWidth : current.usedWidth + spacing + itemWidth
            if !current.items.isEmpty && nextWidth > maxWidth {
                rows.append(current)
                if let maxLines, rows.count >= maxLines {
                    return rows
                }
                current = Row()
            }
            current.usedWidth = current.items.isEmpty ? itemWidth : current.usedWidth + spacing + itemWidth
            current.height = max(current.height, measured.height)
            current.items.append(RowItem(index: index, width: itemWidth))
        }

        if !current.items.isEmpty {
            rows.append(current)
        }
        return rows
    }
}

// MARK: - Comic Cover Image

/// Async cover loader backed by `CoverMemoryCache` and `OhoAppContainer.comicRepository.cover(for:)`.
struct ComicCoverImageView: View {
    @EnvironmentObject private var container: OhoAppContainer

    let comic: ComicSummary
    var width: CGFloat? = 96
    var height: CGFloat? = 128
    var cornerRadius: CGFloat = 8

    @State private var image: UIImage?
    @State private var loadedKey: String?
    @State private var attemptedKey: String?
    @State private var isLoading = false

    private var cacheKey: String {
        "\(comic.identity.key)::\(comic.coverUrl ?? "")"
    }

    private var hasCoverSource: Bool {
        comic.sourceId == "local" || !(comic.coverUrl?.isEmpty ?? true)
    }

    var body: some View {
        let resolvedImage = (loadedKey == cacheKey ? image : nil) ?? CoverMemoryCache.shared.image(forKey: cacheKey)
        let pendingLoad = hasCoverSource && resolvedImage == nil && (isLoading || attemptedKey != cacheKey)

        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color(.tertiarySystemFill))

            if let resolvedImage {
                Image(uiImage: resolvedImage)
                    .resizable()
                    .scaledToFill()
            } else if pendingLoad {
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
        .task(id: cacheKey) {
            await loadCover(for: cacheKey)
        }
    }

    private func loadCover(for key: String) async {
        if let cached = CoverMemoryCache.shared.image(forKey: key) {
            image = cached
            loadedKey = key
            attemptedKey = key
            return
        }
        guard hasCoverSource else {
            attemptedKey = key
            return
        }
        isLoading = true
        defer {
            isLoading = false
            if !Task.isCancelled {
                attemptedKey = key
            }
        }
        let maxPointSide = max(width ?? 128, height ?? 160)
        let maxPixels = maxPointSide * 3.0
        if let data = try? await container.comicRepository.cover(for: comic),
            let decoded = await decodeCoverThumbnail(data: data, maxPixelSize: maxPixels)
        {
            CoverMemoryCache.shared.store(decoded, forKey: key)
            image = decoded
            loadedKey = key
        }
    }
}

// MARK: - Chevronless Navigation Row

/// Wraps a `List` row with `NavigationLink(value:)` while hiding the trailing disclosure chevron.
struct ChevronlessNavigationRow<Value: Hashable, Content: View>: View {
    let value: Value
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .background {
                NavigationLink(value: value) {
                    EmptyView()
                }
                .opacity(0)
            }
    }
}

// MARK: - Comic Cover With Badges

/// Renders a comic cover with globally resolved favorite and reading-progress corner badges,
/// matching Flutter `oho`'s `ComicAnnotations` + `ComicCoverBadge`.
struct ComicCoverWithBadgesView: View {
    @EnvironmentObject private var container: OhoAppContainer

    let comic: ComicSummary
    var width: CGFloat = 96
    var height: CGFloat = 128
    var cornerRadius: CGFloat = 8
    var isFavorited: Bool = false
    var showFavoriteBadge: Bool = true
    var progressBadge: String? = nil
    var showProgressBadge: Bool = true

    var body: some View {
        let key = comic.identity.key
        let resolvedFavorited = isFavorited || container.favoriteComicKeys.contains(key)
        let showBookmark = showFavoriteBadge && container.showFavoriteBadge && resolvedFavorited
        let rawProgress = progressBadge ?? container.historyProgressByKey[key]
        let progressText = (showProgressBadge && container.showProgressBadge ? rawProgress : nil)
            .flatMap { $0.isEmpty ? nil : $0 }

        ZStack(alignment: .topLeading) {
            ComicCoverImageView(comic: comic, width: width, height: height, cornerRadius: cornerRadius)

            if showBookmark || progressText != nil {
                HStack(spacing: 3) {
                    if showBookmark {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    if let progressText {
                        Text(progressText)
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    TintShapeStyle.tint,
                    in: UnevenRoundedRectangle(
                        topLeadingRadius: cornerRadius,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: 6,
                        topTrailingRadius: 0,
                        style: .continuous
                    )
                )
            }
        }
        .frame(width: width, height: height)
    }
}

// MARK: - Comic Row View

enum ComicRowScene {
    case source
    case library
}

/// Standard 96×128 comic list row matching `oho`'s `ComicListItemContent` using `SourceDisplay` + `ComicProjection`.
struct ComicRowView: View {
    @EnvironmentObject private var container: OhoAppContainer

    let comic: ComicSummary
    var scene: ComicRowScene = .source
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

    private var projection: ComicProjection? {
        guard let display = container.display(for: comic.sourceId) else { return nil }
        let enabled = container.tagTranslationEnabled
        let dict = container.tagDictionary
        return ComicProjection(summary: comic, display: display) { item in
            if enabled,
                let translation = item.item.translation,
                let translated = dict?.translate(namespace: translation.namespace, name: translation.name),
                !translated.isEmpty
            {
                return translated
            }
            return item.text ?? ""
        }
    }

    var body: some View {
        let proj = projection
        let resolvedSubtitle = nonEmpty(subtitle) ?? nonEmpty(proj?.subtitle) ?? nonEmpty(fallbackAuthorText)
        let resolvedFooter = nonEmpty(scene == .source ? (proj?.stats ?? footer) : footer)
        let resolvedBadge = nonEmpty(scene == .source ? proj?.badge : sourceBadge)
        let resolvedRating = rating ?? proj?.rating ?? fallbackRating
        let resolvedTagItems = buildTagPills(projection: proj)

        HStack(alignment: .top, spacing: 12) {
            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? AnyShapeStyle(TintShapeStyle.tint) : AnyShapeStyle(Color.secondary))
                    .padding(.top, 4)
            }

            coverWithBadges

            VStack(alignment: .leading, spacing: 4) {
                Text(comic.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                if let resolvedSubtitle {
                    Text(resolvedSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if !resolvedTagItems.isEmpty {
                    adaptiveTagRow(resolvedTagItems)
                }

                if let resolvedRating {
                    ratingView(resolvedRating)
                }

                Spacer(minLength: 0)

                if resolvedFooter != nil || resolvedBadge != nil {
                    HStack(alignment: .bottom, spacing: 6) {
                        if let resolvedFooter {
                            Text(resolvedFooter)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 4)
                        if let resolvedBadge {
                            Text(resolvedBadge)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tint)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    TintShapeStyle.tint.opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                                .lineLimit(1)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 128, alignment: .topLeading)
        }
        .padding(.vertical, 4)
        .background(
            isSelected
                ? AnyShapeStyle(TintShapeStyle.tint.opacity(0.10))
                : AnyShapeStyle(Color.clear),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .contentShape(Rectangle())
        .task(id: comic.sourceId) {
            await container.ensureDisplayLoaded(for: comic.sourceId)
        }
    }

    private struct TagPillData: Identifiable {
        let id: Int
        let label: String
        let groupIndex: Int
    }

    private func buildTagPills(projection: ComicProjection?) -> [TagPillData] {
        if !tags.isEmpty {
            return tags.prefix(12).enumerated().map { TagPillData(id: $0.offset, label: $0.element, groupIndex: 0) }
        }
        if let projTags = projection?.tags, !projTags.isEmpty {
            var groupOrder: [String: Int] = [:]
            var pills: [TagPillData] = []
            pills.reserveCapacity(min(projTags.count, 16))
            for (idx, item) in projTags.prefix(16).enumerated() {
                let text = container.displayLabel(for: item)
                guard !text.isEmpty else { continue }
                let groupIdx: Int
                if let existing = groupOrder[item.fieldId] {
                    groupIdx = existing
                } else {
                    groupIdx = groupOrder.count
                    groupOrder[item.fieldId] = groupIdx
                }
                pills.append(TagPillData(id: idx, label: text, groupIndex: groupIdx))
            }
            return pills
        }
        return fallbackTags.prefix(12).enumerated().map { TagPillData(id: $0.offset, label: $0.element, groupIndex: 0) }
    }

    private func tagColors(for groupIndex: Int) -> (background: AnyShapeStyle, foreground: AnyShapeStyle) {
        switch groupIndex % 3 {
        case 0:
            return (AnyShapeStyle(TintShapeStyle.tint.opacity(0.14)), AnyShapeStyle(TintShapeStyle.tint))
        case 1:
            return (AnyShapeStyle(Color.purple.opacity(0.14)), AnyShapeStyle(Color.purple))
        default:
            return (AnyShapeStyle(Color.teal.opacity(0.14)), AnyShapeStyle(Color.teal))
        }
    }

    private var coverWithBadges: some View {
        ComicCoverWithBadgesView(
            comic: comic,
            width: 96,
            height: 128,
            cornerRadius: 8,
            isFavorited: isFavorited,
            showFavoriteBadge: showFavoriteBadge,
            progressBadge: progressBadge,
            showProgressBadge: showProgressBadge
        )
    }

    private func adaptiveTagRow(_ items: [TagPillData]) -> some View {
        JustifiedFlowLayout(spacing: 4, runSpacing: 4, justifyRows: false, maxLines: 2) {
            ForEach(items) { pill in
                let colors = tagColors(for: pill.groupIndex)
                Text(pill.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(colors.foreground)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(colors.background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .lineLimit(1)
            }
        }
        .clipped()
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

    private func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private var fallbackAuthorText: String? {
        guard let field = comic.fields["authors"] ?? comic.fields["author"], !field.items.isEmpty else { return nil }
        let names = field.items.compactMap(\.text)
        return names.isEmpty ? nil : names.joined(separator: " / ")
    }

    private var fallbackTags: [String] {
        guard let field = comic.fields["tags"], !field.items.isEmpty else { return [] }
        return field.items.compactMap(\.text)
    }

    private var fallbackRating: ComicRating? {
        comic.fields["rating"]?.items.compactMap(\.rating).first
    }
}

// MARK: - Pagination Bar

extension PaginationCursorState {
    /// Matches original `oho`: hide pagination bar while loading or when there is only a single page.
    var shouldShowPaginationBar: Bool {
        if isLoading { return false }
        if pagination == "cursor" {
            return prevCursor != nil || nextCursor != nil || seek != nil || page > 1
        }
        if let totalPages {
            return totalPages > 1
        }
        return page > 1 || hasMore
    }
}

/// Distributes available horizontal width proportionally across children (e.g. `3 : 4 : 3`).
private struct ProportionalHStackLayout: Layout {
    let weights: [CGFloat]
    var spacing: CGFloat = 14

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let totalSpacing = spacing * CGFloat(max(0, subviews.count - 1))
        let maxHeight = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 44
        let width = proposal.width ?? (subviews.map { $0.sizeThatFits(.unspecified).width }.reduce(0, +) + totalSpacing)
        return CGSize(width: width, height: maxHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let totalSpacing = spacing * CGFloat(max(0, subviews.count - 1))
        let availableWidth = max(0, bounds.width - totalSpacing)
        let effectiveWeights = subviews.indices.map { idx in
            idx < weights.count ? max(0.01, weights[idx]) : 1
        }
        let weightSum = effectiveWeights.reduce(0, +)
        var x = bounds.minX
        for (idx, subview) in subviews.enumerated() {
            let childWidth = availableWidth * (effectiveWeights[idx] / weightSum)
            subview.place(
                at: CGPoint(x: x, y: bounds.midY),
                anchor: .leading,
                proposal: ProposedViewSize(width: childWidth, height: bounds.height)
            )
            x += childWidth + spacing
        }
    }
}

/// Prev / Page-jump or Cursor-seek trigger / Next pagination bar matching original `oho` style.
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

    private var canTapCenter: Bool {
        if pagination.isLoading { return false }
        if isCursorMode {
            return pagination.seek != nil && onSeek != nil
        }
        return onJumpPage != nil
    }

    var body: some View {
        ProportionalHStackLayout(weights: [3, 4, 3], spacing: 14) {
            Button(action: onPrevious) {
                Text("上一页")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .foregroundStyle(canGoPrevious ? Color.white : Color(.tertiaryLabel))
                    .background(
                        Capsule()
                            .fill(canGoPrevious ? AnyShapeStyle(TintShapeStyle.tint) : AnyShapeStyle(Color(.secondarySystemFill)))
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canGoPrevious)

            Button {
                if isCursorMode {
                    onSeek?()
                } else if onJumpPage != nil {
                    jumpText = "\(pagination.page)"
                    showJumpAlert = true
                }
            } label: {
                Text(centerLabel)
                    .font(.subheadline.weight(.medium).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .foregroundStyle(Color.primary)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(.secondarySystemFill))
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canTapCenter)

            Button(action: onNext) {
                Text("下一页")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .foregroundStyle(canGoNext ? Color.white : Color(.tertiaryLabel))
                    .background(
                        Capsule()
                            .fill(canGoNext ? AnyShapeStyle(TintShapeStyle.tint) : AnyShapeStyle(Color(.secondarySystemFill)))
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canGoNext)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .alert("跳转到指定页", isPresented: $showJumpAlert) {
            TextField("目标页数", text: $jumpText)
                .keyboardType(.numberPad)
            Button("取消", role: .cancel) {}
            Button("跳转") {
                if let page = Int(jumpText.trimmingCharacters(in: .whitespaces)), page >= 1 {
                    onJumpPage?(page)
                }
            }
        } message: {
            if let total = pagination.totalPages {
                Text("共\(total)页")
            } else {
                Text("请输入目标页数")
            }
        }
    }

    private var centerLabel: String {
        if isCursorMode && pagination.seek != nil {
            return "跳转"
        }
        if let total = pagination.totalPages {
            return "第\(pagination.page)/\(total)页"
        }
        return "第\(pagination.page)页"
    }
}

/// Tracks scroll direction (hide floating bar on scroll down, show on scroll up) and overlays a floating
/// `ComicPaginationBarView` only when the inline bottom bar is off-screen.
struct SmartFloatingPaginationModifier: ViewModifier {
    let pagination: PaginationCursorState
    let isInlineBarVisible: Bool
    let onPrevious: () -> Void
    let onNext: () -> Void
    var onJumpPage: ((Int) -> Void)? = nil
    var onSeek: (() -> Void)? = nil

    @State private var isFloatingAllowed = true
    @State private var lastScrollY: CGFloat = 0

    private var showFloating: Bool {
        pagination.shouldShowPaginationBar && !isInlineBarVisible && isFloatingAllowed
    }

    func body(content: Content) -> some View {
        trackedContent(content)
            .onChange(of: pagination.page) { _, _ in
                isFloatingAllowed = true
            }
            .overlay(alignment: .bottom) {
                if showFloating {
                    ComicPaginationBarView(
                        pagination: pagination,
                        onPrevious: onPrevious,
                        onNext: onNext,
                        onJumpPage: onJumpPage,
                        onSeek: onSeek
                    )
                    .background(.ultraThinMaterial)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: showFloating)
    }

    @ViewBuilder
    private func trackedContent(_ content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { geo in
                geo.contentOffset.y
            } action: { oldY, newY in
                let delta = newY - oldY
                if delta > 8 && newY > 12 {
                    if isFloatingAllowed {
                        isFloatingAllowed = false
                    }
                } else if delta < -8 {
                    if !isFloatingAllowed {
                        isFloatingAllowed = true
                    }
                }
                lastScrollY = newY
            }
        } else {
            content.simultaneousGesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { value in
                        if value.translation.height < -14 {
                            if isFloatingAllowed {
                                isFloatingAllowed = false
                            }
                        } else if value.translation.height > 14 {
                            if !isFloatingAllowed {
                                isFloatingAllowed = true
                            }
                        }
                    }
            )
        }
    }
}

extension View {
    func smartFloatingPagination(
        pagination: PaginationCursorState,
        isInlineBarVisible: Bool,
        onPrevious: @escaping () -> Void,
        onNext: @escaping () -> Void,
        onJumpPage: ((Int) -> Void)? = nil,
        onSeek: (() -> Void)? = nil
    ) -> some View {
        modifier(
            SmartFloatingPaginationModifier(
                pagination: pagination,
                isInlineBarVisible: isInlineBarVisible,
                onPrevious: onPrevious,
                onNext: onNext,
                onJumpPage: onJumpPage,
                onSeek: onSeek
            )
        )
    }
}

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

/// Renders local search-filter toggle and match count (matching Flutter's `ComicFilterOptions`).
struct ComicFilterOptionsView: View {
    @Binding var enabled: Bool
    /// `nil` while the draft toggle no longer matches the currently applied state.
    let matchCount: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("过滤")
                .font(.headline)
            Toggle("启用", isOn: $enabled)
            if let matchCount {
                Text(enabled ? "已过滤 \(matchCount) 项" : "未启用过滤")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Source Filter Sheet

/// Sheet rendering source-declared `SearchFilter` chip groups and local filter toggle (matching Flutter's `SourceFilterDialog`).
struct SourceFilterSheet: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    let filters: [SearchFilter]
    let initialValues: [String: JSONValue]
    var showsLocalFilterToggle: Bool = true
    var initialLocalFilterEnabled: Bool = true
    var matchCount: Int = 0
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
        onApply: @escaping ([String: JSONValue], Bool) -> Void
    ) {
        self.title = title
        self.filters = filters
        self.initialValues = initialValues
        self.showsLocalFilterToggle = showsLocalFilterToggle
        self.initialLocalFilterEnabled = initialLocalFilterEnabled
        self.matchCount = matchCount
        self.onApply = onApply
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
        self.onApply = { updated, _ in onApply(updated) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !filters.isEmpty {
                        SourceFilterGroupsView(
                            filters: filters,
                            values: values,
                            onChanged: { key, value in
                                values[key] = value
                            }
                        )
                    }

                    if showsLocalFilterToggle {
                        ComicFilterOptionsView(
                            enabled: $localFilterEnabled,
                            matchCount: localFilterEnabled == initialLocalFilterEnabled ? matchCount : nil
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
            .onAppear {
                values = initialValues
                localFilterEnabled = initialLocalFilterEnabled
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

/// Single-row top multi-select bar matching Flutter's selection header:
/// close button, selected count, select-all / deselect / invert icon buttons, and overflow action menu.
struct MultiSelectToolbar: View {
    let selectedCount: Int
    let onSelectAll: () -> Void
    let onClear: () -> Void
    let onInvert: () -> Void
    let actions: [MultiSelectAction]
    let onDone: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Button(action: onDone) {
                Image(systemName: "xmark")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("取消选择")

            Text("已选 \(selectedCount)")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .monospacedDigit()
                .lineLimit(1)

            Spacer(minLength: 8)

            Button(action: onSelectAll) {
                Image(systemName: "checklist.checked")
                    .font(.body)
            }
            .accessibilityLabel("全选")

            Button(action: onClear) {
                Image(systemName: "checklist.unchecked")
                    .font(.body)
            }
            .disabled(selectedCount == 0)
            .accessibilityLabel("全不选")

            Button(action: onInvert) {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.body)
            }
            .accessibilityLabel("反选")

            if !actions.isEmpty {
                Menu {
                    ForEach(actions) { action in
                        if action.role == .destructive {
                            Button(role: .destructive, action: action.handler) {
                                Label {
                                    Text(action.title)
                                } icon: {
                                    Image(systemName: action.systemImage)
                                        .foregroundStyle(.red)
                                }
                            }
                            .tint(.red)
                            .disabled(action.isDisabled)
                        } else {
                            Button(role: action.role, action: action.handler) {
                                Label(action.title, systemImage: action.systemImage)
                            }
                            .disabled(action.isDisabled)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.body)
                }
                .disabled(selectedCount == 0)
                .accessibilityLabel("操作")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(.systemBackground))
    }
}
