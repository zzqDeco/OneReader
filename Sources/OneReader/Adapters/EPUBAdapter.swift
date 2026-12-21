import Foundation
import SwiftSoup
import ZIPFoundation

struct EPUBExtractionPolicy: Sendable {
    static let production = EPUBExtractionPolicy(
        maximumExpandedBytes: 4 * 1_024 * 1_024 * 1_024,
        expansionRatio: 100
    )

    let maximumExpandedBytes: UInt64
    let expansionRatio: UInt64
}

struct EPUBAdapter: ProbingAdapter, RevisionAdapter, ListingAdapter, ReadingAdapter,
    SearchingAdapter, RenderingAdapter, ResolvingAdapter
{
    static let id = "onereader.epub"

    let descriptor = AdapterDescriptor(
        id: id,
        version: "1.0.0",
        displayName: "EPUB",
        probeRule: AdapterProbeRule(
            filenameExtensions: ["epub"],
            mediaTypes: ["application/epub+zip"],
            sourceOrigins: [.localFile, .remoteURL],
            magicPrefixes: [Data([0x50, 0x4b, 0x03, 0x04])]
        ),
        capabilities: Set(AdapterCapability.allCases),
        limitations: ["脚本和跨来源资源被禁用", "不执行 EPUB 内嵌交互"]
    )

    private let policy: EPUBExtractionPolicy

    init(policy: EPUBExtractionPolicy = .production) {
        self.policy = policy
    }

    func probe(_ context: AdapterContext) async throws -> AdapterProbeMatch? {
        guard !TextAdapterCore.isDirectory(context.managedURL) else { return nil }
        let extensionMatches = context.filenameExtension == "epub"
        let mediaMatches = context.declaredMediaType == "application/epub+zip"
        guard extensionMatches || mediaMatches else { return nil }
        let archive = try Archive(url: context.managedURL, accessMode: .read)
        let mimetype = try archive["mimetype"].map { try readEntry($0, from: archive, limit: 128) }
        let mimetypeText = mimetype.flatMap { String(data: $0, encoding: .utf8) }
        let magicMatches = mimetypeText?.trimmingCharacters(
            in: .whitespacesAndNewlines
        ) == "application/epub+zip"
        guard archive["META-INF/container.xml"] != nil else {
            throw AdapterError.archiveMissingContainer
        }
        let confidence = magicMatches ? 1.0 : 0.96
        return AdapterProbeMatch(
            adapterID: descriptor.id,
            confidence: confidence,
            evidence: [
                ProbeEvidence(
                    id: "\(descriptor.id):container",
                    adapterID: descriptor.id,
                    rule: magicMatches ? "epub-mimetype" : "epub-container",
                    detail: magicMatches ? "application/epub+zip" : "META-INF/container.xml",
                    confidence: confidence
                )
            ],
            reason: "EPUB 容器与 package 入口可识别"
        )
    }

    func verifyRevision(in context: AdapterContext) async throws {
        guard context.snapshot.revisionKind == .contentDigest else { return }
        let bytes = try Data(contentsOf: context.managedURL, options: [.mappedIfSafe])
        guard AdapterUtilities.sha256(bytes) == context.snapshot.revision else {
            throw AdapterError.unsupportedContent("EPUB digest 与 Snapshot 不一致")
        }
    }

    func listContent(
        in context: AdapterContext,
        under locator: Locator?,
        limit: Int
    ) async throws -> [ContentNode] {
        let book = try prepare(context)
        let maximum = max(1, limit)
        let tocByHref = Dictionary(grouping: book.tocEntries, by: \.href)
        var nodes: [ContentNode] = []
        nodes.reserveCapacity(min(maximum, max(book.items.count, book.tocEntries.count)))
        for item in book.items {
            guard nodes.count < maximum else { break }
            if let entries = tocByHref[item.href], !entries.isEmpty {
                for entry in entries {
                    guard nodes.count < maximum else { break }
                    let locator = makeLocator(
                        context,
                        item: item,
                        book: book,
                        fragment: entry.fragment
                    )
                    nodes.append(
                        ContentNode(
                            id: locator.stableID,
                            title: entry.title,
                            kind: entry.depth == 0 ? .spineItem : .section,
                            locator: locator,
                            depth: entry.depth,
                            order: nodes.count,
                            mediaType: item.mediaType,
                            isReadable: true
                        )
                    )
                }
            } else {
                let locator = makeLocator(context, item: item, book: book)
                nodes.append(
                    ContentNode(
                        id: locator.stableID,
                        title: item.title,
                        kind: .spineItem,
                        locator: locator,
                        depth: 0,
                        order: nodes.count,
                        mediaType: item.mediaType,
                        isReadable: true
                    )
                )
            }
        }
        return nodes
    }

    func readFragment(
        in context: AdapterContext,
        at locator: Locator,
        maxCharacters: Int
    ) async throws -> Observation {
        try context.validate(locator, adapterID: descriptor.id)
        let book = try prepare(context)
        guard let item = item(for: locator, in: book) else {
            throw AdapterError.invalidLocator("EPUB spine item 不存在")
        }
        return AdapterUtilities.makeObservation(
            context: context,
            adapterID: descriptor.id,
            locator: locator,
            mediaType: "text/plain; source=application/epub+zip",
            content: item.plainText,
            maxCharacters: maxCharacters,
            contentReference: try relativeDerivedPath(item.sanitizedURL, context: context)
        )
    }

    func searchContent(
        in context: AdapterContext,
        query: String,
        limit: Int
    ) async throws -> [ContentSearchHit] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        let book = try prepare(context)
        var hits: [ContentSearchHit] = []
        for item in book.items where hits.count < limit {
            var searchRange = item.plainText.startIndex..<item.plainText.endIndex
            var matchOrdinal = 0
            while hits.count < limit,
                  let range = item.plainText.range(
                    of: needle,
                    options: [.caseInsensitive],
                    range: searchRange
                  ) {
                try Task.checkCancellation()
                let excerpt = AdapterUtilities.excerpt(from: item.plainText, matching: range)
                let prefixStart = item.plainText.index(
                    range.lowerBound,
                    offsetBy: -32,
                    limitedBy: item.plainText.startIndex
                ) ?? item.plainText.startIndex
                let suffixEnd = item.plainText.index(
                    range.upperBound,
                    offsetBy: 32,
                    limitedBy: item.plainText.endIndex
                ) ?? item.plainText.endIndex
                let prefixText = String(item.plainText[prefixStart..<range.lowerBound])
                let suffixText = String(item.plainText[range.upperBound..<suffixEnd])
                let base = makeLocator(context, item: item, book: book)
                let locator = Locator(
                    sourceID: base.sourceID,
                    snapshotID: base.snapshotID,
                    adapterID: base.adapterID,
                    payload: base.payload,
                    structuralPath: base.structuralPath,
                    textQuote: TextQuote(
                        prefix: prefixText.isEmpty ? nil : prefixText,
                        exact: String(item.plainText[range]),
                        suffix: suffixText.isEmpty ? nil : suffixText
                    ),
                    fingerprint: AdapterUtilities.sha256(excerpt)
                )
                hits.append(
                    ContentSearchHit(
                        id: "\(base.stableID):search:\(matchOrdinal)",
                        sourceID: context.source.id,
                        snapshotID: context.snapshot.id,
                        adapterID: descriptor.id,
                        locator: locator,
                        title: item.title,
                        context: excerpt,
                        rank: 1 / Double(hits.count + 1)
                    )
                )
                matchOrdinal += 1
                searchRange = range.upperBound..<item.plainText.endIndex
            }
        }
        return hits
    }

    func presentation(
        in context: AdapterContext,
        at locator: Locator?
    ) async throws -> PresentationDocument {
        let book = try prepare(context)
        guard let item = locator.flatMap({ item(for: $0, in: book) }) ?? book.items.first else {
            throw AdapterError.archiveMalformedPackage("spine 为空")
        }
        let resolvedLocator: Locator
        if let locator {
            resolvedLocator = enrichingBookMetrics(locator, item: item, book: book)
        } else {
            resolvedLocator = makeLocator(context, item: item, book: book)
        }
        try context.validate(resolvedLocator, adapterID: descriptor.id)
        return PresentationDocument(
            id: "presentation:\(resolvedLocator.stableID)",
            surface: .sanitizedWeb,
            locator: resolvedLocator,
            title: item.title,
            mediaType: "application/xhtml+xml",
            content: try String(contentsOf: item.sanitizedURL, encoding: .utf8),
            contentURL: item.sanitizedURL,
            baseURL: book.rootURL,
            limitations: descriptor.limitations
        )
    }

    func resolve(
        _ locator: Locator,
        in context: AdapterContext
    ) async throws -> LocatorResolution {
        guard locator.sourceID == context.source.id,
              locator.adapterID == descriptor.id,
              locator.schemaVersion == Locator.currentSchemaVersion else {
            throw AdapterError.invalidLocator("EPUB Source、Adapter 或 schema 不匹配")
        }
        if locator.snapshotID == context.snapshot.id {
            return LocatorResolution(
                state: .current,
                requested: locator,
                resolved: locator,
                reason: "Snapshot 与 Locator 一致"
            )
        }
        let book = try prepare(context)
        let hrefMatch = locator.payload["href"].flatMap { href in
            book.items.first { $0.href == href }
        }
        let quoteMatch = locator.textQuote.flatMap { quote in
            book.items.first { $0.plainText.contains(quote.exact) }
        }
        guard let item = hrefMatch ?? quoteMatch else {
            return LocatorResolution(
                state: .orphaned,
                requested: locator,
                resolved: nil,
                reason: "新 EPUB 中 spine href 与 quote 均不可用"
            )
        }
        return LocatorResolution(
            state: .relocated,
            requested: locator,
            resolved: makeLocator(
                context,
                item: item,
                book: book,
                fragment: locator.payload["fragment"],
                quote: locator.textQuote
            ),
            reason: hrefMatch != nil ? "spine href 仍存在" : "精确 quote 已迁移到其他 spine item"
        )
    }

    private func prepare(_ context: AdapterContext) throws -> PreparedEPUB {
        try Task.checkCancellation()
        let parent = context.derivedRootURL
            .appendingPathComponent("epub", isDirectory: true)
        let snapshotRoot = parent.appendingPathComponent(
            context.snapshot.id,
            isDirectory: true
        )
        let finalRoot = try preparedRoot(snapshotRoot: snapshotRoot, context: context)
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: finalRoot.path) {
            if let cached = loadPreparedFromManifest(root: finalRoot) {
                return cached
            }
            return try buildPrepared(root: finalRoot, context: context)
        }

        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        let stagingRoot = parent.appendingPathComponent(
            ".staging-\(UUID().uuidString.lowercased())",
            isDirectory: true
        )
        try fileManager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        do {
            try Task.checkCancellation()
            try extractValidatedArchive(context.managedURL, to: stagingRoot)
            try Task.checkCancellation()
            let staged = try buildPrepared(root: stagingRoot, context: context)
            var movedIntoFinal = false
            do {
                if fileManager.fileExists(atPath: finalRoot.path) {
                    try fileManager.removeItem(at: stagingRoot)
                } else {
                    try fileManager.createDirectory(
                        at: finalRoot.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try fileManager.moveItem(at: stagingRoot, to: finalRoot)
                    movedIntoFinal = true
                }
            } catch {
                guard fileManager.fileExists(atPath: finalRoot.path) else {
                    throw error
                }
                try? fileManager.removeItem(at: stagingRoot)
            }
            try Task.checkCancellation()
            if movedIntoFinal {
                return rebindPrepared(staged, to: finalRoot)
            }
            if let cached = loadPreparedFromManifest(root: finalRoot) {
                return cached
            }
            return try buildPrepared(root: finalRoot, context: context)
        } catch {
            try? fileManager.removeItem(at: stagingRoot)
            throw error
        }
    }

    private func preparedRoot(
        snapshotRoot: URL,
        context: AdapterContext
    ) throws -> URL {
        let contentRoot = context.contentRootURL.standardizedFileURL
        let managed = context.managedURL.standardizedFileURL
        guard contentRoot != managed else { return snapshotRoot }
        let rootComponents = contentRoot.pathComponents
        let managedComponents = managed.pathComponents
        guard managedComponents.starts(with: rootComponents) else {
            throw AdapterError.resourceOutsideSource(managed.path)
        }
        let relativePath = managedComponents.dropFirst(rootComponents.count)
            .joined(separator: "/")
        guard !relativePath.isEmpty else { return snapshotRoot }
        return snapshotRoot.appendingPathComponent(
            AdapterUtilities.sha256(relativePath),
            isDirectory: true
        )
    }

    private func extractValidatedArchive(_ archiveURL: URL, to root: URL) throws {
        try SecureArchiveExtractor.extract(
            archiveURL: archiveURL,
            to: root,
            policy: ArchiveExtractionPolicy(
                maximumExpandedBytes: policy.maximumExpandedBytes,
                expansionRatio: policy.expansionRatio
            )
        )
    }

    private func buildPrepared(
        root: URL,
        context: AdapterContext
    ) throws -> PreparedEPUB {
        let containerURL = root.appendingPathComponent("META-INF/container.xml")
        guard FileManager.default.fileExists(atPath: containerURL.path) else {
            throw AdapterError.archiveMissingContainer
        }
        let rootfile = try EPUBXMLParser.rootfile(in: containerURL)
        let packagePath = try validatedArchivePath(rootfile)
        let packageURL = root.appendingPathComponent(packagePath)
        guard FileManager.default.fileExists(atPath: packageURL.path) else {
            throw AdapterError.archiveMissingPackage(packagePath)
        }
        let package = try EPUBXMLParser.package(in: packageURL)
        guard !package.spineIDs.isEmpty else {
            throw AdapterError.archiveMalformedPackage("spine 为空")
        }
        let sanitizedDirectory = root.appendingPathComponent(".onereader-sanitized", isDirectory: true)
        if FileManager.default.fileExists(atPath: sanitizedDirectory.path) {
            try FileManager.default.removeItem(at: sanitizedDirectory)
        }
        try FileManager.default.createDirectory(
            at: sanitizedDirectory,
            withIntermediateDirectories: true
        )
        let rawTOCEntries = parseTOCEntries(
            package: package,
            packagePath: packagePath,
            root: root
        )
        var preferredTitlesByHref: [String: String] = [:]
        for entry in rawTOCEntries {
            if entry.fragment == nil, preferredTitlesByHref[entry.href] == nil {
                preferredTitlesByHref[entry.href] = entry.title
            }
        }
        for entry in rawTOCEntries where preferredTitlesByHref[entry.href] == nil {
            preferredTitlesByHref[entry.href] = entry.title
        }

        var items: [PreparedEPUB.Item] = []
        var runningCharOffset = 0
        for (index, id) in package.spineIDs.enumerated() {
            guard let manifest = package.manifest[id] else {
                throw AdapterError.archiveMalformedPackage("spine 引用缺少 manifest item：\(id)")
            }
            let href = try resolvedRelativePath(manifest.href, base: packagePath)
            let originalURL = root.appendingPathComponent(href)
            guard originalURL.standardizedFileURL.pathComponents.starts(
                with: root.standardizedFileURL.pathComponents
            ), FileManager.default.fileExists(atPath: originalURL.path) else {
                throw AdapterError.resourceOutsideSource(href)
            }
            let html = try TextAdapterCore.loadText(originalURL)
            let sanitized = try sanitizedSpine(
                html,
                originalURL: originalURL,
                root: root
            )
            let fallbackTitle = sanitized.title.isEmpty
                ? sanitized.headings.first?.title ?? "章节 \(index + 1)"
                : sanitized.title
            let title = preferredTitlesByHref[href] ?? fallbackTitle
            let sanitizedURL = sanitizedDirectory.appendingPathComponent("spine-\(index).html")
            try Data(sanitized.documentHTML.utf8).write(to: sanitizedURL, options: .atomic)
            let charCount = max(1, sanitized.plainText.count)
            items.append(
                PreparedEPUB.Item(
                    index: index,
                    id: id,
                    href: href,
                    mediaType: manifest.mediaType,
                    title: title,
                    plainText: sanitized.plainText,
                    characterCount: charCount,
                    bookCharOffset: runningCharOffset,
                    originalURL: originalURL,
                    sanitizedURL: sanitizedURL
                )
            )
            runningCharOffset += charCount
        }
        let validHrefs = Set(items.map(\.href))
        let tocEntries = rawTOCEntries.filter { validHrefs.contains($0.href) }
        let prepared = PreparedEPUB(
            title: package.title ?? context.source.displayName,
            rootURL: root,
            items: items,
            tocEntries: tocEntries,
            totalCharacters: max(1, runningCharOffset)
        )
        let manifest = PersistedEPUBManifest(
            schemaVersion: PersistedEPUBManifest.currentSchemaVersion,
            title: prepared.title,
            totalCharacters: prepared.totalCharacters,
            items: prepared.items.map { item in
                PersistedEPUBManifest.ItemRecord(
                    index: item.index,
                    id: item.id,
                    href: item.href,
                    mediaType: item.mediaType,
                    title: item.title,
                    plainText: item.plainText,
                    characterCount: item.characterCount,
                    bookCharOffset: item.bookCharOffset,
                    sanitizedFilename: item.sanitizedURL.lastPathComponent
                )
            },
            tocEntries: prepared.tocEntries
        )
        let manifestURL = sanitizedDirectory.appendingPathComponent(PersistedEPUBManifest.filename)
        let manifestData = try JSONEncoder().encode(manifest)
        try manifestData.write(to: manifestURL, options: .atomic)
        return prepared
    }

    private func loadPreparedFromManifest(root: URL) -> PreparedEPUB? {
        let sanitizedDirectory = root.appendingPathComponent(".onereader-sanitized", isDirectory: true)
        let manifestURL = sanitizedDirectory.appendingPathComponent(PersistedEPUBManifest.filename)
        let fileManager = FileManager.default
        let standardizedRoot = root.standardizedFileURL
        let resolvedRoot = standardizedRoot.resolvingSymlinksInPath().standardizedFileURL
        let standardizedSanitized = sanitizedDirectory.standardizedFileURL
        let resolvedSanitized = standardizedSanitized.resolvingSymlinksInPath().standardizedFileURL
        guard resolvedSanitized.pathComponents == resolvedRoot.pathComponents + [".onereader-sanitized"],
              let sanitizedDirValues = try? standardizedSanitized.resourceValues(
                  forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
              ),
              sanitizedDirValues.isDirectory == true,
              sanitizedDirValues.isSymbolicLink != true else {
            return nil
        }

        func isContainedRegularFile(_ url: URL, under base: URL, resolvedBase: URL) -> Bool {
            let standardized = url.standardizedFileURL
            guard standardized.pathComponents.starts(with: base.pathComponents) else { return false }
            let resolved = standardized.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.pathComponents.starts(with: resolvedBase.pathComponents),
                  resolved.pathComponents.dropFirst(resolvedBase.pathComponents.count)
                    == standardized.pathComponents.dropFirst(base.pathComponents.count),
                  fileManager.fileExists(atPath: standardized.path),
                  let values = try? standardized.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true else {
                return false
            }
            return true
        }

        guard isContainedRegularFile(manifestURL, under: standardizedSanitized, resolvedBase: resolvedSanitized),
              let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(PersistedEPUBManifest.self, from: data),
              manifest.schemaVersion == PersistedEPUBManifest.currentSchemaVersion,
              !manifest.items.isEmpty else {
            return nil
        }

        var items: [PreparedEPUB.Item] = []
        items.reserveCapacity(manifest.items.count)
        for record in manifest.items {
            guard !record.sanitizedFilename.contains("/"),
                  !record.sanitizedFilename.contains("\\"),
                  !record.sanitizedFilename.isEmpty else {
                return nil
            }
            let originalURL = standardizedRoot.appendingPathComponent(record.href)
            let sanitizedURL = standardizedSanitized.appendingPathComponent(record.sanitizedFilename)
            guard isContainedRegularFile(originalURL, under: standardizedRoot, resolvedBase: resolvedRoot),
                  isContainedRegularFile(sanitizedURL, under: standardizedSanitized, resolvedBase: resolvedSanitized) else {
                return nil
            }
            items.append(
                PreparedEPUB.Item(
                    index: record.index,
                    id: record.id,
                    href: record.href,
                    mediaType: record.mediaType,
                    title: record.title,
                    plainText: record.plainText,
                    characterCount: record.characterCount,
                    bookCharOffset: record.bookCharOffset,
                    originalURL: originalURL,
                    sanitizedURL: sanitizedURL
                )
            )
        }
        return PreparedEPUB(
            title: manifest.title,
            rootURL: root,
            items: items,
            tocEntries: manifest.tocEntries,
            totalCharacters: max(1, manifest.totalCharacters)
        )
    }

    private func rebindPrepared(_ book: PreparedEPUB, to finalRoot: URL) -> PreparedEPUB {
        let sanitizedDirectory = finalRoot.appendingPathComponent(".onereader-sanitized", isDirectory: true)
        let reboundItems = book.items.map { item in
            PreparedEPUB.Item(
                index: item.index,
                id: item.id,
                href: item.href,
                mediaType: item.mediaType,
                title: item.title,
                plainText: item.plainText,
                characterCount: item.characterCount,
                bookCharOffset: item.bookCharOffset,
                originalURL: finalRoot.appendingPathComponent(item.href),
                sanitizedURL: sanitizedDirectory.appendingPathComponent(item.sanitizedURL.lastPathComponent)
            )
        }
        return PreparedEPUB(
            title: book.title,
            rootURL: finalRoot,
            items: reboundItems,
            tocEntries: book.tocEntries,
            totalCharacters: book.totalCharacters
        )
    }

    private func parseTOCEntries(
        package: EPUBPackage,
        packagePath: String,
        root: URL
    ) -> [PreparedEPUB.TOCEntry] {
        if let navItem = package.manifest.values.first(where: { $0.properties.contains("nav") }),
           let navPath = try? resolvedRelativePath(navItem.href, base: packagePath) {
            let navURL = root.appendingPathComponent(navPath)
            if navURL.standardizedFileURL.pathComponents.starts(with: root.standardizedFileURL.pathComponents),
               let html = try? TextAdapterCore.loadText(navURL) {
                let entries = parseEPUB3NavTOC(html: html, navPath: navPath)
                if !entries.isEmpty { return entries }
            }
        }
        let ncxItem = package.spineTocID.flatMap { package.manifest[$0] }
            ?? package.manifest.values.first {
                $0.mediaType == "application/x-dtbncx+xml"
                    || $0.href.lowercased().hasSuffix(".ncx")
            }
        if let ncxItem,
           let ncxPath = try? resolvedRelativePath(ncxItem.href, base: packagePath) {
            let ncxURL = root.appendingPathComponent(ncxPath)
            if ncxURL.standardizedFileURL.pathComponents.starts(with: root.standardizedFileURL.pathComponents),
               let rawPoints = try? EPUBXMLParser.ncxNavPoints(in: ncxURL) {
                return rawPoints.compactMap { point -> PreparedEPUB.TOCEntry? in
                    let trimmedTitle = point.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedTitle.isEmpty,
                          let resolved = resolvedTOCReference(point.src, base: ncxPath) else {
                        return nil
                    }
                    return PreparedEPUB.TOCEntry(
                        title: trimmedTitle,
                        href: resolved.href,
                        fragment: resolved.fragment,
                        depth: point.depth
                    )
                }
            }
        }
        return []
    }

    private func parseEPUB3NavTOC(
        html: String,
        navPath: String
    ) -> [PreparedEPUB.TOCEntry] {
        guard let document = try? SwiftSoup.parse(html),
              let navs = try? document.select("nav").array() else { return [] }
        let tocNav = navs.first { nav in
            let epubType = ((try? nav.attr("epub:type")) ?? "").lowercased()
            let plainType = ((try? nav.attr("type")) ?? "").lowercased()
            let role = ((try? nav.attr("role")) ?? "").lowercased()
            return epubType.split(separator: " ").contains("toc")
                || plainType.split(separator: " ").contains("toc")
                || role == "doc-toc"
        } ?? navs.first { nav in
            ((try? nav.select("ol, ul").isEmpty()) == false)
        }
        guard let tocNav else { return [] }
        var entries: [PreparedEPUB.TOCEntry] = []
        for child in tocNav.children().array() {
            let tag = child.tagName().lowercased()
            if tag == "ol" || tag == "ul" {
                collectNavList(child, depth: 0, navPath: navPath, into: &entries)
            }
        }
        return entries
    }

    private func collectNavList(
        _ list: Element,
        depth: Int,
        navPath: String,
        into entries: inout [PreparedEPUB.TOCEntry]
    ) {
        for item in list.children().array() where item.tagName().lowercased() == "li" {
            var linkElement: Element?
            var nestedLists: [Element] = []
            for child in item.children().array() {
                let tag = child.tagName().lowercased()
                if tag == "a", linkElement == nil {
                    linkElement = child
                } else if tag == "ol" || tag == "ul" {
                    nestedLists.append(child)
                } else if linkElement == nil,
                          let nestedAnchor = try? child.select("a[href]").first() {
                    linkElement = nestedAnchor
                }
            }
            var childDepth = depth
            if let anchor = linkElement,
               let rawHref = try? anchor.attr("href"),
               let text = try? anchor.text().trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty,
               let resolved = resolvedTOCReference(rawHref, base: navPath) {
                entries.append(
                    PreparedEPUB.TOCEntry(
                        title: text,
                        href: resolved.href,
                        fragment: resolved.fragment,
                        depth: depth
                    )
                )
                childDepth = depth + 1
            } else if !nestedLists.isEmpty {
                childDepth = depth + 1
            }
            for nested in nestedLists {
                collectNavList(nested, depth: childDepth, navPath: navPath, into: &entries)
            }
        }
    }

    private func resolvedTOCReference(
        _ rawHref: String,
        base basePath: String
    ) -> (href: String, fragment: String?)? {
        let trimmed = rawHref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              URL(string: trimmed)?.scheme == nil else { return nil }
        let parts = trimmed.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let pathPart = String(parts[0])
        let fragmentPart: String? = parts.count == 2
            ? (String(parts[1]).removingPercentEncoding ?? String(parts[1]))
            : nil
        let normalizedFragment = fragmentPart?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveFragment = (normalizedFragment?.isEmpty == false) ? normalizedFragment : nil
        let targetPath: String
        if pathPart.isEmpty {
            targetPath = basePath
        } else if let resolved = try? resolvedRelativePath(pathPart, base: basePath) {
            targetPath = resolved
        } else {
            return nil
        }
        return (targetPath, effectiveFragment)
    }

    private func item(for locator: Locator, in book: PreparedEPUB) -> PreparedEPUB.Item? {
        if let index = locator.payload["spineIndex"].flatMap(Int.init),
           book.items.indices.contains(index) {
            return book.items[index]
        }
        if let href = locator.payload["href"] {
            return book.items.first { $0.href == href }
        }
        return nil
    }

    private func sanitizedSpine(
        _ html: String,
        originalURL: URL,
        root: URL
    ) throws -> SanitizedHTML {
        return try HTMLSanitizer.sanitize(
            html,
            baseURL: originalURL,
            managedDocumentURL: originalURL,
            managedResourceRoot: root
        )
    }

    private func makeLocator(
        _ context: AdapterContext,
        item: PreparedEPUB.Item,
        book: PreparedEPUB,
        fragment: String? = nil,
        quote: TextQuote? = nil
    ) -> Locator {
        var payload: [String: String] = [
            "spineIndex": String(item.index),
            "href": item.href,
            "bookCharOffset": String(item.bookCharOffset),
            "itemCharLength": String(item.characterCount),
            "bookCharTotal": String(book.totalCharacters),
            "spineTotal": String(book.items.count),
        ]
        if let fragment, !fragment.isEmpty {
            payload["fragment"] = fragment
        }
        let structuralPath = fragment.flatMap { $0.isEmpty ? nil : "spine/\(item.index)/\(item.href)#\($0)" }
            ?? "spine/\(item.index)/\(item.href)"
        return Locator(
            sourceID: context.source.id,
            snapshotID: context.snapshot.id,
            adapterID: descriptor.id,
            payload: payload,
            structuralPath: structuralPath,
            textQuote: quote,
            fingerprint: AdapterUtilities.sha256(item.plainText)
        )
    }

    private func enrichingBookMetrics(
        _ locator: Locator,
        item: PreparedEPUB.Item,
        book: PreparedEPUB
    ) -> Locator {
        var payload = locator.payload
        payload["spineIndex"] = String(item.index)
        payload["href"] = item.href
        payload["bookCharOffset"] = String(item.bookCharOffset)
        payload["itemCharLength"] = String(item.characterCount)
        payload["bookCharTotal"] = String(book.totalCharacters)
        payload["spineTotal"] = String(book.items.count)
        return Locator(
            sourceID: locator.sourceID,
            snapshotID: locator.snapshotID,
            adapterID: locator.adapterID,
            schemaVersion: locator.schemaVersion,
            payload: payload,
            structuralPath: locator.structuralPath,
            textQuote: locator.textQuote,
            fingerprint: locator.fingerprint
        )
    }

    private func validatedArchivePath(_ rawPath: String) throws -> String {
        try SecureArchiveExtractor.validatedPath(rawPath)
    }

    private func resolvedRelativePath(_ href: String, base packagePath: String) throws -> String {
        let fragmentFree = href.split(separator: "#", maxSplits: 1)
            .first.map(String.init) ?? href
        let decodedHref = fragmentFree.split(separator: "?", maxSplits: 1)
            .first.map(String.init) ?? fragmentFree
        let baseDirectory = (packagePath as NSString).deletingLastPathComponent
        let decoded = decodedHref.removingPercentEncoding ?? decodedHref
        guard !decoded.hasPrefix("/"), !decoded.contains("\\") else {
            throw AdapterError.resourceOutsideSource(href)
        }
        var components = baseDirectory.split(separator: "/").map(String.init)
        for component in decoded.split(separator: "/").map(String.init) {
            switch component {
            case "", ".":
                continue
            case "..":
                guard !components.isEmpty else {
                    throw AdapterError.resourceOutsideSource(href)
                }
                components.removeLast()
            default:
                components.append(component)
            }
        }
        return try validatedArchivePath(components.joined(separator: "/"))
    }

    private func relativeDerivedPath(_ url: URL, context: AdapterContext) throws -> String {
        let root = context.derivedRootURL.standardizedFileURL.pathComponents
        let components = url.standardizedFileURL.pathComponents
        guard components.starts(with: root) else {
            throw AdapterError.resourceOutsideSource(url.path)
        }
        return components.dropFirst(root.count).joined(separator: "/")
    }

    private func readEntry(_ entry: Entry, from archive: Archive, limit: Int) throws -> Data {
        guard entry.uncompressedSize <= UInt64(limit) else {
            throw AdapterError.archiveExpansionLimit(
                limit: UInt64(limit),
                actual: entry.uncompressedSize
            )
        }
        var data = Data()
        _ = try archive.extract(entry) { chunk in
            guard data.count + chunk.count <= limit else {
                throw AdapterError.archiveExpansionLimit(
                    limit: UInt64(limit),
                    actual: UInt64(data.count + chunk.count)
                )
            }
            data.append(chunk)
        }
        return data
    }
}

