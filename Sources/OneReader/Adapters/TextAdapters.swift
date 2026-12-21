import Foundation
import Markdown

struct PlainTextAdapter: ProbingAdapter, RevisionAdapter, ListingAdapter, IndexingAdapter,
    SearchingAdapter, RenderingAdapter, ResolvingAdapter
{
    static let id = "onereader.text"

    let descriptor = AdapterDescriptor(
        id: id,
        version: "1.0.1",
        displayName: "Plain Text",
        probeRule: AdapterProbeRule(
            filenameExtensions: ["txt", "text", "log"],
            mediaTypes: ["text/plain"],
            sourceOrigins: [.localFile, .remoteURL]
        ),
        capabilities: Set(AdapterCapability.allCases),
        limitations: ["支持 UTF-8、UTF-16（含 BOM）与常见中日韩/西文编码文本"]
    )

    func probe(_ context: AdapterContext) async throws -> AdapterProbeMatch? {
        try TextAdapterCore.probe(
            context,
            descriptor: descriptor,
            extensions: descriptor.probeRule.filenameExtensions,
            confidence: 0.9
        )
    }

    func verifyRevision(in context: AdapterContext) async throws {
        try TextAdapterCore.verifyRevision(context)
    }

    func listContent(
        in context: AdapterContext,
        under locator: Locator?,
        limit: Int
    ) async throws -> [ContentNode] {
        try TextAdapterCore.list(context, adapterID: descriptor.id, kind: .document, limit: limit)
    }

    func readFragment(
        in context: AdapterContext,
        at locator: Locator,
        maxCharacters: Int
    ) async throws -> Observation {
        try TextAdapterCore.read(
            context,
            adapterID: descriptor.id,
            locator: locator,
            mediaType: "text/plain",
            maxCharacters: maxCharacters
        )
    }

    func searchContent(
        in context: AdapterContext,
        query: String,
        limit: Int
    ) async throws -> [ContentSearchHit] {
        try TextAdapterCore.search(
            context,
            adapterID: descriptor.id,
            query: query,
            limit: limit
        )
    }

    func presentation(
        in context: AdapterContext,
        at locator: Locator?
    ) async throws -> PresentationDocument {
        try TextAdapterCore.presentation(
            context,
            adapterID: descriptor.id,
            surface: .nativeText,
            mediaType: "text/plain",
            locator: locator
        )
    }

    func resolve(
        _ locator: Locator,
        in context: AdapterContext
    ) async throws -> LocatorResolution {
        try TextAdapterCore.resolve(locator, in: context, adapterID: descriptor.id)
    }
}

struct CodeAdapter: ProbingAdapter, RevisionAdapter, ListingAdapter, IndexingAdapter,
    SearchingAdapter, RenderingAdapter, ResolvingAdapter
{
    static let id = "onereader.code"
    static let extensions: Set<String> = [
        "c", "cc", "cpp", "cs", "css", "go", "h", "hpp", "java", "js", "jsx",
        "json", "kt", "kts", "m", "mm", "php", "py", "rb", "rs", "sh", "sql",
        "swift", "ts", "tsx", "xml", "yaml", "yml",
    ]

    let descriptor = AdapterDescriptor(
        id: id,
        version: "1.0.1",
        displayName: "Source Code",
        probeRule: AdapterProbeRule(
            filenameExtensions: extensions,
            mediaTypes: ["text/x-source", "application/json", "application/xml"],
            sourceOrigins: [.localFile]
        ),
        capabilities: Set(AdapterCapability.allCases),
        limitations: ["语法高亮由原生呈现层按扩展名选择"]
    )

    func probe(_ context: AdapterContext) async throws -> AdapterProbeMatch? {
        try TextAdapterCore.probe(
            context,
            descriptor: descriptor,
            extensions: Self.extensions,
            confidence: 0.94
        )
    }

    func verifyRevision(in context: AdapterContext) async throws {
        try TextAdapterCore.verifyRevision(context)
    }

    func listContent(
        in context: AdapterContext,
        under locator: Locator?,
        limit: Int
    ) async throws -> [ContentNode] {
        try TextAdapterCore.list(context, adapterID: descriptor.id, kind: .document, limit: limit)
    }

    func readFragment(
        in context: AdapterContext,
        at locator: Locator,
        maxCharacters: Int
    ) async throws -> Observation {
        try TextAdapterCore.read(
            context,
            adapterID: descriptor.id,
            locator: locator,
            mediaType: "text/x-source",
            maxCharacters: maxCharacters
        )
    }

    func searchContent(
        in context: AdapterContext,
        query: String,
        limit: Int
    ) async throws -> [ContentSearchHit] {
        try TextAdapterCore.search(
            context,
            adapterID: descriptor.id,
            query: query,
            limit: limit
        )
    }

    func presentation(
        in context: AdapterContext,
        at locator: Locator?
    ) async throws -> PresentationDocument {
        try TextAdapterCore.presentation(
            context,
            adapterID: descriptor.id,
            surface: .nativeCode,
            mediaType: "text/x-source",
            locator: locator
        )
    }

    func resolve(
        _ locator: Locator,
        in context: AdapterContext
    ) async throws -> LocatorResolution {
        try TextAdapterCore.resolve(locator, in: context, adapterID: descriptor.id)
    }
}

