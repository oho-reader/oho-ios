import OhoCore
import SwiftUI

/// Directly observes `WKWebViewSourceSession` so sheet presentation and dismissal react immediately.
private struct GlobalWebViewSheetModifier: ViewModifier {
    @ObservedObject var session: WKWebViewSourceSession

    func body(content: Content) -> some View {
        content.sheet(
            item: Binding(
                get: { session.activeRequest },
                set: { newValue in
                    if newValue == nil, session.activeRequest != nil {
                        Task { await session.cancel() }
                    }
                }
            )
        ) { request in
            NavigationStack {
                SourceWebViewSheet(
                    options: request.options,
                    onComplete: { webView, result, _ in
                        Task { await session.complete(webView: webView, result: result) }
                    },
                    onCancel: { webView in
                        Task { await session.cancel(webView: webView) }
                    }
                )
            }
        }
    }
}

/// Root 4-tab iOS shell (`首页`, `收藏`, `探索`, `分类`) with shared Search/Settings toolbar
/// actions, `OhoRoute` navigation destinations, and global `WKWebViewSourceSession` sheet.
struct AppShellView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @State private var selectedTab: ShellTab = .home
    @State private var homePath = NavigationPath()
    @State private var favoritesPath = NavigationPath()
    @State private var explorePath = NavigationPath()
    @State private var categoryPath = NavigationPath()

    enum ShellTab: Hashable {
        case home
        case favorites
        case explore
        case category
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            tabStack(path: $homePath) {
                HomeView()
            }
            .tabItem {
                Label("首页", systemImage: "house")
            }
            .tag(ShellTab.home)

            tabStack(path: $favoritesPath) {
                FavoritesView()
            }
            .tabItem {
                Label("收藏", systemImage: "bookmark")
            }
            .tag(ShellTab.favorites)

            tabStack(path: $explorePath) {
                ExploreView()
            }
            .tabItem {
                Label("探索", systemImage: "safari")
            }
            .tag(ShellTab.explore)

            tabStack(path: $categoryPath) {
                CategoryView()
            }
            .tabItem {
                Label("分类", systemImage: "square.grid.2x2")
            }
            .tag(ShellTab.category)
        }
        .modifier(GlobalWebViewSheetModifier(session: container.webViewSession))
    }

    @ViewBuilder
    private func tabStack<Root: View>(
        path: Binding<NavigationPath>,
        @ViewBuilder root: () -> Root
    ) -> some View {
        NavigationStack(path: path) {
            root()
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        NavigationLink(value: OhoRoute.search(SearchRoutePayload())) {
                            Image(systemName: "magnifyingglass")
                        }
                        .accessibilityLabel("搜索")

                        NavigationLink(value: OhoRoute.settings) {
                            Image(systemName: "gearshape")
                        }
                        .accessibilityLabel("设置")
                    }
                }
                .navigationDestination(for: OhoRoute.self) { route in
                    destinationView(for: route)
                }
        }
    }

    @ViewBuilder
    private func destinationView(for route: OhoRoute) -> some View {
        Group {
            switch route {
            case .comicDetail(let comic):
                ComicDetailView(identity: comic.identity, initialSummary: comic)
            case .comicCover(let comic):
                ComicCoverView(comic: comic)
            case .comicComments(let comic):
                ComicCommentsView(identity: comic.identity, title: comic.title)
            case .reader(let payload):
                ReaderRouteHostView(
                    comic: payload.comic,
                    initialChapterId: payload.initialChapterId,
                    initialPageIndex: payload.initialPageIndex
                )
            case .search(let payload):
                SearchView(initialQuery: payload.query, initialSourceId: payload.sourceId)
            case .settings:
                SettingsView()
            case .homeDestination(let card):
                switch card {
                case .following:
                    FollowingView()
                case .imageFavorites:
                    ImageFavoritesView()
                case .history:
                    HistoryView()
                case .readLater:
                    ReadLaterView()
                case .localComics:
                    LocalComicsView()
                }
            case .downloads(let filterIdentity):
                DownloadsView(
                    comic: filterIdentity.map { ComicSummary(sourceId: $0.source, id: $0.id, title: "") }
                )
            case .localChapters(let identity):
                LocalChaptersRouteHostView(identity: identity)
            case .categoryList(let entry):
                CategoryListView(entry: entry)
            case .sourceLogin(let sourceId):
                SourceLoginRouteHostView(sourceId: sourceId)
            case .chapterDownload(let details):
                ChapterDownloadView(comic: details.summary, chapters: details.chapters)
            case .sources:
                SourcesView()
            case .backup:
                BackupView()
            case .diagnostics:
                DiagnosticsView()
            }
        }
        .toolbar(.hidden, for: .tabBar)
    }
}

/// Async loader resolving a `ComicIdentity` to a `LocalComicItem` for `LocalChaptersView`.
private struct LocalChaptersRouteHostView: View {
    @EnvironmentObject private var container: OhoAppContainer

    let identity: ComicIdentity
    @State private var item: LocalComicItem?
    @State private var isLoading = true

    var body: some View {
        Group {
            if let item {
                LocalChaptersView(item: item)
            } else if isLoading {
                ProgressView("正在加载本地章节...")
            } else {
                ContentUnavailableView("未找到本地漫画", systemImage: "folder")
            }
        }
        .task(id: identity.key) {
            isLoading = true
            let vm = LocalComicsViewModel(
                downloadRepository: container.downloadRepository,
                importedComicsRepository: container.importedComicsRepository
            )
            await vm.load()
            item = await vm.items.first { $0.identity == identity }
            isLoading = false
        }
    }
}

/// Wrapper adapting `OhoRoute.sourceLogin(sourceId)` to the canonical `SourceLoginView`.
private struct SourceLoginRouteHostView: View {
    @EnvironmentObject private var container: OhoAppContainer

    let sourceId: String
    @State private var sourceName: String = ""

    var body: some View {
        SourceLoginView(
            sourceName: sourceName.isEmpty ? sourceId : sourceName,
            onLogin: { username, password in
                _ = try await container.sourceRepository.runAction(
                    sourceId: sourceId,
                    key: "login",
                    values: [
                        "username": .string(username),
                        "password": .string(password),
                    ]
                )
            }
        )
        .task(id: sourceId) {
            let installed = (try? await container.sourceRepository.listInstalled()) ?? []
            sourceName = installed.first { $0.manifest.id == sourceId }?.manifest.name ?? sourceId
        }
    }
}
