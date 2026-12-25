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
    @State private var viewingImageIndex: Int?
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                ForEach(visibleCards, id: \.card) { entry in
                    cardView(for: entry)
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
            let homePrefs = HomePreferences(store: container.preferencesStore)
            let stream = await homePrefs.watch()
            for await _ in stream {
                await load()
            }
        }
        .onAppear {
            Task { await load() }
        }
        .fullScreenCover(
            isPresented: Binding(
                get: { viewingImageIndex != nil },
                set: { if !$0 { viewingImageIndex = nil } }
            )
        ) {
            if let index = viewingImageIndex, !previews.imageFavorites.isEmpty {
                FavoriteImageViewer(
                    items: previews.imageFavorites,
                    initialIndex: min(index, previews.imageFavorites.count - 1),
                    onRemoved: {
                        Task { await load() }
                    }
                )
                .environmentObject(container)
            }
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
        if let err = await vm.error, err != errorMessage {
            container.notifications.error(err)
        }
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
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }

                    Spacer()

                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if entry.showsThumbnails {
                thumbnailStrip(for: entry.card)
            }

            if entry.card == .localComics {
                HStack(spacing: 12) {
                    if activeDownloadCount > 0 {
                        NavigationLink(value: OhoRoute.downloads(nil)) {
                            Label("\(activeDownloadCount) 个任务", systemImage: "arrow.down.circle")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    Spacer()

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
                    LazyHStack(spacing: 8) {
                        ForEach(Array(previews.following.prefix(10)), id: \.comic.identity.key) { entry in
                            NavigationLink(value: OhoRoute.comicDetail(entry.comic)) {
                                HomePreviewThumbnail(comic: entry.comic)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        case .imageFavorites:
            if !previews.imageFavorites.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        let previewItems = Array(previews.imageFavorites.prefix(10))
                        ForEach(Array(previewItems.enumerated()), id: \.element.key) { index, item in
                            Button {
                                viewingImageIndex = index
                            } label: {
                                FavoriteImageThumbnailView(item: item, width: 96, height: 128, cornerRadius: 6)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        case .history:
            if !previews.history.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(Array(previews.history.prefix(10)), id: \.identity.key) { entry in
                            NavigationLink(value: OhoRoute.comicDetail(entry.summary)) {
                                HomePreviewThumbnail(comic: entry.summary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        case .readLater:
            if !previews.readLater.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(Array(previews.readLater.prefix(10)), id: \.identity.key) { entry in
                            NavigationLink(value: OhoRoute.comicDetail(entry.summary)) {
                                HomePreviewThumbnail(comic: entry.summary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        case .localComics:
            if !previews.localItems.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(Array(previews.localItems.prefix(10))) { item in
                            switch item {
                            case .imported(let comic):
                                NavigationLink(value: OhoRoute.reader(ReaderRoutePayload(comic: comic.summary))) {
                                    HomePreviewThumbnail(comic: comic.summary)
                                }
                                .buttonStyle(.plain)
                            case .downloaded(let comic, _):
                                NavigationLink(
                                    value: OhoRoute.reader(
                                        ReaderRoutePayload(comic: comic, isOffline: true)
                                    )
                                ) {
                                    HomePreviewThumbnail(comic: comic)
                                }
                                .buttonStyle(.plain)
                            }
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

    var body: some View {
        ComicCoverImageView(comic: comic, width: 96, height: 128, cornerRadius: 6)
            .accessibilityLabel(comic.title)
    }
}

/// Shared thumbnail loader for `ImageFavorite` stored images.
struct FavoriteImageThumbnailView: View {
    @EnvironmentObject private var container: OhoAppContainer

    let item: ImageFavorite
    var width: CGFloat? = nil
    var height: CGFloat? = nil
    var cornerRadius: CGFloat = 8
    var aspectRatio: CGFloat? = nil
    var preserveAspectRatio: Bool = false

    @State private var image: UIImage?
    @State private var loadedKey: String?
    @State private var failedKey: String?
    @State private var isLoading = false

    private var cacheKey: String {
        "fav::\(item.key)"
    }

    var body: some View {
        let resolvedImage = (loadedKey == cacheKey ? image : nil) ?? CoverMemoryCache.shared.image(forKey: cacheKey)
        let hasFailed = failedKey == cacheKey && !isLoading

        Group {
            if preserveAspectRatio {
                if let resolvedImage {
                    Image(uiImage: resolvedImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                } else {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color(.tertiarySystemFill))
                        .aspectRatio(0.75, contentMode: .fit)
                        .overlay {
                            if hasFailed {
                                Image(systemName: "photo.badge.exclamationmark")
                                    .font(.title3)
                                    .foregroundStyle(.secondary)
                            } else {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                }
            } else {
                let base = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(.tertiarySystemFill))
                    .frame(width: width, height: height)

                Group {
                    if let aspectRatio {
                        base.aspectRatio(aspectRatio, contentMode: .fit)
                    } else {
                        base
                    }
                }
                .overlay {
                    if let resolvedImage {
                        Image(uiImage: resolvedImage)
                            .resizable()
                            .scaledToFill()
                    } else if hasFailed {
                        Image(systemName: "photo.badge.exclamationmark")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
        }
        .task(id: cacheKey) {
            await loadThumbnail(for: cacheKey)
        }
    }

    private func loadThumbnail(for key: String) async {
        if let cached = CoverMemoryCache.shared.image(forKey: key) {
            image = cached
            loadedKey = key
            failedKey = nil
            return
        }
        isLoading = true
        failedKey = nil
        defer { isLoading = false }
        do {
            let data = try await container.imageFavoritesRepository.image(for: item)
            guard !Task.isCancelled else { return }
            if let decoded = await decodeCoverThumbnail(data: data, maxPixelSize: 600) ?? UIImage(data: data) {
                CoverMemoryCache.shared.store(decoded, forKey: key)
                image = decoded
                loadedKey = key
                failedKey = nil
            } else {
                failedKey = key
            }
        } catch {
            if !Task.isCancelled {
                failedKey = key
            }
        }
    }
}
