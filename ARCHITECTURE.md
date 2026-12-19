# oho-ios Architecture

Native iOS comic reader with 100% feature parity with `oho` (`d:\Projects\oho`) and full `oho-sources` API v1 compatibility.

## Module Layout

- `Packages/OhoCore/Sources/OhoCore/` — Pure cross-platform Swift 6 library (0 external dependencies; compiles & tests on Windows and iOS/macOS):
  - `Domain/` — Models, enums, validation (`SourceConstraints`), `ChapterDirectory`, `ReadingProgressWriter`, `ComicProjection`, `NaturalCompare`, `HTTPCookies`, `SourceManifest`.
  - `Preferences/` — `PreferencesStore` protocol + in-memory/JSON store + all 23 typed preference controllers.
  - `Persistence/` — Store protocols for all 17 tables + in-memory/file-backed reference stores (for cross-platform tests & previews).
  - `Services/` — Pure Swift `CryptoService` (MD5, SHA256, HMAC-SHA256, PBKDF2-HMAC-SHA256, AES-ECB, AES-256-GCM), `BackupEncryption` (`OHOENC\x01`), `BackupArchive`, `ComicInfoXML`, `CookieJar`, `HTTPClient` protocol + rate-limited redirect-safe client, `JSRuntime` protocol + `SourceHost` + `SourceInstance` + `SourceContract`, `HTMLQueryService` protocol + basic engine, `ImageHostService` protocol, `Caches` (`ComicCache`, `CoverCache`, `DownloadFiles`, `FavoriteImages`, `ImportedComicFiles`), `AppLog` (JSONL rotating + redaction), `TagTranslation` (`TagDictionary`, `TagSuggestionEngine`).
  - `Repositories/` — All 24 repositories matching `oho` responsibilities.
  - `ViewModels/` — Decoupled presentation state & actions for every screen (`Sendable` state + observable/async controllers).
- `Packages/OhoCore/Tests/OhoCoreTests/` — Swift Testing (`import Testing`) test suites running on Windows (`swift test`).
- `App/` — Native iOS SwiftUI app (Apple HIG style, same layout & full feature parity) + Apple SDK adapters:
  - `Adapters/` — `SQLiteDatabase` (`SQLite3`), `JavaScriptCoreRuntime` (`JavaScriptCore`), `SwiftSoupHTMLQueryService` (`SwiftSoup`), `CoreGraphicsImageHost` (`CoreGraphics`/`ImageIO`), `KeychainSourceSecrets` (`Security`), `BiometricAppPrivacy` (`LocalAuthentication`), `NetworkConnectivityMonitor` (`Network`), `WKWebViewSourceSession` (`WebKit`), `PhotosGallerySaver` (`Photos`), `DocumentPickerIO` (`UniformTypeIdentifiers`).
  - `Views/` — All SwiftUI views & components.
  - `Resources/` — `Info.plist`, `Assets.xcassets`.
- `project.yml` — XcodeGen specification for macOS/iOS build (only 1 external SPM dependency: `SwiftSoup`).

## Swift 6 & Cross-Platform Rules (for `OhoCore`)

1. **Strict Swift 6 concurrency**: Mark value types `Sendable`, use `actor` for mutable shared state, avoid global mutable state.
2. **Windows compatibility**:
   - Only import `Foundation` (and `#if canImport(FoundationNetworking) import FoundationNetworking #endif` when using `URLSession`/`URLRequest`/`HTTPURLResponse`).
   - Do NOT import `SwiftUI`, `UIKit`, `Combine`, `JavaScriptCore`, `CryptoKit`, `SQLite3`, `WebKit`, or `OSLog` inside `OhoCore` without `#if canImport(...)` guards.
   - Use 4-space indentation, max line length 120 (matches `.swift-format`).
3. **Testing**: Use `import Testing` (`@Suite`, `@Test`, `#expect`). Keep tests fast, deterministic, and offline.
