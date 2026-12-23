import OhoCore
import SwiftUI
import UIKit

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
        guard let display = container.displayMetadata.display(for: comic.sourceId) else { return nil }
        let enabled = container.displayMetadata.tagTranslationEnabled
        let dict = container.displayMetadata.tagDictionary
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
            await container.displayMetadata.ensureDisplayLoaded(for: comic.sourceId)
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
                let text = container.displayMetadata.displayLabel(for: item)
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
