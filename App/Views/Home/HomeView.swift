import OhoCore
import SwiftUI

/// Home screen displaying ordered/filtered cards (`追更`, `图片收藏`, `历史`, `稍后再看`, `本地`)
/// respecting `HomePreferences`, each with optional horizontal 96×128 thumbnail preview strips.
struct HomeView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var visibleCards: [HomeCardEntry] = []
    @State private var previews = HomePreviews()
    @State private var localComicCount = 0
    @State private var activeDownloadCount = 0
    @State private var showImportSheet = false
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                }

                if visibleCards.isEmpty && !isLoading {
                    ContentUnavailableView(
                        "没有显示的卡片",
                        systemImage: "square.stack.3d.up.slash",
                        description: Text("可在设置中重新启用首页卡片")
                    )
                    .padding(.top, 48)
                } else {
                    ForEach(visibleCards, id: \.card) { entry in
                        cardView(for: entry)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("首页")
        .navigationBarTitleDisplayMode(.large)
        .refreshable {
            await load()
        }
        .task {
            await load()
        }
        .sheet(
            isPresented: $showImportSheet,
            onDismiss: {
                Task { await load() }
            }
        ) {
            NavigationStack {
                ImportComicsSheet()
            }
            .environmentObject(container)
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        let vm = HomeViewModel(
            homePreferences: HomePreferences(store: container.preferencesStore),
            historyRepository: container.historyRepository,
            readLaterRepository: container.readLaterRepository,
            importedComicsRepository: container.importedComicsRepository,
            downloadRepository: container.downloadRepository,
            imageFavoritesRepository: container.imageFavoritesRepository,
            followingRepository: container.followingRepository,
            previewLimit: 10
        )
        await vm.load()
        visibleCards = await vm.visibleCards
        previews = await vm.previews
        localComicCount = await vm.localComicCount
        activeDownloadCount = await vm.activeDownloadCount
        errorMessage = await vm.error
    }

    @ViewBuilder
    private func cardView(for entry: HomeCardEntry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: OhoRoute.homeDestination(entry.card)) {
                HStack(spacing: 10) {
                    Image(systemName: iconName(for: entry.card))
                        .font(.headline)
                        .foregroundStyle(.tint)
                        .frame(width: 26)

                    Text(entry.card.label)
                        .font(.headline)
                        .foregroundStyle(.primary)

                    if entry.card == .localComics {
                        Text("\(localComicCount)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Color(.tertiarySystemFill), in: Capsule())
                    } else if entry.card == .following {
                        let unreadCount = previews.following.filter(\.hasUpdates).count
                        if unreadCount > 0 {
                            Text("\(unreadCount) 更新")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(.tint, in: Capsule())
                        }
                    }

                    Spacer()

                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if entry.card == .localComics {
                HStack(spacing: 10) {
                    Spacer()

                    if activeDownloadCount > 0 {
                        NavigationLink(value: OhoRoute.downloads(nil)) {
                            Label("\(activeDownloadCount) 个任务", systemImage: "arrow.down.circle")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    Button {
                        showImportSheet = true
                    } label: {
                        Label("导入漫画", systemImage: "square.and.arrow.down")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if entry.showsThumbnails {
                thumbnailStrip(for: entry.card)
            }
        }
        .padding(14)
        .background(
            Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private func thumbnailStrip(for card: HomeCard) -> some View {
        switch card {
        case .following:
            if !previews.following.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(Array(previews.following.prefix(10)), id: \.comic.identity.key) { entry in
                            NavigationLink(value: OhoRoute.comicDetail(entry.comic)) {
                                HomePreviewThumbnail(
                                    comic: entry.comic,
                                    badgeText: entry.hasUpdates ? "\(entry.unread.count)" : nil
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        case .imageFavorites:
            if !previews.imageFavorites.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(Array(previews.imageFavorites.prefix(10)), id: \.key) { item in
                            NavigationLink(value: OhoRoute.homeDestination(.imageFavorites)) {
                                FavoriteImageThumbnailView(item: item, width: 96, height: 128)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        case .history:
            if !previews.history.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(Array(previews.history.prefix(10)), id: \.identity.key) { entry in
                            NavigationLink(value: OhoRoute.comicDetail(entry.summary)) {
                                HomePreviewThumbnail(comic: entry.summary, badgeText: entry.progressLabel)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        case .readLater:
            if !previews.readLater.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(Array(previews.readLater.prefix(10)), id: \.identity.key) { entry in
                            NavigationLink(value: OhoRoute.comicDetail(entry.summary)) {
                                HomePreviewThumbnail(comic: entry.summary, badgeText: nil)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        case .localComics:
            if !previews.localComics.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(Array(previews.localComics.prefix(10)), id: \.id) { comic in
                            let summary = ComicSummary(sourceId: "local", id: comic.id, title: comic.title)
                            NavigationLink(value: OhoRoute.localChapters(.local(comic.id))) {
                                HomePreviewThumbnail(comic: summary, badgeText: "\(comic.chapters.count) 章")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func iconName(for card: HomeCard) -> String {
        switch card {
        case .following: return "bell.badge"
        case .imageFavorites: return "photo.on.rectangle.angled"
        case .history: return "clock.arrow.circlepath"
        case .readLater: return "bookmark.circle"
        case .localComics: return "internaldrive"
        }
    }
}

private struct HomePreviewThumbnail: View {
    let comic: ComicSummary
    let badgeText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .bottomTrailing) {
                ComicCoverImageView(comic: comic, width: 96, height: 128, cornerRadius: 8)
                if let badgeText, !badgeText.isEmpty {
                    Text(badgeText)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 4))
                        .padding(4)
                }
            }
            Text(comic.title)
                .font(.caption2)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .frame(width: 96, alignment: .leading)
        }
    }
}

/// Shared thumbnail loader for `ImageFavorite` stored images.
struct FavoriteImageThumbnailView: View {
    @EnvironmentObject private var container: OhoAppContainer

    let item: ImageFavorite
    var width: CGFloat? = nil
    var height: CGFloat? = nil
    var cornerRadius: CGFloat = 8

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color(.tertiarySystemFill))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: item.key) {
            if let data = try? await container.imageFavoritesRepository.image(for: item),
                let decoded = UIImage(data: data)
            {
                image = decoded
            }
        }
    }
}