private struct PreparedEPUB {
    struct Item {
        let index: Int
        let id: String
        let href: String
        let mediaType: String
        let title: String
        let plainText: String
        let characterCount: Int
        let bookCharOffset: Int
        let originalURL: URL
        let sanitizedURL: URL
    }

    struct TOCEntry: Codable, Sendable {
        let title: String
        let href: String
        let fragment: String?
        let depth: Int
    }

    let title: String
    let rootURL: URL
    let items: [Item]
    let tocEntries: [TOCEntry]
    let totalCharacters: Int
}

private struct PersistedEPUBManifest: Codable, Sendable {
    static let currentSchemaVersion = 1
    static let filename = "manifest-v1.json"

    struct ItemRecord: Codable, Sendable {
        let index: Int
        let id: String
        let href: String
        let mediaType: String
        let title: String
        let plainText: String
        let characterCount: Int
        let bookCharOffset: Int
        let sanitizedFilename: String
    }

    let schemaVersion: Int
    let title: String
    let totalCharacters: Int
    let items: [ItemRecord]
    let tocEntries: [PreparedEPUB.TOCEntry]
}

private struct EPUBManifestItem {
    let id: String
    let href: String
    let mediaType: String
    let properties: Set<String>
}

private struct EPUBPackage {
    let title: String?
    let manifest: [String: EPUBManifestItem]
    let spineIDs: [String]
    let spineTocID: String?
}

