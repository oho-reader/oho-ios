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

/// Coordinates presenting a full-height leading side drawer above the root `TabView`.
@MainActor
final class SideDrawerController: ObservableObject {
    @Published var isPresented = false
    @Published var content: AnyView?

    func present<Content: View>(@ViewBuilder content: () -> Content) {
        self.content = AnyView(content())
        withAnimation(.spring(response: 0.3, dampingFraction: 0.88)) {
            isPresented = true
        }
    }

    func update<Content: View>(@ViewBuilder content: () -> Content) {
        guard isPresented else { return }
        self.content = AnyView(content())
    }

    func dismiss() {
        withAnimation(.spring(response: 0.26, dampingFraction: 0.92)) {
            isPresented = false
        }
    }
}

/// Full-screen leading drawer overlay with dimmed backdrop and swipe-left-to-close gesture.
private struct SideDrawerOverlay<Content: View>: View {
    let isPresented: Bool
    let onDismiss: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var dragOffset: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            let drawerWidth = min(proxy.size.width * 0.79, 360)
            ZStack(alignment: .leading) {
                if isPresented {
                    Color.black.opacity(0.35)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture {
                            onDismiss()
                        }
                        .transition(.opacity)
                        .zIndex(1)

                    content()
                        .frame(width: drawerWidth)
                        .frame(maxHeight: .infinity)
                        .background(Color(.systemBackground).ignoresSafeArea())
                        .shadow(color: Color.black.opacity(0.18), radius: 16, x: 4, y: 0)
                        .offset(x: dragOffset)
                        .gesture(
                            DragGesture(minimumDistance: 12)
                                .onChanged { value in
                                    dragOffset = min(0, value.translation.width)
                                }
                                .onEnded { value in
                                    let shouldClose =
                                        value.translation.width < -drawerWidth * 0.28
                                        || value.predictedEndTranslation.width < -drawerWidth * 0.5
                                    if shouldClose {
                                        dragOffset = 0
                                        onDismiss()
                                    } else {
                                        withAnimation(.spring(response: 0.25, dampingFraction: 0.88)) {
                                            dragOffset = 0
                                        }
                                    }
                                }
                        )
                        .transition(.move(edge: .leading))
                        .zIndex(2)
                }
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.88), value: isPresented)
        }
        .allowsHitTesting(isPresented)
    }
}

/// Root 4-tab iOS shell (`首页`, `收藏`, `探索`, `分类`) with shared Search/Settings toolbar
/// actions, `OhoRoute` navigation destinations, and global `WKWebViewSourceSession` sheet.
struct AppShellView: View {
    @EnvironmentObject private var container: OhoAppContainer

    @StateObject private var drawerController = SideDrawerController()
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
        ZStack(alignment: .leading) {
            TabView(selection: $selectedTab) {
                tabStack(path: $homePath) {
                    HomeView()
                }
                .tabItem {
                    Label("首页", systemImage: "house")
                }
                .tag(ShellTab.home)

                tabStack(path: $favoritesPath) {
                    FavoritesView(
                        drawerController: drawerController,
                        onOpenSources: {
                            favoritesPath.append(OhoRoute.sources)
                        },
                        onOpenRoute: { route in
                            favoritesPath.append(route)
                        }
                    )
                }
                .tabItem {
                    Label("收藏", systemImage: "bookmark")
                }
                .tag(ShellTab.favorites)

                tabStack(path: $explorePath, showsTrailingActions: false) {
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

            SideDrawerOverlay(
                isPresented: drawerController.isPresented && drawerController.content != nil,
                onDismiss: { drawerController.dismiss() },
                content: {
                    if let drawerContent = drawerController.content {
                        drawerContent
                    }
                }
            )
            .zIndex(100)
        }
        .modifier(GlobalWebViewSheetModifier(session: container.webViewSession))
    }

    @ViewBuilder
    private func tabStack<Root: View>(
        path: Binding<NavigationPath>,
        showsTrailingActions: Bool = true,
        @ViewBuilder root: () -> Root
    ) -> some View {
        NavigationStack(path: path) {
            root()
                .toolbar {
                    if showsTrailingActions {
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
                    initialPageIndex: payload.initialPageIndex,
                    isOffline: payload.isOffline,
                    resumePolicy: payload.resumePolicy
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
