import OhoCore
import SwiftUI
import UIKit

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
    let resumePolicy: ReadingResumePolicy

    init(
        comic: ComicSummary,
        chapters: [ChapterInfo] = [],
        initialChapterId: String? = nil,
        initialPageIndex: Int? = nil,
        isOffline: Bool = false,
        resumePolicy: ReadingResumePolicy = .firstAvailableChapter
    ) {
        self.comic = comic
        self.chapters = chapters
        self.initialChapterId = initialChapterId
        self.initialPageIndex = initialPageIndex
        self.isOffline = isOffline
        self.resumePolicy = resumePolicy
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
