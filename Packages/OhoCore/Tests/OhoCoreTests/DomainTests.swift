import Foundation
import Testing

@testable import OhoCore

private actor RecordedPositions {
    var items: [ReadingPosition] = []

    func append(_ position: ReadingPosition) {
        items.append(position)
    }

    func snapshot() -> [ReadingPosition] {
        items
    }
}

private actor FetchCounter {
    var count = 0

    func increment() {
        count += 1
    }

    func value() -> Int {
        count
    }
}

@Suite("Domain Utilities")
struct DomainUtilitiesTests {
    @Test("NaturalCompare orders numbers naturally including arbitrary-length digits")
    func naturalCompare() {
        #expect(NaturalCompare.compare("ch2", "ch10") == .orderedAscending)
        #expect(NaturalCompare.compare("Ch02", "ch2") == .orderedAscending)
        #expect(NaturalCompare.compare("10000000000000000000000002", "10000000000000000000000010") == .orderedAscending)
        #expect(NaturalCompare.compare("same", "same") == .orderedSame)
    }

    @Test("HTTPCookies.parseCookieHeader preserves padding and duplicates without leaking secrets")
    func parseCookieHeader() throws {
        let parsed = try HTTPCookies.parseCookieHeader("a=1==; b=2; a=3; ")
        #expect(parsed.count == 3)
        #expect(parsed[0].name == "a" && parsed[0].value == "1==")
        #expect(parsed[1].name == "b" && parsed[1].value == "2")
        #expect(parsed[2].name == "a" && parsed[2].value == "3")

        #expect(try HTTPCookies.parseCookieHeader(nil).isEmpty)
        #expect(try HTTPCookies.parseCookieHeader("").isEmpty)

        let secret = "super-secret-token"
        do {
            _ = try HTTPCookies.parseCookieHeader(secret)
            Issue.record("Expected CookieHeaderError")
        } catch let error as CookieHeaderError {
            #expect(!error.description.contains(secret))
        }
    }

