import Foundation
import OhoCore
import SwiftUI

#if canImport(UIKit)
    import UIKit
#endif

// MARK: - ComicDetailView

public struct ComicDetailView: View {
    public let identity: ComicIdentity
    public let initialSummary: ComicSummary?

    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: ComicDetailViewModel?
    @State private var details: ComicDetails?
    @State private var summary: ComicSummary
    @State private var directory: ChapterDirectory?
    @State private var visibleChapters: [ChapterInfo] = []
    @State private var filteredChapterCount: Int = 0
    @State private var canExpandChapters = false
    @State private var isChaptersExpanded = false
    @State private var isChaptersAscending = true
    @State private var chapterGroups: [ChapterGroupInfo] = []
    @State private var selectedGroupId: String?

    @State private var isLiked = false
    @State private var likesCount: Int?
    @State private var isReadLater = false
    @State private var isFollowing = false
    @State private var isFavorited = false
    @State private var historyEntry: HistoryEntry?

    @State private var canLike = false
    @State private var canComment = false
    @State private var canThumbnails = false
    @State private var canRecommendations = false
    @State private var sourceName: String = ""
    @State private var sourceDisplay: SourceDisplay?

    @State private var thumbnails: [ComicThumbnailTarget] = []
    @State private var hasMoreThumbnails = false
    @State private var isLoadingThumbnails = false
    @State private var recommendations: [ComicSummary] = []

    @State private var isLoading = false
    @State private var isDescriptionExpanded = false
    @State private var isDescriptionTruncated = false
    @State private var errorMessage: String?
    @State private var toastMessage: String?
    @State private var showNavTitle = false

    @State private var showCover = false
    @State private var showFavoriteSheet = false
    @State private var showComments = false
    @State private var showChapterDownloads = false
    @State private var activeSession: ReaderLaunchTarget?
    @State private var selectedRecommendation: ComicSummary?
    @State private var tagSearchTarget: String?
    @State private var tagListTarget: CategoryEntry?