private struct EPUBNCXNavPoint {
    let title: String
    let src: String
    let depth: Int
}

private enum EPUBXMLParser {
    static func rootfile(in url: URL) throws -> String {
        let delegate = ContainerDelegate()
        try parse(url, delegate: delegate)
        guard let path = delegate.rootfile else {
            throw AdapterError.archiveMissingContainer
        }
        return path
    }

    static func package(in url: URL) throws -> EPUBPackage {
        let delegate = PackageDelegate()
        try parse(url, delegate: delegate)
        return EPUBPackage(
            title: delegate.title?.trimmingCharacters(in: .whitespacesAndNewlines),
            manifest: delegate.manifest,
            spineIDs: delegate.spineIDs,
            spineTocID: delegate.spineTocID
        )
    }

    static func ncxNavPoints(in url: URL) throws -> [EPUBNCXNavPoint] {
        let delegate = NCXDelegate()
        try parse(url, delegate: delegate)
        return delegate.points
    }

    private static func parse(_ url: URL, delegate: XMLParserDelegate) throws {
        guard let parser = XMLParser(contentsOf: url) else {
            throw AdapterError.archiveMalformedPackage(url.lastPathComponent)
        }
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        guard parser.parse() else {
            throw AdapterError.archiveMalformedPackage(
                parser.parserError?.localizedDescription ?? url.lastPathComponent
            )
        }
    }