    @Test("JSONValue validates finite doubles and nesting depth")
    func jsonValueValidation() throws {
        let parsed = try JSONValue.parse(string: #"{"ok":true,"n":42,"r":3.5}"#)
        #expect(parsed["ok"]?.boolValue == true)
        #expect(parsed["n"]?.intValue == 42)
        #expect(parsed["r"]?.doubleValue == 3.5)

        #expect(throws: JSONValueError.nonFiniteNumber) {
            try JSONValue.double(.infinity).validate()
        }

        var nested: JSONValue = .null
        for _ in 0...JSONValue.maxDepth {
            nested = .array([nested])
        }
        #expect(throws: JSONValueError.self) {
            try nested.validate()
        }
    }

    @Test("ThemePalette light and dark accents maintain readable contrast")
    func themePaletteContrast() {
        func relativeLuminance(_ hex: UInt32) -> Double {
            func linearize(_ channel: UInt32) -> Double {
                let c = Double(channel & 0xFF) / 255.0
                return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            let r = linearize(hex >> 16)
            let g = linearize(hex >> 8)
            let b = linearize(hex)
            return 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        func contrast(_ l1: Double, _ l2: Double) -> Double {
            (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
        }

        let darkSurface = relativeLuminance(0xFF1C_1C1E)
        for palette in ThemePalette.allCases {
            if palette == .dynamicColors {
                #expect(palette.lightAccentHex == nil)
                #expect(palette.darkAccentHex == nil)
                continue
            }
            guard let lightHex = palette.lightAccentHex, let darkHex = palette.darkAccentHex else {
                Issue.record("Missing accent hex for \(palette.rawValue)")
                continue
            }
            let lightLum = relativeLuminance(lightHex)
            let darkLum = relativeLuminance(darkHex)

            // Light accent must pass WCAG AA (>= 4.5:1) against white background & white button text.
            #expect(contrast(1.0, lightLum) >= 4.5, "Light contrast too low for \(palette.rawValue)")
            // Dark accent must stay comfortable (not glaring, >= 4.0:1 with white button text)
            // while remaining clearly visible on black (>= 4.2:1) and dark grouped surfaces (>= 3.4:1).
            #expect(contrast(1.0, darkLum) >= 4.0, "Dark white-text contrast too low for \(palette.rawValue)")
            #expect(contrast(darkLum, 0.0) >= 4.2, "Dark black-surface contrast too low for \(palette.rawValue)")
            #expect(contrast(darkLum, darkSurface) >= 3.4, "Dark surface contrast too low for \(palette.rawValue)")
        }
    }
}

@Suite("SourceManifest & Constraints")
struct SourceManifestAndConstraintsTests {
    @Test("SourceManifest.parse accepts valid header and rejects invalid cases")
    func manifestParse() throws {
        let valid = """
            /* @oho-source
            {
              "id": "demo.source_1",
              "name": "Demo",
              "version": "1.0.0",
              "apiVersion": 1
            }
            */
            console.log("hi");
            """
        let manifest = try SourceManifest.parse(valid)
        #expect(manifest.id == "demo.source_1")
        #expect(manifest.name == "Demo")
        #expect(manifest.version == "1.0.0")

        let missingName = """
            /* @oho-source
            {
              "id": "demo",
              "version": "1.0.0",
              "apiVersion": 1
            }
            */
            """
        #expect(throws: SourceException.self) {
            try SourceManifest.parse(missingName)
        }

        let wrongApi = """
            /* @oho-source
            {
              "id": "demo",
              "name": "Demo",
              "version": "1.0.0",
              "apiVersion": 2
            }
            */
            """
        do {
            _ = try SourceManifest.parse(wrongApi)
            Issue.record("Expected incompatibleApi")
        } catch let error as SourceException {
            #expect(error.code == "incompatibleApi")
        }

        let localId = """
            /* @oho-source
            {
              "id": "local",
              "name": "Local",
              "version": "1.0.0",
              "apiVersion": 1
            }
            */
            """
        #expect(throws: SourceException.self) {
            try SourceManifest.parse(localId)
        }

        let nulScript = valid + "\u{0000}"
        #expect(throws: SourceException.self) {
            try SourceManifest.parse(nulScript)
        }
    }

    @Test("SourceConstraints.normalizeSourceAddress normalizes origins and rejects invalid URLs")
    func normalizeAddress() throws {
        #expect(try SourceConstraints.normalizeSourceAddress("example.com/") == "https://example.com")
        #expect(try SourceConstraints.normalizeSourceAddress("http://example.com:8080") == "http://example.com:8080")
        #expect(
            try SourceConstraints.normalizeSourceAddress("https://example.com/sub///", allowPath: true)
                == "https://example.com/sub"
        )
        #expect(throws: SourceException.self) {
            try SourceConstraints.normalizeSourceAddress("https://example.com/sub", allowPath: false)
        }
        #expect(throws: SourceException.self) {
            try SourceConstraints.normalizeSourceAddress("https://user:pass@example.com")
        }
        #expect(throws: SourceException.self) {
            try SourceConstraints.normalizeSourceAddress("https://example.com/a/../b", allowPath: true)
        }
    }

    @Test("SourceConstraints.validateSettingDeclarations accepts multiselect settings")
    func multiselectSettings() throws {
        let options: JSONValue = .array([
            .object(["value": .string("doujinshi"), "label": .string("Doujinshi")]),
            .object(["value": .string("manga"), "label": .string("Manga")]),
        ])
        let valid: JSONValue = .array([
            .object([
                "key": .string("defaultCategories"),
                "type": .string("multiselect"),
                "label": .string("默认分类"),
                "default": .array([.string("doujinshi"), .string("manga")]),
                "options": options,
            ]),
            .object([
                "key": .string("emptyDefault"),
                "type": .string("multiselect"),
                "label": .string("空默认"),
                "default": .array([]),
                "options": options,
            ]),
        ])
        try SourceConstraints.validateSettingDeclarations(valid)

        let invalidDefault: JSONValue = .array([
            .object([
                "key": .string("badDefault"),
                "type": .string("multiselect"),
                "label": .string("错误默认"),
                "default": .string("manga"),
                "options": options,
            ])
        ])
        #expect(throws: SourceException.self) {
            try SourceConstraints.validateSettingDeclarations(invalidDefault)
        }

        let duplicateDefault: JSONValue = .array([
            .object([
                "key": .string("dupDefault"),
                "type": .string("multiselect"),
                "label": .string("重复默认"),
                "default": .array([.string("manga"), .string("manga")]),
                "options": options,
            ])
        ])
        #expect(throws: SourceException.self) {
            try SourceConstraints.validateSettingDeclarations(duplicateDefault)
        }

        let unknownDefault: JSONValue = .array([
            .object([
                "key": .string("unknownDefault"),
                "type": .string("multiselect"),
                "label": .string("未知默认"),
                "default": .array([.string("other")]),
                "options": options,
            ])
        ])
        #expect(throws: SourceException.self) {
            try SourceConstraints.validateSettingDeclarations(unknownDefault)
        }

        #expect(throws: SourceException.self) {
            try SourceConstraints.validateSettingDeclarations(valid, allowMultiselect: false)
        }

        let descriptor = try SourceDescriptor.parse(
            .object([
                "methods": .array([.string("getComic"), .string("getGallery"), .string("resolveImage")]),
                "readingMode": .string("gallery"),
                "settings": valid,
            ])
        )
        #expect(descriptor.settings.count == 2)
    }
}

