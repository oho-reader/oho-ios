import Foundation
import OhoCore
import SwiftUI

// MARK: - ComicDetailView

public struct ComicDetailView: View {
    public let identity: ComicIdentity
    public let initialSummary: ComicSummary?

    @EnvironmentObject private var container: OhoAppContainer

    @State private var viewModel: ComicDetailViewModel?
    @State private var state: ComicDetailViewModel.State

    @State private var isDescriptionExpanded = false
    @State private var isDescriptionTruncated = false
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
        _state = State(initialValue: ComicDetailViewModel.State(identity: identity, initialSummary: initialSummary))
    }

    private var shouldShowSkeleton: Bool {
        !state.hasLoaded && state.error == nil
    }

    private var currentHistoryEntry: HistoryEntry? {
        container.annotations.historyEntryByKey[identity.key]
    }

    public var body: some View {
        ScrollView {
            if shouldShowSkeleton {
                ComicDetailSkeletonView(isLocal: identity.source == "local")
                    .padding(16)
                    .transition(.opacity)
            } else {
                LazyVStack(alignment: .leading, spacing: 14) {
                    headerSection
                    if state.areActionsReady {
                        actionButtonsRow
                    } else {
                        Color.clear
                            .frame(height: 36)
                            .accessibilityHidden(true)
                    }
                    primaryButtonsRow
                    if let historyEntry = currentHistoryEntry {
                        lastReadPill(historyEntry)
                    }
                    if let description = state.details?.description,
                        !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    {
                        descriptionSection(description)
                    }
                    metadataSection
                    chaptersSection
                    if state.canThumbnails && (!state.thumbnails.isEmpty || state.hasMoreThumbnails) {
                        thumbnailsSection
                    }
                    if state.canRecommendations && !state.recommendations.isEmpty {
                        recommendationsSection
                    }
                }
                .padding(16)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: shouldShowSkeleton)
        .background(Color(.systemBackground))
        .navigationTitle(showNavTitle && !shouldShowSkeleton ? state.summary.title : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        copyToPasteboard(state.summary.title)
                        container.notifications.success("已复制标题")
                    } label: {
                        Label("复制标题", systemImage: "doc.on.doc")
                    }
                    Button {
                        copyToPasteboard(identity.id)
                        container.notifications.success("已复制 ID")
                    } label: {
                        Label("复制 ID", systemImage: "number")
                    }
                    if identity.source != "local" {
                        Button {
                            Task { await viewModel?.refreshInformation() }
                        } label: {
                            Label("刷新信息", systemImage: "arrow.clockwise")
                        }
                        .disabled(state.isLoading)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .refreshable {
            await viewModel?.refreshInformation()
        }
        .sheet(
            isPresented: $showFavoriteSheet,
            onDismiss: {
                Task { await viewModel?.refreshMembership() }
            }
        ) {
            FavoriteSelectionView(comic: state.summary)
        }
        .sheet(isPresented: $showChapterDownloads) {
            if state.details != nil || state.hasDirectory {
                NavigationStack {
                    ChapterDownloadView(
                        comic: state.summary,
                        chapters: state.details?.chapters ?? state.visibleChapters,
                        groups: state.chapterGroups
                    )
                }
            }
        }
        .navigationDestination(isPresented: $showCover) {
            ComicCoverView(comic: state.summary)
        }
        .navigationDestination(isPresented: $showComments) {
            ComicCommentsView(identity: identity, title: state.summary.title)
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
        .navigationDestination(item: $activeSession) { target in
            ReaderView(
                session: target.session,
                initialPageOverride: target.pageIndexOverride
            )
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
            .navigationBarBackButtonHidden(true)
        }
        .onChange(of: activeSession) { _, newValue in
            if newValue == nil {
                Task { await viewModel?.refreshHistory() }
            }
        }
        .task {
            await runViewModel()
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(alignment: .top, spacing: 16) {
            Button {
                showCover = true
            } label: {
                ComicCoverImageView(comic: state.summary, width: 104, height: 148, cornerRadius: 12)
                    .shadow(color: .black.opacity(0.12), radius: 6, x: 0, y: 3)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 8) {
                Text(state.summary.title.isEmpty ? "加载中..." : state.summary.title)
                    .font(.title3.weight(.semibold))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .onAppear { showNavTitle = false }
                    .onDisappear { showNavTitle = true }

                if let subtitle = state.details?.detailSubtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                Text(
                    state.sourceName.isEmpty
                        ? (identity.source == "local" ? "本地漫画" : identity.source) : state.sourceName
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let errorMessage = state.error {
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
            if currentHistoryEntry != nil {
                actionCapsule(
                    title: "从头开始",
                    systemImage: "arrow.counterclockwise"
                ) {
                    Task { await openReader(fromStart: true) }
                }
            }

            actionCapsule(
                title: "稍后再看",
                systemImage: state.isReadLater ? "clock.fill" : "clock",
                active: state.isReadLater
            ) {
                Task { _ = try? await viewModel?.toggleReadLater() }
            }

            actionCapsule(
                title: state.isFavorited ? "已收藏" : "收藏",
                systemImage: state.isFavorited ? "bookmark.fill" : "bookmark",
                active: state.isFavorited
            ) {
                showFavoriteSheet = true
            }

            if identity.source != "local" {
                actionCapsule(
                    title: state.isFollowing ? "已追更" : "追更",
                    systemImage: state.isFollowing ? "bell.fill" : "bell",
                    active: state.isFollowing
                ) {
                    Task { _ = try? await viewModel?.toggleFollowing() }
                }
            }

            if state.canLike {
                let likeDisabled = state.isLiked && !(state.details?.canUnlike ?? true)
                actionCapsule(
                    title: state.likesCount.map { "\($0)" } ?? "点赞",
                    systemImage: state.isLiked ? "heart.fill" : "heart",
                    active: state.isLiked,
                    isDisabled: likeDisabled
                ) {
                    Task {
                        do {
                            _ = try await viewModel?.toggleLike()
                        } catch {
                            container.notifications.error("\(error)")
                        }
                    }
                }
            }

            if state.canComment {
                actionCapsule(
                    title: state.summary.commentCount.map { "\($0)" } ?? "评论",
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
        isDisabled: Bool = false,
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
            .opacity(isDisabled ? 0.55 : 1)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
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
                .disabled(state.isLoading || state.error != nil)
            }

            Button {
                Task { await openReader(fromStart: false) }
            } label: {
                Label(currentHistoryEntry != nil ? "继续阅读" : "开始阅读", systemImage: "play.circle")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Capsule().fill(.tint))
                    .foregroundStyle(Color.white)
            }
            .buttonStyle(.plain)
            .disabled(state.isLoading || state.error != nil)
        }
    }

    private func lastReadPill(_ entry: HistoryEntry) -> some View {
        let palette = ComicTagStyle.neutral
        return HStack(spacing: 6) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(
                state.details?.readingMode == "gallery"
                    ? "上次阅读：第 \(entry.pageIndex + 1) 页"
                    : "上次阅读：\(entry.title) · 第 \(entry.pageIndex + 1) 页"
            )
            .font(.subheadline.weight(.medium))
            .foregroundStyle(palette.foreground)
            .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(palette.background)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 0.5)
        }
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
        let activeDisplay = state.sourceDisplay ?? container.displayMetadata.display(for: identity.source)
        if let display = activeDisplay, !display.detail.isEmpty {
            for key in display.detail {
                guard let field = state.summary.fields[key], field.state == "value", !field.items.isEmpty else {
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
            for (key, field) in state.summary.fields.sorted(by: { $0.key < $1.key })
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
        let statusText = state.details?.status?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasStatus = statusText != nil && !(statusText?.isEmpty ?? true)

        if !groups.isEmpty || hasStatus {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeading("信息")

                ForEach(Array(groups.enumerated()), id: \.element.id) { groupIndex, group in
                    let groupPalette = ComicTagStyle.palette(for: groupIndex)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(container.displayMetadata.translateGroupLabel(group.label, fieldId: group.id))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)

                        if group.type == "rating", let rating = group.items.compactMap(\.rating).first {
                            ComicRatingStars(rating: rating)
                        } else {
                            JustifiedFlowLayout(spacing: 8, runSpacing: 8, justifyRows: false) {
                                ForEach(Array(group.items.enumerated()), id: \.offset) { _, item in
                                    let displayText = container.displayMetadata.displayLabel(for: item)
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
                                                detailMetadataChip(displayText, palette: groupPalette)
                                            }
                                            .buttonStyle(.plain)
                                            .contextMenu {
                                                Button {
                                                    copyToPasteboard(item.text ?? displayText)
                                                    container.notifications.success("已复制")
                                                } label: {
                                                    Label("复制原标签", systemImage: "doc.on.doc")
                                                }
                                            }
                                        } else {
                                            detailMetadataChip(displayText, palette: ComicTagStyle.neutral)
                                                .contextMenu {
                                                    Button {
                                                        copyToPasteboard(item.text ?? displayText)
                                                        container.notifications.success("已复制")
                                                    } label: {
                                                        Label("复制", systemImage: "doc.on.doc")
                                                    }
                                                }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                if let statusText, !statusText.isEmpty {
                    detailMetadataChip(statusText, palette: ComicTagStyle.neutral)
                }
            }
        }
    }

    private func detailMetadataChip(_ text: String, palette: ComicTagStyle.Palette) -> some View {
        Text(text)
            .font(.subheadline.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(palette.background)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(palette.border, lineWidth: 0.5)
            }
            .foregroundStyle(palette.foreground)
    }

    // MARK: - Chapters

    @ViewBuilder
    private var chaptersSection: some View {
        if state.details?.readingMode != "gallery" && !state.visibleChapters.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Divider()
                    .padding(.top, 4)

                HStack {
                    Text("章节 (\(state.filteredChapterCount))")
                        .font(.title3.weight(.semibold))
                    Spacer()
                    if state.chapterGroups.count > 1 {
                        Picker(
                            "分组",
                            selection: Binding(
                                get: { state.selectedGroupId },
                                set: { newValue in
                                    Task { await viewModel?.selectGroup(newValue) }
                                }
                            )
                        ) {
                            ForEach(state.chapterGroups, id: \.id) { group in
                                Text(group.title).tag(group.id)
                            }
                        }
                        .pickerStyle(.menu)
                    }
                    Button {
                        Task { await viewModel?.toggleChapterOrder() }
                    } label: {
                        Image(systemName: state.isChaptersAscending ? "arrow.down" : "arrow.up")
                            .font(.subheadline.weight(.medium))
                    }
                    .accessibilityLabel(state.isChaptersAscending ? "正序" : "倒序")
                }

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(state.visibleChapters, id: \.id) { chapter in
                        let isCurrent = currentHistoryEntry?.chapterId == chapter.id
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

                if state.canExpandChapters {
                    Button {
                        Task { await viewModel?.toggleChaptersExpanded() }
                    } label: {
                        Label(
                            state.isChaptersExpanded ? "收起章节" : "显示全部 (\(state.filteredChapterCount))",
                            systemImage: state.isChaptersExpanded ? "chevron.up" : "chevron.down"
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
                ForEach(state.thumbnails, id: \.id) { target in
                    Button {
                        Task {
                            await openReader(chapterId: target.chapterId, pageIndexOverride: target.pageIndex)
                        }
                    } label: {
                        VStack(spacing: 4) {
                            ThumbnailTileView(comic: state.summary, target: target)
                            Text("P\(target.pageIndex + 1)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .onAppear {
                        if target.id == state.thumbnails.last?.id,
                            state.hasMoreThumbnails,
                            !state.isLoadingThumbnails
                        {
                            Task { await viewModel?.loadMoreThumbnails() }
                        }
                    }
                }
            }

            if state.isLoadingThumbnails {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .padding(.vertical, 8)
            } else if state.hasMoreThumbnails {
                Button("加载更多预览") {
                    Task { await viewModel?.loadMoreThumbnails() }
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
                ForEach(state.recommendations, id: \.identity.key) { item in
                    Button {
                        selectedRecommendation = item
                    } label: {
                        ComicRowView(
                            comic: item,
                            sourceBadge: state.sourceName.isEmpty ? item.sourceId : state.sourceName
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Data Loading & Actions

    private func runViewModel() async {
        let vm: ComicDetailViewModel
        if let existing = viewModel {
            vm = existing
        } else {
            let created = ComicDetailViewModel(
                identity: identity,
                initialSummary: initialSummary,
                comicRepository: container.comicRepository,
                historyRepository: container.historyRepository,
                favoritesRepository: container.favoritesRepository,
                readLaterRepository: container.readLaterRepository,
                followingRepository: container.followingRepository,
                downloadRepository: container.downloadRepository
            )
            viewModel = created
            vm = created
        }

        let stream = await vm.stateStream()
        let observer = Task {
            for await snapshot in stream {
                state = snapshot
            }
        }
        defer { observer.cancel() }

        let alreadyLoaded = await vm.state.hasLoaded
        if !alreadyLoaded {
            await vm.load(forceRefresh: false)
            let loaded = await vm.state
            if loaded.canThumbnails {
                Task { await vm.loadMoreThumbnails() }
            }
            if loaded.canRecommendations {
                Task { await vm.loadRecommendations() }
            }
        }
        await observer.value
    }

    private func handleDownloadTap() async {
        guard let vm = viewModel else { return }
        if state.details?.readingMode == "gallery" {
            do {
                let result = try await vm.enqueueGalleryDownload()
                if result.added > 0 {
                    container.notifications.success("已加入下载队列")
                } else if result.alreadyDownloaded > 0 {
                    container.notifications.notify("该画廊已下载")
                } else {
                    container.notifications.notify("已在下载队列中")
                }
            } catch {
                container.notifications.error("下载失败: \(error)")
            }
        } else {
            let chapters = state.details?.chapters ?? state.allChapters
            if chapters.count == 1, let singleChapter = chapters.first {
                do {
                    let result = try await vm.enqueueChapterDownload(singleChapter)
                    if result.added > 0 {
                        container.notifications.success("已加入下载队列")
                    } else if result.alreadyDownloaded > 0 {
                        container.notifications.notify("该章节已下载")
                    } else {
                        container.notifications.notify("已在下载队列中")
                    }
                } catch {
                    container.notifications.error("下载失败: \(error)")
                }
            } else {
                showChapterDownloads = true
            }
        }
    }

    private func openListTarget(title: String, target: [String: JSONValue]) async {
        guard let vm = viewModel else { return }
        do {
            tagListTarget = try await vm.resolveListTarget(title: title, target: target)
        } catch {
            container.notifications.error("漫画源不可用：\(error)")
        }
    }

    private func openReader(chapterId: String? = nil, fromStart: Bool = false, pageIndexOverride: Int? = nil) async {
        guard let vm = viewModel else { return }
        do {
            let session = try await vm.prepareReadingSession(chapterId: chapterId, fromStart: fromStart)
            activeSession = ReaderLaunchTarget(
                session: session,
                pageIndexOverride: fromStart ? 0 : pageIndexOverride
            )
        } catch {
            container.notifications.error("无法打开阅读器: \(error)")
        }
    }

    private func copyToPasteboard(_ text: String) {
        #if canImport(UIKit)
            UIPasteboard.general.string = text
        #endif
    }
}

private struct ReaderLaunchTarget: Identifiable, Hashable {
    let id = UUID()
    let session: PreparedReadingSession
    let pageIndexOverride: Int?

    static func == (lhs: ReaderLaunchTarget, rhs: ReaderLaunchTarget) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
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
        let cropSuffix: String
        if let crop = target.crop {
            cropSuffix = "::\(crop.x),\(crop.y),\(crop.width),\(crop.height)"
        } else {
            cropSuffix = ""
        }
        return "thumb::\(comic.identity.key)::\(target.id)::\(target.image["url"]?.stringValue ?? "")\(cropSuffix)"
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
            let decoded = await decodeThumbnailImage(data: data, crop: target.crop, maxPixelSize: 640)
        {
            CoverMemoryCache.shared.store(decoded, forKey: key)
            image = decoded
            loadedKey = key
        }
    }
}

// MARK: - Detail Skeleton

private struct ComicDetailSkeletonView: View {
    let isLocal: Bool

    private let actionChipWidths: [CGFloat] = [84, 72, 72, 68]
    private let metadataChipWidths: [CGFloat] = [68, 86, 74, 94, 62, 80]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header: cover + title / subtitle / source lines
            HStack(alignment: .top, spacing: 16) {
                skeletonBlock(cornerRadius: 12)
                    .frame(width: 104, height: 148)

                VStack(alignment: .leading, spacing: 10) {
                    skeletonBlock(cornerRadius: 6)
                        .frame(maxWidth: .infinity)
                        .frame(height: 22)
                    skeletonBlock(cornerRadius: 6)
                        .frame(width: 150, height: 22)
                    skeletonBlock(cornerRadius: 5)
                        .frame(width: 116, height: 15)
                        .padding(.top, 2)
                    skeletonBlock(cornerRadius: 4)
                        .frame(width: 72, height: 13)
                }
                Spacer(minLength: 0)
            }

            // Action capsules
            JustifiedFlowLayout(spacing: 8, justifyRows: false) {
                ForEach(Array(actionChipWidths.enumerated()), id: \.offset) { _, width in
                    Capsule()
                        .fill(Color(.secondarySystemFill))
                        .frame(width: width, height: 34)
                }
            }

            // Primary buttons
            HStack(spacing: 12) {
                if !isLocal {
                    Capsule()
                        .fill(Color(.secondarySystemFill))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                }
                Capsule()
                    .fill(Color(.secondarySystemFill))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
            }

            // Description section
            VStack(alignment: .leading, spacing: 8) {
                Divider()
                    .padding(.top, 4)
                skeletonBlock(cornerRadius: 6)
                    .frame(width: 48, height: 22)
                skeletonBlock(cornerRadius: 5)
                    .frame(maxWidth: .infinity)
                    .frame(height: 14)
                skeletonBlock(cornerRadius: 5)
                    .frame(maxWidth: .infinity)
                    .frame(height: 14)
                skeletonBlock(cornerRadius: 5)
                    .frame(width: 210, height: 14)
            }

            // Metadata section
            VStack(alignment: .leading, spacing: 10) {
                Divider()
                    .padding(.top, 4)
                skeletonBlock(cornerRadius: 6)
                    .frame(width: 48, height: 22)
                skeletonBlock(cornerRadius: 4)
                    .frame(width: 44, height: 14)
                JustifiedFlowLayout(spacing: 8, runSpacing: 8, justifyRows: false) {
                    ForEach(Array(metadataChipWidths.enumerated()), id: \.offset) { _, width in
                        skeletonBlock(cornerRadius: 10)
                            .frame(width: width, height: 32)
                    }
                }
            }

            // Chapters section
            VStack(alignment: .leading, spacing: 10) {
                Divider()
                    .padding(.top, 4)
                HStack {
                    skeletonBlock(cornerRadius: 6)
                        .frame(width: 96, height: 22)
                    Spacer()
                    skeletonBlock(cornerRadius: 5)
                        .frame(width: 24, height: 20)
                }
                VStack(spacing: 8) {
                    ForEach(0..<4, id: \.self) { _ in
                        HStack(spacing: 8) {
                            skeletonBlock(cornerRadius: 10)
                                .frame(maxWidth: .infinity)
                                .frame(height: 40)
                            skeletonBlock(cornerRadius: 10)
                                .frame(maxWidth: .infinity)
                                .frame(height: 40)
                        }
                    }
                }
            }
        }
        .modifier(SkeletonShimmerModifier())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在加载漫画详情")
    }

    private func skeletonBlock(cornerRadius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color(.secondarySystemFill))
    }
}

private struct SkeletonShimmerModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var isAnimating = false

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content
                .overlay {
                    GeometryReader { proxy in
                        let width = max(proxy.size.width, 1)
                        let highlight = Color.white.opacity(colorScheme == .dark ? 0.16 : 0.55)
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: highlight, location: 0.5),
                                .init(color: .clear, location: 1),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        .frame(width: width * 0.75)
                        .offset(x: isAnimating ? width * 1.25 : -width * 0.9)
                        .animation(
                            .linear(duration: 1.35).repeatForever(autoreverses: false),
                            value: isAnimating
                        )
                    }
                    .allowsHitTesting(false)
                }
                .mask(content)
                .onAppear {
                    isAnimating = true
                }
        }
    }
}