    private final class ContainerDelegate: NSObject, XMLParserDelegate {
        var rootfile: String?

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            guard localName(qName ?? elementName) == "rootfile", rootfile == nil else { return }
            rootfile = attributeDict["full-path"]
        }
    }

    private final class PackageDelegate: NSObject, XMLParserDelegate {
        var title: String?
        var manifest: [String: EPUBManifestItem] = [:]
        var spineIDs: [String] = []
        var spineTocID: String?
        private var capturesTitle = false
        private var titleBuffer = ""

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            switch localName(qName ?? elementName) {
            case "title":
                capturesTitle = title == nil
                if capturesTitle { titleBuffer = "" }
            case "item":
                guard let id = attributeDict["id"],
                      let href = attributeDict["href"],
                      let mediaType = attributeDict["media-type"] else { return }
                manifest[id] = EPUBManifestItem(
                    id: id,
                    href: href,
                    mediaType: mediaType,
                    properties: Set((attributeDict["properties"] ?? "").split(separator: " ").map(String.init))
                )
            case "spine":
                if let toc = attributeDict["toc"], !toc.isEmpty {
                    spineTocID = toc
                }
            case "itemref":
                if let idref = attributeDict["idref"] { spineIDs.append(idref) }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if capturesTitle { titleBuffer += string }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            if localName(qName ?? elementName) == "title", capturesTitle {
                title = titleBuffer
                capturesTitle = false
            }
        }
    }

    private final class NCXDelegate: NSObject, XMLParserDelegate {
        private struct PendingPoint {
            let depth: Int
            var title = ""
            var src: String?
            var emitted = false
        }

        var points: [EPUBNCXNavPoint] = []
        private var stack: [PendingPoint] = []
        private var inNavLabel = false
        private var inLabelText = false

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            switch localName(qName ?? elementName) {
            case "navPoint":
                flushTopIfReady()
                stack.append(PendingPoint(depth: stack.count))
            case "navLabel":
                inNavLabel = true
            case "text":
                if inNavLabel, !stack.isEmpty { inLabelText = true }
            case "content":
                if !stack.isEmpty, let src = attributeDict["src"] {
                    stack[stack.count - 1].src = src
                    flushTopIfReady()
                }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inLabelText, !stack.isEmpty {
                stack[stack.count - 1].title += string
            }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            switch localName(qName ?? elementName) {
            case "text":
                inLabelText = false
            case "navLabel":
                inNavLabel = false
                flushTopIfReady()
            case "navPoint":
                flushTopIfReady()
                if !stack.isEmpty { stack.removeLast() }
            default:
                break
            }
        }

        private func flushTopIfReady() {
            guard !stack.isEmpty,
                  !stack[stack.count - 1].emitted,
                  let src = stack[stack.count - 1].src,
                  !src.isEmpty else { return }
            let title = stack[stack.count - 1].title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return }
            stack[stack.count - 1].emitted = true
            points.append(
                EPUBNCXNavPoint(
                    title: title,
                    src: src,
                    depth: stack[stack.count - 1].depth
                )
            )
        }
    }

    private static func localName(_ value: String) -> String {
        value.split(separator: ":").last.map(String.init) ?? value
    }
}