@Suite("Pagination & Following")
struct PaginationAndFollowingTests {
    @Test("ComicSeekRequest and ComicSeekCapabilities validate strictly")
    func seekValidation() throws {
        let caps = try ComicSeekCapabilities.fromJSON([
            "directions": .array([
                .object(["id": .string("older"), "label": .string("Older")])
            ]),
            "types": .array([
                .object([
                    "kind": .string("timeOffset"),
                    "units": .array([.string("day"), .string("week")]),
                    "directions": .array([.string("older")]),
                ]),
                .object([
                    "kind": .string("date"),
                    "directions": .array([.string("older")]),
                ]),
                .object([
                    "kind": .string("identifier"),
                    "format": .string("digits"),
                    "directions": .array([.string("older")]),
                ]),
            ]),
        ])

        let validOffset = try ComicSeekRequest(
            anchor: "a1",
            kind: "timeOffset",
            value: .int(2),
            direction: "older",
            unit: "day"
        )
        #expect(caps.allows(validOffset))

        #expect(throws: ComicSeekError.self) {
            _ = try ComicSeekRequest(anchor: "a1", kind: "timeOffset", value: .int(0), direction: "older", unit: "day")
        }

        let validDate = try ComicSeekRequest(
            anchor: "a1", kind: "date", value: .string("2024-02-29"), direction: "older")
        #expect(caps.allows(validDate))

        #expect(throws: ComicSeekError.self) {
            _ = try ComicSeekRequest(anchor: "a1", kind: "date", value: .string("2023-02-29"), direction: "older")
        }

        let validId = try ComicSeekRequest(
            anchor: "a1", kind: "identifier", value: .string("12345"), direction: "older")
        #expect(caps.allows(validId))

        let badId = try ComicSeekRequest(anchor: "a1", kind: "identifier", value: .string("abc"), direction: "older")
        #expect(!caps.allows(badId))
    }

    @Test("FollowingEntry transitions track unread and opened chapters")
    func followingTransitions() {
        let comic = ComicSummary(sourceId: "s1", id: "c1", title: "Comic 1")
        let ch1 = ChapterInfo(id: "ch1", title: "Chapter 1", order: 1)
        let ch2 = ChapterInfo(id: "ch2", title: "Chapter 2", order: 2)
        let ch3 = ChapterInfo(id: "ch3", title: "Chapter 3", order: 3)

        let initial = FollowingEntry(comic: comic, addedAt: 100, known: ["ch1"])
        #expect(!initial.hasUpdates)

        let updated = initial.observe(summary: comic, chapters: [ch1, ch2, ch3])
        #expect(updated.hasUpdates)
        #expect(updated.unread.map(\.id) == ["ch2", "ch3"])
        #expect(updated.known == ["ch1", "ch2", "ch3"])

        let opened = updated.open("ch2")
        #expect(opened.opened == ["ch2"])
        #expect(opened.unread.map(\.id) == ["ch3"])

        // Re-observing an already opened chapter does not mark it unread again.
        let reobserved = opened.observe(summary: comic, chapters: [ch1, ch2, ch3])
        #expect(reobserved.unread.map(\.id) == ["ch3"])
    }
}

@Suite("ChapterDirectory & ReadingProgressWriter")
struct DirectoryAndProgressTests {
    @Test("ChapterDirectory paginates, deduplicates concurrent loadNext, groups, and resolves adjacent")
    func chapterDirectory() async throws {
        let fetchCount = FetchCounter()
        let directory = ChapterDirectory { cursor in
            await fetchCount.increment()
            try? await Task.sleep(nanoseconds: 20_000_000)
            if cursor == nil {
                return ChapterDirectoryPage(
                    items: [
                        ChapterInfo(id: "c1", title: "One", order: 1, group: "Main", groupId: "g1"),
                        ChapterInfo(id: "c2", title: "Two", order: 2, group: "Main", groupId: "g1"),
                    ],
                    nextCursor: "p2"
                )
            }
            return ChapterDirectoryPage(
                items: [
                    ChapterInfo(id: "c3", title: "Extra", order: 3, group: "Extra", groupId: "g2")
                ],
                nextCursor: nil
            )
        }

        async let a: Void = directory.loadNext()
        async let b: Void = directory.loadNext()
        _ = try await (a, b)
        #expect(await fetchCount.value() == 1)
        #expect(await directory.items.map(\.id) == ["c1", "c2"])

        let nextId = try await directory.adjacent(id: "c2", direction: 1)
        #expect(nextId == "c3")
        #expect(await directory.complete)
        #expect(await directory.hasGroups)
        #expect(await directory.groups.map(\.title) == ["Main", "Extra"])
        #expect(await directory.groupItems(id: "g2").map(\.id) == ["c3"])
        #expect(try await directory.adjacent(id: "c1", direction: -1) == nil)
    }

