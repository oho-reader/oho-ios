import Foundation

/// All 33 official `oho-sources` API v1 hook names.
public enum SourceMethod: String, CaseIterable, Sendable, Codable, Hashable {
    // Required (3; chapters requires getChapter, gallery requires getGallery)
    case getComic
    case resolveImage
    case getChapter
    case getGallery

    // Optional (29)
    case getRecommendations
    case getThumbnails
    case onImageError
    case getHome
    case getSearchFilters
    case getListFilters
    case getComments
    case getCommentReplies
    case setLike
    case resolveInput
    case formatTagQuery
    case getFavoriteStates
    case setFavorite
    case resolveCover
    case transformImage
    case search
    case getList
    case getCategories
    case getFavoriteFolders
    case getFavoriteComics
    case createFavoriteFolder
    case renameFavoriteFolder
    case deleteFavoriteFolder
    case addFavorite
    case removeFavorite
    case removeFavoriteRecords
    case getSettings
    case onAction
    case onSettingChanged
}

/// Parsed and validated plugin descriptor returned by `__ohoLoad()`.
public struct SourceDescriptor: Sendable, Equatable {
    public let display: SourceDisplay
    public let readingMode: String
    public let tagSystem: JSONValue?
    public let filterScope: String?
    public let pagination: String
    public let methodPagination: [String: String]
    public let settings: [JSONValue]
    public let searchFilters: [SearchFilter]
    public let listFilters: [SearchFilter]
    public let explore: [JSONValue]
    public let favorites: [String: JSONValue]?
    public let declaredMethods: Set<SourceMethod>

    public init(
        display: SourceDisplay,
        readingMode: String = "chapters",
        tagSystem: JSONValue? = nil,
        filterScope: String? = nil,
        pagination: String = "page",
        methodPagination: [String: String] = [:],
        settings: [JSONValue] = [],
        searchFilters: [SearchFilter] = [],
        listFilters: [SearchFilter] = [],
        explore: [JSONValue] = [],
        favorites: [String: JSONValue]? = nil,
        declaredMethods: Set<SourceMethod>
    ) {
        self.display = display
        self.readingMode = readingMode
        self.tagSystem = tagSystem
        self.filterScope = filterScope
        self.pagination = pagination
        self.methodPagination = methodPagination
        self.settings = settings
        self.searchFilters = searchFilters
        self.listFilters = listFilters
        self.explore = explore
        self.favorites = favorites
        self.declaredMethods = declaredMethods
    }

    public func paginationMode(for method: String) -> String {
        methodPagination[method] ?? pagination
    }

    public static func parse(_ value: JSONValue) throws -> SourceDescriptor {
        let obj = try SourceConstraints.sourceObject(value, label: "descriptor")
        if obj.keys.contains("getChapters") {
            throw SourceException(
                code: "invalidPlugin",
                message: "Return the complete chapters in getComic instead of getChapters"
            )
        }

        let rawMethods = try SourceConstraints.sourceList(obj["methods"], label: "methods")
        var methodNames: Set<String> = []
        var declaredMethods: Set<SourceMethod> = []
        for raw in rawMethods {
            let name = try SourceConstraints.sourceString(raw, label: "method")
            if name == "getChapters" {
                throw SourceException(
                    code: "invalidPlugin",
                    message: "Return the complete chapters in getComic instead of getChapters"
                )
            }
            methodNames.insert(name)
            if let method = SourceMethod(rawValue: name) {
                declaredMethods.insert(method)
            }
        }

        let readingMode = obj["readingMode"]?.stringValue ?? "chapters"
        guard readingMode == "chapters" || readingMode == "gallery" else {
            throw SourceException(code: "invalidPlugin", message: "Invalid readingMode: \(readingMode)")
        }

        let requiredUnitHook: SourceMethod = readingMode == "gallery" ? .getGallery : .getChapter
        let required: [SourceMethod] = [.getComic, .resolveImage, requiredUnitHook]
        for hook in required where !declaredMethods.contains(hook) {
            throw SourceException(code: "invalidPlugin", message: "Missing required hook: \(hook.rawValue)")
        }

        let display: SourceDisplay
        if let rawDisplay = obj["display"]?.objectValue {
            display = try SourceDisplay.fromJSON(rawDisplay)
        } else {
            display = .empty
        }

        let pagination: String
        var methodPagination: [String: String] = [:]
        if let rawPaginationObj = obj["pagination"]?.objectValue {
            for (methodKey, rawMode) in rawPaginationObj {
                guard let mode = rawMode.stringValue, mode == "page" || mode == "cursor" else {
                    throw SourceException(code: "invalidPlugin", message: "Invalid pagination mode for \(methodKey)")
                }
                methodPagination[methodKey] = mode
            }
            pagination = methodPagination["getList"] ?? methodPagination["search"] ?? "page"
        } else {
            let mode = obj["pagination"]?.stringValue ?? "page"
            guard mode == "page" || mode == "cursor" else {
                throw SourceException(code: "invalidPlugin", message: "Invalid pagination mode: \(mode)")
            }
            pagination = mode
        }

        let settings = obj["settings"]?.arrayValue ?? []
        if !settings.isEmpty {
            try SourceConstraints.validateSettingDeclarations(.array(settings))
        }

        let rawSearchFilters = obj["searchFilters"]?.arrayValue ?? []
        let searchFilters = try rawSearchFilters.map {
            try SearchFilter.fromJSON(try SourceConstraints.sourceObject($0, label: "searchFilter"))
        }

        let rawListFilters = obj["listFilters"]?.arrayValue ?? []
        let listFilters = try rawListFilters.map {
            try SearchFilter.fromJSON(try SourceConstraints.sourceObject($0, label: "listFilter"))
        }

        return SourceDescriptor(
            display: display,
            readingMode: readingMode,
            tagSystem: obj["tagSystem"],
            filterScope: obj["filterScope"]?.stringValue,
            pagination: pagination,
            methodPagination: methodPagination,
            settings: settings,
            searchFilters: searchFilters,
            listFilters: listFilters,
            explore: obj["explore"]?.arrayValue ?? [],
            favorites: obj["favorites"]?.objectValue,
            declaredMethods: declaredMethods
        )
    }
}