struct MarkdownAdapter: ProbingAdapter, RevisionAdapter, ListingAdapter, IndexingAdapter,
    SearchingAdapter, RenderingAdapter, ResolvingAdapter
{
    static let id = "onereader.markdown"

    let descriptor = AdapterDescriptor(
        id: id,
        version: "1.0.1",
        displayName: "Markdown",
        probeRule: AdapterProbeRule(
            filenameExtensions: ["md", "markdown", "mdown", "mkd"],
            mediaTypes: ["text/markdown"],
            sourceOrigins: [.localFile, .remoteURL]
        ),
        capabilities: Set(AdapterCapability.allCases),
        limitations: ["HTML 块按不可信内容处理"]
    )

    func probe(_ context: AdapterContext) async throws -> AdapterProbeMatch? {
        try TextAdapterCore.probe(
            context,
            descriptor: descriptor,
            extensions: descriptor.probeRule.filenameExtensions,
            confidence: 0.98
        )
    }

    func verifyRevision(in context: AdapterContext) async throws {
        try TextAdapterCore.verifyRevision(context)
    }

    func listContent(
        in context: AdapterContext,
        under locator: Locator?,
        limit: Int
    ) async throws -> [ContentNode] {
        let text = try TextAdapterCore.loadText(context.managedURL)
        let document = Document(parsing: text, source: context.managedURL)
        var collector = MarkdownHeadingCollector()
        collector.visit(document)
        let path = TextAdapterCore.locatorPath(context)
        let headings = collector.headings.prefix(max(1, limit)).enumerated().map { index, heading in
            let startLine = heading.range?.lowerBound.line
            let endLine = heading.range.map { max($0.lowerBound.line, $0.upperBound.line) }
            var payload = ["path": path, "headingLevel": String(heading.level)]
            if let startLine { payload["startLine"] = String(startLine) }
            if let endLine { payload["endLine"] = String(endLine) }
            let locator = Locator(
                sourceID: context.source.id,
                snapshotID: context.snapshot.id,
                adapterID: descriptor.id,
                payload: payload,
                structuralPath: heading.structuralPath,
                textQuote: TextQuote(prefix: nil, exact: heading.title, suffix: nil),
                fingerprint: AdapterUtilities.sha256(heading.title)
            )
            return ContentNode(
                id: locator.stableID,
                title: heading.title,
                kind: .section,
                locator: locator,
                depth: max(0, heading.level - 1),
                order: index,
                mediaType: "text/markdown",
                isReadable: true
            )
        }
        if !headings.isEmpty { return Array(headings) }
        return try TextAdapterCore.list(
            context,
            adapterID: descriptor.id,
            kind: .document,
            limit: limit
        )
    }

    func readFragment(
        in context: AdapterContext,
        at locator: Locator,
        maxCharacters: Int
    ) async throws -> Observation {
        try TextAdapterCore.read(
            context,
            adapterID: descriptor.id,
            locator: locator,
            mediaType: "text/markdown",
            maxCharacters: maxCharacters
        )
    }

    func searchContent(
        in context: AdapterContext,
        query: String,
        limit: Int
    ) async throws -> [ContentSearchHit] {
        try TextAdapterCore.search(
            context,
            adapterID: descriptor.id,
            query: query,
            limit: limit
        )
    }

    func presentation(
        in context: AdapterContext,
        at locator: Locator?
    ) async throws -> PresentationDocument {
        try TextAdapterCore.presentation(
            context,
            adapterID: descriptor.id,
            surface: .nativeMarkdown,
            mediaType: "text/markdown",
            locator: locator
        )
    }

    func resolve(
        _ locator: Locator,
        in context: AdapterContext
    ) async throws -> LocatorResolution {
        try TextAdapterCore.resolve(locator, in: context, adapterID: descriptor.id)
    }
}

