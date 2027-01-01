# oho-ios

Native iOS comic reader implementing the `oho-sources` API v1 contract.

## Boundaries

- `Packages/OhoCore/`: Pure cross-platform Swift 6 library with zero external dependencies (compiles and runs tests on Windows and macOS/iOS).
  - Strict Swift 6 concurrency: mark value types `Sendable`, use `actor` for shared mutable state, avoid global mutable state.
  - Keep `OhoCore` Windows-compatible: import `Foundation` only (with `#if canImport(FoundationNetworking)` where needed). Do not import Apple-only frameworks (`SwiftUI`, `UIKit`, `Combine`, `JavaScriptCore`, `CryptoKit`, `SQLite3`, `WebKit`, `OSLog`) without `#if canImport(...)` guards.
- `App/`: iOS SwiftUI/UIKit views (`App/Views/`) and Apple SDK adapters (`App/Adapters/`).
- Code style: 4-space indentation, 120-character max line length (`.swift-format`).

## Testing

- Run `OhoCoreTests` (Swift Testing: `import Testing`) from the repository root before completing changes:
  ```sh
  swift test
  ```
- **Windows sandbox note**: This machine has Swift + MSVC/Windows SDK installed, so `swift test` works natively. However, the terminal sandbox blocks reading Windows SDK headers (failing with `'stdlib.h' file not found`). Run `swift test` with `BypassSandbox: true` (or via host-level `run_checks`) rather than assuming the toolchain is unavailable.
- Full iOS app compilation and unsigned IPA builds run via manual GitHub Actions workflow (`.github/workflows/ios-ci.yml`).
