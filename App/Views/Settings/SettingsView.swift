import OhoCore
import SwiftUI

// MARK: - SettingsView

/// Main Settings screen containing all 8 categories matching `oho`.
public struct SettingsView: View {
    public init() {}

    public var body: some View {
        List {
            Section {
                NavigationLink {
                    AppearanceSettingsView()
                } label: {
                    Label("外观与布局", systemImage: "paintpalette")
                }

                NavigationLink {
                    BrowsingSettingsView()
                } label: {
                    Label("浏览与搜索", systemImage: "magnifyingglass")
                }

                NavigationLink {
                    ReaderSettingsView()
                } label: {
                    Label("阅读器", systemImage: "book")
                }

                NavigationLink {
                    DownloadSettingsView()
                } label: {
                    Label("下载与缓存", systemImage: "arrow.down.circle")
                }
            }

            Section {
                NavigationLink {
                    SourcesView()
                } label: {
                    Label("漫画源", systemImage: "puzzlepiece.extension")
                }

                NavigationLink {
                    BackupView(favoritesOnly: false)
                } label: {
                    Label("备份与恢复", systemImage: "externaldrive")
                }

                NavigationLink {
                    SecurityDiagnosticsView()
                } label: {
                    Label("安全与诊断", systemImage: "lock.shield")
                }
            }

            Section {
                NavigationLink {
                    AboutView()
                } label: {
                    Label("关于", systemImage: "info.circle")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("设置")
    }
}

// MARK: - Shared ViewModel Factory

@MainActor
func makeSettingsViewModel(from container: OhoAppContainer) -> SettingsViewModel {
    let store = container.preferencesStore
    return SettingsViewModel(
        themePreferences: ThemePreferences(store: store),
        comicCardPreferences: ComicCardPreferences(store: store),
        homePreferences: HomePreferences(store: store),
        favoriteOpenActionPreferences: FavoriteOpenActionPreferences(store: store),
        searchFilterPreferences: container.searchFilterPreferences,
        commentFilterPreferences: CommentFilterPreferences(store: store),
        followingPreferences: container.followingPreferences,
        tagTranslationRepository: container.tagTranslationRepository,
        readerPreferences: ReaderPreferences(store: store),
        downloadPreferences: container.downloadPreferences,
        coverCache: container.coverCache,
        appLockRepository: container.appLockRepository
    )
}
