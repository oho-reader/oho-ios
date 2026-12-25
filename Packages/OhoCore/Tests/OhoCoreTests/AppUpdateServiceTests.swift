import Foundation
import Testing

@testable import OhoCore

@Suite("AppUpdateService")
struct AppUpdateServiceTests {
    @Test("AppVersion parses 2-part and 3-part versions and compares correctly")
    func versionComparison() {
        #expect(AppVersion.isNewer("v0.0.2", than: "0.0.1"))
        #expect(AppVersion.isNewer("0.10", than: "0.0.1"))
        #expect(AppVersion.isNewer("v0.10", than: "0.2.0"))
        #expect(AppVersion.isNewer("1.0.0", than: "0.10"))
        #expect(AppVersion.isNewer("1.0.0", than: "1.0.0-beta.1"))
        #expect(AppVersion.isNewer("1.0.0-beta.2", than: "1.0.0-beta.1"))

        #expect(!AppVersion.isNewer("v0.0.1", than: "0.0.1"))
        #expect(!AppVersion.isNewer("0.10.0", than: "0.10"))
        #expect(!AppVersion.isNewer("0.0.1", than: "0.0.2"))
        #expect(!AppVersion.isNewer("not-a-version", than: "0.0.1"))
    }

    @Test("checkForUpdates detects newer GitHub release and points to latest page")
    func detectsNewerRelease() async throws {
        let payload = """
            {
              "tag_name": "v0.0.2",
              "html_url": "https://github.com/oho-reader/oho-ios/releases/tag/v0.0.2",
              "body": "Bug fixes and improvements"
            }
            """
        let transport = StubHTTPTransport { request in
            #expect(request.headers["Accept"] == "application/vnd.github+json")
            #expect(request.headers["User-Agent"] == "Oho-iOS/0.0.1")
            return HTTPResponseData(
                statusCode: 200,
                url: request.url,
                body: Data(payload.utf8)
            )
        }
        let service = AppUpdateService(httpTransport: transport)
        let result = try await service.checkForUpdates(currentVersion: "0.0.1")

        #expect(
            result
                == .updateAvailable(
                    AppUpdateInfo(
                        currentVersion: "0.0.1",
                        latestVersion: "0.0.2",
                        tagName: "v0.0.2",
                        releaseURL: AppUpdateService.defaultLatestReleasePageURL,
                        releaseNotes: "Bug fixes and improvements"
                    )
                )
        )
    }

    @Test("checkForUpdates reports upToDate when current matches latest")
    func reportsUpToDate() async throws {
        let payload = #"{"tag_name": "v0.10"}"#
        let transport = StubHTTPTransport { request in
            HTTPResponseData(statusCode: 200, url: request.url, body: Data(payload.utf8))
        }
        let service = AppUpdateService(httpTransport: transport)
        let result = try await service.checkForUpdates(currentVersion: "0.10.0")

        #expect(result == .upToDate(currentVersion: "0.10.0", latestVersion: "0.10"))
    }

    @Test("checkForUpdates treats 404 (no releases yet) as upToDate")
    func treatsNotFoundAsUpToDate() async throws {
        let transport = StubHTTPTransport { request in
            HTTPResponseData(statusCode: 404, url: request.url, body: Data())
        }
        let service = AppUpdateService(httpTransport: transport)
        let result = try await service.checkForUpdates(currentVersion: "0.0.1")

        #expect(result == .upToDate(currentVersion: "0.0.1", latestVersion: nil))
    }

    @Test("checkForUpdates throws httpError on server failure")
    func throwsOnServerError() async {
        let transport = StubHTTPTransport { request in
            HTTPResponseData(statusCode: 503, url: request.url, body: Data())
        }
        let service = AppUpdateService(httpTransport: transport)

        await #expect(throws: AppUpdateError.httpError(503)) {
            _ = try await service.checkForUpdates(currentVersion: "0.0.1")
        }
    }
}