    @Test("ReadingProgressWriter saves first report immediately, debounces later writes, and flushes")
    func progressWriter() async {
        let recorded = RecordedPositions()
        let writer = ReadingProgressWriter(debounceNanoseconds: 120_000_000) { position in
            await recorded.append(position)
        }

        await writer.report(ReadingPosition(pageIndex: 0, pageOffset: 0))
        try? await Task.sleep(nanoseconds: 25_000_000)
        #expect(await recorded.snapshot().count == 1)

        // Ignored due to epsilon dedup
        await writer.report(ReadingPosition(pageIndex: 0, pageOffset: 0.00005))
        // Debounced updates collapse to latest
        await writer.report(ReadingPosition(pageIndex: 1, pageOffset: 0.1))
        await writer.report(ReadingPosition(pageIndex: 2, pageOffset: 0.5))

        try? await Task.sleep(nanoseconds: 20_000_000)
        #expect(await recorded.snapshot().count == 1)

        await writer.flush()
        let all = await recorded.snapshot()
        #expect(all.count == 2)
        #expect(all.last?.pageIndex == 2)
        #expect(all.last?.pageOffset == 0.5)
    }
}

@Suite("Search, Projection & Diagnostics")
struct SearchProjectionAndDiagnosticsTests {
    @Test("SearchFilterRule.matches and ComicProjection resolve fields accurately")
    func searchAndProjection() throws {
        let display = SourceDisplay(
            fields: [
                "authors": SourceDisplayField(label: "Author", type: "text", action: "none", role: "author"),
                "tags": SourceDisplayField(label: "Tags", type: "text", action: "search"),
                "rating": SourceDisplayField(label: "Score", type: "rating", action: "none"),
            ],
            list: SourceListDisplay([
                "subtitle": ["authors"],
                "tags": ["tags"],
                "rating": ["rating"],
            ]),
            detail: ["authors", "tags"],
            capabilities: [:]
        )

        let summary = ComicSummary(
            sourceId: "s1",
            id: "c1",
            title: "Starlight",
            fields: [
                "authors": ComicField(state: "value", items: [ComicDisplayItem(text: "Alice")]),
                "tags": ComicField(state: "value", items: [ComicDisplayItem(text: "SciFi", query: "scifi")]),
                "rating": ComicField(
                    state: "value",
                    items: [ComicDisplayItem(rating: ComicRating(value: 4.5, max: 5, count: 10))]
                ),
            ]
        )

        let projection = ComicProjection(summary: summary, display: display)
        #expect(projection.subtitle == "Alice")
        #expect(projection.tags.map(\.text) == ["SciFi"])
        #expect(projection.rating?.value == 4.5)
        #expect(projection.detail.count == 2)

        let titleRule = try SearchFilterRule(keyword: "star", scope: .title, match: .contains)
        #expect(titleRule.matches(summary, display: display))

        let tagExact = try SearchFilterRule(keyword: "scifi", scope: .tags, match: .exact)
        #expect(tagExact.matches(summary, display: display))

        let authorRule = try SearchFilterRule(keyword: "alice", scope: .tags, match: .exact)
        #expect(authorRule.matches(summary, display: display))

        let miss = try SearchFilterRule(keyword: "star", scope: .tags, match: .contains)
        #expect(!miss.matches(summary, display: display))
    }

    @Test("LogFilter.matches filters by level, tag, source, and text query")
    func logFilterMatches() {
        let entry = LogEntry(
            id: "1",
            time: Date(timeIntervalSince1970: 1_700_000_000),
            level: .error,
            tag: "network",
            message: "Request timed out",
            sourceId: "demo"
        )

        #expect(LogFilter().matches(entry))
        #expect(LogFilter(levels: [.error], tags: ["network"], sources: ["demo"], query: "timed out").matches(entry))
        #expect(!LogFilter(levels: [.warning]).matches(entry))
        #expect(!LogFilter(tags: ["reader"]).matches(entry))
        #expect(!LogFilter(sources: ["other"]).matches(entry))
        #expect(!LogFilter(query: "succeeded").matches(entry))
    }
}
