import ImageIO
import OhoCore
import SwiftUI
import UIKit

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

/// Decodes a comic preview thumbnail, cropping out the requested sprite tile when `crop` is present.
func decodeThumbnailImage(
    data: Data,
    crop: ComicThumbnailCrop?,
    maxPixelSize: CGFloat
) async -> UIImage? {
    guard let crop else {
        return await decodeCoverThumbnail(data: data, maxPixelSize: maxPixelSize)
    }
    return await Task.detached(priority: .utility) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let fullImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            return nil
        }
        let cropRect = CGRect(x: crop.x, y: crop.y, width: crop.width, height: crop.height)
        guard cropRect.minX >= 0,
            cropRect.minY >= 0,
            cropRect.width > 0,
            cropRect.height > 0,
            cropRect.maxX <= CGFloat(fullImage.width),
            cropRect.maxY <= CGFloat(fullImage.height),
            let cropped = fullImage.cropping(to: cropRect)
        else {
            return nil
        }

        // Materialize into an independent bitmap so cached tiles do not retain the full sprite sheet.
        let targetWidth = max(1, Int(ceil(cropRect.width)))
        let targetHeight = max(1, Int(ceil(cropRect.height)))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        if let context = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            context.interpolationQuality = .high
            context.draw(cropped, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
            if let standalone = context.makeImage() {
                return UIImage(cgImage: standalone)
            }
        }
        return UIImage(cgImage: cropped)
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

    private var loadTaskId: String {
        "\(cacheKey)::\(container.displayMetadata.sourceDisplays.count)"
    }

    var body: some View {
        let resolvedImage = (loadedKey == cacheKey ? image : nil) ?? CoverMemoryCache.shared.image(forKey: cacheKey)
        let pendingLoad = resolvedImage == nil && (isLoading || attemptedKey != loadTaskId)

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
        .task(id: loadTaskId) {
            await loadCover(for: cacheKey, taskId: loadTaskId)
        }
    }

    private func loadCover(for key: String, taskId: String) async {
        if let cached = CoverMemoryCache.shared.image(forKey: key) {
            image = cached
            loadedKey = key
            attemptedKey = taskId
            return
        }
        isLoading = true
        defer {
            isLoading = false
            if !Task.isCancelled {
                attemptedKey = taskId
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

// MARK: - Source Avatar View

/// Resolves comment/user avatars with source cookies and headers, retaining a fixed circular slot
/// (matching Flutter `oho`'s `SourceAvatar`).
struct SourceAvatarView: View {
    @EnvironmentObject private var container: OhoAppContainer

    let sourceId: String
    let url: String?
    var size: CGFloat = 40

    @State private var image: UIImage?
    @State private var loadedKey: String?

    private var trimmedUrl: String? {
        guard let raw = url?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private var cacheKey: String? {
        guard let trimmedUrl else { return nil }
        return "avatar::\(sourceId)::\(trimmedUrl)"
    }

    var body: some View {
        let resolvedImage: UIImage? = {
            guard let cacheKey else { return nil }
            if loadedKey == cacheKey, let image {
                return image
            }
            return CoverMemoryCache.shared.image(forKey: cacheKey)
        }()

        ZStack {
            Circle()
                .fill(Color(.tertiarySystemFill))

            if let resolvedImage {
                Image(uiImage: resolvedImage)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "person")
                    .font(.system(size: size * 0.45))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .task(id: cacheKey) {
            await loadAvatar()
        }
    }

    private func loadAvatar() async {
        guard let trimmedUrl, let cacheKey else { return }
        if let cached = CoverMemoryCache.shared.image(forKey: cacheKey) {
            image = cached
            loadedKey = cacheKey
            return
        }
        if let data = try? await container.comicRepository.sourceImage(sourceId: sourceId, url: trimmedUrl),
            let decoded = await decodeCoverThumbnail(data: data, maxPixelSize: max(120, size * 3))
        {
            CoverMemoryCache.shared.store(decoded, forKey: cacheKey)
            image = decoded
            loadedKey = cacheKey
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
        let resolvedFavorited = isFavorited || container.annotations.favoriteComicKeys.contains(key)
        let showBookmark = showFavoriteBadge && container.annotations.showFavoriteBadge && resolvedFavorited
        let rawProgress = progressBadge ?? container.annotations.historyProgressByKey[key]
        let progressText = (showProgressBadge && container.annotations.showProgressBadge ? rawProgress : nil)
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