/// Resolved image request parameters returned by `resolveImage`, `resolveCover`, or `onImageError`.
public struct ImageRequestSpec: Sendable, Codable, Hashable {
    public var url: String
    public var headers: [String: String]
    public var transform: JSONValue?
    public var retryContext: JSONValue?

    public init(
        url: String,
        headers: [String: String] = [:],
        transform: JSONValue? = nil,
        retryContext: JSONValue? = nil
    ) {
        self.url = url
        self.headers = headers
        self.transform = transform
        self.retryContext = retryContext
    }

    public static func fromJSON(_ data: [String: JSONValue]) throws -> ImageRequestSpec {
        let url = try SourceConstraints.sourceString(data["url"], label: "image.url")
        var headers: [String: String] = [:]
        if let rawHeaders = data["headers"]?.objectValue {
            for (k, v) in rawHeaders {
                if let str = v.stringValue {
                    headers[k] = str
                }
            }
        }
        return ImageRequestSpec(
            url: url,
            headers: headers,
            transform: data["transform"],
            retryContext: data["retryContext"]
        )
    }

    public func toJSON() -> [String: JSONValue] {
        var result: [String: JSONValue] = [
            "url": .string(url),
            "headers": .object(headers.mapValues { .string($0) }),
        ]
        if let transform {
            result["transform"] = transform
        }
        if let retryContext {
            result["retryContext"] = retryContext
        }
        return result
    }
}

/// Result returned by `getChapter` or `getGallery`.
public struct ReadingUnit: Sendable, Codable, Hashable {
    public var pages: [JSONValue]

    public init(pages: [JSONValue]) {
        self.pages = pages
    }

    public static func fromJSON(_ value: JSONValue) throws -> ReadingUnit {
        if let obj = value.objectValue, let rawPages = obj["pages"]?.arrayValue {
            return ReadingUnit(pages: rawPages)
        }
        if let array = value.arrayValue {
            return ReadingUnit(pages: array)
        }
        throw SourceException(code: "invalidData", message: "Reading unit must contain a pages array")
    }
}