    public init(identity: ComicIdentity, initialSummary: ComicSummary? = nil) {
        self.identity = identity
        self.initialSummary = initialSummary
        _summary = State(
            initialValue: initialSummary ?? ComicSummary(sourceId: identity.source, id: identity.id, title: "")
        )
    }

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                headerSection
                actionButtonsRow
                primaryButtonsRow
                if let historyEntry {
                    lastReadPill(historyEntry)
                }
                if let description = details?.description,
                    !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                    descriptionSection(description)
                }
                metadataSection
                chaptersSection
                if canThumbnails && (!thumbnails.isEmpty || hasMoreThumbnails) {
                    thumbnailsSection
                }
                if canRecommendations && !recommendations.isEmpty {
                    recommendationsSection
                }
            }
            .padding(16)
        }
        .background(Color(.systemBackground))
        .navigationTitle(showNavTitle ? summary.title : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        copyToPasteboard(summary.title)
                        toastMessage = "已复制标题"
                    } label: {
                        Label("复制标题", systemImage: "doc.on.doc")
                    }
                    Button {
                        copyToPasteboard(identity.id)
                        toastMessage = "已复制 ID"
                    } label: {
                        Label("复制 ID", systemImage: "number")
                    }
                    if identity.source != "local" {
                        Button {
                            Task { await refreshInfo() }
                        } label: {
                            Label("刷新信息", systemImage: "arrow.clockwise")
                        }
                        .disabled(isLoading)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .refreshable {
            await refreshInfo()
        }
        .overlay(alignment: .bottom) {
            if let toastMessage {
                Text(toastMessage)
                    .font(.subheadline)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            withAnimation {
                                if self.toastMessage == toastMessage {
                                    self.toastMessage = nil
                                }
                            }
                        }
                    }
            }
        }
        .sheet(
            isPresented: $showFavoriteSheet,
            onDismiss: {
                Task { await refreshMembership() }
            }
        ) {
            FavoriteSelectionView(comic: summary)
        }
        .sheet(isPresented: $showChapterDownloads) {
            if details != nil || directory != nil {
                NavigationStack {
                    ChapterDownloadView(
                        comic: summary,
                        chapters: details?.chapters ?? visibleChapters,
                        groups: chapterGroups
                    )
                }
            }
        }
        .navigationDestination(isPresented: $showCover) {
            ComicCoverView(comic: summary)
        }
        .navigationDestination(isPresented: $showComments) {
            ComicCommentsView(identity: identity, title: summary.title)
        }
        .navigationDestination(item: $selectedRecommendation) { comic in
            ComicDetailView(identity: comic.identity, initialSummary: comic)
        }
        .navigationDestination(item: $tagSearchTarget) { query in
            SearchResultsView(initialQuery: query, initialSourceId: identity.source == "local" ? nil : identity.source)
        }
        .navigationDestination(item: $tagListTarget) { entry in
            CategoryListView(entry: entry)
        }
        .fullScreenCover(
            item: $activeSession,
            onDismiss: {
                Task {
                    historyEntry = try? await container.historyRepository.find(identity: identity)
                }
            }
        ) { target in
            ReaderView(
                session: target.session,
                initialPageOverride: target.pageIndexOverride
            )
            .environmentObject(container)
        }
        .task {
            await bootstrap()
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(alignment: .top, spacing: 16) {
            Button {
                showCover = true
            } label: {
                ComicCoverImageView(comic: summary, width: 104, height: 148, cornerRadius: 12)
                    .shadow(color: .black.opacity(0.12), radius: 6, x: 0, y: 3)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 8) {
                Text(summary.title.isEmpty ? "加载中..." : summary.title)
                    .font(.title3.weight(.semibold))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .onAppear { showNavTitle = false }
                    .onDisappear { showNavTitle = true }

                if let subtitle = details?.detailSubtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                Text(sourceName.isEmpty ? (identity.source == "local" ? "本地漫画" : identity.source) : sourceName)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Action Buttons

    private var actionButtonsRow: some View {
        JustifiedFlowLayout(spacing: 8, justifyRows: false) {
            if historyEntry != nil {
                actionCapsule(
                    title: "从头开始",
                    systemImage: "arrow.counterclockwise"
                ) {
                    Task { await openReader(fromStart: true) }
                }
            }

            actionCapsule(
                title: "稍后再看",
                systemImage: isReadLater ? "clock.fill" : "clock",
                active: isReadLater
            ) {
                Task {
                    guard let vm = viewModel else { return }
                    isReadLater = (try? await vm.toggleReadLater()) ?? isReadLater
                }
            }

            actionCapsule(
                title: isFavorited ? "已收藏" : "收藏",
                systemImage: isFavorited ? "bookmark.fill" : "bookmark",
                active: isFavorited
            ) {
                showFavoriteSheet = true
            }

            if identity.source != "local" {
                actionCapsule(
                    title: isFollowing ? "已追更" : "追更",
                    systemImage: isFollowing ? "bell.fill" : "bell",
                    active: isFollowing
                ) {
                    Task {
                        guard let vm = viewModel else { return }
                        isFollowing = (try? await vm.toggleFollowing()) ?? isFollowing
                    }
                }
            }

            if canLike {
                actionCapsule(
                    title: likesCount.map { "\($0)" } ?? "点赞",
                    systemImage: isLiked ? "heart.fill" : "heart",
                    active: isLiked
                ) {
                    Task {
                        guard let vm = viewModel else { return }
                        if let result = try? await vm.toggleLike() {
                            isLiked = result.isLiked
                            likesCount = result.likesCount
                        }
                    }
                }
            }

            if canComment {
                actionCapsule(
                    title: summary.commentCount.map { "\($0)" } ?? "评论",
                    systemImage: "bubble.right"
                ) {
                    showComments = true
                }
            }
        }
    }

    private func actionCapsule(
        title: String,
        systemImage: String,
        active: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.subheadline)
                    .foregroundStyle(active ? AnyShapeStyle(TintShapeStyle.tint) : AnyShapeStyle(Color.primary))
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(active ? AnyShapeStyle(TintShapeStyle.tint) : AnyShapeStyle(Color.primary))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                Capsule()
                    .fill(active ? AnyShapeStyle(TintShapeStyle.tint.opacity(0.12)) : AnyShapeStyle(Color.clear))
            )
            .overlay {
                Capsule()
                    .strokeBorder(
                        active ? AnyShapeStyle(TintShapeStyle.tint.opacity(0.5)) : AnyShapeStyle(Color(.separator)),
                        lineWidth: 1
                    )
            }
        }
        .buttonStyle(.plain)
    }

    private var primaryButtonsRow: some View {
        HStack(spacing: 12) {
            if identity.source != "local" {
                Button {
                    Task { await handleDownloadTap() }
                } label: {
                    Label("下载", systemImage: "arrow.down.circle")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Capsule().fill(TintShapeStyle.tint.opacity(0.15)))
                        .foregroundStyle(.tint)
                }
                .buttonStyle(.plain)
                .disabled(isLoading || errorMessage != nil)
            }

            Button {
                Task { await openReader(fromStart: false) }
            } label: {
                Label(historyEntry != nil ? "继续阅读" : "开始阅读", systemImage: "play.circle")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Capsule().fill(.tint))
                    .foregroundStyle(Color.white)
            }
            .buttonStyle(.plain)
            .disabled(isLoading || errorMessage != nil)
        }
    }

    private func lastReadPill(_ entry: HistoryEntry) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.subheadline)
                .foregroundStyle(.tint)
            Text(
                details?.readingMode == "gallery"
                    ? "上次阅读：第 \(entry.pageIndex + 1) 页"
                    : "上次阅读：\(entry.title) · 第 \(entry.pageIndex + 1) 页"
            )
            .font(.subheadline)
            .foregroundStyle(.primary)
            .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Capsule().fill(Color(.secondarySystemFill)))
    }

    // MARK: - Description & Metadata

    private func sectionHeading(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text(title)
                .font(.title3.weight(.semibold))
        }
        .padding(.top, 4)
    }

    private func descriptionSection(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeading("简介")
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .lineLimit(isDescriptionExpanded ? nil : 4)
                .textSelection(.enabled)
                .background {
                    if !isDescriptionExpanded {
                        GeometryReader { visibleGeo in
                            Text(text)
                                .font(.subheadline)
                                .frame(width: visibleGeo.size.width, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .background {
                                    GeometryReader { fullGeo in
                                        Color.clear
                                            .onAppear {
                                                isDescriptionTruncated =
                                                    fullGeo.size.height > visibleGeo.size.height + 1
                                            }
                                            .onChange(of: fullGeo.size.height) { _, newFullHeight in
                                                isDescriptionTruncated = newFullHeight > visibleGeo.size.height + 1
                                            }
                                            .onChange(of: visibleGeo.size.height) { _, newVisibleHeight in
                                                isDescriptionTruncated = fullGeo.size.height > newVisibleHeight + 1
                                            }
                                    }
                                }
                                .hidden()
                        }
                    }
                }
            if isDescriptionTruncated || isDescriptionExpanded {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isDescriptionExpanded.toggle()
                    }
                } label: {
                    Label(
                        isDescriptionExpanded ? "收起简介" : "展开简介",
                        systemImage: isDescriptionExpanded ? "chevron.up" : "chevron.down"
                    )
                    .font(.caption.weight(.medium))
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private struct ResolvedMetadataGroup: Identifiable {
        let id: String
        let label: String
        let type: String
        let action: String
        let items: [ComicDisplayItem]
    }

    private var resolvedMetadataGroups: [ResolvedMetadataGroup] {
        var groups: [ResolvedMetadataGroup] = []
        let activeDisplay = sourceDisplay ?? container.display(for: identity.source)
        if let display = activeDisplay, !display.detail.isEmpty {
            for key in display.detail {
                guard let field = summary.fields[key], field.state == "value", !field.items.isEmpty else {
                    continue
                }
                let def = display.fields[key]
                groups.append(
                    ResolvedMetadataGroup(
                        id: key,
                        label: def?.label ?? key,
                        type: def?.type ?? "text",
                        action: def?.action ?? "none",
                        items: field.items
                    )
                )
            }
        } else {
            let fallbackLabels: [String: String] = [
                "authors": "作者",
                "author": "作者",
                "tags": "标签",
                "categories": "分类",
                "status": "状态",
            ]
            for (key, field) in summary.fields.sorted(by: { $0.key < $1.key })
            where field.state == "value" && !field.items.isEmpty {
                let hasListItem = field.items.contains { $0.target != nil }
                let hasSearchableItem = field.items.contains { $0.query != nil }
                let inferredAction = hasListItem ? "list" : (hasSearchableItem ? "search" : "none")
                groups.append(
                    ResolvedMetadataGroup(
                        id: key,
                        label: fallbackLabels[key] ?? key,
                        type: field.items.contains(where: { $0.rating != nil }) ? "rating" : "text",
                        action: inferredAction,
                        items: field.items
                    )
                )
            }
        }
        return groups
    }

    @ViewBuilder
    private var metadataSection: some View {
        let groups = resolvedMetadataGroups
        let statusText = details?.status?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasStatus = statusText != nil && !(statusText?.isEmpty ?? true)

        if !groups.isEmpty || hasStatus {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeading("信息")

                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(container.translateGroupLabel(group.label, fieldId: group.id))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)

                        if group.type == "rating", let rating = group.items.compactMap(\.rating).first {
                            ComicRatingStars(rating: rating)
                        } else {
                            JustifiedFlowLayout(spacing: 8, runSpacing: 8, justifyRows: false) {
                                ForEach(Array(group.items.enumerated()), id: \.offset) { _, item in
                                    let displayText = container.displayLabel(for: item)
                                    if !displayText.isEmpty {
                                        let canOpenList =
                                            group.action == "list" && identity.source != "local" && item.target != nil
                                        let canSearch =
                                            group.action == "search" && identity.source != "local"
                                            && item.query != nil
                                        if canOpenList || canSearch {
                                            Button {
                                                if canOpenList, let target = item.target {
                                                    Task {
                                                        await openListTarget(
                                                            title: item.text ?? displayText,
                                                            target: target
                                                        )
                                                    }
                                                } else if let query = item.query {
                                                    tagSearchTarget = query
                                                }
                                            } label: {
                                                Text(displayText)
                                                    .font(.subheadline)
                                                    .lineLimit(1)
                                                    .padding(.horizontal, 13)
                                                    .padding(.vertical, 7)
                                                    .background(
                                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                            .fill(TintShapeStyle.tint.opacity(0.14))
                                                    )
                                                    .foregroundStyle(.tint)
                                            }
                                            .buttonStyle(.plain)
                                            .contextMenu {
                                                Button {
                                                    copyToPasteboard(item.text ?? displayText)
                                                    toastMessage = "已复制"
                                                } label: {
                                                    Label("复制原标签", systemImage: "doc.on.doc")
                                                }
                                            }
                                        } else {
                                            Text(displayText)
                                                .font(.subheadline)
                                                .lineLimit(1)
                                                .padding(.horizontal, 13)
                                                .padding(.vertical, 7)
                                                .background(
                                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                        .fill(Color(.secondarySystemFill))
                                                )
                                                .foregroundStyle(.primary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                if let statusText, !statusText.isEmpty {
                    Text(statusText)
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color(.secondarySystemFill))
                        )
                        .foregroundStyle(.primary)
                }
            }
        }
    }

    // MARK: - Chapters

    @ViewBuilder
    private var chaptersSection: some View {
        if details?.readingMode != "gallery" && !visibleChapters.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Divider()
                    .padding(.top, 4)

                HStack {
                    Text("章节 (\(filteredChapterCount))")
                        .font(.title3.weight(.semibold))
                    Spacer()
                    if chapterGroups.count > 1 {
                        Picker(
                            "分组",
                            selection: Binding(
                                get: { selectedGroupId },
                                set: { newValue in
                                    Task {
                                        guard let vm = viewModel else { return }
                                        await vm.selectGroup(newValue)
                                        await syncChapters(from: vm)
                                    }
                                }
                            )
                        ) {
                            ForEach(chapterGroups, id: \.id) { group in
                                Text(group.title).tag(group.id)
                            }
                        }
                        .pickerStyle(.menu)
                    }
                    Button {
                        Task {
                            guard let vm = viewModel else { return }
                            await vm.toggleChapterOrder()
                            await syncChapters(from: vm)
                        }
                    } label: {
                        Image(systemName: isChaptersAscending ? "arrow.down" : "arrow.up")
                            .font(.subheadline.weight(.medium))
                    }
                    .accessibilityLabel(isChaptersAscending ? "正序" : "倒序")
                }

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(visibleChapters, id: \.id) { chapter in
                        let isCurrent = historyEntry?.chapterId == chapter.id
                        Button {
                            Task { await openReader(chapterId: chapter.id) }
                        } label: {
                            Text(chapter.title)
                                .font(.subheadline)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(isCurrent ? AnyShapeStyle(TintShapeStyle.tint.opacity(0.18)) : AnyShapeStyle(Color(.secondarySystemFill)))
                                )
                                .foregroundStyle(isCurrent ? AnyShapeStyle(TintShapeStyle.tint) : AnyShapeStyle(Color.primary))
                        }
                        .buttonStyle(.plain)
                    }
                }

                if canExpandChapters {
                    Button {
                        Task {
                            guard let vm = viewModel else { return }
                            await vm.toggleChaptersExpanded()
                            await syncChapters(from: vm)
                        }
                    } label: {
                        Label(
                            isChaptersExpanded ? "收起章节" : "显示全部 (\(filteredChapterCount))",
                            systemImage: isChaptersExpanded ? "chevron.up" : "chevron.down"
                        )
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                }
            }
        }
    }

    // MARK: - Thumbnails

    private var thumbnailsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading("预览")

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(thumbnails, id: \.id) { target in
                    Button {
                        Task {
                            await openReader(chapterId: target.chapterId, pageIndexOverride: target.pageIndex)
                        }
                    } label: {
                        VStack(spacing: 4) {
                            ThumbnailTileView(comic: summary, target: target)
                            Text("P\(target.pageIndex + 1)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .onAppear {
                        if target.id == thumbnails.last?.id, hasMoreThumbnails, !isLoadingThumbnails {
                            Task { await loadMoreThumbnails() }
                        }
                    }
                }
            }

            if isLoadingThumbnails {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .padding(.vertical, 8)
            } else if hasMoreThumbnails {
                Button("加载更多预览") {
                    Task { await loadMoreThumbnails() }
                }
                .font(.subheadline)
                .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: - Recommendations

    private var recommendationsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading("相关推荐")
            LazyVStack(spacing: 8) {
                ForEach(recommendations, id: \.identity.key) { item in
                    Button {
                        selectedRecommendation = item
                    } label: {
                        ComicRowView(comic: item, sourceBadge: sourceName.isEmpty ? item.sourceId : sourceName)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Data Loading & Actions

    private func bootstrap() async {
        if viewModel == nil {
            viewModel = ComicDetailViewModel(
                identity: identity,
                initialSummary: initialSummary,
                comicRepository: container.comicRepository,
                favoritesRepository: container.favoritesRepository,
                readLaterRepository: container.readLaterRepository,
                followingRepository: container.followingRepository,
                downloadRepository: container.downloadRepository
            )
        }
        guard let vm = viewModel else { return }
        isLoading = true
        await vm.load(forceRefresh: false)
        await syncAll(from: vm)
        historyEntry = try? await container.historyRepository.find(identity: identity)
        isLoading = false

        if canThumbnails {
            hasMoreThumbnails = true
            Task { await loadMoreThumbnails() }
        }
        if canRecommendations {
            Task {
                await vm.loadRecommendations()
                recommendations = await vm.recommendations
            }
        }
    }

    private func refreshInfo() async {
        guard let vm = viewModel else { return }
        await vm.refreshInformation()
        await syncAll(from: vm)
        historyEntry = try? await container.historyRepository.find(identity: identity)
    }

    private func refreshMembership() async {
        if let snapshot = try? await container.favoritesRepository.load() {
            isFavorited = snapshot.contains(identity)
        }
    }

    private func loadMoreThumbnails() async {
        guard let vm = viewModel else { return }
        isLoadingThumbnails = true
        await vm.loadMoreThumbnails()
        thumbnails = await vm.thumbnails
        hasMoreThumbnails = await vm.hasMoreThumbnails
        isLoadingThumbnails = await vm.isLoadingThumbnails
    }

    private func syncAll(from vm: ComicDetailViewModel) async {
        details = await vm.details
        summary = await vm.summary
        directory = await vm.directory
        isLiked = await vm.isLiked
        likesCount = await vm.likesCount
        isReadLater = await vm.isReadLater
        isFollowing = await vm.isFollowing
        isFavorited = await vm.isFavorited
        canLike = await vm.canLike
        canComment = await vm.canComment
        canThumbnails = await vm.canThumbnails
        canRecommendations = await vm.canRecommendations
        sourceName = await vm.sourceName
        sourceDisplay = await vm.sourceDisplay
        errorMessage = await vm.error
        await syncChapters(from: vm)
    }

    private func syncChapters(from vm: ComicDetailViewModel) async {
        visibleChapters = await vm.visibleChapters
        filteredChapterCount = await vm.filteredChapterCount
        canExpandChapters = await vm.canExpandChapters
        isChaptersExpanded = await vm.isChaptersExpanded
        isChaptersAscending = await vm.isChaptersAscending
        chapterGroups = await vm.chapterGroups
        selectedGroupId = await vm.selectedGroupId
    }

    private func handleDownloadTap() async {
        guard let vm = viewModel else { return }
        if details?.readingMode == "gallery" {
            do {
                let result = try await vm.enqueueGalleryDownload()
                if result.added > 0 {
                    toastMessage = "已加入下载队列"
                } else if result.alreadyDownloaded > 0 {
                    toastMessage = "该画廊已下载"
                } else {
                    toastMessage = "已在下载队列中"
                }
            } catch {
                toastMessage = "下载失败: \(error)"
            }
        } else {
            showChapterDownloads = true
        }
    }

    private func openListTarget(title: String, target: [String: JSONValue]) async {
        guard identity.source != "local" else { return }
        do {
            let installed = (try? await container.sourceRepository.listInstalled()) ?? []
            let manifest = installed.first(where: { $0.manifest.id == identity.source })?.manifest
            let instance = try await container.sourceRepository.load(sourceId: identity.source)
            let descriptor = await instance.descriptor
            let source = CategorySource(
                id: identity.source,
                name: manifest?.name ?? (sourceName.isEmpty ? identity.source : sourceName),
                revision: manifest?.version ?? "",
                filters: descriptor.listFilters,
                pagination: descriptor.paginationMode(for: "getList")
            )
            tagListTarget = CategoryEntry(source: source, title: title, target: target)
        } catch {
            toastMessage = "漫画源不可用：\(error)"
        }
    }

    private func openReader(chapterId: String? = nil, fromStart: Bool = false, pageIndexOverride: Int? = nil) async {
        do {
            let requestedId: String?
            if fromStart {
                if let first = try? await directory?.first() {
                    requestedId = first
                } else {
                    requestedId = nil
                }
            } else {
                requestedId = chapterId
            }
            let session = try await ReadingSession.prepare(
                comic: summary,
                details: details,
                requestedChapterId: requestedId,
                policy: .firstAvailableChapter,
                comicRepository: container.comicRepository,
                historyRepository: container.historyRepository
            )
            activeSession = ReaderLaunchTarget(
                session: session,
                pageIndexOverride: fromStart ? 0 : pageIndexOverride
            )
        } catch {
            toastMessage = "无法打开阅读器: \(error)"
        }
    }

    private func copyToPasteboard(_ text: String) {
        #if canImport(UIKit)
            UIPasteboard.general.string = text
        #endif
    }
}

private struct ReaderLaunchTarget: Identifiable {
    let id = UUID()
    let session: PreparedReadingSession
    let pageIndexOverride: Int?
}

private struct ComicRatingStars: View {
    let rating: ComicRating

    var body: some View {
        HStack(spacing: 4) {
            let normalized = rating.max > 0 ? (rating.value / rating.max) * 5.0 : 0
            ForEach(0..<5, id: \.self) { index in
                let fill = normalized - Double(index)
                Image(systemName: fill >= 0.75 ? "star.fill" : (fill >= 0.25 ? "star.leadinghalf.filled" : "star"))
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Text(String(format: "%.1f / %.0f", rating.value, rating.max))
                .font(.caption)
                .foregroundStyle(.secondary)
            if let count = rating.count {
                Text("(\(count))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

private struct ThumbnailTileView: View {
    @EnvironmentObject private var container: OhoAppContainer
    let comic: ComicSummary
    let target: ComicThumbnailTarget

    @State private var image: UIImage?
    @State private var loadedKey: String?
    @State private var isLoading = false

    private var cacheKey: String {
        "thumb::\(comic.identity.key)::\(target.id)::\(target.image["url"]?.stringValue ?? "")"
    }

    var body: some View {
        let resolvedImage = (loadedKey == cacheKey ? image : nil) ?? CoverMemoryCache.shared.image(forKey: cacheKey)

        Color(.tertiarySystemFill)
            .aspectRatio(0.7, contentMode: .fit)
            .overlay {
                if let resolvedImage {
                    Image(uiImage: resolvedImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "photo")
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color(.separator).opacity(0.4), lineWidth: 0.5)
            }
            .contentShape(Rectangle())
            .task(id: cacheKey) {
                await loadThumbnail(for: cacheKey)
            }
    }

    private func loadThumbnail(for key: String) async {
        if let cached = CoverMemoryCache.shared.image(forKey: key) {
            image = cached
            loadedKey = key
            return
        }
        isLoading = true
        defer { isLoading = false }
        if let data = try? await container.comicRepository.thumbnailImage(for: comic, target: target),
            let decoded = await decodeCoverThumbnail(data: data, maxPixelSize: 640)
        {
            CoverMemoryCache.shared.store(decoded, forKey: key)
            image = decoded
            loadedKey = key
        }
    }
}

// MARK: - ComicCoverView

public struct ComicCoverView: View {
    public let comic: ComicSummary

    @EnvironmentObject private var container: OhoAppContainer
    @State private var coverData: Data?
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var saveMessage: String?

    public init(comic: ComicSummary) {
        self.comic = comic
    }

    public var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if isLoading {
                ProgressView()
                    .tint(.white)
            } else if let coverData, let image = UIImage(data: coverData) {
                ZoomableImageView(image: image)
            } else {
                ContentUnavailableView {
                    Label("无法加载封面", systemImage: "photo")
                } actions: {
                    Button("重试") {
                        Task { await loadCover() }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .foregroundStyle(.white)
            }
        }
        .navigationTitle("封面")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await saveToPhotos() }
                } label: {
                    if isSaving {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "square.and.arrow.down")
                    }
                }
                .disabled(coverData == nil || isSaving)
                .accessibilityLabel("保存到相册")
            }
        }
        .alert(
            "提示",
            isPresented: Binding(
                get: { saveMessage != nil },
                set: { if !$0 { saveMessage = nil } }
            )
        ) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(saveMessage ?? "")
        }
        .task {
            await loadCover()
        }
    }

    private func loadCover() async {
        isLoading = true
        coverData = try? await container.comicRepository.cover(for: comic)
        isLoading = false
    }

    private func saveToPhotos() async {
        guard let coverData, !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await PhotosGallerySaver.saveImage(data: coverData)
            saveMessage = "已保存到相册"
        } catch {
            saveMessage = "保存失败: \(error)"
        }
    }
}

// MARK: - ComicCommentsView

public struct ComicCommentsView: View {
    public let identity: ComicIdentity
    public let title: String
    public let commentId: String?

    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: CommentsViewModel?
    @State private var comments: [ComicComment] = []
    @State private var filteredOutCount = 0
    @State private var isFilterEnabled = true
    @State private var canReadReplies = false
    @State private var keywords: [String] = []
    @State private var pagination = PaginationCursorState()
    @State private var hasLoaded = false
    @State private var errorMessage: String?

    @State private var showFilterSheet = false
    @State private var newKeyword = ""
    @State private var selectedReplyComment: ComicComment?

    public init(identity: ComicIdentity, title: String, commentId: String? = nil) {
        self.identity = identity
        self.title = title
        self.commentId = commentId
    }

    public var body: some View {
        List {
            if filteredOutCount > 0 && isFilterEnabled {
                Section {
                    HStack {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                            .foregroundStyle(.secondary)
                        Text("已过滤 \(filteredOutCount) 条评论")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("暂时显示") {
                            Task {
                                guard let vm = viewModel else { return }
                                await vm.setFilterEnabled(false)
                                await syncState(from: vm)
                            }
                        }
                        .font(.caption)
                    }
                }
            }

            if (!hasLoaded || pagination.isLoading) && comments.isEmpty {
                HStack {
                    Spacer()
                    ProgressView("加载评论...")
                    Spacer()
                }
                .listRowSeparator(.hidden)
            } else if let errorMessage, comments.isEmpty {
                ContentUnavailableView(
                    "加载失败",
                    systemImage: "exclamationmark.triangle",
                    description: Text(errorMessage)
                )
                .listRowSeparator(.hidden)
            } else {
                ForEach(comments, id: \.id) { comment in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(comment.author)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            if let timeText = comment.timeText, !timeText.isEmpty {
                                Text(timeText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Text(comment.content)
                            .font(.body)
                            .textSelection(.enabled)

                        if commentId == nil && canReadReplies && comment.replyCount > 0 {
                            Button {
                                selectedReplyComment = comment
                            } label: {
                                Text("\(comment.replyCount) 条回复")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.tint)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                    .onAppear {
                        if comment.id == comments.last?.id, pagination.hasMore, !pagination.isLoadingMore {
                            Task {
                                guard let vm = viewModel else { return }
                                await vm.loadNext()
                                await syncState(from: vm)
                            }
                        }
                    }
                }

                if pagination.isLoadingMore {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .listRowSeparator(.hidden)
                }
            }
        }
        .listStyle(.plain)
        .refreshable {
            guard let vm = viewModel else { return }
            await vm.refresh()
            await syncState(from: vm)
        }
        .navigationTitle(commentId == nil ? "评论" : "回复")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Task {
                        guard let vm = viewModel else { return }
                        await vm.toggleFilterEnabled()
                        await syncState(from: vm)
                    }
                } label: {
                    Image(
                        systemName: isFilterEnabled
                            ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .accessibilityLabel(isFilterEnabled ? "关闭评论过滤" : "开启评论过滤")

                Button {
                    showFilterSheet = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("评论过滤设置")
            }
        }
        .sheet(isPresented: $showFilterSheet) {
            commentFilterSheet
        }
        .navigationDestination(item: $selectedReplyComment) { comment in
            ComicCommentsView(identity: identity, title: title, commentId: comment.id)
        }
        .task {
            await bootstrap()
        }
    }

    private var commentFilterSheet: some View {
        NavigationStack {
            List {
                Section("过滤开关") {
                    Toggle(
                        "启用关键词过滤",
                        isOn: Binding(
                            get: { isFilterEnabled },
                            set: { value in
                                Task {
                                    guard let vm = viewModel else { return }
                                    await vm.setFilterEnabled(value)
                                    await syncState(from: vm)
                                }
                            }
                        ))
                }

                Section("添加屏蔽关键词") {
                    HStack {
                        TextField("输入关键词", text: $newKeyword)
                            .textInputAutocapitalization(.never)
                        Button("添加") {
                            let trimmed = newKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            newKeyword = ""
                            Task {
                                guard let vm = viewModel else { return }
                                _ = try? await vm.filterPreferences.add(trimmed)
                                await vm.reloadKeywords()
                                await syncState(from: vm)
                            }
                        }
                        .disabled(newKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                if !keywords.isEmpty {
                    Section("已屏蔽关键词 (\(keywords.count))") {
                        ForEach(keywords, id: \.self) { keyword in
                            Text(keyword)
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) {
                                        Task {
                                            guard let vm = viewModel else { return }
                                            let updated = keywords.filter { $0 != keyword }
                                            try? await vm.filterPreferences.setKeywords(updated)
                                            await vm.reloadKeywords()
                                            await syncState(from: vm)
                                        }
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("评论过滤")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showFilterSheet = false }
                }
            }
        }
    }

    private func bootstrap() async {
        if viewModel == nil {
            viewModel = CommentsViewModel(
                identity: identity,
                commentId: commentId,
                comicRepository: container.comicRepository,
                filterPreferences: CommentFilterPreferences(store: container.preferencesStore)
            )
        }
        guard let vm = viewModel else { return }
        await vm.refresh()
        await syncState(from: vm)
        hasLoaded = true
    }

    private func syncState(from vm: CommentsViewModel) async {
        comments = await vm.comments
        filteredOutCount = await vm.filteredOutCount
        isFilterEnabled = await vm.isFilterEnabled
        canReadReplies = await vm.canReadReplies
        keywords = await vm.keywords
        pagination = await vm.pagination
        errorMessage = await vm.error
    }
}