extension PlainTextAdapter {
    func indexContent(
        in context: AdapterContext,
        emit: @Sendable (Observation) async throws -> Void
    ) async throws {
        try await TextAdapterCore.index(
            context, adapterID: descriptor.id, mediaType: "text/plain", emit: emit
        )
    }
}

extension CodeAdapter {
    func indexContent(
        in context: AdapterContext,
        emit: @Sendable (Observation) async throws -> Void
    ) async throws {
        try await TextAdapterCore.index(
            context, adapterID: descriptor.id, mediaType: "text/x-source", emit: emit
        )
    }
}

extension MarkdownAdapter {
    func indexContent(
        in context: AdapterContext,
        emit: @Sendable (Observation) async throws -> Void
    ) async throws {
        try await TextAdapterCore.index(
            context, adapterID: descriptor.id, mediaType: "text/markdown", emit: emit
        )
    }
}

private struct MarkdownHeadingCollector: MarkupWalker {
    struct HeadingValue {
        let title: String
        let level: Int
        let range: SourceRange?
        let structuralPath: String
    }

    var headings: [HeadingValue] = []
    private var headingCounts: [Int: Int] = [:]

    mutating func visitHeading(_ heading: Heading) -> () {
        let next = (headingCounts[heading.level] ?? 0) + 1
        headingCounts[heading.level] = next
        for deeper in Array(headingCounts.keys) where deeper > heading.level {
            headingCounts[deeper] = nil
        }
        let path = (1...heading.level).compactMap { level in
            headingCounts[level].map { "h\(level)[\($0)]" }
        }.joined(separator: "/")
        headings.append(
            HeadingValue(
                title: heading.plainText,
                level: heading.level,
                range: heading.range,
                structuralPath: path
            )
        )
    }
}

enum TextAdapterCore {
    static let maximumTextBytes = 64 * 1_024 * 1_024
    static let probePrefixBytes = 64 * 1_024
    static let indexChunkCharacters = 64 * 1_024
    static let indexOverlapCharacters = 512

    static func probe(
        _ context: AdapterContext,
        descriptor: AdapterDescriptor,
        extensions: Set<String>,
        confidence: Double
    ) throws -> AdapterProbeMatch? {
        guard !isDirectory(context.managedURL) else { return nil }
        let extensionMatches = extensions.contains(context.filenameExtension)
        let mediaMatches = context.declaredMediaType.map {
            descriptor.probeRule.mediaTypes.contains($0)
        } ?? false
        guard extensionMatches || mediaMatches else { return nil }
        try probeText(context.managedURL)
        let evidence = ProbeEvidence(
            id: "\(descriptor.id):text-probe",
            adapterID: descriptor.id,
            rule: extensionMatches ? "filename-extension" : "media-type",
            detail: extensionMatches ? context.filenameExtension : context.declaredMediaType ?? "",
            confidence: confidence
        )
        return AdapterProbeMatch(
            adapterID: descriptor.id,
            confidence: confidence,
            evidence: [evidence],
            reason: "文本编码与声明格式匹配"
        )
    }

    static func verifyRevision(_ context: AdapterContext) throws {
        guard context.snapshot.revisionKind == .contentDigest else { return }
        let data = try Data(contentsOf: context.managedURL, options: [.mappedIfSafe])
        guard AdapterUtilities.sha256(data) == context.snapshot.revision else {
            throw AdapterError.unsupportedContent("托管文本 digest 与 Snapshot 不一致")
        }
    }

    static func list(
        _ context: AdapterContext,
        adapterID: String,
        kind: ContentNodeKind,
        limit: Int
    ) throws -> [ContentNode] {
        guard limit > 0 else { return [] }
        let locator = rootLocator(context, adapterID: adapterID)
        return [
            ContentNode(
                id: locator.stableID,
                title: context.source.displayName,
                kind: kind,
                locator: locator,
                depth: 0,
                order: 0,
                mediaType: nil,
                isReadable: true
            )
        ]
    }