/// Manages a live, isolated source runtime instance and exposes typed methods for all 32 hooks.
public actor SourceInstance {
    public let manifest: SourceManifest
    public let descriptor: SourceDescriptor
    public let runtime: any JSRuntime
    public let host: SourceHost
    public let budget: SourceCallBudget
    public private(set) var isClosed: Bool = false

    public init(
        manifest: SourceManifest,
        descriptor: SourceDescriptor,
        runtime: any JSRuntime,
        host: SourceHost,
        budget: SourceCallBudget
    ) {
        self.manifest = manifest
        self.descriptor = descriptor
        self.runtime = runtime
        self.host = host
        self.budget = budget
    }

    /// Starts a runtime via `runtimeFactory`, executes `script`, parses and validates its descriptor,
    /// and transitions `host` out of loading mode.
    public static func load(
        manifest: SourceManifest,
        script: String,
        runtimeFactory: any JSRuntimeFactory,
        host: SourceHost,
        budget: SourceCallBudget? = nil
    ) async throws -> SourceInstance {
        let effectiveBudget = budget ?? host.budget
        let runtime = try await runtimeFactory.start(sourceId: manifest.id)
        await host.setLoading(true)
        do {
            let rawDescriptor = try await runtime.load(script: script) { method, args in
                try await host.handle(method: method, args: args)
            }
            let descriptor = try SourceDescriptor.parse(rawDescriptor)
            await host.setLoading(false)
            return SourceInstance(
                manifest: manifest,
                descriptor: descriptor,
                runtime: runtime,
                host: host,
                budget: effectiveBudget
            )
        } catch {
            await runtime.close()
            throw error
        }
    }

    public func supports(_ method: SourceMethod) -> Bool {
        descriptor.declaredMethods.contains(method)
    }

    public func close() async {
        isClosed = true
        await runtime.close()
    }

    // MARK: - Core Invoke Helper

    public func invokeJSON(
        _ method: SourceMethod,
        args: JSONValue = .object([:])
    ) async throws -> JSONValue {
        guard supports(method) else {
            throw SourceException(code: "unsupported", message: "Source does not implement \(method.rawValue)")
        }
        let runtime = self.runtime
        let isTransform = method == .transformImage
        let startedAt = Date()
        var logFields: [String: String] = ["method": method.rawValue]
        if let comicId = args.objectValue?["comicId"]?.stringValue {
            logFields["comicId"] = comicId
        }
        if let chapterId = args.objectValue?["chapterId"]?.stringValue {
            logFields["chapterId"] = chapterId
        }
        if let query = args.objectValue?["query"]?.stringValue {
            logFields["query"] = query
        }
        let result: SourceHostBridgeValue
        do {
            result = try await budget.run(isTransformImage: isTransform) {
                try await runtime.invoke(method: method.rawValue, args: .json(args))
            }
        } catch let error as SourceException {
            if error.code == "timeout" {
                isClosed = true
                await runtime.close()
            }
            let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1000)
            logFields["code"] = error.code
            logFields["durationMs"] = "\(elapsedMs)"
            await host.log?.error(
                tag: "source",
                message: "\(method.rawValue) failed: \(error.code)",
                sourceId: manifest.id,
                fields: logFields,
                error: error.message,
                stack: error.stack
            )
            throw error
        } catch {
            let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1000)
            logFields["durationMs"] = "\(elapsedMs)"
            await host.log?.error(
                tag: "source",
                message: "\(method.rawValue) failed",
                sourceId: manifest.id,
                fields: logFields,
                error: "\(error)"
            )
            throw error
        }
        let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1000)
        logFields["durationMs"] = "\(elapsedMs)"
        await host.log?.debug(
            tag: "source",
            message: "\(method.rawValue) completed",
            sourceId: manifest.id,
            fields: logFields
        )
        return result.jsonValue ?? .null
    }

    // MARK: - All 32 Typed Hooks

    // 1. getComic (required)
    public func getComic(id: String) async throws -> ComicDetails {
        let raw = try await invokeJSON(.getComic, args: .object(["comicId": .string(id)]))
        let obj = try SourceConstraints.sourceObject(raw, label: "comic")
        let fallbackSummary = ComicSummary(
            sourceId: manifest.id,
            id: id,
            title: obj["title"]?.stringValue ?? id,
            readingMode: descriptor.readingMode
        )
        return try ComicDetails.merge(previous: fallbackSummary, data: obj)
    }

    // 2. getRecommendations
    public func getRecommendations(comicId: String) async throws -> [ComicSummary] {
        let raw = try await invokeJSON(.getRecommendations, args: .object(["comicId": .string(comicId)]))
        let items: [JSONValue]
        if let arr = raw.arrayValue {
            items = arr
        } else if let obj = raw.objectValue, let arr = obj["items"]?.arrayValue {
            items = arr
        } else {
            throw SourceException(code: "invalidData", message: "getRecommendations must return an array")
        }
        return try items.map {
            try ComicSummary.fromJSON(sourceId: manifest.id, try SourceConstraints.sourceObject($0, label: "comic"))
        }
    }

    // 3. getChapter (required for chapters mode)
    public func getChapter(comicId: String, chapterId: String) async throws -> ReadingUnit {
        let raw = try await invokeJSON(
            .getChapter,
            args: .object([
                "comicId": .string(comicId),
                "chapterId": .string(chapterId),
            ]))
        return try ReadingUnit.fromJSON(raw)
    }

    // 4. getGallery (required for gallery mode)
    public func getGallery(comicId: String) async throws -> ReadingUnit {
        let raw = try await invokeJSON(.getGallery, args: .object(["comicId": .string(comicId)]))
        return try ReadingUnit.fromJSON(raw)
    }

    // 5. getThumbnails
    public func getThumbnails(
        comicId: String,
        chapterId: String? = nil,
        page: Int? = nil,
        cursor: String? = nil
    ) async throws -> ComicThumbnailPage {
        var args: [String: JSONValue] = ["comicId": .string(comicId)]
        if let chapterId { args["chapterId"] = .string(chapterId) }
        if let page { args["page"] = .int(Int64(page)) }
        if let cursor { args["cursor"] = .string(cursor) }
        let raw = try await invokeJSON(.getThumbnails, args: .object(args))
        let list = raw.arrayValue ?? raw.objectValue?["items"]?.arrayValue ?? []
        let items = try list.map {
            try ComicThumbnailTarget.fromJSON(try SourceConstraints.sourceObject($0, label: "thumbnail"))
        }
        let nextCursor: String?
        if let rawCursor = raw.objectValue?["nextCursor"], rawCursor != .null {
            guard let cursorString = rawCursor.stringValue else {
                throw SourceException(code: "invalidData", message: "nextCursor must be a string or null")
            }
            nextCursor = cursorString
        } else {
            nextCursor = nil
        }
        return ComicThumbnailPage(items: items, nextCursor: nextCursor)
    }

    // 6. resolveImage (required)
    public func resolveImage(
        comicId: String? = nil,
        chapterId: String? = nil,
        pageIndex: Int = 0,
        page: JSONValue
    ) async throws -> ImageRequestSpec {
        var args: [String: JSONValue] = [
            "pageIndex": .int(Int64(pageIndex)),
            "page": page,
        ]
        if let comicId { args["comicId"] = .string(comicId) }
        if let chapterId { args["chapterId"] = .string(chapterId) }
        let raw = try await invokeJSON(.resolveImage, args: .object(args))
        let obj = try SourceConstraints.sourceObject(raw, label: "resolveImage")
        return try ImageRequestSpec.fromJSON(obj)
    }

    // 7. onImageError
    public func onImageError(
        comicId: String? = nil,
        chapterId: String? = nil,
        pageIndex: Int = 0,
        page: JSONValue,
        request: ImageRequestSpec,
        error: SourceException,
        attempt: Int
    ) async throws -> ImageRequestSpec? {
        var args: [String: JSONValue] = [
            "pageIndex": .int(Int64(pageIndex)),
            "page": page,
            "request": .object(request.toJSON()),
            "error": .object(error.toJSON()),
            "attempt": .int(Int64(attempt)),
        ]
        if let comicId { args["comicId"] = .string(comicId) }
        if let chapterId { args["chapterId"] = .string(chapterId) }
        let raw = try await invokeJSON(.onImageError, args: .object(args))
        if raw.isNull { return nil }
        let obj = try SourceConstraints.sourceObject(raw, label: "onImageError")
        return try ImageRequestSpec.fromJSON(obj)
    }

    // 8. getHome
    public func getHome(target: [String: JSONValue]? = nil) async throws -> [ExploreSection] {
        let args: JSONValue = target.map { .object(["target": .object($0)]) } ?? .object([:])
        let raw = try await invokeJSON(.getHome, args: args)
        let list = raw.arrayValue ?? raw.objectValue?["sections"]?.arrayValue ?? []
        return try list.map {
            try ExploreSection.fromJSON(sourceId: manifest.id, try SourceConstraints.sourceObject($0, label: "section"))
        }
    }

    // 8b. getSearchFilters
    public func getSearchFilters() async throws -> [SearchFilter] {
        let raw = try await invokeJSON(.getSearchFilters, args: .object([:]))
        let list = raw.arrayValue ?? raw.objectValue?["filters"]?.arrayValue ?? []
        return try list.map {
            try SearchFilter.fromJSON(try SourceConstraints.sourceObject($0, label: "filter"))
        }
    }

    // 9. getListFilters
    public func getListFilters(target: [String: JSONValue]) async throws -> [SearchFilter] {
        let raw = try await invokeJSON(.getListFilters, args: .object(["target": .object(target)]))
        let list = raw.arrayValue ?? raw.objectValue?["filters"]?.arrayValue ?? []
        return try list.map {
            try SearchFilter.fromJSON(try SourceConstraints.sourceObject($0, label: "filter"))
        }
    }

    // 10. getComments
    public func getComments(comicId: String, page: Int = 1) async throws -> ComicCommentPage {
        let raw = try await invokeJSON(
            .getComments,
            args: .object([
                "comicId": .string(comicId),
                "page": .int(Int64(page)),
            ]))
        let obj = try SourceConstraints.sourceObject(raw, label: "comments")
        return try ComicCommentPage.fromJSON(obj, canReadReplies: supports(.getCommentReplies))
    }

    // 11. getCommentReplies
    public func getCommentReplies(
        comicId: String,
        commentId: String,
        page: Int = 1
    ) async throws -> ComicCommentPage {
        let raw = try await invokeJSON(
            .getCommentReplies,
            args: .object([
                "comicId": .string(comicId),
                "commentId": .string(commentId),
                "page": .int(Int64(page)),
            ]))
        let obj = try SourceConstraints.sourceObject(raw, label: "commentReplies")
        return try ComicCommentPage.fromJSON(obj, canReadReplies: false)
    }

    // 12. setLike
    public func setLike(comicId: String, isLiked: Bool) async throws -> ComicLike {
        let raw = try await invokeJSON(
            .setLike,
            args: .object([
                "comicId": .string(comicId),
                "isLiked": .bool(isLiked),
            ]))
        let obj = try SourceConstraints.sourceObject(raw, label: "setLike")
        return ComicLike(
            isLiked: obj["isLiked"]?.boolValue ?? isLiked,
            likesCount: obj["likesCount"]?.intValue
        )
    }

    // 13. resolveInput
    public func resolveInput(_ input: String) async throws -> ComicSummary? {
        let raw = try await invokeJSON(.resolveInput, args: .object(["input": .string(input)]))
        if raw.isNull { return nil }
        let obj = try SourceConstraints.sourceObject(raw, label: "resolveInput")
        if let comicId = obj["comicId"]?.stringValue, obj["id"] == nil {
            return ComicSummary(sourceId: manifest.id, id: comicId, title: obj["title"]?.stringValue ?? comicId)
        }
        return try ComicSummary.fromJSON(sourceId: manifest.id, obj)
    }

    // 14. formatTagQuery
    public func formatTagQuery(tag: ComicTag) async throws -> String {
        var args: [String: JSONValue] = [
            "namespace": .string(tag.group ?? tag.kind),
            "kind": .string(tag.kind),
            "name": .string(tag.name),
        ]
        if let group = tag.group { args["group"] = .string(group) }
        if let translation = tag.translation { args["translation"] = .object(translation.toJSON()) }
        let raw = try await invokeJSON(.formatTagQuery, args: .object(args))
        return try SourceConstraints.sourceString(raw, label: "formatTagQuery")
    }

    // 15. getFavoriteStates
    public func getFavoriteStates(comicIds: [String]) async throws -> [NetworkFavoriteState] {
        let raw = try await invokeJSON(
            .getFavoriteStates,
            args: .object([
                "comicIds": .array(comicIds.map { .string($0) })
            ]))
        let list = try SourceConstraints.sourceList(raw, label: "favoriteStates")
        return try list.map { item in
            let obj = try SourceConstraints.sourceObject(item, label: "favoriteState")
            let comicId = try SourceConstraints.sourceString(obj["comicId"], label: "comicId")
            let isFavorited = obj["isFavorited"]?.boolValue
            let folderIds = obj["folderIds"]?.arrayValue?.compactMap(\.stringValue)
            return NetworkFavoriteState(comicId: comicId, isFavorited: isFavorited, folderIds: folderIds)
        }
    }

    // 16. setFavorite
    public func setFavorite(
        comicId: String,
        isFavorited: Bool,
        folderIds: [String]? = nil
    ) async throws -> NetworkFavoriteState {
        var args: [String: JSONValue] = [
            "comicId": .string(comicId),
            "isFavorited": .bool(isFavorited),
            "folderId": isFavorited ? (folderIds?.first.map { .string($0) } ?? .null) : .null,
        ]
        if let folderIds {
            args["folderIds"] = .array(folderIds.map { .string($0) })
        }
        let raw = try await invokeJSON(.setFavorite, args: .object(args))
        if raw.isNull {
            return NetworkFavoriteState(comicId: comicId, isFavorited: isFavorited, folderIds: folderIds)
        }
        let obj = try SourceConstraints.sourceObject(raw, label: "setFavorite")
        return NetworkFavoriteState(
            comicId: obj["comicId"]?.stringValue ?? comicId,
            isFavorited: obj["isFavorited"]?.boolValue ?? isFavorited,
            folderIds: obj["folderIds"]?.arrayValue?.compactMap(\.stringValue) ?? folderIds
        )
    }

    // 17. resolveCover
    public func resolveCover(coverUrl: String, comicId: String? = nil) async throws -> ImageRequestSpec {
        var args: [String: JSONValue] = ["url": .string(coverUrl)]
        if let comicId { args["comicId"] = .string(comicId) }
        let raw = try await invokeJSON(.resolveCover, args: .object(args))
        let obj = try SourceConstraints.sourceObject(raw, label: "resolveCover")
        return try ImageRequestSpec.fromJSON(obj)
    }

    // 18. transformImage (serialized via budget)
    public func transformImage(bytes: Data, transform: JSONValue?, page: JSONValue? = nil) async throws -> Data {
        guard supports(.transformImage) else {
            throw SourceException(code: "unsupported", message: "Source does not implement transformImage")
        }
        let base64 = bytes.base64EncodedString()
        var args: [String: JSONValue] = [
            "bytes": .object(["__ohoBytes__": .string(base64)]),
            "bytesBase64": .string(base64),
            "context": transform ?? .null,
        ]
        if let transform { args["transform"] = transform }
        if let page { args["page"] = page }
        let payload = args
        let runtime = self.runtime
        let result: SourceHostBridgeValue
        do {
            result = try await budget.run(isTransformImage: true) {
                try await runtime.invoke(method: SourceMethod.transformImage.rawValue, args: .json(.object(payload)))
            }
        } catch let error as SourceException where error.code == "timeout" {
            await runtime.close()
            throw error
        }
        switch result {
        case .bytes(let data):
            return data
        case .json(let value):
            if let tagged = value.objectValue?["__ohoBytes__"]?.stringValue,
                let decoded = Data(base64Encoded: tagged)
            {
                return decoded
            }
            if let b64 = value.objectValue?["bytesBase64"]?.stringValue ?? value.stringValue,
                let decoded = Data(base64Encoded: b64)
            {
                return decoded
            }
            if let arr = value.arrayValue ?? value.objectValue?["bytes"]?.arrayValue {
                var out = Data()
                out.reserveCapacity(arr.count)
                for item in arr {
                    guard let byte = item.intValue, (0...255).contains(byte) else {
                        throw SourceException(code: "invalidData", message: "transformImage returned invalid bytes")
                    }
                    out.append(UInt8(byte))
                }
                return out
            }
            throw SourceException(code: "invalidData", message: "transformImage must return image bytes")
        }
    }

    // 19. search
    public func search(
        query: String,
        page: Int? = 1,
        cursor: String? = nil,
        filters: [String: JSONValue] = [:],
        seek: ComicSeekRequest? = nil
    ) async throws -> ComicPage {
        var args: [String: JSONValue] = [
            "query": .string(query),
            "filters": .object(filters),
        ]
        if descriptor.pagination == "cursor" {
            if let cursor { args["cursor"] = .string(cursor) }
            if let seek { args["seek"] = .object(seek.toJSON()) }
        } else if let page {
            args["page"] = .int(Int64(page))
        }
        let raw = try await invokeJSON(.search, args: .object(args))
        let obj = try SourceConstraints.sourceObject(raw, label: "search")
        return try ComicPage.fromJSON(sourceId: manifest.id, obj, pagination: descriptor.pagination)
    }

    // 20. getList
    public func getList(
        target: [String: JSONValue],
        page: Int? = 1,
        cursor: String? = nil,
        filters: [String: JSONValue] = [:],
        seek: ComicSeekRequest? = nil
    ) async throws -> ComicPage {
        var args: [String: JSONValue] = [
            "target": .object(target),
            "filters": .object(filters),
        ]
        if descriptor.pagination == "cursor" {
            if let cursor { args["cursor"] = .string(cursor) }
            if let seek { args["seek"] = .object(seek.toJSON()) }
        } else if let page {
            args["page"] = .int(Int64(page))
        }
        let raw = try await invokeJSON(.getList, args: .object(args))
        let obj = try SourceConstraints.sourceObject(raw, label: "getList")
        return try ComicPage.fromJSON(sourceId: manifest.id, obj, pagination: descriptor.pagination)
    }

    // 21. getCategories
    public func getCategories() async throws -> [CategoryGroup] {
        let raw = try await invokeJSON(.getCategories)
        let list = raw.arrayValue ?? raw.objectValue?["groups"]?.arrayValue ?? []
        let source = CategorySource(
            id: manifest.id,
            name: manifest.name,
            revision: manifest.version,
            filters: descriptor.listFilters,
            pagination: descriptor.pagination
        )
        return try list.map { groupRaw in
            let obj = try SourceConstraints.sourceObject(groupRaw, label: "categoryGroup")
            let title = try SourceConstraints.sourceString(obj["title"], label: "categoryGroup.title")
            let rawItems = try SourceConstraints.sourceList(obj["items"], label: "categoryGroup.items")
            let entries = try rawItems.map { itemRaw -> CategoryEntry in
                let itemObj = try SourceConstraints.sourceObject(itemRaw, label: "categoryItem")
                let itemTitle = try SourceConstraints.sourceString(itemObj["title"], label: "categoryItem.title")
                let target = try SourceConstraints.sourceObject(itemObj["target"], label: "categoryItem.target")
                return CategoryEntry(source: source, title: itemTitle, target: target)
            }
            return CategoryGroup(title: title, items: entries)
        }
    }

    // 22. getFavoriteFolders
    public func getFavoriteFolders() async throws -> [NetworkFavoriteFolder] {
        let raw = try await invokeJSON(.getFavoriteFolders)
        let list = raw.arrayValue ?? raw.objectValue?["folders"]?.arrayValue ?? []
        return try list.map {
            try NetworkFavoriteFolder.fromJSON(try SourceConstraints.sourceObject($0, label: "folder"))
        }
    }

    // 23. getFavoriteComics
    public func getFavoriteComics(
        folderId: String? = nil,
        page: Int? = 1,
        cursor: String? = nil
    ) async throws -> NetworkFavoritePage {
        var args: [String: JSONValue] = [:]
        if let folderId { args["folderId"] = .string(folderId) }
        if descriptor.pagination == "cursor" {
            if let cursor { args["cursor"] = .string(cursor) }
        } else if let page {
            args["page"] = .int(Int64(page))
        }
        let raw = try await invokeJSON(.getFavoriteComics, args: .object(args))
        let obj = try SourceConstraints.sourceObject(raw, label: "favoriteComics")
        let rawItems = try SourceConstraints.sourceList(obj["items"], label: "favoriteComics.items")
        let items = try rawItems.map {
            try NetworkFavoriteComic.fromJSON(
                source: manifest.id,
                try SourceConstraints.sourceObject($0, label: "favoriteComic")
            )
        }
        return NetworkFavoritePage(
            items: items,
            totalPages: obj["totalPages"]?.intValue,
            nextCursor: obj["nextCursor"]?.stringValue,
            prevCursor: obj["prevCursor"]?.stringValue,
            position: obj["position"]?.stringValue,
            pagination: descriptor.pagination
        )
    }

    // 24. createFavoriteFolder
    public func createFavoriteFolder(name: String) async throws -> NetworkFavoriteFolder {
        let raw = try await invokeJSON(.createFavoriteFolder, args: .object(["name": .string(name)]))
        var obj = try SourceConstraints.sourceObject(raw, label: "folder")
        if obj["name"] == nil {
            obj["name"] = .string(name)
        }
        return try NetworkFavoriteFolder.fromJSON(obj)
    }

    // 25. renameFavoriteFolder
    public func renameFavoriteFolder(folderId: String, name: String) async throws -> JSONValue {
        try await invokeJSON(
            .renameFavoriteFolder,
            args: .object([
                "folderId": .string(folderId),
                "name": .string(name),
            ]))
    }

    // 26. deleteFavoriteFolder
    public func deleteFavoriteFolder(folderId: String) async throws -> JSONValue {
        try await invokeJSON(.deleteFavoriteFolder, args: .object(["folderId": .string(folderId)]))
    }

    // 27. addFavorite
    public func addFavorite(comicId: String, folderId: String? = nil) async throws -> JSONValue {
        var args: [String: JSONValue] = [
            "comicId": .string(comicId),
            "comicIds": .array([.string(comicId)]),
        ]
        if let folderId { args["folderId"] = .string(folderId) }
        return try await invokeJSON(.addFavorite, args: .object(args))
    }

    // 28. removeFavorite
    public func removeFavorite(comicId: String, folderId: String? = nil) async throws -> JSONValue {
        var args: [String: JSONValue] = [
            "comicId": .string(comicId),
            "comicIds": .array([.string(comicId)]),
        ]
        if let folderId { args["folderId"] = .string(folderId) }
        return try await invokeJSON(.removeFavorite, args: .object(args))
    }

    // 29. removeFavoriteRecords
    public func removeFavoriteRecords(favoriteIds: [String], folderId: String? = nil) async throws -> JSONValue {
        var args: [String: JSONValue] = [
            "favoriteIds": .array(favoriteIds.map { .string($0) })
        ]
        if let folderId { args["folderId"] = .string(folderId) }
        return try await invokeJSON(.removeFavoriteRecords, args: .object(args))
    }

    // 30. getSettings
    public func getSettings() async throws -> [JSONValue] {
        let raw = try await invokeJSON(.getSettings)
        return raw.arrayValue ?? raw.objectValue?["settings"]?.arrayValue ?? []
    }

    // 31. onAction
    public func onAction(key: String, values: [String: JSONValue] = [:]) async throws -> JSONValue {
        try await invokeJSON(
            .onAction,
            args: .object([
                "key": .string(key),
                "values": .object(values),
            ]))
    }

    // 32. onSettingChanged
    public func onSettingChanged(key: String, value: JSONValue) async throws -> JSONValue {
        try await invokeJSON(
            .onSettingChanged,
            args: .object([
                "key": .string(key),
                "value": value,
            ]))
    }

    // MARK: - Image Pipeline (resolveImage + onImageError retry + transformImage)

    /// Resolves and fetches a single image page, invoking `onImageError` up to `maxRetries` times
    /// (default 3) on transport/HTTP failure, and running `transformImage` if requested.
    public func fetchImagePage(
        comicId: String? = nil,
        chapterId: String? = nil,
        pageIndex: Int = 0,
        page: JSONValue,
        httpClient: SourceHTTPClient? = nil,
        maxRetries: Int = 3
    ) async throws -> Data {
        let client = httpClient ?? host.httpClient
        var spec = try await resolveImage(
            comicId: comicId,
            chapterId: chapterId,
            pageIndex: pageIndex,
            page: page
        )
        let allowedRetries = max(0, maxRetries)
        var attempt = 0

        while true {
            guard let url = URL(string: spec.url) else {
                throw SourceException(code: "invalidData", message: "Invalid image URL: \(spec.url)")
            }
            let request = HTTPRequestOptions(
                url: url,
                method: "GET",
                headers: spec.headers,
                maxResponseBytes: HTTPRequestOptions.maxBinaryResponseBytes
            )

            do {
                let response = try await client.send(request)
                guard (200...299).contains(response.statusCode) else {
                    let httpErr = SourceException.imageHttp(response.statusCode)
                    // oho.js contract: automatic onImageError retries cover transport, timeout, and 5xx (not 4xx).
                    if (400...499).contains(response.statusCode) {
                        throw httpErr
                    }
                    attempt += 1
                    guard attempt <= allowedRetries, supports(.onImageError),
                        let alternate = try await onImageError(
                            comicId: comicId,
                            chapterId: chapterId,
                            pageIndex: pageIndex,
                            page: page,
                            request: spec,
                            error: httpErr,
                            attempt: attempt
                        )
                    else {
                        throw httpErr
                    }
                    spec = alternate
                    continue
                }
                if supports(.transformImage), spec.transform != nil {
                    return try await transformImage(bytes: response.body, transform: spec.transform, page: page)
                }
                return response.body
            } catch let error as SourceException {
                throw error
            } catch let httpError as HTTPClientError {
                let code = if case .timeout = httpError { "timeout" } else { "networkError" }
                let mapped = SourceException(code: code, message: "\(httpError)")
                attempt += 1
                guard attempt <= allowedRetries, supports(.onImageError),
                    let alternate = try await onImageError(
                        comicId: comicId,
                        chapterId: chapterId,
                        pageIndex: pageIndex,
                        page: page,
                        request: spec,
                        error: mapped,
                        attempt: attempt
                    )
                else {
                    throw mapped
                }
                spec = alternate
            }
        }
    }
}