    static func index(
        _ context: AdapterContext,
        adapterID: String,
        mediaType: String,
        chunkCharacters: Int = indexChunkCharacters,
        overlapCharacters: Int = indexOverlapCharacters,
        emit: @Sendable (Observation) async throws -> Void
    ) async throws {
        let text = try loadText(context.managedURL)
        let chunkSize = max(1, chunkCharacters)
        let overlap = min(max(0, overlapCharacters), chunkSize - 1)
        let path = locatorPath(context)
        var lower = text.startIndex
        var utf16Offset = 0
        var line = 1
        repeat {
            try Task.checkCancellation()
            let upper = text.index(lower, offsetBy: chunkSize, limitedBy: text.endIndex)
                ?? text.endIndex
            let body = String(text[lower..<upper])
            let locator = Locator(
                sourceID: context.source.id,
                snapshotID: context.snapshot.id,
                adapterID: adapterID,
                payload: [
                    "path": path,
                    "indexTextRange": "utf16",
                    "startUTF16": String(utf16Offset),
                    "endUTF16": String(utf16Offset + body.utf16.count),
                    "startLine": String(line),
                    "endLine": String(line + lineBreakCount(body)),
                ],
                structuralPath: path,
                textQuote: body.isEmpty ? nil : TextQuote(
                    prefix: nil, exact: String(body.prefix(160)), suffix: nil
                ),
                fingerprint: AdapterUtilities.sha256(body)
            )
            try await emit(AdapterUtilities.makeObservation(
                context: context,
                adapterID: adapterID,
                locator: locator,
                mediaType: mediaType,
                content: body,
                maxCharacters: chunkSize
            ))
            guard upper != text.endIndex else { break }
            let next = text.index(upper, offsetBy: -overlap)
            let advanced = text[lower..<next]
            utf16Offset += advanced.utf16.count
            line += lineBreakCount(advanced)
            lower = next
        } while lower < text.endIndex
    }

    static func read(
        _ context: AdapterContext,
        adapterID: String,
        locator: Locator,
        mediaType: String,
        maxCharacters: Int
    ) throws -> Observation {
        try context.validate(locator, adapterID: adapterID)
        let text = try loadText(context.managedURL)
        let selected: String
        if locator.payload["indexTextRange"] == "utf16",
           locator.payload["positionKind"] != "textViewport" {
            guard let start = locator.payload["startUTF16"].flatMap(Int.init),
                  let end = locator.payload["endUTF16"].flatMap(Int.init),
                  start >= 0, end >= start, end <= text.utf16.count,
                  let range = Range(NSRange(location: start, length: end - start), in: text),
                  range.lowerBound.samePosition(in: text) != nil,
                  range.upperBound.samePosition(in: text) != nil else {
                throw AdapterError.invalidLocator("索引文本范围超出内容或切断 Unicode 字符")
            }
            selected = String(text[range])
        } else if let lines = locator.lineRange {
            let allLines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            let lower = max(1, lines.lowerBound)
            let upper = min(allLines.count, lines.upperBound)
            guard lower <= upper else {
                throw AdapterError.invalidLocator("行范围超出文本")
            }
            selected = allLines[(lower - 1)...(upper - 1)].joined(separator: "\n")
        } else {
            selected = text
        }
        return AdapterUtilities.makeObservation(
            context: context,
            adapterID: adapterID,
            locator: locator,
            mediaType: mediaType,
            content: selected,
            maxCharacters: maxCharacters
        )
    }

    static func search(
        _ context: AdapterContext,
        adapterID: String,
        query: String,
        limit: Int
    ) throws -> [ContentSearchHit] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        let text = try loadText(context.managedURL)
        var searchRange = text.startIndex..<text.endIndex
        var hits: [ContentSearchHit] = []
        while hits.count < limit,
              let range = text.range(of: needle, options: [.caseInsensitive], range: searchRange) {
            try Task.checkCancellation()
            let prefixSlice = text[..<range.lowerBound]
            let line = 1 + lineBreakCount(prefixSlice)
            let quote = AdapterUtilities.excerpt(from: text, matching: range)
            let prefixStart = text.index(
                range.lowerBound,
                offsetBy: -32,
                limitedBy: text.startIndex
            ) ?? text.startIndex
            let suffixEnd = text.index(
                range.upperBound,
                offsetBy: 32,
                limitedBy: text.endIndex
            ) ?? text.endIndex
            let prefixText = String(text[prefixStart..<range.lowerBound])
            let suffixText = String(text[range.upperBound..<suffixEnd])
            let nsRange = NSRange(range, in: text)
            let locator = Locator(
                sourceID: context.source.id,
                snapshotID: context.snapshot.id,
                adapterID: adapterID,
                payload: [
                    "path": locatorPath(context),
                    "startLine": String(line),
                    "startUTF16": String(nsRange.location),
                    "endUTF16": String(NSMaxRange(nsRange)),
                ],
                structuralPath: locatorPath(context),
                textQuote: TextQuote(
                    prefix: prefixText.isEmpty ? nil : prefixText,
                    exact: String(text[range]),
                    suffix: suffixText.isEmpty ? nil : suffixText
                ),
                fingerprint: AdapterUtilities.sha256(quote)
            )
            hits.append(
                ContentSearchHit(
                    id: "\(locator.stableID):\(hits.count)",
                    sourceID: context.source.id,
                    snapshotID: context.snapshot.id,
                    adapterID: adapterID,
                    locator: locator,
                    title: context.source.displayName,
                    context: quote,
                    rank: 1 / Double(hits.count + 1)
                )
            )
            searchRange = range.upperBound..<text.endIndex
        }
        return hits
    }

    static func presentation(
        _ context: AdapterContext,
        adapterID: String,
        surface: PresentationSurface,
        mediaType: String,
        locator: Locator?
    ) throws -> PresentationDocument {
        let resolvedLocator = locator ?? rootLocator(context, adapterID: adapterID)
        try context.validate(resolvedLocator, adapterID: adapterID)
        let content = try loadText(context.managedURL)
        let resourceRoot = isDirectory(context.contentRootURL)
            ? context.contentRootURL
            : context.managedURL.deletingLastPathComponent()
        return PresentationDocument(
            id: "presentation:\(resolvedLocator.stableID)",
            surface: surface,
            locator: resolvedLocator,
            title: context.source.displayName,
            mediaType: mediaType,
            content: content,
            contentURL: context.managedURL,
            baseURL: resourceRoot,
            limitations: []
        )
    }

    static func resolve(
        _ locator: Locator,
        in context: AdapterContext,
        adapterID: String
    ) throws -> LocatorResolution {
        guard locator.sourceID == context.source.id,
              locator.adapterID == adapterID,
              locator.schemaVersion == Locator.currentSchemaVersion else {
            throw AdapterError.invalidLocator("Source、Adapter 或 schema 不匹配")
        }
        if locator.snapshotID == context.snapshot.id {
            return LocatorResolution(
                state: .current,
                requested: locator,
                resolved: locator,
                reason: "Snapshot 与 Locator 一致"
            )
        }

        let text = try loadText(context.managedURL)
        let currentPath = locatorPath(context)
        let structuralMatch = locator.relativePath == currentPath
        let quoteRange = try matchingQuote(in: text, locator: locator)
        let requiresQuoteRelocation = locator.lineRange != nil
        guard requiresQuoteRelocation ? quoteRange != nil : structuralMatch || quoteRange != nil else {
            return LocatorResolution(
                state: .orphaned,
                requested: locator,
                resolved: nil,
                reason: "新 Snapshot 中未找到结构路径或精确 quote"
            )
        }
        var payload = locator.payload
        payload["path"] = currentPath
        if let quoteRange, locator.lineRange != nil {
            let startLine = 1 + lineBreakCount(text[..<quoteRange.lowerBound])
            let endLine = startLine + lineBreakCount(text[quoteRange])
            payload["startLine"] = String(startLine)
            payload["endLine"] = String(endLine)
            if locator.payload["indexTextRange"] == "utf16" {
                let range = NSRange(quoteRange, in: text)
                payload["startUTF16"] = String(range.location)
                payload["endUTF16"] = String(NSMaxRange(range))
            }
        }
        let relocated = Locator(
            sourceID: context.source.id,
            snapshotID: context.snapshot.id,
            adapterID: adapterID,
            payload: payload,
            structuralPath: locator.structuralPath,
            textQuote: locator.textQuote,
            fingerprint: locator.fingerprint
        )
        return LocatorResolution(
            state: .relocated,
            requested: locator,
            resolved: relocated,
            reason: quoteRange != nil ? "精确 quote 已在新文本中重新定位" : "结构路径仍存在"
        )
    }

    /// Swift Character treats CRLF as one grapheme, just like one source line break.
    static func lineBreakCount(_ text: some StringProtocol) -> Int {
        text.reduce(0) { $1.isNewline ? $0 + 1 : $0 }
    }

    private static func matchingQuote(in text: String, locator: Locator) throws -> Range<String.Index>? {
        guard let quote = locator.textQuote, !quote.exact.isEmpty else { return nil }
        let originalOffset = locator.payload["startUTF16"].flatMap(Int.init)
        var searchRange = text.startIndex..<text.endIndex
        var best: Range<String.Index>?
        var bestContext = -1
        var bestDistance = Int.max
        var tied = false
        while let range = text.range(of: quote.exact, range: searchRange) {
            try Task.checkCancellation()
            let context = (quote.prefix.map { text[..<range.lowerBound].hasSuffix($0) ? 1 : 0 } ?? 0)
                + (quote.suffix.map { text[range.upperBound...].hasPrefix($0) ? 1 : 0 } ?? 0)
            let distance = originalOffset.map {
                abs(NSRange(range, in: text).location - max(0, $0))
            } ?? 0
            if context > bestContext || (context == bestContext && distance < bestDistance) {
                best = range
                bestContext = context
                bestDistance = distance
                tied = false
            } else if context == bestContext && distance == bestDistance {
                tied = true
            }
            searchRange = range.upperBound..<text.endIndex
        }
        // Never silently map an ambiguous repeated quote to its first occurrence.
        return tied ? nil : best
    }

    static func probeText(
        _ url: URL,
        maximumBytes: Int = maximumTextBytes
    ) throws {
        let safeLimit = max(1, maximumBytes)
        if let fileSize = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           fileSize > safeLimit {
            throw AdapterError.textSizeLimit(limit: safeLimit, actual: Int64(fileSize))
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let prefixLimit = min(safeLimit, probePrefixBytes)
        let raw = try handle.read(upToCount: prefixLimit + 1) ?? Data()
        if raw.count > safeLimit {
            throw AdapterError.textSizeLimit(limit: safeLimit, actual: Int64(raw.count))
        }
        let isTruncatedPrefix = raw.count > prefixLimit
        let prefix = isTruncatedPrefix ? Data(raw.prefix(prefixLimit)) : raw
        _ = try decodeTextData(prefix, url: url, isTruncatedPrefix: isTruncatedPrefix)
    }

    static func loadText(
        _ url: URL,
        maximumBytes: Int = maximumTextBytes
    ) throws -> String {
        let safeLimit = max(1, maximumBytes)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: safeLimit + 1) ?? Data()
        guard data.count <= safeLimit else {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
                .map(Int64.init) ?? Int64(data.count)
            throw AdapterError.textSizeLimit(limit: safeLimit, actual: size)
        }
        return try decodeTextData(data, url: url, isTruncatedPrefix: false)
    }

    static func decodeTextData(
        _ data: Data,
        url: URL,
        isTruncatedPrefix: Bool = false
    ) throws -> String {
        guard !data.isEmpty else { return "" }

        // 1. Explicit Unicode BOMs (must precede NUL rejection since UTF-16 naturally contains 0x00).
        if data.count >= 3, data[data.startIndex] == 0xEF, data[data.startIndex + 1] == 0xBB, data[data.startIndex + 2] == 0xBF {
            let body = data.dropFirst(3)
            guard !containsDisallowedControlBytes(body) else {
                throw AdapterError.unreadableText(url.path)
            }
            if let text = decodeStrict(
                Data(body),
                encoding: .utf8,
                isTruncatedPrefix: isTruncatedPrefix,
                rejectReplacementCharacter: false
            ) {
                return text
            }
            throw AdapterError.unreadableText(url.path)
        }
        if data.count >= 2, data[data.startIndex] == 0xFF, data[data.startIndex + 1] == 0xFE {
            if let text = decodeUTF16(Data(data.dropFirst(2)), littleEndian: true, isTruncatedPrefix: isTruncatedPrefix) {
                return text
            }
            throw AdapterError.unreadableText(url.path)
        }
        if data.count >= 2, data[data.startIndex] == 0xFE, data[data.startIndex + 1] == 0xFF {
            if let text = decodeUTF16(Data(data.dropFirst(2)), littleEndian: false, isTruncatedPrefix: isTruncatedPrefix) {
                return text
            }
            throw AdapterError.unreadableText(url.path)
        }

        // 2. Reject binary NUL and non-text C0 control bytes.
        guard !containsDisallowedControlBytes(data) else {
            throw AdapterError.unreadableText(url.path)
        }

        // 3. Strict UTF-8 fast path. Swift's String(data:encoding:.utf8) returns nil on invalid
        // byte sequences and never synthesizes U+FFFD, so literal U+FFFD characters remain valid.
        if let utf8 = decodeStrict(
            data,
            encoding: .utf8,
            isTruncatedPrefix: isTruncatedPrefix,
            rejectReplacementCharacter: false
        ) {
            return utf8
        }

        // 4. Deterministic legacy CJK and Western fallbacks (GB18030 covers GBK/GB2312).
        // Evaluate strict decodes across supported encodings and pick the highest-scoring
        // script-coherent candidate so Shift-JIS/Big5/Windows-1252 are never misread as
        // rare GB18030 ideographs regardless of host locale.
        if let decoded = decodeBestLegacyEncoding(data, isTruncatedPrefix: isTruncatedPrefix) {
            return decoded
        }
        throw AdapterError.unreadableText(url.path)
    }

    private enum LegacyEncodingKind: CaseIterable {
        case gb18030
        case big5
        case shiftJIS
        case windowsCP1252

        var encoding: String.Encoding {
            switch self {
            case .gb18030:
                String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                    CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
                ))
            case .big5:
                String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                    CFStringEncoding(CFStringEncodings.big5.rawValue)
                ))
            case .shiftJIS:
                String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                    CFStringEncoding(CFStringEncodings.shiftJIS.rawValue)
                ))
            case .windowsCP1252:
                .windowsCP1252
            }
        }
    }

    private static func decodeBestLegacyEncoding(
        _ data: Data,
        isTruncatedPrefix: Bool
    ) -> String? {
        let isSampled = data.count > probePrefixBytes
        let sampleData = isSampled ? Data(data.prefix(probePrefixBytes)) : data
        let sampleTruncated = isTruncatedPrefix || isSampled
        var ranked: [(kind: LegacyEncodingKind, score: Int, sampleText: String)] = []
        for kind in LegacyEncodingKind.allCases {
            guard let decodedSample = decodeStrict(
                sampleData,
                encoding: kind.encoding,
                isTruncatedPrefix: sampleTruncated,
                rejectReplacementCharacter: true
            ) else {
                continue
            }
            let score = legacyScriptScore(
                decoded: decodedSample,
                rawSample: sampleData[...],
                kind: kind
            )
            if score > 0 {
                ranked.append((kind, score, decodedSample))
            }
        }
        ranked.sort { $0.score > $1.score }
        for candidate in ranked {
            if !isSampled {
                return candidate.sampleText
            }
            if let fullText = decodeStrict(
                data,
                encoding: candidate.kind.encoding,
                isTruncatedPrefix: isTruncatedPrefix,
                rejectReplacementCharacter: true
            ) {
                return fullText
            }
        }
        return nil
    }

    private static func legacyScriptScore(
        decoded: String,
        rawSample: Data.SubSequence,
        kind: LegacyEncodingKind
    ) -> Int {
        var score = 0
        var nonASCIICount = 0
        var kanaCount = 0
        for scalar in decoded.unicodeScalars.prefix(8_192) {
            let v = scalar.value
            if v < 0x80 {
                score += 1
                continue
            }
            nonASCIICount += 1
            switch v {
            case 0x3040...0x30FF:
                // Full-width Japanese Hiragana / Katakana strongly signals Shift-JIS.
                kanaCount += 1
                score += (kind == .shiftJIS) ? 8 : 2
            case 0x3000...0x303F, 0xFF01...0xFF5E:
                // CJK punctuation and full-width forms.
                score += 4
            case 0x4E00...0x9FFF:
                // Common CJK Unified Ideographs.
                score += 3
            case 0xFF61...0xFF9F:
                // Half-width Katakana usually indicates GB18030/Big5 bytes misread as Shift-JIS.
                score -= 5
            case 0x0080...0x009F:
                // C1 controls should not appear in real prose.
                score -= 8
            case 0x00A0...0x024F, 0x2013...0x2026:
                // Accented Latin and Windows-1252 typographic punctuation.
                score += (kind == .windowsCP1252) ? 3 : -1
            default:
                score -= 2
            }
        }
        if kind == .shiftJIS, nonASCIICount > 0, kanaCount == 0 {
            // Short Western strings with Windows-1252 smart quotes (e.g. “Café”) can accidentally
            // pair 0x93/0xE9 with adjacent ASCII letters into stray JIS Level-2 kanji; discount
            // Shift-JIS when ASCII-adjacent bytes form isolated kanji with zero kana.
            var asciiLetterAdjacentLeadBytes = 0
            var index = rawSample.startIndex
            while index < rawSample.endIndex {
                let b = rawSample[index]
                if (0x81...0x9F).contains(b) || (0xE0...0xFC).contains(b) {
                    let next = rawSample.index(after: index)
                    if next < rawSample.endIndex {
                        let trail = rawSample[next]
                        if (0x41...0x5A).contains(trail) || (0x61...0x7A).contains(trail) {
                            asciiLetterAdjacentLeadBytes += 1
                        }
                        index = rawSample.index(after: next)
                        continue
                    }
                }
                index = rawSample.index(after: index)
            }
            score -= asciiLetterAdjacentLeadBytes * 3
        } else if kind == .gb18030, nonASCIICount > 0 {
            // Standard Simplified Chinese (GB2312/GBK common plane) uses lead bytes 0xA1..0xF7
            // paired with 0xA1..0xFE; heavy use of 0x81..0xA0 lead bytes indicates Shift-JIS
            // or non-GB2312 binary misdecoded into obscure GB18030 ideographs.
            var rareLeadBytes = 0
            var commonGBLeadBytes = 0
            var index = rawSample.startIndex
            while index < rawSample.endIndex {
                let b = rawSample[index]
                if b < 0x80 {
                    index = rawSample.index(after: index)
                } else {
                    let next = rawSample.index(after: index)
                    if next < rawSample.endIndex {
                        let trail = rawSample[next]
                        if (0xA1...0xF7).contains(b), (0xA1...0xFE).contains(trail) {
                            commonGBLeadBytes += 1
                        } else if (0x81...0xA0).contains(b) || (0x40...0x7E).contains(trail) {
                            rareLeadBytes += 1
                        }
                        index = rawSample.index(after: next)
                    } else {
                        break
                    }
                }
            }
            score += commonGBLeadBytes * 2 - rareLeadBytes * 3
        } else if kind == .windowsCP1252, nonASCIICount > 0 {
            // Only penalize long contiguous high-byte runs (>= 4 bytes), which indicate CJK
            // multi-byte text rather than short Western sequences like «é» or “Café”.
            var excessRunBytes = 0
            var currentRun = 0
            for byte in rawSample {
                if byte >= 0x80 {
                    currentRun += 1
                    if currentRun >= 4 {
                        excessRunBytes += 1
                    }
                } else {
                    currentRun = 0
                }
            }
            score -= excessRunBytes * 4
        }
        return score
    }

    private static func containsDisallowedControlBytes<C: Collection>(_ bytes: C) -> Bool where C.Element == UInt8 {
        bytes.contains { byte in
            byte < 0x20 && byte != 0x09 && byte != 0x0A && byte != 0x0C && byte != 0x0D && byte != 0x1B
        }
    }

    private static func decodeStrict(
        _ data: Data,
        encoding: String.Encoding,
        isTruncatedPrefix: Bool,
        rejectReplacementCharacter: Bool = true
    ) -> String? {
        let maxTrim = isTruncatedPrefix ? min(3, max(0, data.count - 1)) : 0
        for trim in 0...maxTrim {
            let slice = trim == 0 ? data : data.dropLast(trim)
            if let decoded = String(data: slice, encoding: encoding),
               !decoded.unicodeScalars.contains("\0"),
               (!rejectReplacementCharacter || !decoded.unicodeScalars.contains("\u{FFFD}")) {
                return decoded
            }
        }
        return nil
    }

    private static func decodeUTF16(
        _ body: Data,
        littleEndian: Bool,
        isTruncatedPrefix: Bool
    ) -> String? {
        var candidate = body
        if isTruncatedPrefix {
            if candidate.count % 2 == 1 {
                candidate = candidate.dropLast(1)
            }
            if candidate.count >= 2 {
                let lastHi = candidate[candidate.index(candidate.endIndex, offsetBy: -2)]
                let lastLo = candidate[candidate.index(candidate.endIndex, offsetBy: -1)]
                let codeUnit = littleEndian
                    ? (UInt16(lastLo) << 8) | UInt16(lastHi)
                    : (UInt16(lastHi) << 8) | UInt16(lastLo)
                if (0xD800...0xDBFF).contains(codeUnit) {
                    candidate = candidate.dropLast(2)
                }
            }
        } else if candidate.count % 2 == 1 {
            return nil
        }
        let encoding: String.Encoding = littleEndian ? .utf16LittleEndian : .utf16BigEndian
        guard let decoded = String(data: candidate, encoding: encoding),
              !decoded.unicodeScalars.contains("\0") else {
            return nil
        }
        return decoded
    }

    static func rootLocator(_ context: AdapterContext, adapterID: String) -> Locator {
        Locator(
            sourceID: context.source.id,
            snapshotID: context.snapshot.id,
            adapterID: adapterID,
            payload: ["path": locatorPath(context)],
            structuralPath: locatorPath(context),
            textQuote: nil,
            fingerprint: context.snapshot.digest
        )
    }

    static func locatorPath(_ context: AdapterContext) -> String {
        let root = context.contentRootURL.standardizedFileURL.pathComponents
        let candidate = context.managedURL.standardizedFileURL.pathComponents
        if candidate.count > root.count, candidate.starts(with: root) {
            return candidate.dropFirst(root.count).joined(separator: "/")
        }
        return context.source.displayName
    }

    static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }
}
